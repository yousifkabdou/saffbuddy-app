/* Checks for the post cooldown (#67, supabase/post_cooldown.sql): a user can't post a new request
   within 2 minutes of their last one, so a post/cancel loop can't flood everyone of a gender with
   "new request" pushes. Cancel, Leave, joining and other users aren't affected.
   Every rule has its negative case.

   Run the whole file in the SQL Editor. It ends in rollback, so nothing is saved.
   "Success. No rows returned" = every check passed; a failure stops with "FAIL: <check names>".
   npm test also runs this file on a local Postgres (supabase/tests/run-sql-checks.mjs).

   Fake users: p1-p6 = Men. Room 057 (shared).
   now() is fixed for the whole transaction, so to move past a cooldown the admin moves its
   `until` back instead of waiting.
   Do an action and check its result in SEPARATE statements: a statement sees the data as it was
   when it started, so a check in the same statement as the action can't see what it changed. */
begin;

insert into auth.users (id, email)
select ('00000000-0000-0000-0000-0000000003' || n)::uuid, 'p' || n || '@osu.edu'
from unnest(array['01','02','03','04','05','06']) n;
insert into public.profiles (id, first_name, gender)
select ('00000000-0000-0000-0000-0000000003' || n)::uuid, 'Test', 'Men'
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
  select ('00000000-0000-0000-0000-0000000003' || '0' || substr(name, 2))::uuid
$$;
create function pg_temp.room() returns uuid language sql stable as $$
  select id from public.rooms where room_num = '057'
$$;
create function pg_temp.request_of(who uuid) returns uuid language sql stable as $$
  select id from public.requests where requester = who
$$;
-- The user posts a request starting in 10 minutes, the way the app does. 'posted' or the error.
create function pg_temp.post(who uuid) returns text language sql as $$
  select case when v like 'error:%' then v else 'posted' end
  from pg_temp.value_as(who, format('select public.post_request(%L, 10)', pg_temp.room())) v
$$;
create function pg_temp.leave(who uuid) returns text language sql as $$
  select pg_temp.value_as(who, 'select public.leave_request()')
$$;
create function pg_temp.join(who uuid, req uuid) returns text language sql as $$
  select pg_temp.value_as(who, format(
    'with j as (insert into public.joiners (request_id, member) values (%L, auth.uid()) returning 1) select count(*) from j', req))
$$;
-- Admin: put who's cooldown `left` from now (negative = already over).
create function pg_temp.cooldown_left(who uuid, left_ interval) returns void language sql as $$
  update public.post_cooldowns set until = now() + left_ where owner = who
$$;
create function pg_temp.until_of(who uuid) returns text language sql stable as $$
  select coalesce((select (until - now())::text from public.post_cooldowns where owner = who), 'none')
$$;

/* ---------- Posting starts a 2-minute cooldown ---------- */
select pg_temp.check('P1 a first post works', 'posted', pg_temp.post(pg_temp.u('p1')));
select pg_temp.check('P2 ...and starts a 2-minute cooldown', '00:02:00', pg_temp.until_of(pg_temp.u('p1')));

select pg_temp.check('P3 cancel works at once (no wait to cancel)', 'cancelled', pg_temp.leave(pg_temp.u('p1')));

select pg_temp.check('P4 NEGATIVE: posting again at once is refused with SB429', 'error:SB429',
  pg_temp.post(pg_temp.u('p1')));
select pg_temp.check('P5 ...nothing was posted', 'false', (pg_temp.request_of(pg_temp.u('p1')) is not null)::text);
select pg_temp.check('P6 ...and the refused post didn''t restart the cooldown', '00:02:00', pg_temp.until_of(pg_temp.u('p1')));

-- The insert grant lets a client insert directly, skipping post_request(): the same rule applies.
select pg_temp.check('P7 NEGATIVE: a direct insert is refused too', 'error:SB429',
  pg_temp.value_as(pg_temp.u('p1'), format(
    'with r as (insert into public.requests (room_id, requester, gender, start_time)
                values (%L, auth.uid(), ''Men'', now() + interval ''10 minutes'') returning 1) select count(*) from r',
    pg_temp.room())));

select pg_temp.cooldown_left(pg_temp.u('p1'), interval '1 second');
select pg_temp.check('P8 NEGATIVE: still refused with 1 second left', 'error:SB429', pg_temp.post(pg_temp.u('p1')));

select pg_temp.cooldown_left(pg_temp.u('p1'), interval '0 seconds');
select pg_temp.check('P9 allowed from exactly 2 minutes after the last post', 'posted', pg_temp.post(pg_temp.u('p1')));

/* ---------- Nobody else is held back ---------- */
select pg_temp.check('P10 another user can post while p1 waits', 'posted', pg_temp.post(pg_temp.u('p2')));
select pg_temp.check('P11 someone cooling down can still join', '1',
  pg_temp.join(pg_temp.u('p3'), pg_temp.request_of(pg_temp.u('p2'))) );

/* ---------- A handover doesn't skip it ---------- */
-- p2 posted (above) and p3 joined. p2 leaves: the request goes to p3, and p2 is free to post,
-- but it's still within 2 minutes of p2's last post.
select pg_temp.check('P12 setup: p2 hands over to p3', 'handed_over', pg_temp.leave(pg_temp.u('p2')));
select pg_temp.check('P13 NEGATIVE: p2 can''t post again within 2 minutes of their last post', 'error:SB429',
  pg_temp.post(pg_temp.u('p2')));
select pg_temp.check('P14 the new holder (p3) can cancel at once', 'cancelled', pg_temp.leave(pg_temp.u('p3')));

/* ---------- Other rules still answer first ---------- */
select pg_temp.check('P15 someone already holding a request gets "already have one" (23505), not the cooldown', 'error:23505',
  pg_temp.post(pg_temp.u('p1')));
-- p2 is cooling down and holds no request. Posting as p2 from p6's account is refused by the
-- insert policy (42501), not with SB429, so it can't be used to learn that p2 just posted.
select pg_temp.check('P16 NEGATIVE: posting with someone else''s id is just "not allowed", whatever their cooldown', 'error:42501',
  pg_temp.value_as(pg_temp.u('p6'), format(
    'with r as (insert into public.requests (room_id, requester, gender, start_time)
                values (%L, %L, ''Men'', now() + interval ''10 minutes'') returning 1) select count(*) from r',
    pg_temp.room(), pg_temp.u('p2'))));

/* ---------- Clients can't see or touch it ---------- */
select pg_temp.check('P17 NEGATIVE: signed-in users and anon have no rights on post_cooldowns', 'false',
  (select bool_or(has_table_privilege(r, 'public.post_cooldowns', p))
   from unnest(array['anon', 'authenticated']) r,
        unnest(array['SELECT', 'INSERT', 'UPDATE', 'DELETE']) p)::text);
select pg_temp.check('P18 NEGATIVE: a user can''t read it even trying', 'error:42501',
  pg_temp.value_as(pg_temp.u('p1'), 'select count(*) from public.post_cooldowns'));
select pg_temp.check('P19 NEGATIVE: clients can''t run the cooldown functions', 'false',
  (select bool_or(has_function_privilege(r, f, 'EXECUTE'))
   from unnest(array['anon', 'authenticated']) r,
        unnest(array['public.check_post_cooldown()', 'public.clear_post_cooldowns()']) f)::text);

/* ---------- It doesn't last ---------- */
-- p4's cooldown is over, p5's isn't. The every-minute job deletes only p4's.
select pg_temp.post(pg_temp.u('p4'));
select pg_temp.post(pg_temp.u('p5'));
select pg_temp.cooldown_left(pg_temp.u('p4'), interval '-1 second');
select public.clear_post_cooldowns();
select pg_temp.check('P20 the job deletes cooldowns that are over', 'none', pg_temp.until_of(pg_temp.u('p4')));
select pg_temp.check('P21 NEGATIVE: ...and keeps ones that aren''t', '00:02:00', pg_temp.until_of(pg_temp.u('p5')));

select pg_temp.value_as(pg_temp.u('p5'), 'select public.delete_my_account()');
select pg_temp.check('P22 deleting the account deletes its cooldown', 'none', pg_temp.until_of(pg_temp.u('p5')));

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
