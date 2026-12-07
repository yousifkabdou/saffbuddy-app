/* Checks that the notification switches (supabase/notification_settings.sql, #51) stop the pushes
   they name, and only those: send_push in supabase/pushes.sql skips users who switched a type off.

   Like push_checks.sql, this needs npm test's stand-in for pg_net (net.stub_requests records what
   would have gone to Expo), so it isn't for the SQL Editor.

   Every action and its check are separate statements: a statement only sees the database as it was
   when it started (docs/ai-log.md, 2026-11-28).

   Fake users, all Men with one phone each ('ExponentPushToken[<name>]'): n1..n4. */
begin;

create function pg_temp.u(name text) returns uuid language sql immutable as $$
  select ('00000000-0000-0000-0000-0000000006' || '0' || substr(name, 2))::uuid
$$;

insert into auth.users (id, email)
select pg_temp.u(n), n || '@osu.edu' from unnest(array['n1','n2','n3','n4']) n;
insert into public.profiles (id, first_name, gender)
select pg_temp.u(n), 'Test', 'Men' from unnest(array['n1','n2','n3','n4']) n;
insert into public.push_tokens (token, owner)
select 'ExponentPushToken[' || n || ']', pg_temp.u(n) from unnest(array['n1','n2','n3','n4']) n;

create function pg_temp.room() returns uuid language sql stable as $$
  select id from public.rooms where room_num = '057'
$$;
create function pg_temp.req(owner text) returns uuid language sql stable as $$
  select id from public.requests where requester = pg_temp.u(owner)
$$;

-- Run a statement as a user; 'ok:<rows>' or 'error:<sqlstate>'.
create function pg_temp.attempt(who uuid, stmt text) returns text language plpgsql as $$
declare n bigint;
begin
  perform set_config('request.jwt.claims', json_build_object('sub', who, 'role', 'authenticated')::text, true);
  set local role authenticated;
  execute stmt;
  get diagnostics n = row_count;
  reset role;
  return 'ok:' || n;
exception when others then
  reset role;
  return 'error:' || sqlstate;
end $$;
create function pg_temp.post_as(who text) returns text language sql as $$
  select pg_temp.attempt(pg_temp.u(who), format('select public.post_request(%L, 10)', pg_temp.room()))
$$;
create function pg_temp.join_as(who text, owner text) returns text language sql as $$
  select pg_temp.attempt(pg_temp.u(who),
    format('insert into public.joiners (member, request_id) values (%L, %L)', pg_temp.u(who), pg_temp.req(owner)))
$$;
create function pg_temp.leave_as(who text) returns text language sql as $$
  select pg_temp.attempt(pg_temp.u(who), 'select public.leave_request()')
$$;
-- A user flips one of their own switches the way the app does: 'enabled', 'new_request', ...
create function pg_temp.set_switch(who text, switch text, value boolean) returns text language sql as $$
  select pg_temp.attempt(pg_temp.u(who), format('update public.notification_settings set %I = %L', switch, value))
$$;

-- What was handed to (stub) pg_net since the last mark.
create temp table mark (since bigint);
insert into mark select coalesce(max(id), 0) from net.stub_requests;
create function pg_temp.reset_mark() returns void language sql as $$
  update mark set since = (select coalesce(max(id), 0) from net.stub_requests)
$$;
-- Who got what since the mark: 'name:kind' sorted, e.g. 'n1:left,n2:left'. 'none' if nothing.
create function pg_temp.got() returns text language sql stable as $$
  select coalesce(string_agg(substring(m ->> 'to' from '\[(.*)\]') || ':' || (m -> 'data' ->> 'kind'), ','
                             order by m ->> 'to', m -> 'data' ->> 'kind'), 'none')
  from net.stub_requests s, jsonb_array_elements(s.body) m
  where s.id > (select since from mark) and s.url like '%/push/send'
$$;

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
grant insert on results to authenticated;

-- ---------- 1. Someone posts a request ----------
select pg_temp.check('1 n2 turns "someone posts" off', 'ok:1', pg_temp.set_switch('n2', 'new_request', false));
select pg_temp.check('2 n3 turns "all notifications" off', 'ok:1', pg_temp.set_switch('n3', 'enabled', false));
select pg_temp.reset_mark();
select pg_temp.check('3 n1 posts', 'ok:1', pg_temp.post_as('n1'));
select pg_temp.check('4 NEGATIVE: only n4 is told; n2 (switch off) and n3 (master off) aren''t', 'n4:new_request', pg_temp.got());
-- Turning them back on works, and the master switch restores the other choices as they were.
select pg_temp.check('5 n2 turns it back on', 'ok:1', pg_temp.set_switch('n2', 'new_request', true));
select pg_temp.check('6 n3 turns the master back on', 'ok:1', pg_temp.set_switch('n3', 'enabled', true));
select pg_temp.reset_mark();
select pg_temp.check('7 n4 posts', 'ok:1', pg_temp.post_as('n4'));
select pg_temp.check('8 both told again (n1 is in a request)', 'n2:new_request,n3:new_request', pg_temp.got());
select pg_temp.check('8b n4 cancels', 'ok:1', pg_temp.leave_as('n4'));

-- ---------- 2. Someone joins ----------
select pg_temp.check('9 requester n1 turns "someone joins" off', 'ok:1', pg_temp.set_switch('n1', 'joined', false));
select pg_temp.reset_mark();
select pg_temp.check('10 n2 joins n1', 'ok:1', pg_temp.join_as('n2', 'n1'));
select pg_temp.check('11 NEGATIVE: n1 isn''t told', 'none', pg_temp.got());
-- The join still counts as announced for the join/leave flood rule (#54): the leave after it
-- reaches people whose "someone leaves" switch is on. Otherwise one person's switch would silence
-- leaves for everyone else in the request.
select pg_temp.reset_mark();
select pg_temp.check('12 n2 leaves', 'ok:1', pg_temp.leave_as('n2'));
select pg_temp.check('13 n1 is still told about the leave', 'n1:left_alone', pg_temp.got());
select pg_temp.check('14 n1 turns "someone joins" back on', 'ok:1', pg_temp.set_switch('n1', 'joined', true));
-- now() doesn't move inside this transaction: pretend n2's last "joined" push was a minute ago.
update public.join_push_cooldowns set last_pushed_at = now() - interval '1 minute' where member = pg_temp.u('n2');
select pg_temp.reset_mark();
select pg_temp.check('15 n2 joins again', 'ok:1', pg_temp.join_as('n2', 'n1'));
select pg_temp.check('16 n1 is told', 'n1:joined', pg_temp.got());

-- ---------- 3. Someone leaves ----------
select pg_temp.check('17 n3 joins n1', 'ok:1', pg_temp.join_as('n3', 'n1'));
select pg_temp.check('18 n2 turns "someone leaves" off', 'ok:1', pg_temp.set_switch('n2', 'someone_left', false));
select pg_temp.reset_mark();
select pg_temp.check('19 n3 leaves', 'ok:1', pg_temp.leave_as('n3'));
-- n1 gets "left", not the alone variant: n2 is still in it, just not told.
select pg_temp.check('20 NEGATIVE: n1 is told, n2 (switch off) isn''t', 'n1:left', pg_temp.got());
select pg_temp.check('21 n1 turns the master off', 'ok:1', pg_temp.set_switch('n1', 'enabled', false));
select pg_temp.check('22 n4 joins n1', 'ok:1', pg_temp.join_as('n4', 'n1'));
select pg_temp.reset_mark();
select pg_temp.check('23 n4 leaves', 'ok:1', pg_temp.leave_as('n4'));
select pg_temp.check('24 NEGATIVE: nobody is told (n1 master off, n2 switch off)', 'none', pg_temp.got());

-- ---------- 4. Handover ----------
-- In n1's request: n2 (joined first, "someone leaves" off) and n4.
select pg_temp.check('25 n4 joins n1 again', 'ok:1', pg_temp.join_as('n4', 'n1'));
update public.joiners set joined_at = now() - interval '1 minute' where member = pg_temp.u('n2');
select pg_temp.reset_mark();
select pg_temp.check('26 n1 leaves: handed to n2', 'ok:1', pg_temp.leave_as('n1'));
select pg_temp.check('27 n2 gets "now yours" despite "someone leaves" off; n4 gets "left"',
  'n2:now_yours,n4:left', pg_temp.got());
select pg_temp.check('28 n4 turns the master off', 'ok:1', pg_temp.set_switch('n4', 'enabled', false));
select pg_temp.reset_mark();
select pg_temp.check('29 n2 leaves: handed to n4, alone', 'ok:1', pg_temp.leave_as('n2'));
select pg_temp.check('30 handed over', 'true', (pg_temp.req('n4') is not null)::text);
select pg_temp.check('31 NEGATIVE: with the master off, even "now yours" isn''t sent', 'none', pg_temp.got());

-- ---------- 5. A missing row means the defaults ----------
-- Every user has a row (created with the profile), but if one were ever missing, the user gets
-- pushes as a new user would rather than none.
select pg_temp.check('32 n4 cancels', 'ok:1', pg_temp.leave_as('n4'));
delete from public.notification_settings where owner = pg_temp.u('n3');
select pg_temp.reset_mark();
select pg_temp.skip_post_cooldowns();
select pg_temp.check('33 n1 posts', 'ok:1', pg_temp.post_as('n1'));
select pg_temp.check('34 n3 (no row) is told; n4 (master off) isn''t; n2 is', 'n2:new_request,n3:new_request', pg_temp.got());

select test, expected, actual, case when expected = actual then 'pass' else 'FAIL' end as result
from results;

do $$
declare failed text;
begin
  select string_agg(test, '; ') into failed from results where expected is distinct from actual;
  if failed is not null then raise exception 'FAIL: %', failed; end if;
end $$;

rollback;
