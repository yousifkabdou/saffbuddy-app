/* Post cooldown (#67), 2026-12-06. A schema file, and also run ONCE on the live project in the
   SQL Editor, as a whole, AFTER the app update that explains it is published (see the end).
   Safe to run again: every step creates if missing or replaces.

   Why: every new request pushes everyone of that gender who isn't in a request (push_on_request in
   pushes.sql). A requester alone can cancel at once and post again, so without a limit a
   post/cancel loop could send those pushes as fast as it ran. Now a user can post at most one
   request every 2 minutes. Cancelling, leaving and joining are never held back.

   What changes for who can see or write what:
   - New table post_cooldowns: one row per user who posted in the last 2 minutes, holding only
     until when they can't post again. No room, no request. Nobody can read or write it through
     the app or the API (RLS on, no policies, no grants to anon/authenticated). A job deletes each
     row once its time is up (every minute), and deleting an account deletes its row.
   - Posting a request (post_request() or a direct insert) is refused with error SB429 if the
     user's cooldown hasn't run out. Nothing else about posting changes.

   Order: publish the app update (eas update) FIRST, so a refused post shows "You can request again
   2 minutes after your last request" instead of a generic "Couldn't post your request".
   Afterwards: run supabase/tests/post_cooldown_checks.sql in the SQL Editor (it ends in rollback). */

begin;

create table if not exists public.post_cooldowns (
  owner uuid primary key references public.profiles(id) on delete cascade,
  until timestamptz not null
);
alter table public.post_cooldowns enable row level security;
-- Supabase gives anon and authenticated every right on new tables: take them all away.
revoke all on public.post_cooldowns from anon, authenticated;

/* Runs before every insert into requests. If the poster's cooldown hasn't run out, the insert is
   refused; otherwise it starts a new one. Both happen in the insert's transaction, so a post that
   fails for any other reason doesn't start a cooldown either.
   Fires after one_role_on_request (triggers run in name order), which takes the per-user lock, so
   two posts at the same instant can't both pass.
   security definer: it writes post_cooldowns, which the poster can't. It only ever touches the
   poster's own row: an insert naming someone else as requester is left to the insert policy,
   which refuses it. Skipping those also means the error can't reveal whether that other user
   posted recently (they'd get "cooling down" instead of "not allowed"). */
create or replace function public.check_post_cooldown()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.requester is distinct from auth.uid() then
    return new;
  end if;
  -- Already holding a request: the insert fails anyway on requests' unique requester, whose
  -- "you already have a request" says more than a cooldown would. Leave it to that.
  if exists (select 1 from public.requests r where r.requester = new.requester) then
    return new;
  end if;
  if exists (select 1 from public.post_cooldowns c where c.owner = new.requester and c.until > now()) then
    raise exception 'You can request again 2 minutes after your last request' using errcode = 'SB429';
  end if;
  insert into public.post_cooldowns (owner, until)
  values (new.requester, now() + interval '2 minutes')
  on conflict (owner) do update set until = excluded.until;
  return new;
end;
$$;

revoke execute on function public.check_post_cooldown() from public, anon, authenticated;

drop trigger if exists post_cooldown_on_request on public.requests;
create trigger post_cooldown_on_request
before insert on public.requests
for each row execute function public.check_post_cooldown();

-- Deletes cooldowns that have run out, so none is kept longer than its 2 minutes (give or take
-- the minute between runs). Not security definer: pg_cron runs it as postgres.
create or replace function public.clear_post_cooldowns()
returns void
language sql
set search_path = ''
as $$
  delete from public.post_cooldowns where until <= now()
$$;

revoke execute on function public.clear_post_cooldowns() from public, anon, authenticated;

-- Same name again replaces the job, so re-running this file doesn't add a second one.
select cron.schedule(
  'clear-post-cooldowns',
  '* * * * *',  -- every minute
  $$select public.clear_post_cooldowns()$$
);

commit;
