/* Request handover (#46), 2026-11-28. Run ONCE on the live project in the SQL Editor, as a whole,
   AFTER hardening_2026_11_23.sql (running that one again would re-grant direct deletes; if it
   ever is, run this file again after it). Safe to run again: every step replaces or re-creates.
   Running this again removes the Cancel cooldown (#67) from leave_request_as(): if it ever is,
   run request_pushes_2026_11_29.sql and then cancel_cooldown_2026_12_06.sql again after it.

   Before running it: npm test passes (it builds a local database from the schema files, runs both
   migrations, then the checks in supabase/tests/, including handover_checks.sql).
   After running it: run supabase/tests/security_checks.sql and handover_checks.sql in the SQL
   Editor; each ends in rollback and raises "FAIL: ..." if any check fails.

   What changes for who can see or write what:
   1. joiners.joined_at: when someone joined, set by the database. Clients can insert only
      member and request_id, so nobody can backdate a join. Only the joiner can read their own row
      (unchanged select policy), and the row is deleted when they leave or the request ends.
   2. Clients can no longer delete from requests or joiners directly. Leave and Cancel go through
      leave_request(), which hands a request with joiners over to its earliest joiner instead of
      deleting it. Still refused after the join cutoff (start + 2 min).
   3. delete_my_account() hands the user's request over before deleting them.
   4. The live-update ping also fires when a request's requester changes (a handover).
   requests.requester stays hidden from clients (no change to the select grant). */

begin;

-- 1. joined_at. Existing joins get the time this runs; ties are broken by member id.
alter table public.joiners add column if not exists joined_at timestamptz not null default now();

-- 2. Grants and the old delete policies. Revoking table-wide insert also removes any column grant,
--    so the column grant comes after it.
revoke delete on public.requests from anon, authenticated;
revoke insert, delete on public.joiners from anon, authenticated;
grant insert (member, request_id) on public.joiners to authenticated;
drop policy if exists "requesters cancel only before the join cutoff" on public.requests;
drop policy if exists "joiners leave only before the join cutoff" on public.joiners;

-- Leave / cancel / handover (copied from joins.sql; src/lib/__tests__/sqlDrift.test.ts checks they match)
create or replace function public.leave_request_as(who uuid, enforce_cutoff boolean)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  mine public.requests%rowtype;
  new_requester uuid;
  joined_start timestamptz;
begin
  if who is null then
    return null;
  end if;
  perform pg_advisory_xact_lock(hashtext('saffbuddy-member:' || who::text));

  select * into mine from public.requests where requester = who for update;
  if found then
    if enforce_cutoff and mine.start_time <= now() - interval '2 minutes' then
      return 'too_late';
    end if;
    loop
      -- Earliest joiner; member breaks a tie so the choice never depends on row order.
      select member into new_requester from public.joiners
      where request_id = mine.id
      order by joined_at, member
      limit 1;
      exit when new_requester is null; -- nobody (left) in it: cancel below
      perform pg_advisory_xact_lock(hashtext('saffbuddy-member:' || new_requester::text));
      delete from public.joiners where member = new_requester and request_id = mine.id;
      if found then
        update public.requests set requester = new_requester where id = mine.id;
        return 'handed_over';
      end if;
      -- They left while we waited for their lock: try the next earliest.
    end loop;
    delete from public.requests where id = mine.id;
    return 'cancelled';
  end if;

  select r.start_time into joined_start
  from public.joiners j join public.requests r on r.id = j.request_id
  where j.member = who
  for update of j;
  if not found then
    return null;
  end if;
  if enforce_cutoff and joined_start <= now() - interval '2 minutes' then
    return 'too_late';
  end if;
  delete from public.joiners where member = who;
  return 'left';
end;
$$;

revoke execute on function public.leave_request_as(uuid, boolean) from public, anon, authenticated;

create or replace function public.leave_request()
returns text
language sql
security definer
set search_path = ''
as $$
  select public.leave_request_as(auth.uid(), true)
$$;

revoke execute on function public.leave_request() from public, anon;
grant execute on function public.leave_request() to authenticated;

-- 3. Account deletion hands over first (copied from delete_account.sql)
create or replace function public.delete_my_account()
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform public.leave_request_as(auth.uid(), false);
  delete from auth.users where id = auth.uid();
end;
$$;

revoke execute on function public.delete_my_account() from public, anon;
grant execute on function public.delete_my_account() to authenticated;

-- 4. Ping on handover too (live_updates.sql)
drop trigger if exists ping_on_request_change on public.requests;
create trigger ping_on_request_change
after insert or delete or update of requester on public.requests
for each row execute function public.ping_request_change();

commit;
