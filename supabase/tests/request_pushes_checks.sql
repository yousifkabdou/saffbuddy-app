/* Checks for the "new request", "left" and "now yours" pushes (supabase/pushes.sql, #49): who gets
   which push for each event, the copy, and that expiry and cascade deletes send nothing.

   Like push_checks.sql, this needs npm test's stand-in for pg_net (net.stub_requests records what
   would have gone to Expo), so it isn't for the SQL Editor.

   Every action and its check are separate statements: a statement only sees the database as it was
   when it started (docs/ai-log.md, 2026-11-28).

   Fake users, all with one phone each ('ExponentPushToken[<name>]'):
     m1..m6 = Men, w1, w2 = Women. Room 057 is shared by both genders. */
begin;

create function pg_temp.u(name text) returns uuid language sql immutable as $$
  select ('00000000-0000-0000-0000-0000000004' || case when name like 'w%' then '9' else '0' end
          || substr(name, 2))::uuid
$$;

insert into auth.users (id, email)
select pg_temp.u(n), n || '@osu.edu' from unnest(array['m1','m2','m3','m4','m5','m6','w1','w2']) n;
insert into public.profiles (id, first_name, gender)
select pg_temp.u(n), 'Test', case when n like 'w%' then 'Women' else 'Men' end
from unnest(array['m1','m2','m3','m4','m5','m6','w1','w2']) n;
insert into public.push_tokens (token, owner)
select 'ExponentPushToken[' || n || ']', pg_temp.u(n) from unnest(array['m1','m2','m3','m4','m5','m6','w1','w2']) n;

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
create function pg_temp.delete_account_as(who text) returns text language sql as $$
  select pg_temp.attempt(pg_temp.u(who), 'select public.delete_my_account()')
$$;

-- What was handed to (stub) pg_net since the last mark.
create temp table mark (since bigint);
insert into mark select coalesce(max(id), 0) from net.stub_requests;
create function pg_temp.reset_mark() returns void language sql as $$
  update mark set since = (select coalesce(max(id), 0) from net.stub_requests)
$$;
create function pg_temp.messages() returns setof jsonb language sql stable as $$
  select m from net.stub_requests s, jsonb_array_elements(s.body) m
  where s.id > (select since from mark) and s.url like '%/push/send'
$$;
-- Who got what since the mark: 'name:kind' sorted, e.g. 'm1:left,m2:left'. 'none' if nothing.
create function pg_temp.got() returns text language sql stable as $$
  select coalesce(string_agg(substring(m ->> 'to' from '\[(.*)\]') || ':' || (m -> 'data' ->> 'kind'), ','
                             order by m ->> 'to', m -> 'data' ->> 'kind'), 'none')
  from pg_temp.messages() m
$$;
-- The copy of each kind sent since the mark: 'kind=title|body' sorted.
create function pg_temp.copy() returns text language sql stable as $$
  select string_agg(distinct (m -> 'data' ->> 'kind') || '=' || (m ->> 'title') || '|' || (m ->> 'body'), ';')
  from pg_temp.messages() m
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

-- ---------- 1. New request ----------
-- m5 is already in a request (m6's), so they're not told about new ones.
insert into public.requests (room_id, requester, gender, start_time)
values (pg_temp.room(), pg_temp.u('m6'), 'Men', now() + interval '20 minutes');
insert into public.joiners (member, request_id) values (pg_temp.u('m5'), pg_temp.req('m6'));
select pg_temp.reset_mark();
select pg_temp.check('1 m1 posts a request', 'ok:1', pg_temp.post_as('m1'));
select pg_temp.check('2 every Man not in a request gets "new_request", nobody else',
  'm2:new_request,m3:new_request,m4:new_request', pg_temp.got());
select pg_temp.check('3 the copy names the room and a start time',
  'true',
  (pg_temp.copy() ~ '^new_request=SaffBuddy request at Thompson Library 057\|Starts at ([1-9]|1[0-2]):[0-5][0-9] [AP]M\. Join and multiply your reward!$')::text);
-- The exact time, at fixed moments: campus time whatever the database's clock (UTC), across the
-- clock change. Set as admin and sent directly, since post_request only allows times from now.
update public.requests set start_time = '2026-12-03 18:45:00+00' where id = pg_temp.req('m1');
select pg_temp.reset_mark();
select public.send_push(array[pg_temp.u('m2')], 'new_request', pg_temp.req('m1'));
select pg_temp.check('3a winter: 18:45 UTC is 1:45 PM in Columbus (EST)',
  'new_request=SaffBuddy request at Thompson Library 057|Starts at 1:45 PM. Join and multiply your reward!',
  pg_temp.copy());
update public.requests set start_time = '2026-07-03 04:05:00+00' where id = pg_temp.req('m1');
select pg_temp.reset_mark();
select public.send_push(array[pg_temp.u('m2')], 'new_request', pg_temp.req('m1'));
select pg_temp.check('3b summer, past midnight: 04:05 UTC is 12:05 AM in Columbus (EDT)',
  'new_request=SaffBuddy request at Thompson Library 057|Starts at 12:05 AM. Join and multiply your reward!',
  pg_temp.copy());
update public.requests set start_time = now() + interval '10 minutes' where id = pg_temp.req('m1');
select pg_temp.reset_mark();
do $$
begin
  perform public.send_push(array[pg_temp.u('m2')], 'new_request', null);
  insert into results values ('3c NEGATIVE: a new_request push with no request is refused, not sent blank', 'refused', 'allowed');
exception when invalid_parameter_value then
  insert into results values ('3c NEGATIVE: a new_request push with no request is refused, not sent blank', 'refused', 'refused');
end $$;
select pg_temp.check('3d nothing was sent for it', 'none', pg_temp.got());

-- ---------- 2. A joiner leaves ----------
select pg_temp.check('4 m2 joins m1', 'ok:1', pg_temp.join_as('m2', 'm1'));
select pg_temp.check('5 m3 joins m1', 'ok:1', pg_temp.join_as('m3', 'm1'));
select pg_temp.reset_mark();
select pg_temp.check('6 m3 leaves', 'ok:1', pg_temp.leave_as('m3'));
select pg_temp.check('7 everyone still in it (requester and joiner) gets "left"; not the leaver',
  'm1:left,m2:left', pg_temp.got());
select pg_temp.check('8 the copy', 'left=Someone left your request|Stay with your SaffBuddies to multiply your reward!',
  pg_temp.copy());
select pg_temp.reset_mark();
select pg_temp.check('9 m2 leaves', 'ok:1', pg_temp.leave_as('m2'));
select pg_temp.check('10 the one person left gets the alone variant', 'm1:left_alone', pg_temp.got());
select pg_temp.check('11 the copy', 'left_alone=Everyone else left your request|InshaAllah others join.',
  pg_temp.copy());

-- ---------- 3. The requester leaves: handover ----------
-- m4 and m3 join m1; m4 joined first, so m4 gets the request. joined_at is set as admin: inside
-- one transaction now() never moves, so every join would otherwise tie.
select pg_temp.check('12 m4 joins m1', 'ok:1', pg_temp.join_as('m4', 'm1'));
select pg_temp.check('13 m3 joins m1', 'ok:1', pg_temp.join_as('m3', 'm1'));
update public.joiners set joined_at = now() - interval '1 minute' where member = pg_temp.u('m4');
select pg_temp.reset_mark();
select pg_temp.check('14 m1 leaves with joiners in it', 'ok:1', pg_temp.leave_as('m1'));
select pg_temp.check('15 handed to m4', 'true', (pg_temp.req('m4') is not null)::text);
select pg_temp.check('16 the new requester gets "now_yours", the other joiner "left"; not the leaver',
  'm3:left,m4:now_yours', pg_temp.got());
select pg_temp.check('17 the copy',
  'left=Someone left your request|Stay with your SaffBuddies to multiply your reward!;now_yours=This request is now yours|The original requester left. Stay with your SaffBuddies to multiply your reward!',
  pg_temp.copy());
select pg_temp.reset_mark();
select pg_temp.check('18 m4 leaves too', 'ok:1', pg_temp.leave_as('m4'));
select pg_temp.check('19 handed to m3, who is now alone: the alone variant', 'm3:now_yours_alone', pg_temp.got());
select pg_temp.check('20 the copy',
  'now_yours_alone=This request is now yours|The original requester left. InshaAllah others join.', pg_temp.copy());
select pg_temp.reset_mark();
select pg_temp.check('21 m3 cancels (alone)', 'ok:1', pg_temp.leave_as('m3'));
select pg_temp.check('22 NEGATIVE: a cancel sends nothing', 'none', pg_temp.got());

-- ---------- 4. Join/leave loops can't flood the requester ----------
-- A leave is announced only if the join before it was. #54 mutes a rejoin within a minute of
-- the last "joined" push; without this, each loop would still send a "left" push.
select pg_temp.skip_post_cooldowns();
select pg_temp.check('23 m1 posts again', 'ok:1', pg_temp.post_as('m1'));
select pg_temp.check('24 m2 joins', 'ok:1', pg_temp.join_as('m2', 'm1'));
select pg_temp.reset_mark();
select pg_temp.check('25 m2 leaves', 'ok:1', pg_temp.leave_as('m2'));
select pg_temp.check('26 announced join, so the leave is announced', 'm1:left_alone', pg_temp.got());
-- now() doesn't move inside this transaction: pretend m2's "joined" push was 30 seconds ago.
update public.join_push_cooldowns set last_pushed_at = now() - interval '30 seconds' where member = pg_temp.u('m2');
select pg_temp.reset_mark();
select pg_temp.check('27 m2 rejoins within the minute', 'ok:1', pg_temp.join_as('m2', 'm1'));
select pg_temp.check('28 m2 leaves again', 'ok:1', pg_temp.leave_as('m2'));
select pg_temp.check('29 NEGATIVE: muted join, so the leave is muted too', 'none', pg_temp.got());
select pg_temp.reset_mark();
select pg_temp.check('30 m3 joins (m2''s cooldown never mutes someone else)', 'ok:1', pg_temp.join_as('m3', 'm1'));
select pg_temp.check('31 m3 leaves', 'ok:1', pg_temp.leave_as('m3'));
select pg_temp.check('32 both announced', 'm1:joined,m1:left_alone', pg_temp.got());
-- A minute after m2's last "joined" push, a rejoin is announced again, and so is its leave.
update public.join_push_cooldowns set last_pushed_at = now() - interval '1 minute' where member = pg_temp.u('m2');
select pg_temp.reset_mark();
select pg_temp.check('33 m2 rejoins a minute later', 'ok:1', pg_temp.join_as('m2', 'm1'));
select pg_temp.check('34 m2 leaves', 'ok:1', pg_temp.leave_as('m2'));
select pg_temp.check('35 both announced again', 'm1:joined,m1:left_alone', pg_temp.got());

-- ---------- 5. Account deletion counts as a leave ----------
-- m6's request has m5 (joined in section 1); m3 joins it too.
select pg_temp.check('36 m3 joins m6', 'ok:1', pg_temp.join_as('m3', 'm6'));
update public.joiners set joined_at = now() - interval '1 minute' where member = pg_temp.u('m5');
select pg_temp.reset_mark();
select pg_temp.check('37 joiner m3 deletes their account', 'ok:1', pg_temp.delete_account_as('m3'));
select pg_temp.check('38 the others are told like a leave', 'm5:left,m6:left', pg_temp.got());
select pg_temp.reset_mark();
select pg_temp.check('39 requester m6 deletes their account', 'ok:1', pg_temp.delete_account_as('m6'));
select pg_temp.check('40 handed over to m5, alone', 'm5:now_yours_alone', pg_temp.got());
select pg_temp.reset_mark();
select pg_temp.check('41 m5, now alone, deletes their account', 'ok:1', pg_temp.delete_account_as('m5'));
select pg_temp.check('42 NEGATIVE: nobody left to tell, nothing sent', 'none', pg_temp.got());

-- ---------- 6. Endings that send nothing ----------
select pg_temp.check('43 m2 joins m1', 'ok:1', pg_temp.join_as('m2', 'm1'));
select pg_temp.reset_mark();
delete from auth.users where id = pg_temp.u('m2'); -- deleted from the dashboard: a plain cascade
select pg_temp.check('44 NEGATIVE: an account deleted by cascade (not delete_my_account) sends nothing', 'none',
  pg_temp.got());
-- A requester deleted from the dashboard: the cascade deletes their request and its joins, no handover.
select pg_temp.check('44b w1 posts', 'ok:1', pg_temp.post_as('w1'));
select pg_temp.check('44c w2 joins w1', 'ok:1', pg_temp.join_as('w2', 'w1'));
select pg_temp.reset_mark();
delete from auth.users where id = pg_temp.u('w1');
select pg_temp.check('44d NEGATIVE: a requester deleted by cascade sends nothing', 'none', pg_temp.got());
insert into auth.users (id, email) values (pg_temp.u('w1'), 'w1@osu.edu');
insert into public.profiles (id, first_name, gender) values (pg_temp.u('w1'), 'Test', 'Women');
insert into public.push_tokens (token, owner) values ('ExponentPushToken[w1]', pg_temp.u('w1'));
select pg_temp.check('45 m4 joins m1', 'ok:1', pg_temp.join_as('m4', 'm1'));
update public.requests set start_time = now() - interval '3 minutes' where id = pg_temp.req('m1');
select pg_temp.reset_mark();
select pg_temp.check('46 m4 tries to leave after the cutoff', 'ok:1', pg_temp.leave_as('m4'));
select pg_temp.check('47 NEGATIVE: refused, so nothing sent', 'none|1',
  pg_temp.got() || '|' || (select count(*) from public.joiners where member = pg_temp.u('m4')));
update public.requests set start_time = now() - interval '11 minutes' where id = pg_temp.req('m1');
select pg_temp.reset_mark();
select public.expire_requests();
select pg_temp.check('48 the request expired', 'true', (pg_temp.req('m1') is null)::text);
select pg_temp.check('49 NEGATIVE: expiry (and its cascade to joiners) sends nothing', 'none', pg_temp.got());

-- ---------- 7. Gender separation ----------
select pg_temp.reset_mark();
select pg_temp.skip_post_cooldowns();
select pg_temp.check('50 w1 posts', 'ok:1', pg_temp.post_as('w1'));
select pg_temp.check('51 only the other Woman hears of it; NEGATIVE: no Man does', 'w2:new_request', pg_temp.got());
select pg_temp.reset_mark();
select pg_temp.check('52 w2 joins w1', 'ok:1', pg_temp.join_as('w2', 'w1'));
select pg_temp.check('53 w2 leaves', 'ok:1', pg_temp.leave_as('w2'));
select pg_temp.check('54 NEGATIVE: only w1 hears of it, no Man', 'w1:joined,w1:left_alone', pg_temp.got());

-- Even if a Woman were somehow in a Men's request (inserted as admin: the join policy refuses it),
-- no leave or handover push reaches her, and she isn't counted when choosing the alone variant.
select pg_temp.skip_post_cooldowns();
select pg_temp.check('55 m1 posts again', 'ok:1', pg_temp.post_as('m1'));
select pg_temp.check('56 m4 joins m1', 'ok:1', pg_temp.join_as('m4', 'm1'));
insert into public.joiners (member, request_id, joined_at) values (pg_temp.u('w2'), pg_temp.req('m1'), now() - interval '1 minute');
select pg_temp.reset_mark();
select pg_temp.check('57 m4 leaves', 'ok:1', pg_temp.leave_as('m4'));
select pg_temp.check('58 NEGATIVE: only m1 is told (alone), not the Woman', 'm1:left_alone', pg_temp.got());
select pg_temp.reset_mark();
select pg_temp.check('59 m1 leaves: the request goes to the Woman, its earliest joiner', 'ok:1', pg_temp.leave_as('m1'));
select pg_temp.check('60 NEGATIVE: she gets no push about a Men''s request', 'none', pg_temp.got());

-- ---------- 8. What every push in this file contained ----------
update mark set since = 0;
select pg_temp.check('61 checks 62-64 look at every push this file sent', 'true', (select count(*) > 20 from pg_temp.messages())::text);
select pg_temp.check('62 each message has only to, title, body, sound and data', 'body,data,sound,title,to',
  (select string_agg(distinct k, ',' order by k) from pg_temp.messages() m, jsonb_object_keys(m) k));
select pg_temp.check('63 data is only the kind', 'kind',
  (select string_agg(distinct k, ',') from pg_temp.messages() m, jsonb_object_keys(m -> 'data') k));
-- No id (every request, room and user id is a uuid) or gender in any push, "new_request" included.
select pg_temp.check('64 NEGATIVE: no id or gender in any push', '0',
  (select count(*) from pg_temp.messages() m
   where (m - 'to')::text ~* '[0-9a-f]{8}-[0-9a-f]{4}|\m(men|women|brothers?|sisters?)\M')::text);
-- Only "new_request" may name a room and time (docs/adr/0003, 2026-12-03).
select pg_temp.check('64a NEGATIVE: no room or time in any push but new_request', '0',
  (select count(*) from pg_temp.messages() m
   where m -> 'data' ->> 'kind' <> 'new_request'
     and (m - 'to')::text ~* '057|thompson|[0-9]:[0-9]{2}')::text);

-- ---------- 9. Clients can't reach any of it ----------
select pg_temp.check('65 NEGATIVE: no client can execute the new push functions', 'false',
  (select bool_or(has_function_privilege(r, f, 'EXECUTE'))
   from unnest(array['anon', 'authenticated']) r,
        unnest(array['public.push_on_request()', 'public.push_on_leave(uuid,uuid,timestamptz)',
                     'public.push_on_handover(uuid,uuid)', 'public.request_member_ids(uuid)']) f)::text);
select pg_temp.check('66 push_on_request is security definer with search_path pinned', 'true',
  (select prosecdef and proconfig @> array['search_path=""'] from pg_proc
   where oid = 'public.push_on_request()'::regprocedure)::text);
select pg_temp.check('67 the others aren''t security definer (only owner-run code calls them)', 'false',
  (select bool_or(prosecdef) from pg_proc
   where oid in ('public.push_on_leave(uuid,uuid,timestamptz)'::regprocedure,
                 'public.push_on_handover(uuid,uuid)'::regprocedure, 'public.request_member_ids(uuid)'::regprocedure))::text);

select test, expected, actual, case when expected = actual then 'pass' else 'FAIL' end as result
from results;

do $$
declare failed text;
begin
  select string_agg(test, '; ') into failed from results where expected is distinct from actual;
  if failed is not null then raise exception 'FAIL: %', failed; end if;
end $$;

rollback;
