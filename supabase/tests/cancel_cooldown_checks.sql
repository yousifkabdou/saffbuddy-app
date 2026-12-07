/* Checks for the Cancel cooldown (#67, cancel_cooldown_2026_12_06.sql): a requester alone can't
   cancel until 2 minutes after posting, so a post/cancel loop can't flood everyone of a gender
   with "new request" pushes. Leaving with joiners (handover) and joiners leaving aren't affected.
   Every rule has its negative case.

   Run the whole file in the SQL Editor. It ends in rollback, so nothing is saved.
   "Success. No rows returned" = every check passed; a failure stops with "FAIL: <check names>".
   npm test also runs this file on a local Postgres (supabase/tests/run-sql-checks.mjs).

   Fake users: c1-c6 = Men. Room 057 (shared).
   now() is fixed for the whole transaction, so a request posted here is "0 seconds old"; to make
   one older, the admin moves its posted_at back.
   Do an action and check its result in SEPARATE statements: a statement sees the data as it was
   when it started, so a check in the same statement as the action can't see what it changed. */
begin;

insert into auth.users (id, email)
select ('00000000-0000-0000-0000-0000000002' || n)::uuid, 'c' || n || '@osu.edu'
from unnest(array['01','02','03','04','05','06']) n;
insert into public.profiles (id, first_name, gender)
select ('00000000-0000-0000-0000-0000000002' || n)::uuid, 'Test', 'Men'
from unnest(array['01','02','03','04','05','06']) n;

-- Runs a one-value statement as a signed-in user (or anon when who is null) and returns the
-- value ('null' if none), or 'error:<sqlstate>'.
create function pg_temp.value_as(who uuid, stmt text) returns text language plpgsql as $$
declare v text;
begin
  perform set_config('request.jwt.claims',
    case when who is null then '{"role":"anon"}'
         else json_build_object('sub', who, 'role', 'authenticated')::text end, true);
  if who is null then set local role anon; else set local role authenticated; end if;
  execute stmt into v;
  reset role;
  return coalesce(v, 'null');
exception when others then
  reset role;
  return 'error:' || sqlstate;
end $$;

create temp table results (test text, expected text, actual text);
create function pg_temp.check(test text, expected text, actual text) returns void language sql as $$
  insert into results values (test, expected, coalesce(actual, 'null'))
$$;

create function pg_temp.u(name text) returns uuid language sql immutable as $$
  select ('00000000-0000-0000-0000-0000000002' || '0' || substr(name, 2))::uuid
$$;
create function pg_temp.room() returns uuid language sql stable as $$
  select id from public.rooms where room_num = '057'
$$;
create function pg_temp.request_of(who uuid) returns uuid language sql stable as $$
  select id from public.requests where requester = who
$$;
-- The user posts a request starting in 10 minutes, the way the app does.
create function pg_temp.post(who uuid) returns text language sql as $$
  select pg_temp.value_as(who, format('select public.post_request(%L, 10)', pg_temp.room()))
$$;
-- Admin: make who's request look posted `age` ago.
create function pg_temp.age(who uuid, age interval) returns void language sql as $$
  update public.requests set posted_at = now() - age where requester = who
$$;
create function pg_temp.leave(who uuid) returns text language sql as $$
  select pg_temp.value_as(who, 'select public.leave_request()')
$$;

/* ---------- A requester alone ---------- */
select pg_temp.post(pg_temp.u('c1'));
select pg_temp.check('C1 the server sets posted_at to the time of posting', 'true',
  (select (posted_at = now())::text from public.requests where requester = pg_temp.u('c1')));

select pg_temp.check('C2 NEGATIVE: cancel right after posting is refused as too_soon', 'too_soon',
  pg_temp.leave(pg_temp.u('c1')));
select pg_temp.check('C3 ...and the request is still there', 'true',
  (pg_temp.request_of(pg_temp.u('c1')) is not null)::text);

select pg_temp.age(pg_temp.u('c1'), interval '1 minute 59 seconds');
select pg_temp.check('C4 NEGATIVE: still refused at 1:59', 'too_soon', pg_temp.leave(pg_temp.u('c1')));

select pg_temp.age(pg_temp.u('c1'), interval '2 minutes');
select pg_temp.check('C5 allowed from exactly 2 minutes', 'cancelled', pg_temp.leave(pg_temp.u('c1')));
select pg_temp.check('C6 ...and the request is gone', 'false',
  (pg_temp.request_of(pg_temp.u('c1')) is not null)::text);

/* ---------- Others aren't held back ---------- */
-- c2 posts, c3 joins. Both within the 2 minutes.
select pg_temp.post(pg_temp.u('c2'));
select pg_temp.check('C7 setup: c3 joins c2''s request', '1',
  pg_temp.value_as(pg_temp.u('c3'), format(
    'with j as (insert into public.joiners (request_id, member) values (%L, auth.uid()) returning 1) select count(*) from j',
    pg_temp.request_of(pg_temp.u('c2')))));

select pg_temp.check('C8 a requester with a joiner can leave (hand over) at once', 'handed_over',
  pg_temp.leave(pg_temp.u('c2')));

-- c3 now holds c2's request, alone, still within 2 minutes of when c2 posted it. Cancelling
-- would delete it just as fast as a loop could, so the same rule applies.
select pg_temp.check('C9 NEGATIVE: the new holder, alone, can''t cancel within 2 minutes either', 'too_soon',
  pg_temp.leave(pg_temp.u('c3')));

-- c4 posts, c5 joins, c5 leaves at once.
select pg_temp.post(pg_temp.u('c4'));
select pg_temp.value_as(pg_temp.u('c5'), format(
  'with j as (insert into public.joiners (request_id, member) values (%L, auth.uid()) returning 1) select count(*) from j',
  pg_temp.request_of(pg_temp.u('c4'))));
select pg_temp.check('C10 a joiner can leave at once', 'left', pg_temp.leave(pg_temp.u('c5')));

/* ---------- Account deletion isn't held back ---------- */
select pg_temp.value_as(pg_temp.u('c4'), 'select public.delete_my_account()');
select pg_temp.check('C11 deleting the account right after posting still removes the request', 'false',
  (pg_temp.request_of(pg_temp.u('c4')) is not null)::text);

/* ---------- Clients can't touch posted_at ---------- */
-- A direct insert that tries to backdate it: the server's time wins.
select pg_temp.value_as(pg_temp.u('c6'), format(
  'with r as (insert into public.requests (room_id, requester, gender, start_time, posted_at)
              values (%L, auth.uid(), ''Men'', now() + interval ''10 minutes'', now() - interval ''1 hour'')
              returning 1) select count(*) from r', pg_temp.room()));
select pg_temp.check('C12 NEGATIVE: a client can''t backdate posted_at on insert', 'true',
  (select (posted_at = now())::text from public.requests where requester = pg_temp.u('c6')));
select pg_temp.check('C13 NEGATIVE: ...so they still can''t cancel at once', 'too_soon', pg_temp.leave(pg_temp.u('c6')));

select pg_temp.check('C14 NEGATIVE: signed-in users and anon can''t read posted_at', 'false',
  (has_column_privilege('authenticated', 'public.requests', 'posted_at', 'SELECT')
   or has_column_privilege('anon', 'public.requests', 'posted_at', 'SELECT'))::text);
select pg_temp.check('C15 NEGATIVE: nobody but the admin can change posted_at', 'false',
  (has_column_privilege('authenticated', 'public.requests', 'posted_at', 'UPDATE')
   or has_column_privilege('anon', 'public.requests', 'posted_at', 'UPDATE'))::text);

select test, expected, actual,
  case when actual is not distinct from expected then 'pass' else 'FAIL' end as result
from results;

do $$
declare failed text;
begin
  select string_agg(test || ' (expected ' || expected || ', got ' || actual || ')', '; ')
    into failed from results where actual is distinct from expected;
  if failed is not null then raise exception 'FAIL: %', failed; end if;
end $$;

rollback;
