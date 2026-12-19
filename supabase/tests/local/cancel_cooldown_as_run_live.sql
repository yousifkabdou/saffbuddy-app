/* TEST FIXTURE, never run this. An exact copy of supabase/cancel_cooldown_2026_12_06.sql as merged
   in PR #80 and run on the live project on 2026-12-06, before that design was replaced (#81).
   run-sql-checks.mjs applies it and then undo_cancel_cooldown_2026_12_06.sql, so the checks prove
   the undo really brings the live database back. */

/* Cancel cooldown (#67), 2026-12-06. Run ONCE on the live project in the SQL Editor, as a whole,
   AFTER the app update that understands 'too_soon' is published (see the end of this comment).
   Safe to run again: every step adds if missing or replaces.
   Running handover_2026_11_28.sql or request_pushes_2026_11_29.sql again would put back a
   leave_request_as() without the cooldown, with no error. If that ever happens, run this again after.
   Same SQL as requests.sql (posted_at, set_posted_at) and joiners.sql (leave_request_as);
   sqlDrift.test.ts checks they match.

   Why: every new request pushes everyone of that gender who isn't in a request, and a requester
   alone could cancel at once and post again, so a post/cancel loop could send those pushes as fast
   as it ran. Now a cancel within 2 minutes of posting is refused.

   What changes for who can see or write what:
   - requests gains posted_at (when the request was posted). Nobody but the admin can read or change
     it: it's not in the select grant, there's no update grant, and a trigger overwrites whatever a
     client sends on insert with the server's time. It's deleted with the request (about 10 minutes
     after the start time, or on cancel), so it's no history.
   - leave_request() (Leave/Cancel in the app) returns 'too_soon' and changes nothing when a
     requester alone cancels within 2 minutes of posting. Handing over (requester with joiners),
     a joiner leaving, and account deletion work as before, at any time.
   Existing requests get posted_at = the time this runs, so they can be cancelled 2 minutes later.

   Order: publish the app update (eas update) FIRST. An app without it treats 'too_soon' as done:
   the request disappears from the screen, then comes back on the next refresh, with no message.
   (The new app with the old database is fine: it just never gets 'too_soon'.)
   Afterwards: run supabase/tests/cancel_cooldown_checks.sql in the SQL Editor (it ends in rollback). */

begin;

alter table public.requests add column if not exists posted_at timestamptz not null default now();

create or replace function public.set_posted_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.posted_at := now();
  return new;
end;
$$;

revoke execute on function public.set_posted_at() from public, anon, authenticated;

drop trigger if exists set_posted_at on public.requests;
create trigger set_posted_at
before insert on public.requests
for each row execute function public.set_posted_at();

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
    -- Nobody to hand over to, so this is a cancel. posted_at is the original post time, so after a
    -- handover the new holder waits out the rest of the same 2 minutes.
    if enforce_cutoff and mine.posted_at > now() - interval '2 minutes' then
      return 'too_soon';
    end if;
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

commit;
