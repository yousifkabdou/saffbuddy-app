/* New request, leave and handover pushes (#49), 2026-11-29. Run ONCE on the live project in the
   SQL Editor, as a whole: FIRST run supabase/pushes.sql again (it adds the push functions this
   calls), THEN this file. It also has to come after handover_2026_11_28.sql: running that one
   again would put back the leave_request_as() without pushes (if it ever is, run this again).
   Safe to run again, but running it again removes the Cancel cooldown (#67) from
   leave_request_as(): if it ever is, run cancel_cooldown_2026_12_06.sql again after it.

   Before running it: npm test passes (request_pushes_checks.sql checks who gets which push).
   After running it: run supabase/tests/push_live_checks.sql and handover_checks.sql.

   What changes for who can see or write what: nothing. leave_request_as() does exactly what it
   did, then queues the "left" / "now yours" pushes. Pushes carry only title, body and kind
   (docs/adr/0003). Clients still can't call leave_request_as() or any push function. */

begin;

-- Stop here if pushes.sql hasn't been run yet: without push_on_leave(), every leave would fail.
do $$
begin
  if to_regprocedure('public.push_on_leave(uuid, uuid, timestamptz)') is null
     or to_regprocedure('public.push_on_handover(uuid, uuid)') is null then
    raise exception 'Run supabase/pushes.sql first';
  end if;
end $$;

-- Leave / cancel / handover, now with pushes (copied from joins.sql; src/lib/__tests__/sqlDrift.test.ts checks they match)
-- BEGIN copy of joins.sql
create or replace function public.leave_request_as(who uuid, enforce_cutoff boolean)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  mine public.requests%rowtype;
  new_requester uuid;
  joined_request uuid;
  joined_start timestamptz;
  joined_time timestamptz;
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
        perform public.push_on_handover(mine.id, new_requester); -- supabase/pushes.sql
        return 'handed_over';
      end if;
      -- They left while we waited for their lock: try the next earliest.
    end loop;
    delete from public.requests where id = mine.id;
    return 'cancelled';
  end if;

  select r.id, r.start_time, j.joined_at into joined_request, joined_start, joined_time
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
  perform public.push_on_leave(joined_request, who, joined_time); -- supabase/pushes.sql
  return 'left';
end;
$$;
-- END copy

revoke execute on function public.leave_request_as(uuid, boolean) from public, anon, authenticated;

commit;
