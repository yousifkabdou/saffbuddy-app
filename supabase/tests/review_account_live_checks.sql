/* Live-project check: the App Review account still works (audit F13). Run in the SQL Editor
   before every App Store / external TestFlight submission (docs/release-checklist.md).
   Read-only: it changes nothing. "Success. No rows returned" = the account is ready; a failure
   stops with "FAIL: <checks>", and the checklist says how to fix each one.

   Why this exists: delete_my_account() deletes review@saffbuddy.app like any other account, and
   the review notes tell Apple's reviewer they can delete it. The app can't re-create it (password
   sign-in never creates an account), so the next review would get "Wrong password". */
begin;

create temp table results (test text, expected text, actual text);

insert into results select '1 the review account exists', '1',
  (select count(*)::text from auth.users where lower(email) = 'review@saffbuddy.app');
-- An unconfirmed email can't sign in with a password.
insert into results select '2 its email is confirmed', 'true',
  (select (email_confirmed_at is not null)::text from auth.users where lower(email) = 'review@saffbuddy.app');
-- Only shows a password is set, not that it's the one in the review notes.
insert into results select '3 it has a password', 'true',
  (select (coalesce(encrypted_password, '') <> '')::text from auth.users where lower(email) = 'review@saffbuddy.app');
-- Without a profile the reviewer lands on setup instead of the map the notes describe.
insert into results select '4 it has a Men profile', 'Men',
  (select p.gender from auth.users u join public.profiles p on p.id = u.id
   where lower(u.email) = 'review@saffbuddy.app');

select test, expected, actual, case when expected = actual then 'pass' else 'FAIL' end as result
from results;

do $$
declare failed text;
begin
  select string_agg(test, '; ') into failed from results where expected is distinct from coalesce(actual, 'null');
  if failed is not null then raise exception 'FAIL: %', failed; end if;
end $$;

rollback;
