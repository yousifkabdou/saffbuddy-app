# Release checklist

Run through this before every App Store submission and every external TestFlight build
that goes to Apple for review.

## 1. The App Review account works

Apple's reviewer signs in as `review@saffbuddy.app` with a password, and the review notes tell
them they can delete the account under Profile. Deleting it removes the account, its password
and its Men profile, and the app can't re-create it. So check it before every submission (audit
F13).

Run `supabase/tests/review_account_live_checks.sql` in the SQL Editor. It changes nothing.

- **"Success. No rows returned"**: the account is ready. Go to the next step.
- **FAIL: 1 the review account exists** (it was deleted):
  1. Supabase dashboard → Authentication → Users → Add user → Create new user.
  2. Email `review@saffbuddy.app`, the password from the review notes in App Store Connect,
     and turn on **Auto Confirm User**.
  3. Run the profile SQL below, then run the check file again.
- **FAIL: 2 its email is confirmed**: open the user in Authentication → Users and confirm
  the email, or delete the user and re-create it as above with Auto Confirm User on.
- **FAIL: 3 it has a password**: open the user in Authentication → Users and set the password
  from the review notes.
- **FAIL: 4 it has a Men profile** (no profile, or a reviewer picked Women at setup): run the
  profile SQL below.

Profile SQL. This writes to the live database, and only touches the review account's own row:

```sql
-- Creates the review account's profile, or sets it back to Men if a reviewer picked Women.
-- Runs as the SQL Editor's admin role, which can update profiles (the app can't: gender
-- never changes for real users).
insert into public.profiles (id, first_name, gender)
select id, 'Reviewer', 'Men' from auth.users where lower(email) = 'review@saffbuddy.app'
on conflict (id) do update set gender = 'Men';
```

The check confirms that a password is set, but not that it's the one in the review notes. If
you aren't sure, set it again in the dashboard.
