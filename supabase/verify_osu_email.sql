/* Who can have an account: @osu.edu addresses, the App Review account, and people the developer
   invites (invited_emails, below). Two places need the same rule, so it lives in one function:
   - verify_osu_email: the "Before User Created" Auth hook (Dashboard -> Authentication -> Hooks)
   - keep_osu_email: a trigger that stops an existing account changing its email to an
     address that isn't allowed (supabase.auth.updateUser({ email }) never calls the sign-up hook).
   The names still say "osu" because the hook is registered in the dashboard by name.
   The app doesn't check the address itself: it can't see the invite list, so it relies on the
   hook's refusal (sendCodeErrorMessage in src/lib/authErrors.ts).
   The live project got the invite list from invite_list_2026_12_04.sql (same SQL as here). */

/* The invite list: people without an @osu.edu address who may sign up. The developer adds one in
   the SQL Editor: insert into public.invited_emails values ('name@example.com');
   Emails are stored lowercase and without spaces, so the match below can be exact.
   Nobody else can read or write it: RLS is on with no policies and anon/authenticated have no
   grants. Only is_osu_email reads it (as its owner, see security definer below), and it only
   answers yes or no for one address.
   Kept out of the repo on purpose: the repo is public, and these are people's personal emails.
   Removing an invite stops a new sign-up but doesn't delete an account that already exists. */
create table if not exists public.invited_emails (
  email text primary key
    check (email = lower(email) and email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$')
);
alter table public.invited_emails enable row level security;
revoke all on public.invited_emails from anon, authenticated;

-- true for:
-- - <one or more non-@, non-space characters>@osu.edu (any case). Anchored at both ends, so
--   x@evil.com@osu.edu (two @), "x y@osu.edu", notosu.edu and osu.edu.evil.com don't match.
-- - review@saffbuddy.app, the account Apple's App Review signs in with (password, set in the
--   dashboard; see REVIEW_EMAIL in authErrors.ts). Exact match only, and only whoever reads that
--   inbox (the developer) could ever get a code for it.
-- - an address on the invite list, exact match in any case.
-- null/missing -> false.
-- "is_osu_email.email" names the argument: inside the subquery a bare "email" would mean the
-- table's column, which would make every address count as invited whenever the list isn't empty.
-- security definer so the table needs no grant to anyone; execute is limited to the Auth server.
-- stable, not immutable: the answer depends on the table.
-- Accepted: someone trying to sign up with an address can tell whether it's invited (they get a
-- code or a refusal), the same way they can tell an address is OSU.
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

/* Deleting an account also removes its invite, so the privacy policy's "deleting your account
   deletes your email" holds for invited people too. They'd need inviting again to come back.
   A trigger rather than a line in delete_my_account, so a delete from the dashboard does it too.
   security definer: whoever deletes the user (the app's delete_my_account, or the Auth server
   for a dashboard delete) has no rights on invited_emails. */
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

create or replace function public.verify_osu_email(info jsonb)
returns jsonb
language plpgsql
set search_path = ''
as $$
begin
  if public.is_osu_email(info -> 'user' ->> 'email') then
    return '{}'::jsonb;
  end if;

  return jsonb_build_object('error',
    jsonb_build_object('http_code', 400, 'message', 'Invalid email, only "@osu.edu emails" are allowed to sign up')
  );
end;
$$;
-- Grant access to function to supabase_auth_admin
grant execute on function public.verify_osu_email to supabase_auth_admin;

-- Grant access to schema to supabase_auth_admin
grant usage on schema public to supabase_auth_admin;

-- Revoke function permissions from authenticated, anon and public
revoke execute on function public.verify_osu_email from authenticated, anon, public;

/* Email changes. Supabase Auth first saves the new address in email_change (pending),
   then moves it into email once confirmed; both are checked, so a change to an address that
   isn't allowed is refused
   right when it's asked for. Raising here makes Auth return an error to the caller.
   security definer: it runs as the user Auth connects as, and only needs to call is_osu_email. */
create or replace function public.keep_osu_email()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.email is distinct from old.email and new.email is not null
     and not public.is_osu_email(new.email) then
    raise exception 'Only @osu.edu email addresses are allowed' using errcode = 'check_violation';
  end if;
  if new.email_change is distinct from old.email_change and coalesce(new.email_change, '') <> ''
     and not public.is_osu_email(new.email_change) then
    raise exception 'Only @osu.edu email addresses are allowed' using errcode = 'check_violation';
  end if;
  return new;
end;
$$;

revoke execute on function public.keep_osu_email() from public, anon, authenticated;

drop trigger if exists keep_osu_email on auth.users;
create trigger keep_osu_email
before update of email, email_change on auth.users
for each row execute function public.keep_osu_email();
