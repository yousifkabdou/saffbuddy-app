/* Checks for request handover (#46): leave_request(), joined_at, account deletion handing over,
   and the live-update ping. Every rule has its negative case.

   Run the whole file in the SQL Editor. It ends in rollback, so nothing is saved.
   "Success. No rows returned" = every check passed; a failure stops with "FAIL: <check names>".
   npm test also runs this file on a local Postgres (supabase/tests/run-sql-checks.mjs).

   Fake users: h1-h7 = Men, g1 = Women. Room 057 (shared).
   Joins that need a fixed order are inserted as admin with explicit joined_at times.
   Do an action and check its result in SEPARATE statements: a statement sees the data as it was
   when it started, so a check in the same statement as the action can't see what it changed. */
begin;

insert into auth.users (id, email)
select ('00000000-0000-0000-0000-0000000001' || n)::uuid, 'h' || n || '@osu.edu'
from unnest(array['01','02','03','04','05','06','07','f1']) n;
insert into public.profiles (id, first_name, gender)
select ('00000000-0000-0000-0000-0000000001' || n)::uuid, 'Test', case when n = 'f1' then 'Women' else 'Men' end
from unnest(array['01','02','03','04','05','06','07','f1']) n;

-- Same helpers as security_checks.sql: run a statement as a user (or anon when who is null).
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
-- Runs a one-value select as a user and returns the value ('null' if none).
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
-- Lets a test user post again in the same run, skipping the 2-minute post cooldown (#67; its own
-- checks are in post_cooldown_checks.sql). Does nothing where supabase/post_cooldown.sql hasn't
-- been run yet (no post_cooldowns table), so this file works on the live project before and after.
-- execute: a plain delete would fail on the missing table even when skipped.
create function pg_temp.skip_post_cooldowns() returns void language plpgsql as $$
begin
  if to_regclass('public.post_cooldowns') is not null then
    execute 'delete from public.post_cooldowns';
  end if;
end $$;

create function pg_temp.u(name text) returns uuid language sql immutable as $$
  select ('00000000-0000-0000-0000-0000000001' || case when name = 'g1' then 'f1' else '0' || substr(name, 2) end)::uuid
$$;
create function pg_temp.room() returns uuid language sql stable as $$
  select id from public.rooms where room_num = '057'
$$;
create function pg_temp.request_of(who uuid) returns uuid language sql stable as $$
  select id from public.requests where requester = who
$$;
create function pg_temp.is_joined(who uuid) returns text language sql stable as $$
  select (count(*) > 0)::text from public.joiners where member = who
$$;
create function pg_temp.pings(t text) returns bigint language sql as
  $$ select count(*) from realtime.messages where topic = t and event = 'changed' $$;
-- Admin setup: a request by who starting at start_offset from now.
create function pg_temp.post(who uuid, start_offset interval, gender text default 'Men') returns uuid language sql as $$
  insert into public.requests (room_id, requester, gender, start_time)
  values (pg_temp.room(), who, gender, now() + start_offset) returning id
$$;
create function pg_temp.join_at(who uuid, req uuid, at timestamptz) returns void language sql as $$
  insert into public.joiners (member, request_id, joined_at) values (who, req, at)
$$;


/* ---------- joined_at is set by the database ---------- */
select pg_temp.post(pg_temp.u('h1'), interval '10 minutes');
select pg_temp.check('J1 a client join works without sending joined_at', 'ok:1',
  pg_temp.attempt(pg_temp.u('h2'), format('insert into public.joiners (member, request_id) values (%L, %L)',
    pg_temp.u('h2'), pg_temp.request_of(pg_temp.u('h1')))));
select pg_temp.check('J2 the database filled joined_at with the current time', 'true',
  (select joined_at = now() from public.joiners where member = pg_temp.u('h2'))::text);
select pg_temp.check('J3 NEGATIVE: a client cannot set its own joined_at (to jump the queue)', 'error',
  pg_temp.attempt(pg_temp.u('h3'), format('insert into public.joiners (member, request_id, joined_at) values (%L, %L, now() - interval ''1 hour'')',
    pg_temp.u('h3'), pg_temp.request_of(pg_temp.u('h1')))));
select pg_temp.check('J4 NEGATIVE: a client cannot change joined_at afterwards', 'error',
  pg_temp.attempt(pg_temp.u('h2'), format('update public.joiners set joined_at = now() - interval ''1 hour'' where member = %L', pg_temp.u('h2'))));
select pg_temp.check('J5 NEGATIVE: authenticated has no insert on joined_at, only member and request_id', 'false/true/true',
  has_column_privilege('authenticated', 'public.joiners', 'joined_at', 'INSERT')::text || '/' ||
  has_column_privilege('authenticated', 'public.joiners', 'member', 'INSERT')::text || '/' ||
  has_column_privilege('authenticated', 'public.joiners', 'request_id', 'INSERT')::text);


/* ---------- No bypassing the handover ---------- */
select pg_temp.check('B1 NEGATIVE: a requester cannot delete their request directly', 'error',
  pg_temp.attempt(pg_temp.u('h1'), format('delete from public.requests where id = %L', pg_temp.request_of(pg_temp.u('h1')))));
select pg_temp.check('B2 NEGATIVE: a joiner cannot delete their join row directly', 'error',
  pg_temp.attempt(pg_temp.u('h2'), format('delete from public.joiners where member = %L', pg_temp.u('h2'))));
select pg_temp.check('B3 NEGATIVE: a client cannot change a request''s requester', 'error',
  pg_temp.attempt(pg_temp.u('h2'), format('update public.requests set requester = %L where id = %L', pg_temp.u('h2'), pg_temp.request_of(pg_temp.u('h1')))));
select pg_temp.check('B4 NEGATIVE: authenticated has no delete on requests or joiners', 'false',
  (has_table_privilege('authenticated', 'public.requests', 'DELETE')
   or has_table_privilege('authenticated', 'public.joiners', 'DELETE'))::text);
select pg_temp.check('B5 NEGATIVE: no delete policy is left on requests or joiners', '0',
  (select count(*) from pg_policies where schemaname = 'public' and tablename in ('requests', 'joiners') and cmd = 'DELETE')::text);
select pg_temp.check('B6 NEGATIVE: a client cannot call leave_request_as (it takes any user id)', 'error',
  pg_temp.attempt(pg_temp.u('h3'), format('select public.leave_request_as(%L, false)', pg_temp.u('h1'))));
select pg_temp.check('B7 NEGATIVE: anon cannot call leave_request', 'error',
  pg_temp.attempt(null, 'select public.leave_request()'));
select pg_temp.check('B8 NEGATIVE: no one but the owner can execute leave_request_as', 'false',
  (has_function_privilege('anon', 'public.leave_request_as(uuid, boolean)', 'EXECUTE')
   or has_function_privilege('authenticated', 'public.leave_request_as(uuid, boolean)', 'EXECUTE'))::text);
select pg_temp.check('B9 NEGATIVE: the requester column stays hidden from clients', 'false',
  has_column_privilege('authenticated', 'public.requests', 'requester', 'SELECT')::text);
select pg_temp.check('B10 NEGATIVE: someone in no request leaves nothing (null)', 'null',
  pg_temp.value_as(pg_temp.u('h3'), 'select public.leave_request()'));
select pg_temp.check('B11 NEGATIVE: an other-gender user calling leave_request gets null too', 'null',
  pg_temp.value_as(pg_temp.u('g1'), 'select public.leave_request()'));
select pg_temp.check('B12 NEGATIVE: after all of the above, h1 still holds the request and h2 is still joined', 'true/true',
  (pg_temp.request_of(pg_temp.u('h1')) is not null)::text || '/' || pg_temp.is_joined(pg_temp.u('h2')));


/* ---------- Handover with one joiner (h1's request, h2 joined) ---------- */
create temp table ids as select pg_temp.request_of(pg_temp.u('h1')) as r1;
create temp table base as select pg_temp.pings('requests:Men') as m, pg_temp.pings('requests:Women') as w;
select pg_temp.check('H1 requester with one joiner leaves: handed_over', 'handed_over',
  pg_temp.value_as(pg_temp.u('h1'), 'select public.leave_request()'));
select pg_temp.check('H2 the joiner is now the requester of the same request', 'true',
  (pg_temp.request_of(pg_temp.u('h2')) = (select r1 from ids))::text);
select pg_temp.check('H3 their join row is removed', 'false', pg_temp.is_joined(pg_temp.u('h2')));
select pg_temp.check('H4 the old requester is out of it', 'null',
  pg_temp.value_as(pg_temp.u('h1'), 'select public.my_request_id()'));
select pg_temp.check('H5 the app sees it as theirs: my_request_id returns it for the new requester', 'true',
  (pg_temp.value_as(pg_temp.u('h2'), 'select public.my_request_id()') = (select r1 from ids)::text)::text);
select pg_temp.check('H6 ...and check_for_member_request no longer says they joined', 'null',
  pg_temp.value_as(pg_temp.u('h2'), 'select public.check_for_member_request()'));
select pg_temp.check('H7 request_count drops to 0 joiners (the new requester is counted as requester)', 'null',
  pg_temp.value_as(pg_temp.u('h2'), format('select count from public.request_count() where request_id = %L', (select r1 from ids))));
select pg_temp.check('H8 the handover pinged the Men channel (live update)', 'true',
  (pg_temp.pings('requests:Men') > (select m from base))::text);
select pg_temp.check('H9 NEGATIVE: the handover did not ping the Women channel', 'true',
  (pg_temp.pings('requests:Women') = (select w from base))::text);
select pg_temp.check('H10 the new requester is still one role only: cannot join another request', 'error',
  pg_temp.attempt(pg_temp.u('h2'), format('insert into public.joiners (member, request_id) values (%L, %L)',
    pg_temp.u('h2'), pg_temp.post(pg_temp.u('h7'), interval '20 minutes'))));
select pg_temp.skip_post_cooldowns();
select pg_temp.check('H11 the old requester is free again: can post a new request (2-minute post cooldown aside, see post_cooldown_checks.sql)', 'ok:1',
  pg_temp.attempt(pg_temp.u('h1'), format('select public.post_request(%L, 15)', pg_temp.room())));

-- h2 is now alone in the request: leaving cancels it. Then h1 and h7 cancel theirs, for the next part.
update base set m = pg_temp.pings('requests:Men');
select pg_temp.check('C1 requester alone leaves: cancelled', 'cancelled',
  pg_temp.value_as(pg_temp.u('h2'), 'select public.leave_request()'));
select pg_temp.check('C2 the cancelled request is gone', '0',
  (select count(*) from public.requests where id = (select r1 from ids))::text);
select pg_temp.check('C3 cancel pings too', 'true',
  (pg_temp.pings('requests:Men') > (select m from base))::text);
select pg_temp.value_as(pg_temp.u('h1'), 'select public.leave_request()');
select pg_temp.value_as(pg_temp.u('h7'), 'select public.leave_request()');


/* ---------- Several joiners: the earliest takes over, the others stay ----------
   h1's request; joined in the order h4 (earliest), h3, h2 (latest). */
select pg_temp.skip_post_cooldowns();
update ids set r1 = pg_temp.post(pg_temp.u('h1'), interval '10 minutes');
select pg_temp.join_at(pg_temp.u('h2'), (select r1 from ids), now() - interval '1 minute');
select pg_temp.join_at(pg_temp.u('h3'), (select r1 from ids), now() - interval '2 minutes');
select pg_temp.join_at(pg_temp.u('h4'), (select r1 from ids), now() - interval '3 minutes');
select pg_temp.check('S1 requester with three joiners leaves: handed_over', 'handed_over',
  pg_temp.value_as(pg_temp.u('h1'), 'select public.leave_request()'));
select pg_temp.check('S2 the earliest joiner (h4) is the requester', 'true',
  (pg_temp.request_of(pg_temp.u('h4')) = (select r1 from ids))::text);
select pg_temp.check('S3 the other joiners stay joined (h3, h2)', 'true/true',
  pg_temp.is_joined(pg_temp.u('h3')) || '/' || pg_temp.is_joined(pg_temp.u('h2')));
select pg_temp.check('S4 request_count is now 2', '2',
  pg_temp.value_as(pg_temp.u('h3'), format('select count from public.request_count() where request_id = %L', (select r1 from ids))));
select pg_temp.check('S5 the new requester (h4) leaves too: handed_over again', 'handed_over',
  pg_temp.value_as(pg_temp.u('h4'), 'select public.leave_request()'));
select pg_temp.check('S5b ...to the next earliest joiner (h3)', 'true',
  (pg_temp.request_of(pg_temp.u('h3')) = (select r1 from ids))::text);
select pg_temp.check('S6 ...and h2 is still a joiner, h4 is out', 'true/false/null',
  pg_temp.is_joined(pg_temp.u('h2')) || '/' || pg_temp.is_joined(pg_temp.u('h4')) || '/' ||
  pg_temp.value_as(pg_temp.u('h4'), 'select public.my_request_id()'));
select pg_temp.check('S7 a joiner leaving still works as before: left', 'left',
  pg_temp.value_as(pg_temp.u('h2'), 'select public.leave_request()'));
select pg_temp.check('S7b ...and the request carries on with h3 as requester', 'false/true',
  pg_temp.is_joined(pg_temp.u('h2')) || '/' || (pg_temp.request_of(pg_temp.u('h3')) = (select r1 from ids))::text);
select pg_temp.check('S8 the last one alone cancels', 'cancelled',
  pg_temp.value_as(pg_temp.u('h3'), 'select public.leave_request()'));
select pg_temp.check('S8b ...and the request is gone', '0',
  (select count(*) from public.requests where id = (select r1 from ids))::text);

-- A tie on joined_at is broken by user id, so the result never depends on row order.
select pg_temp.skip_post_cooldowns();
update ids set r1 = pg_temp.post(pg_temp.u('h1'), interval '10 minutes');
select pg_temp.join_at(pg_temp.u('h5'), (select r1 from ids), now() - interval '1 minute');
select pg_temp.join_at(pg_temp.u('h2'), (select r1 from ids), now() - interval '1 minute');
select pg_temp.check('S9 same joined_at: handed_over', 'handed_over',
  pg_temp.value_as(pg_temp.u('h1'), 'select public.leave_request()'));
select pg_temp.check('S9b ...to the lower user id (h2), h5 stays joined', 'true/true',
  (pg_temp.request_of(pg_temp.u('h2')) = (select r1 from ids))::text || '/' || pg_temp.is_joined(pg_temp.u('h5')));
select pg_temp.value_as(pg_temp.u('h5'), 'select public.leave_request()');
select pg_temp.value_as(pg_temp.u('h2'), 'select public.leave_request()');


/* ---------- The join cutoff still applies ---------- */
-- h1's request started 3 minutes ago (past start + 2 min), h2 and h3 joined.
select pg_temp.skip_post_cooldowns();
update ids set r1 = pg_temp.post(pg_temp.u('h1'), interval '-3 minutes');
select pg_temp.join_at(pg_temp.u('h2'), (select r1 from ids), now() - interval '5 minutes');
select pg_temp.join_at(pg_temp.u('h3'), (select r1 from ids), now() - interval '4 minutes');
select pg_temp.check('K1 NEGATIVE: requester with joiners cannot leave after the cutoff', 'too_late',
  pg_temp.value_as(pg_temp.u('h1'), 'select public.leave_request()'));
select pg_temp.check('K2 NEGATIVE: ...nothing changed (h1 still requester, h2 still joined)', 'true/true',
  (pg_temp.request_of(pg_temp.u('h1')) = (select r1 from ids))::text || '/' || pg_temp.is_joined(pg_temp.u('h2')));
select pg_temp.check('K3 NEGATIVE: joiner cannot leave after the cutoff', 'too_late',
  pg_temp.value_as(pg_temp.u('h3'), 'select public.leave_request()'));
select pg_temp.check('K3b NEGATIVE: ...and is still joined', 'true', pg_temp.is_joined(pg_temp.u('h3')));
-- h6's request started 3 minutes ago, nobody joined.
select pg_temp.post(pg_temp.u('h6'), interval '-3 minutes');
select pg_temp.check('K4 NEGATIVE: requester alone cannot cancel after the cutoff', 'too_late',
  pg_temp.value_as(pg_temp.u('h6'), 'select public.leave_request()'));
select pg_temp.check('K4b NEGATIVE: ...and the request is still there', '1',
  (select count(*) from public.requests where requester = pg_temp.u('h6'))::text);


/* ---------- Account deletion hands over ---------- */
create function pg_temp.delete_account(who uuid) returns text language plpgsql as $$
begin
  perform set_config('request.jwt.claims', json_build_object('sub', who, 'role', 'authenticated')::text, true);
  set local role authenticated;
  perform public.delete_my_account();
  reset role;
  return 'ok';
exception when others then
  reset role;
  return 'error:' || sqlstate;
end $$;
-- Past the cutoff too: the user is going either way, and handing over keeps the congregation.
select pg_temp.check('D1 h1 (requester, past the cutoff, joiners h2 and h3) deletes their account', 'ok',
  pg_temp.delete_account(pg_temp.u('h1')));
select pg_temp.check('D2 the request survives, handed over to the earliest joiner (h2)', 'true',
  (pg_temp.request_of(pg_temp.u('h2')) = (select r1 from ids))::text);
select pg_temp.check('D3 h3 is still a joiner, h2''s join row is gone', 'true/false',
  pg_temp.is_joined(pg_temp.u('h3')) || '/' || pg_temp.is_joined(pg_temp.u('h2')));
select pg_temp.check('D4 h1 is deleted', '0', (select count(*) from public.profiles where id = pg_temp.u('h1'))::text);
select pg_temp.check('D5 h6 (requester alone, past the cutoff) deletes their account', 'ok',
  pg_temp.delete_account(pg_temp.u('h6')));
select pg_temp.check('D5b ...and their request goes too', '0',
  (select count(*) from public.requests where requester = pg_temp.u('h6'))::text);
select pg_temp.check('D6 h3 (a joiner) deletes their account', 'ok', pg_temp.delete_account(pg_temp.u('h3')));
select pg_temp.check('D6b ...they just leave; the request carries on with h2', 'false/true',
  pg_temp.is_joined(pg_temp.u('h3')) || '/' || (pg_temp.request_of(pg_temp.u('h2')) = (select r1 from ids))::text);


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
