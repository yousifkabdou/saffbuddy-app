/* Checks for the invite list (invite_list_2026_12_04.sql / verify_osu_email.sql): who may sign
   up, and that nobody but the sign-up check can see the list. Every rule has its negative case.

   Run the whole file in the SQL Editor. It ends in rollback, so nothing is saved (real invites
   on the live project are untouched; the test addresses below are made up).
   Result: "Success. No rows returned" = every check passed. A failure stops with an error
   "FAIL: <check names>".
   npm test also runs this file on a local Postgres (supabase/tests/run-sql-checks.mjs). */
begin;

insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-0000000000e1', 'inv.m1@osu.edu'),
  ('00000000-0000-0000-0000-0000000000e2', 'inv.m2@osu.edu');

-- Runs one statement as anon (who = null) or as a signed-in user, the way PostgREST would.
-- Returns 'ok:<rows>' or 'error:<sqlstate>'.
create function pg_temp.attempt(who uuid, stmt text) returns text language plpgsql as $$
declare n bigint;
begin
  perform set_config('request.jwt.claims',
    case when who is null then '{"role":"anon"}'
         else json_build_object('sub', who, 'role', 'authenticated')::text end, true);
  if who is null then set local role anon; else set local role authenticated; end if;
  execute stmt;
  get diagnostics n = row_count;
  reset role;
  return 'ok:' || n;
exception when others then
  reset role;
  return 'error:' || sqlstate;
end $$;

-- Same, as the admin (postgres).
create function pg_temp.admin(stmt text) returns text language plpgsql as $$
declare n bigint;
begin
  execute stmt;
  get diagnostics n = row_count;
  return 'ok:' || n;
exception when others then
  return 'error:' || sqlstate;
end $$;

create temp table results (test text, expected text, actual text);
create function pg_temp.check(test text, expected text, actual text) returns void language sql as $$
  insert into results values (test, expected, actual)
$$;
create function pg_temp.allowed(email text) returns text language sql as $$
  select public.is_osu_email(email)::text
$$;

/* ---------- Before inviting ---------- */
select pg_temp.check('I1 NEGATIVE: an address not on the list is refused', 'false',
  pg_temp.allowed('inv.test.1@example.com'));

select pg_temp.check('I2 admin can add invites', 'ok:2',
  pg_temp.admin('insert into public.invited_emails values (''inv.test.1@example.com''), (''inv.test.2@example.org'')'));

/* ---------- Matching ---------- */
select pg_temp.check('I' || n || ' is_osu_email(' || coalesce(email, 'null') || ')', expected::text,
  pg_temp.allowed(email))
from (values
  (3, 'inv.test.1@example.com', true),
  (4, 'Inv.Test.1@Example.COM', true),               -- any case
  (5, 'inv.test.2@example.org', true),
  -- Not on the list, while the list has rows. Catches a bare "email" in the subquery
  -- meaning the column, which would make every address count as invited.
  (6, 'inv.test.3@example.com', false),
  (7, 'someone@gmail.com', false),
  -- Near misses of an invited address
  (8, 'inv.test.1@example.com.evil.com', false),
  (9, 'xinv.test.1@example.com', false),
  (10, 'inv.test.1@example.com ', false),
  (11, ' inv.test.1@example.com', false),
  (12, 'x@inv.test.1@example.com', false),
  (13, 'inv.test.1@example.co', false),
  (14, '', false),
  (15, null, false),
  -- The rules from before still hold
  (16, 'a.1@osu.edu', true),
  (17, 'review@saffbuddy.app', true),
  (18, 'x@evil.com@osu.edu', false)
) v(n, email, expected);

/* ---------- Sign-up hook and email changes ---------- */
select pg_temp.check('I19 hook accepts an invited address', '{}',
  public.verify_osu_email('{"user":{"email":"inv.test.1@example.com"}}')::text);
select pg_temp.check('I20 NEGATIVE: hook refuses an address that isn''t invited', 'true',
  (public.verify_osu_email('{"user":{"email":"inv.test.3@example.com"}}') ? 'error')::text);
select pg_temp.check('I21 NEGATIVE: hook refuses a missing email', 'true',
  (public.verify_osu_email('{"user":{}}') ? 'error')::text);
select pg_temp.check('I22 an account can change its email to an invited address', 'ok:1',
  pg_temp.admin('update auth.users set email = ''inv.test.2@example.org'' where id = ''00000000-0000-0000-0000-0000000000e1'''));
select pg_temp.check('I23 NEGATIVE: email cannot change to an address that isn''t invited', 'error',
  pg_temp.admin('update auth.users set email = ''inv.test.3@example.com'' where id = ''00000000-0000-0000-0000-0000000000e1'''));
select pg_temp.check('I24 NEGATIVE: a pending change to an address that isn''t invited is refused', 'error',
  pg_temp.admin('update auth.users set email_change = ''inv.test.3@example.com'' where id = ''00000000-0000-0000-0000-0000000000e1'''));

/* ---------- What can be stored ---------- */
select pg_temp.check('I' || n || ' NEGATIVE: list refuses ' || quote_literal(email), 'error',
  pg_temp.admin(format('insert into public.invited_emails values (%L)', email)))
from (values (25, 'Upper@example.com'), (26, ' x@example.com'), (27, 'x@example.com '),
             (28, 'x@example'), (29, 'x@y@example.com'), (30, 'x y@example.com'), (31, '')) v(n, email);

/* ---------- Nobody but the sign-up check can see or change the list ---------- */
select pg_temp.check('I32 NEGATIVE: anon cannot read the list', 'error',
  pg_temp.attempt(null, 'select * from public.invited_emails'));
select pg_temp.check('I33 NEGATIVE: a signed-in user cannot read the list', 'error',
  pg_temp.attempt('00000000-0000-0000-0000-0000000000e2', 'select * from public.invited_emails'));
select pg_temp.check('I34 NEGATIVE: a signed-in user cannot invite themselves', 'error',
  pg_temp.attempt('00000000-0000-0000-0000-0000000000e2', 'insert into public.invited_emails values (''me@gmail.com'')'));
select pg_temp.check('I35 NEGATIVE: a signed-in user cannot remove an invite', 'error',
  pg_temp.attempt('00000000-0000-0000-0000-0000000000e2', 'delete from public.invited_emails'));
select pg_temp.check('I36 NEGATIVE: anon and authenticated have no privilege on the list', 'false',
  (select bool_or(has_table_privilege(r, 'public.invited_emails', p))
   from unnest(array['anon', 'authenticated']) r,
        unnest(array['SELECT', 'INSERT', 'UPDATE', 'DELETE', 'TRUNCATE']) p)::text);
select pg_temp.check('I37 RLS is on for the list', 'true',
  (select relrowsecurity from pg_class where oid = 'public.invited_emails'::regclass)::text);
select pg_temp.check('I38 NEGATIVE: a signed-in user cannot ask whether an address is invited', 'error',
  pg_temp.attempt('00000000-0000-0000-0000-0000000000e2', 'select public.is_osu_email(''inv.test.1@example.com'')'));
select pg_temp.check('I39 NEGATIVE: anon cannot ask whether an address is invited', 'error',
  pg_temp.attempt(null, 'select public.is_osu_email(''inv.test.1@example.com'')'));
select pg_temp.check('I40 the Auth server can run the check', 'true',
  has_function_privilege('supabase_auth_admin', 'public.is_osu_email(text)', 'EXECUTE')::text);
select pg_temp.check('I41 NEGATIVE: no client can run forget_invite', 'false',
  (select bool_or(has_function_privilege(r, 'public.forget_invite()', 'EXECUTE'))
   from unnest(array['anon', 'authenticated']) r)::text);
select pg_temp.check('I42 is_osu_email and forget_invite are security definer with search_path pinned', 'true',
  (select bool_and(prosecdef and proconfig @> array['search_path=""']) from pg_proc
   where oid in ('public.is_osu_email(text)'::regprocedure, 'public.forget_invite()'::regprocedure))::text);

/* ---------- Deleting an account removes its invite ---------- */
-- inv.m1 now has the invited address inv.test.2@example.org (I22). Stored with capitals here,
-- to show the match ignores case.
update auth.users set email = 'Inv.Test.2@Example.org' where id = '00000000-0000-0000-0000-0000000000e1';
select pg_temp.check('I43a an OSU account can be deleted', 'ok:1',
  pg_temp.admin('delete from auth.users where id = ''00000000-0000-0000-0000-0000000000e2'''));
select pg_temp.check('I43b deleting it left both invites alone', '2',
  (select count(*) from public.invited_emails where email like 'inv.test.%')::text);
select pg_temp.check('I44 an invited account can be deleted', 'ok:1',
  pg_temp.admin('delete from auth.users where id = ''00000000-0000-0000-0000-0000000000e1'''));
select pg_temp.check('I45 its invite is gone, the other one stays', 'inv.test.1@example.com',
  (select string_agg(email, ',') from public.invited_emails where email like 'inv.test.%'));
select pg_temp.check('I46 NEGATIVE: so that address can''t sign up again without a new invite', 'false',
  pg_temp.allowed('inv.test.2@example.org'));


select test, expected, actual,
  case when actual = expected or (expected = 'error' and actual like 'error:%') then 'pass' else 'FAIL' end as result
from results;

do $$
declare failed text;
begin
  select string_agg(test || ' (expected ' || expected || ', got ' || coalesce(actual, 'null') || ')', '; ')
  into failed from results
  -- coalesce: if actual is null, the comparison is null and "not null" is null too, so without it
  -- a check that returned nothing would be skipped instead of failing.
  where not coalesce(actual = expected or (expected = 'error' and actual like 'error:%'), false);
  if failed is not null then raise exception 'FAIL: %', failed; end if;
end $$;

rollback;
