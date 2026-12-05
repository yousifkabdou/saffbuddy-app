/* Invite list, 2026-12-04. Run ONCE on the live project in the SQL Editor, as a whole.
   Safe to run again: every step creates if missing or replaces.
   Same SQL as the invite-list parts of verify_osu_email.sql (sqlDrift.test.ts checks they match).

   What changes for who can see or write what:
   - New table invited_emails: addresses without @osu.edu that may sign up. Nobody can read or
     write it through the app or the API (RLS on, no policies, no grants to anon/authenticated).
     The developer adds addresses in the SQL Editor.
   - is_osu_email (used by the sign-up hook and the email-change trigger) also allows an address
     on that list. Everything it refused before, it still refuses unless the address is invited.
   - Deleting an account also deletes its address from the list (trigger forget_invite).
   Nothing changes for existing accounts, requests, or what any user can see.

   Afterwards: run supabase/tests/invite_checks.sql in the SQL Editor (it ends in rollback, so it
   saves nothing). Then add an invite:
     insert into public.invited_emails values (lower(trim('name@example.com')));

   Re-running hardening_2026_11_23.sql would put back the old is_osu_email (no invites); run this
   file again after it if that ever happens. */

begin;

create table if not exists public.invited_emails (
  email text primary key
    check (email = lower(email) and email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$')
);
alter table public.invited_emails enable row level security;
revoke all on public.invited_emails from anon, authenticated;

create or replace function public.is_osu_email(email text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(
    email ~* '^[^@\s]+@osu\.edu$'
    or lower(email) = 'review@saffbuddy.app'
    or exists (select 1 from public.invited_emails i where i.email = lower(is_osu_email.email)),
    false)
$$;

revoke execute on function public.is_osu_email(text) from public, anon, authenticated;
grant execute on function public.is_osu_email(text) to supabase_auth_admin;

create or replace function public.forget_invite()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from public.invited_emails where email = lower(old.email);
  return old;
end;
$$;

revoke execute on function public.forget_invite() from public, anon, authenticated;

drop trigger if exists forget_invite on auth.users;
create trigger forget_invite
after delete on auth.users
for each row execute function public.forget_invite();

commit;
