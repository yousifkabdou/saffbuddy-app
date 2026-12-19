// Runs the SQL checks in supabase/tests/ on a local Postgres (PGlite: real Postgres compiled
// to WebAssembly, in memory), so `npm test` and CI catch a broken security rule without
// touching the live project. Plain Node, not Jest: Jest can't load PGlite's WebAssembly.
//
// It builds the database from the schema files in the README's order, on top of a small stub
// of Supabase's auth/realtime/cron (local/supabase_stub.sql), then applies the latest migration
// again to prove it's safe to re-run. Each check file raises "FAIL: ..." if a check fails.
// The live project can still differ (dashboard edits), so also run the files in the SQL Editor.
import { PGlite } from "@electric-sql/pglite";
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const dir = join(dirname(fileURLToPath(import.meta.url)), "..");
const read = (file) => readFileSync(join(dir, file), "utf8");

// Order matters: each file uses tables or functions from the ones before it.
const SCHEMA_ORDER = [
  "profile.sql", "rooms.sql", "requests.sql", "joiners.sql", "tally.sql",
  "expiry.sql", "live_updates.sql", "delete_account.sql", "verify_osu_email.sql", "push_tokens.sql", "notification_settings.sql", "pushes.sql", "heartbeat.sql", "post_cooldown.sql",
];
// notification_settings.sql, pushes.sql, heartbeat.sql and post_cooldown.sql are schema files, not migrations; they're
// re-run here only to prove they're safe to run again (the live project runs the first two again
// for #51, and the last two once each to add them).
const MIGRATIONS = ["hardening_2026_11_23.sql", "handover_2026_11_28.sql", "request_pushes_2026_11_29.sql",
  "notification_settings.sql", "pushes.sql", "invite_list_2026_12_04.sql", "heartbeat.sql", "tests/local/cancel_cooldown_as_run_live.sql", "undo_cancel_cooldown_2026_12_06.sql",
  "undo_cancel_cooldown_2026_12_06.sql", "post_cooldown.sql", "closed_rooms_2026_12_18.sql"];
const CHECKS = ["security_checks.sql", "expiry_checks.sql", "delete_account_checks.sql", "live_updates_checks.sql", "overnight_checks.sql", "handover_checks.sql", "push_tokens_checks.sql", "push_checks.sql", "request_pushes_checks.sql", "notification_settings_checks.sql", "notification_switch_pushes_checks.sql", "invite_checks.sql", "heartbeat_checks.sql", "post_cooldown_checks.sql", "closed_rooms_checks.sql"];

// Merged but not yet run on the live project, each with the check file that only works once it
// is. The other checks also run on a database without these files, the way live is now: the
// check files get run in the SQL Editor there in between, and must work (#67: handover_checks
// broke live because it used post_cooldowns before post_cooldown.sql had been run).
// Take a file out of here once it's been run live.
const NOT_YET_LIVE = {}; // e.g. { "post_cooldown.sql": "post_cooldown_checks.sql" } until it was run live on 2026-12-06

async function run(db, label, file) {
  try {
    await db.exec(read(file));
    console.log(`  ok    ${label} ${file}`);
    return true;
  } catch (e) {
    console.log(`  FAIL  ${label} ${file}\n        ${e.message}`);
    await db.exec("rollback").catch(() => {}); // a failed file leaves its transaction open
    return false;
  }
}

// Builds a fresh database without the files in `skip`, then runs every check file except `skipChecks`.
async function build(title, skip, skipChecks) {
  console.log(title);
  const db = new PGlite();
  let ok = await run(db, "stub  ", "tests/local/supabase_stub.sql");
  for (const f of SCHEMA_ORDER.filter((f) => !skip.includes(f))) ok = ok && (await run(db, "schema", f));
  for (const f of MIGRATIONS.filter((f) => !skip.includes(f))) ok = ok && (await run(db, "rerun ", f));
  if (ok) {
    // Every check file runs even if an earlier one failed, so one run shows all failures.
    for (const f of CHECKS.filter((f) => !skipChecks.includes(f))) ok = (await run(db, "check ", `tests/${f}`)) && ok;
  }
  await db.close();
  return ok;
}

let ok = await build("All schema files:", [], []);
if (Object.keys(NOT_YET_LIVE).length > 0) {
  ok = (await build(`As live is now (without ${Object.keys(NOT_YET_LIVE).join(", ")}):`,
    Object.keys(NOT_YET_LIVE), Object.values(NOT_YET_LIVE))) && ok;
}
console.log(ok ? "SQL checks passed" : "SQL checks FAILED");
process.exit(ok ? 0 : 1);
