/* Heartbeat (added 2026-12-05). A schema file, and also run ONCE on the live project in the
   SQL Editor, as a whole. Safe to run again: it replaces the function and repeats the same grants.

   Why: Supabase pauses a Free plan project after a week without database activity (e.g. over a
   break), and the app is down until someone restores it from the dashboard. A GitHub Actions job
   (.github/workflows/heartbeat.yml) calls this once a day so the project never looks idle.

   What changes for who can see or write what:
   - anon (anyone with the public app key, which ships inside the app) can run heartbeat(). It
     returns the number 1 and reads no table, so it reveals nothing about users, rooms or requests.
   - Not security definer: it runs with anon's own rights, which still reach no table.
   - stable: Postgres refuses any write inside it.
   Nothing else changes: anon still has no access to any table, and no other function.

   Afterwards: run supabase/tests/heartbeat_checks.sql in the SQL Editor (it ends in rollback).
   If the API can't find the function at first (error PGRST202), run: notify pgrst, 'reload schema'; */

begin;

create or replace function public.heartbeat()
returns integer
language sql
stable
set search_path = ''
as $$
  select 1
$$;

-- New functions are executable by everyone (Postgres default) and Supabase also grants them to
-- anon and authenticated: take it all away, then give back only what the job needs.
revoke execute on function public.heartbeat() from public, anon, authenticated;
grant execute on function public.heartbeat() to anon;

commit;
