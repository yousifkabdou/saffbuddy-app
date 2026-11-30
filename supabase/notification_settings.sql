/* Notification switches (#51): which server-sent pushes a user wants. One row per user.

   Only the pushes the server sends are here, because the server has to know them to skip a user
   (send_push in pushes.sql reads this table). The phone-only types (start reminder, prayer
   reminders) are stored on the phone and never sent to us (src/lib/notificationSettings.ts).
   Nothing here says where or when anyone prays (docs/adr/0001): just four on/off switches.

   - enabled:      the "All notifications" switch. Off = no server push at all, whatever the
                   others say. It's its own column, so turning it back on restores the user's
                   other choices instead of switching everything on.
   - new_request:  "Someone posts a request"
   - joined:       "Someone joins your request"
   - someone_left: "Someone leaves your request". "This request is now yours" ignores this one
                   (nobody should miss becoming responsible for a request), but not `enabled`.

   Who can do what:
   - Read and update: only your own row (RLS), and only the four switches (column grant), so a
     row can't be moved to another user.
   - Insert and delete: nobody. The row is created with the profile (trigger below) and deleted
     with it (on delete cascade), so every user always has exactly one.
   - anon: nothing.
   Safe to run more than once. Live project: run this, then pushes.sql again (its send_push reads
   this table), then supabase/tests/notification_settings_checks.sql. */
create table if not exists public.notification_settings (
  owner uuid primary key references public.profiles(id) on delete cascade,
  -- The defaults decided in #45: everything the server sends is on.
  enabled boolean not null default true,
  new_request boolean not null default true,
  joined boolean not null default true,
  someone_left boolean not null default true
);

alter table public.notification_settings enable row level security;

-- Supabase grants everything on new tables by default: revoke first, then grant only what's needed.
revoke all on public.notification_settings from anon, authenticated;
grant select on public.notification_settings to authenticated;
grant update (enabled, new_request, joined, someone_left) on public.notification_settings to authenticated;

drop policy if exists "users read only their own notification settings" on public.notification_settings;
create policy "users read only their own notification settings"
on public.notification_settings
for select
to authenticated
using (owner = auth.uid());

-- with check as well as using: the row has to still be the caller's after the change. (The column
-- grant already stops owner changing; this keeps it true even if that grant is ever widened.)
drop policy if exists "users update only their own notification settings" on public.notification_settings;
create policy "users update only their own notification settings"
on public.notification_settings
for update
to authenticated
using (owner = auth.uid())
with check (owner = auth.uid());

/* Creates the new user's row, with the defaults above, when their profile is created at setup.
   security definer: users can't insert into the table themselves (no grant). Safe because it only
   ever inserts the id of the profile just created, and the profiles policy only lets a user
   create their own. */
create or replace function public.create_notification_settings()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.notification_settings (owner) values (new.id) on conflict (owner) do nothing;
  return null; -- after trigger: the return value is ignored
end;
$$;

revoke execute on function public.create_notification_settings() from public, anon, authenticated;

drop trigger if exists create_notification_settings on public.profiles;
create trigger create_notification_settings
after insert on public.profiles
for each row execute function public.create_notification_settings();

-- Accounts made before this file ran get their row (with the defaults) now.
insert into public.notification_settings (owner)
select id from public.profiles
on conflict (owner) do nothing;
