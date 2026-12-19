/// <reference types="node" />
import { describe, expect, it } from "@jest/globals";
import { readFileSync } from "fs";
import { join } from "path";

// The migrations (MIGRATIONS below) re-create functions and policies that also live in the schema files.
// The live database (and npm test's local one) ends up with whichever copy ran last: the migrations.
// sqlConstants.test.ts only reads the schema files, so if one copy is edited and not the other,
// every test still passes while the database runs the other version. This checks they match.
const sql = (file: string) => readFileSync(join(__dirname, "../../../supabase", file), "utf8");

// Every "create or replace function public.<name>" ... "$$;" block, keyed by name, whitespace squashed.
function functions(text: string): Record<string, string> {
  const out: Record<string, string> = {};
  for (const m of text.matchAll(/create or replace function public\.(\w+)\([\s\S]*?\$\$[\s\S]*?\$\$;/g)) {
    out[m[1]] = m[0].replace(/\s+/g, " ").trim();
  }
  return out;
}

// Every 'create policy "<name>"' ... ';' block, keyed by name, whitespace squashed and "public." dropped
// (the migration qualifies table names, the schema files don't; both mean the same table).
function policies(text: string): Record<string, string> {
  const out: Record<string, string> = {};
  for (const m of text.matchAll(/create policy "([^"]+)"[\s\S]*?;/g)) {
    out[m[1]] = m[0].replace(/public\./g, "").replace(/\s+/g, " ").trim();
  }
  return out;
}

// Policies a file drops ('drop policy if exists "<name>"'), in the order they appear.
function droppedPolicies(text: string): { name: string; at: number }[] {
  return [...text.matchAll(/drop policy if exists "([^"]+)"/g)].map((m) => ({ name: m[1], at: m.index }));
}

// Every "grant ... ;" statement, whitespace squashed and "public." dropped (as for policies).
function grants(text: string): string[] {
  return [...text.matchAll(/^\s*grant [\s\S]*?;/gm)].map((m) => m[0].replace(/public\./g, "").replace(/\s+/g, " ").trim());
}

// Migrations in the order they're run on the live project (and in run-sql-checks.mjs).
const MIGRATIONS = ["hardening_2026_11_23.sql", "handover_2026_11_28.sql", "request_pushes_2026_11_29.sql",
  "invite_list_2026_12_04.sql", "undo_cancel_cooldown_2026_12_06.sql", "closed_rooms_2026_12_18.sql"];

// What the live database ends up with after every migration: the last definition of each
// function and policy wins, and a policy dropped (and not re-created after) is null.
function finalState() {
  const fns: Record<string, string> = {};
  const pols: Record<string, string | null> = {};
  for (const file of MIGRATIONS) {
    const text = sql(file);
    Object.assign(fns, functions(text));
    // Within a file, a drop then create of the same name leaves it created: apply in file order.
    const created = [...text.matchAll(/create policy "([^"]+)"/g)].map((m) => ({ name: m[1], at: m.index }));
    const defs = policies(text);
    for (const e of [...droppedPolicies(text).map((d) => ({ ...d, def: null })),
                     ...created.map((c) => ({ ...c, def: defs[c.name] }))].sort((a, b) => a.at - b.at)) {
      pols[e.name] = e.def;
    }
  }
  return { fns, pols };
}

describe("the migrations and the schema files define the same SQL", () => {
  const schema = ["profile.sql", "requests.sql", "joiners.sql", "expiry.sql", "live_updates.sql",
    "delete_account.sql", "verify_osu_email.sql"].map(sql).join("\n");
  const { fns, pols } = finalState();

  it.each(Object.keys(fns))("function %s", (name) => {
    expect(functions(schema)[name]).toBe(fns[name]);
  });

  // A dropped policy must be gone from the schema too, or a fresh project would still have it.
  it.each(Object.keys(pols))("policy %s", (name) => {
    expect(policies(schema)[name] ?? null).toBe(pols[name]);
  });

  // Grants too: re-running an old migration (by mistake, or to re-apply one part of it) must not
  // hand back a right the schema has since taken away, e.g. direct deletes that skip the handover.
  it.each(MIGRATIONS)("every grant in %s is also in the schema files", (file) => {
    const schemaGrants = grants([schema, ...["rooms.sql", "push_tokens.sql", "pushes.sql"].map(sql)].join("\n"));
    expect(grants(sql(file)).filter((g) => !schemaGrants.includes(g))).toEqual([]);
  });

  it("finds the blocks it compares (so an empty match can't pass silently)", () => {
    expect(Object.keys(fns).length).toBeGreaterThanOrEqual(10);
    // The 2026-11-23 delete policies, dropped by the handover migration.
    expect(Object.values(pols).filter((p) => p === null).length).toBeGreaterThanOrEqual(2);
  });
});
