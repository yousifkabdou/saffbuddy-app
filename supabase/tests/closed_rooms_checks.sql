/* Checks for closed rooms (#68, supabase/closed_rooms_2026_12_18.sql): nobody can post a new
   request in a room whose is_open is false; requests already there run their course.
   Every rule has its negative case.

   Run the whole file in the SQL Editor. It ends in rollback, so nothing is saved (the room it
   closes is open again afterwards).
   "Success. No rows returned" = every check passed; a failure stops with "FAIL: <check names>".
   npm test also runs this file on a local Postgres (supabase/tests/run-sql-checks.mjs).

   Fake users: c1-c4 = Men, c5 = Women. Room 057 (shared) and the brothers' room 050.
   Each user posts at most once, so the 2-minute post cooldown never gets in the way.
   Do an action and check its result in SEPARATE statements: a statement sees the data as it was
   when it started, so a check in the same statement as the action can't see what it changed. */
begin;

insert into auth.users (id, email)
select ('00000000-0000-0000-0000-0000000006c' || n)::uuid, 'c' || n || '@osu.edu'
from unnest(array['1','2','3','4','5']) n;
insert into public.profiles (id, first_name, gender)
select ('00000000-0000-0000-0000-0000000006c' || n)::uuid, 'Test', case when n = '5' then 'Women' else 'Men' end
from unnest(array['1','2','3','4','5']) n;

-- Runs a one-value statement as a signed-in user and returns the value ('null' if none),
-- or 'error:<sqlstate>'.
create function pg_temp.value_as(who uuid, stmt text) returns text language plpgsql as $$
declare v text;
begin
  perform set_config('request.jwt.claims', json_build_object('sub', who, 'role', 'authenticated')::text, true);
  set local role authenticated;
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
  select ('00000000-0000-0000-0000-0000000006c' || substr(name, 2))::uuid
$$;
create function pg_temp.room(num text) returns uuid language sql stable as $$
  select id from public.rooms where room_num = num
$$;
-- Admin (as postgres): open or close a room.
create function pg_temp.set_open(num text, open_ boolean) returns void language sql as $$
  update public.rooms set is_open = open_ where room_num = num
$$;
-- The user posts a request starting in 10 minutes, the way the app does. 'posted' or the error.
create function pg_temp.post(who uuid, num text) returns text language sql as $$
  select case when v like 'error:%' then v else 'posted' end
  from pg_temp.value_as(who, format('select public.post_request(%L, 10)', pg_temp.room(num))) v
$$;
-- The same post as a direct insert, skipping post_request(): only the insert policy decides.
create function pg_temp.insert_direct(who uuid, num text) returns text language sql as $$
  select pg_temp.value_as(who, format(
    'with r as (insert into public.requests (room_id, requester, gender, start_time)
                values (%L, auth.uid(), ''Men'', now() + interval ''10 minutes'') returning 1) select count(*) from r',
    pg_temp.room(num)))
$$;
create function pg_temp.join(who uuid, req uuid) returns text language sql as $$
  select pg_temp.value_as(who, format(
    'with j as (insert into public.joiners (request_id, member) values (%L, auth.uid()) returning 1) select count(*) from j', req))
$$;
create function pg_temp.leave(who uuid) returns text language sql as $$
  select pg_temp.value_as(who, 'select public.leave_request()')
$$;
create function pg_temp.request_of(who uuid) returns uuid language sql stable as $$
  select id from public.requests where requester = who
$$;

/* ---------- An open room works as before ---------- */
select pg_temp.check('C1 posting in an open room works', 'posted', pg_temp.post(pg_temp.u('c1'), '057'));

/* ---------- Closing the room ---------- */
select pg_temp.set_open('057', false);

select pg_temp.check('C2 NEGATIVE: post_request in a closed room is refused with SB423', 'error:SB423',
  pg_temp.post(pg_temp.u('c2'), '057'));
select pg_temp.check('C3 NEGATIVE: a direct insert in a closed room is refused by the policy', 'error:42501',
  pg_temp.insert_direct(pg_temp.u('c2'), '057'));
select pg_temp.check('C4 ...so c2 has no request', 'null', pg_temp.request_of(pg_temp.u('c2'))::text);

-- A refusal isn't a post, so it starts no post cooldown: c2 can post elsewhere at once.
select pg_temp.check('C5 a refused post starts no cooldown', 'none',
  coalesce((select 'some' from public.post_cooldowns where owner = pg_temp.u('c2')), 'none'));

/* ---------- A request already there runs its course ---------- */
select pg_temp.check('C6 the request posted before closing is still there', 'true',
  (pg_temp.request_of(pg_temp.u('c1')) is not null)::text);
select pg_temp.check('C7 it can still be joined', '1', pg_temp.join(pg_temp.u('c3'), pg_temp.request_of(pg_temp.u('c1'))));
select pg_temp.check('C8 ...and left', 'left', pg_temp.leave(pg_temp.u('c3')));

/* ---------- The other gender learns nothing about a room it can't see ---------- */
-- c5 (a sister) can't see the brothers' room 050. Closed or open, her post gets the same
-- "not allowed" (42501), never SB423, so she can't tell whether that room is closed.
select pg_temp.set_open('050', false);
select pg_temp.check('C9 NEGATIVE: a sister posting in a closed brothers'' room gets 42501, not SB423', 'error:42501',
  pg_temp.post(pg_temp.u('c5'), '050'));
select pg_temp.set_open('050', true);
select pg_temp.check('C10 ...and the same 42501 when it''s open', 'error:42501',
  pg_temp.post(pg_temp.u('c5'), '050'));

/* ---------- Reopening ---------- */
select pg_temp.set_open('057', true);
select pg_temp.check('C11 after reopening, posting there works again', 'posted', pg_temp.post(pg_temp.u('c2'), '057'));
select pg_temp.check('C12 ...and so does a direct insert', '1', pg_temp.insert_direct(pg_temp.u('c4'), '057'));

/* ---------- Users still can't open or close rooms ---------- */
select pg_temp.check('C13 NEGATIVE: a user can''t close a room', 'error:42501',
  pg_temp.value_as(pg_temp.u('c1'), $q$with r as (update public.rooms set is_open = false returning 1) select count(*) from r$q$));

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
