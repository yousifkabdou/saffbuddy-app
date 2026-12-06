/* Checks for the heartbeat (supabase/heartbeat.sql): anon can run it, it returns nothing about
   the app, and it opens nothing else to anon. Every rule has its negative case.

   Run the whole file in the SQL Editor. It ends in rollback, so nothing is saved.
   Result: "Success. No rows returned" = every check passed. A failure stops with an error
   "FAIL: <check names>".
   npm test also runs this file on a local Postgres (supabase/tests/run-sql-checks.mjs). */
begin;

-- Runs one query as anon, the way PostgREST would for a request with only the public key.
-- Returns 'ok:<value>' or 'error:<sqlstate>'.
create function pg_temp.as_anon(stmt text) returns text language plpgsql as $$
declare v text;
begin
  perform set_config('request.jwt.claims', '{"role":"anon"}', true);
  set local role anon;
  execute stmt into v;
  reset role;
  return 'ok:' || coalesce(v, 'null');
exception when others then
  reset role;
  return 'error:' || sqlstate;
end $$;

create temp table results (test text, expected text, actual text);
create function pg_temp.check(test text, expected text, actual text) returns void language sql as $$
  insert into results values (test, expected, actual)
$$;

select pg_temp.check('H1 anon can run heartbeat() and gets 1', 'ok:1',
  pg_temp.as_anon('select public.heartbeat()::text'));

-- Runs with the caller's own rights (not security definer), so it can't reach anything anon can't.
select pg_temp.check('H2 NEGATIVE: heartbeat() is not security definer', 'false',
  (select prosecdef::text from pg_proc where oid = 'public.heartbeat()'::regprocedure));

-- 'stable' makes Postgres refuse any write inside it, so it can't be turned into a way to write.
select pg_temp.check('H3 heartbeat() is read-only (stable or immutable)', 'true',
  (select (provolatile in ('s', 'i'))::text from pg_proc where oid = 'public.heartbeat()'::regprocedure));

select pg_temp.check('H4 NEGATIVE: heartbeat() reads no table', 'false',
  (select (prosrc ~* '\m(from|join)\M')::text from pg_proc where oid = 'public.heartbeat()'::regprocedure));

-- Not just the tables G5 in security_checks.sql names: every table and view in public, so a
-- table added later is covered too. Views, so H8/H9 can prove they'd catch a leak.
create temp view anon_tables as select coalesce(string_agg(distinct c.relname, ', ' order by c.relname), 'none') as found
  from pg_class c, unnest(array['SELECT','INSERT','UPDATE','DELETE']) p
  where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'v', 'm', 'p')
    and has_table_privilege('anon', c.oid, p);
create temp view anon_functions as select coalesce(string_agg(p.proname, ', ' order by p.proname), 'none') as found
  from pg_proc p
  where p.pronamespace = 'public'::regnamespace
    and has_function_privilege('anon', p.oid, 'EXECUTE')
    -- Not counted: event trigger functions (nobody can call one directly, e.g. Supabase's own
    -- rls_auto_enable on the live project) and functions an extension installed in public.
    and p.prorettype <> 'event_trigger'::regtype
    and not exists (select 1 from pg_depend d
                    where d.classid = 'pg_proc'::regclass and d.objid = p.oid and d.deptype = 'e');

select pg_temp.check('H5 NEGATIVE: anon has no privilege on any table or view in public', 'none',
  (select found from anon_tables));
select pg_temp.check('H6 NEGATIVE: heartbeat() is the only function in public anon can run', 'heartbeat',
  (select found from anon_functions));

select pg_temp.check('H7 signed-in users don''t need it, so they can''t run it either', 'false',
  has_function_privilege('authenticated', 'public.heartbeat()', 'EXECUTE')::text);

-- Prove H5 and H6 would catch a leak: plant one of each (rolled back at the end).
create table public.leak_example (x int);
grant select on public.leak_example to anon;
create function public.leak_example_fn() returns int language sql as $f$ select 1 $f$;
select pg_temp.check('H8 H5 catches a table anon can read', 'leak_example', (select found from anon_tables));
select pg_temp.check('H9 H6 catches another function anon can run', 'heartbeat, leak_example_fn',
  (select found from anon_functions));

select test, expected, actual,
  case when actual is not distinct from expected then 'pass' else 'FAIL' end as result
from results;

do $$
declare failed text;
begin
  select string_agg(test || ' (expected ' || expected || ', got ' || coalesce(actual, 'null') || ')', '; ')
    into failed from results where actual is distinct from expected;
  if failed is not null then raise exception 'FAIL: %', failed; end if;
end $$;

rollback;
