/* Undo the Cancel block (#67), 2026-12-06. Run on the live project in the SQL Editor, as a whole,
   NOW: it puts back how Cancel worked before, which is what the app people have expects.
   Safe to run again, and safe on a database that never had the Cancel block.

   cancel_cooldown_2026_12_06.sql (PR #80) was run live, then replaced by a limit on posting
   (post_cooldown.sql, PR #81) before the app update went out. Until this runs, someone who cancels
   within 2 minutes of posting sees the request vanish and come back with no message.

   What changes for who can see or write what:
   - Cancel (leave_request()) works at once again for a requester alone: no 'too_soon'.
     leave_request_as() becomes exactly the copy in joiners.sql (sqlDrift.test.ts checks).
   - requests.posted_at, and the trigger that set it, are removed. That deletes the posting times of
     current requests; nothing else used them.
   Nothing else changes. Leaving, handover, the join cutoff and account deletion work as before.

   It checks itself at the end: if anything of the Cancel block is left, it stops with an error and
   nothing is saved. Afterwards, run supabase/tests/security_checks.sql and handover_checks.sql
   (both cancel at once; each ends in rollback).
   post_cooldown.sql comes later, AFTER the app update (see its header). */

begin;

drop trigger if exists set_posted_at on public.requests;
drop function if exists public.set_posted_at();
alter table public.requests drop column if exists posted_at;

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

revoke execute on function public.leave_request_as(uuid, boolean) from public, anon, authenticated;

-- Self-check: nothing of the Cancel block is left.
do $$
begin
  if exists (select 1 from information_schema.columns
             where table_schema = 'public' and table_name = 'requests' and column_name = 'posted_at')
     or exists (select 1 from pg_proc where proname = 'set_posted_at' and pronamespace = 'public'::regnamespace)
     or (select prosrc ~ 'too_soon' from pg_proc where oid = 'public.leave_request_as(uuid, boolean)'::regprocedure) then
    raise exception 'FAIL: the Cancel block is still there';
  end if;
end $$;

commit;
