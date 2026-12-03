/* Checks for server pushes (supabase/pushes.sql, #48): who gets the "joined" push, what it
   contains, that a failed send never undoes the join, and the clean-up of tokens Expo reports dead.

   npm test runs this on a local Postgres where net.http_post() is a stub that records each call
   (net.stub_requests) instead of sending it, so checks can read what would have gone to Expo and
   play Expo's answers back. Not for the SQL Editor: it needs that stub (net.stub_requests), so it
   fails there. Live, run supabase/tests/push_live_checks.sql instead.

   Fake users (all Men unless noted):
     p1 = requester with two phones, p2 = joins p1, p3 = bystander with a phone,
     w1 = Women, with a phone, tries to join p1
     p4 = requester with no phones, p5 = joins p4
     p6 = requester, p7 = joins p6 while pg_net is failing
     p8 = requester with 150 phones (inserted as admin, past the cap) to check batching
     p9 = requester who signs out before Expo answers, p10 = joins p9
     p11 = a Man inserted as the requester of a Women's request (impossible through the app's
           policies), p12 = Women, joins it as admin: the gender filter must still hold.
     p13 = joins p6 while p7 is in cooldown (#54: someone else's cooldown never mutes them) */
begin;

create function pg_temp.u(name text) returns uuid language sql immutable as $$
  select ('00000000-0000-0000-0000-0000000003' || lpad(case when name like 'w%' then '9' || substr(name, 2)
                                                          else substr(name, 2) end, 2, '0'))::uuid
$$;

insert into auth.users (id, email)
select pg_temp.u(n), n || '@osu.edu'
from unnest(array['p1','p2','p3','p4','p5','p6','p7','p8','p9','p10','p11','p13','w1']) n;
insert into public.profiles (id, first_name, gender)
select pg_temp.u(n), 'Test', case when n like 'w%' then 'Women' else 'Men' end
from unnest(array['p1','p2','p3','p4','p5','p6','p7','p8','p9','p10','p11','p13','w1']) n;
-- p12 is a Women's account; named p12 only so it sorts with the other joiners.
insert into auth.users (id, email) values (pg_temp.u('p12'), 'p12@osu.edu');
insert into public.profiles (id, first_name, gender) values (pg_temp.u('p12'), 'Test', 'Women');

-- Phones. As admin, so registered_at doesn't matter and p8 can go past the cap of 10.
insert into public.push_tokens (token, owner) values
  ('ExponentPushToken[p1a]', pg_temp.u('p1')),
  ('ExponentPushToken[p1b]', pg_temp.u('p1')),
  ('ExponentPushToken[p2a]', pg_temp.u('p2')),
  ('ExponentPushToken[p3a]', pg_temp.u('p3')),
  ('ExponentPushToken[w1a]', pg_temp.u('w1')),
  ('ExponentPushToken[p6a]', pg_temp.u('p6')),
  ('ExponentPushToken[p9a]', pg_temp.u('p9')),
  ('ExponentPushToken[p11a]', pg_temp.u('p11'));
insert into public.push_tokens (token, owner)
select 'ExponentPushToken[p8-' || lpad(n::text, 3, '0') || ']', pg_temp.u('p8') from generate_series(1, 150) n;

-- Requests, as admin. Room 057 is shared by both genders.
create function pg_temp.room() returns uuid language sql stable as $$
  select id from public.rooms where room_num = '057'
$$;
insert into public.requests (room_id, requester, gender, start_time)
select pg_temp.room(), pg_temp.u(n), case when n = 'p11' then 'Women' else 'Men' end, now() + interval '10 minutes'
from unnest(array['p1','p4','p6','p8','p9','p11']) n;
create function pg_temp.req(owner text) returns uuid language sql stable as $$
  select id from public.requests where requester = pg_temp.u(owner)
$$;
-- Posting those requests queued "new_request" pushes (#49, checked in request_pushes_checks.sql).
-- This file is about "joined" and Expo's answers, so start with nothing waiting.
delete from public.push_in_flight;

-- Run a statement as a user; 'ok:<rows>' or 'error:<sqlstate>'.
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
create function pg_temp.join_as(who text, owner text) returns text language sql as $$
  select pg_temp.attempt(pg_temp.u(who),
    format('insert into public.joiners (member, request_id) values (%L, %L)', pg_temp.u(who), pg_temp.req(owner)))
$$;

-- What was handed to (stub) pg_net since the last mark.
create temp table mark (since bigint);
insert into mark select coalesce(max(id), 0) from net.stub_requests;
create function pg_temp.sent() returns setof net.stub_requests language sql stable as $$
  select * from net.stub_requests where id > (select since from mark) order by id
$$;
create function pg_temp.reset_mark() returns void language sql as $$
  update mark set since = (select coalesce(max(id), 0) from net.stub_requests)
$$;
-- Every message sent since the mark, one row each.
create function pg_temp.messages() returns setof jsonb language sql stable as $$
  select m from pg_temp.sent() s, jsonb_array_elements(s.body) m
$$;

create temp table results (test text, expected text, actual text);
create function pg_temp.check(test text, expected text, actual text) returns void language sql as $$
  insert into results values (test, expected, coalesce(actual, 'null'))
$$;
grant insert on results to authenticated, anon;

-- ---------- 1. p2 joins p1's request ----------
select pg_temp.check('1 p2 joins p1', 'ok:1', pg_temp.join_as('p2', 'p1'));
select pg_temp.check('2 one request to Expo''s push API', '1|https://exp.host/--/api/v2/push/send',
  (select count(*) || '|' || max(url) from pg_temp.sent()));
select pg_temp.check('3 sent to both of p1''s phones and nobody else',
  'ExponentPushToken[p1a],ExponentPushToken[p1b]',
  (select string_agg(m ->> 'to', ',' order by m ->> 'to') from pg_temp.messages() m));
select pg_temp.check('4 NEGATIVE: the joiner, the bystander and the other gender got nothing', '0',
  (select count(*) from pg_temp.messages() m
   where m ->> 'to' in ('ExponentPushToken[p2a]', 'ExponentPushToken[p3a]', 'ExponentPushToken[w1a]'))::text);
select pg_temp.check('5 the copy', 'A SaffBuddy joined!|May Allah accept your prayer and multiply the reward!',
  (select string_agg(distinct (m ->> 'title') || '|' || (m ->> 'body'), ';') from pg_temp.messages() m));
select pg_temp.check('6 each message has only to, title, body, sound and data', 'body,data,sound,title,to',
  (select string_agg(distinct k, ',' order by k) from pg_temp.messages() m, jsonb_object_keys(m) k));
select pg_temp.check('7 data is only the kind', '{"kind": "joined"}',
  (select string_agg(distinct (m -> 'data')::text, ';') from pg_temp.messages() m));
select pg_temp.check('8 NEGATIVE: no request id, room, time or gender anywhere in what was sent', '0',
  (select count(*) from pg_temp.sent() s
   where s.body::text ilike any (array['%' || pg_temp.req('p1') || '%', '%' || pg_temp.room() || '%',
                                       '%057%', '%Thompson%', '%brother%', '%start%', '%' || pg_temp.u('p1') || '%']))::text);
select pg_temp.check('9 waiting for Expo''s answer', '1', (select count(*) from public.push_in_flight)::text);

-- ---------- 2. Joins that must send nothing ----------
select pg_temp.reset_mark();
select pg_temp.check('10 NEGATIVE: w1 can''t join a Men''s request', 'error:42501', pg_temp.join_as('w1', 'p1'));
select pg_temp.check('11 p5 joins p4, who has no phones', 'ok:1', pg_temp.join_as('p5', 'p4'));
select pg_temp.check('12 NEGATIVE: nothing sent for either', '0', (select count(*) from pg_temp.sent())::text);

-- p12 (Women) joins a Women's request whose requester row says p11 (a Man). Inserted as admin:
-- the policies can't produce this, but if anything ever did, a Man must not get a Women's push.
insert into public.joiners (member, request_id) values (pg_temp.u('p12'), pg_temp.req('p11'));
select pg_temp.check('13 NEGATIVE: a requester of the other gender gets nothing', '0', (select count(*) from pg_temp.sent())::text);

-- ---------- 3. A failing send never undoes the join ----------
select set_config('stub.net_fail', 'on', true);
select pg_temp.check('14 p7 joins p6 while pg_net fails: the join still works', 'ok:1', pg_temp.join_as('p7', 'p6'));
select set_config('stub.net_fail', 'off', true);
select pg_temp.check('15 the join row is there', '1',
  (select count(*) from public.joiners where member = pg_temp.u('p7') and request_id = pg_temp.req('p6'))::text);
select pg_temp.check('16 nothing left waiting from the failed send', '1', (select count(*) from public.push_in_flight)::text);

do $$
begin
  perform public.send_push(array[pg_temp.u('p1')], 'no_such_kind');
  insert into results values ('17 NEGATIVE: an unknown kind is refused', 'refused', 'allowed');
exception when invalid_parameter_value then
  insert into results values ('17 NEGATIVE: an unknown kind is refused', 'refused', 'refused');
end $$;

-- ---------- 4. Batching: Expo takes at most 100 messages per request ----------
select pg_temp.reset_mark();
insert into public.joiners (member, request_id) values (pg_temp.u('p3'), pg_temp.req('p8'));
select pg_temp.check('18 150 phones go in two requests of 100 and 50', '100,50',
  (select string_agg(jsonb_array_length(body)::text, ',' order by id) from pg_temp.sent()));
select pg_temp.check('19 every phone exactly once', '150|150',
  (select count(*) || '|' || count(distinct m ->> 'to') from pg_temp.messages() m));
-- Expo fails both (500): nothing is retried and no phone is removed.
insert into net._http_response (id, status_code, content)
select id, 500, '{"errors":[{"code":"INTERNAL_SERVER_ERROR"}]}' from pg_temp.sent();
select public.process_push_responses();
select pg_temp.check('20 NEGATIVE: an error answer removes no phones', '150',
  (select count(*) from public.push_tokens where owner = pg_temp.u('p8'))::text);
select pg_temp.check('21 the error answers are dealt with and dropped', '0|0',
  (select count(*) from public.push_in_flight f join pg_temp.sent() s on s.id = f.request_id) || '|' ||
  (select count(*) from net._http_response r join pg_temp.sent() s on s.id = r.id));

-- ---------- 5. Expo's answer to p1's push: one ok ticket, one dead phone ----------
insert into net._http_response (id, status_code, content)
select f.request_id, 200, '{"data":[
    {"status":"ok","id":"ticket-p1a"},
    {"status":"error","message":"\"ExponentPushToken[p1b]\" is not a registered push notification recipient","details":{"error":"DeviceNotRegistered"}}]}'
from public.push_in_flight f where 'ExponentPushToken[p1a]' = any (f.items);
select public.process_push_responses();
select pg_temp.check('22 the phone Expo called unregistered is removed', 'ExponentPushToken[p1a]',
  (select string_agg(token, ',') from public.push_tokens where owner = pg_temp.u('p1')));
select pg_temp.check('23 the ok ticket waits for its receipt', 'ExponentPushToken[p1a]',
  (select string_agg(token, ',') from public.push_receipts where ticket_id = 'ticket-p1a'));
select pg_temp.check('24 the answer is dealt with and dropped', '0|0',
  (select count(*) from public.push_in_flight) || '|' || (select count(*) from net._http_response));

-- ---------- 6. Receipts, 15 minutes later ----------
select pg_temp.reset_mark();
select public.process_push_responses();
select pg_temp.check('25 NEGATIVE: receipts aren''t asked for before 15 minutes', '0', (select count(*) from pg_temp.sent())::text);
update public.push_receipts set sent_at = now() - interval '16 minutes';
select public.process_push_responses();
select pg_temp.check('26 then asked for, by ticket id only', '1|https://exp.host/--/api/v2/push/getReceipts|{"ids": ["ticket-p1a"]}',
  (select count(*) || '|' || max(url) || '|' || max(body::text) from pg_temp.sent()));
select public.process_push_responses();
select pg_temp.check('27 NEGATIVE: not asked for twice while waiting', '1', (select count(*) from pg_temp.sent())::text);
insert into net._http_response (id, status_code, content)
select id, 200, '{"data":{"ticket-p1a":{"status":"error","message":"not registered","details":{"error":"DeviceNotRegistered"}}}}'
from pg_temp.sent();
select public.process_push_responses();
select pg_temp.check('28 a DeviceNotRegistered receipt removes that phone', '0',
  (select count(*) from public.push_tokens where owner = pg_temp.u('p1'))::text);
select pg_temp.check('29 nothing left waiting', '0|0|0',
  (select count(*) from public.push_receipts) || '|' || (select count(*) from public.push_in_flight) || '|' ||
  (select count(*) from net._http_response));
select pg_temp.check('30 NEGATIVE: nobody else''s phones were removed', '1|1|1|150',
  (select count(*) filter (where token = 'ExponentPushToken[p2a]') || '|' ||
          count(*) filter (where token = 'ExponentPushToken[p3a]') || '|' ||
          count(*) filter (where token = 'ExponentPushToken[w1a]') || '|' ||
          count(*) filter (where owner = pg_temp.u('p8'))
   from public.push_tokens));

-- ---------- 7. A phone signs out before Expo answers; an answer that never comes ----------
select pg_temp.reset_mark();
select pg_temp.check('31 p10 joins p9', 'ok:1', pg_temp.join_as('p10', 'p9'));
select public.process_push_responses();
select pg_temp.check('32 no answer yet: still waiting', '1', (select count(*) from public.push_in_flight)::text);
delete from public.push_tokens where token = 'ExponentPushToken[p9a]'; -- p9 signs out
insert into net._http_response (id, status_code, content)
select id, 200, '{"data":[{"status":"ok","id":"ticket-p9a"}]}' from pg_temp.sent();
select public.process_push_responses();
select pg_temp.check('33 a ticket for a signed-out phone is dropped, not kept', '0|0',
  (select count(*) from public.push_receipts) || '|' || (select count(*) from public.push_in_flight));

insert into public.push_tokens (token, owner) values ('ExponentPushToken[p9a]', pg_temp.u('p9'));
select pg_temp.reset_mark();
select public.send_push(array[pg_temp.u('p9')], 'joined');
update public.push_in_flight set created_at = now() - interval '2 hours';
select public.process_push_responses();
select pg_temp.check('34 an answer that never came is given up on', '0', (select count(*) from public.push_in_flight)::text);

-- Receipts older than a day are dropped even if never answered (Expo keeps them about a day).
insert into public.push_receipts (ticket_id, token, sent_at, asked_at)
values ('ticket-old', 'ExponentPushToken[p9a]', now() - interval '25 hours', now() - interval '24 hours');
select public.process_push_responses();
select pg_temp.check('35 old receipts are dropped', '0', (select count(*) from public.push_receipts)::text);

-- ---------- 8. Clients can't reach any of it ----------
select pg_temp.check('36 NEGATIVE: a user can''t send pushes', 'error:42501',
  pg_temp.attempt(pg_temp.u('p2'), format('select public.send_push(array[%L]::uuid[], %L)', pg_temp.u('p1'), 'joined')));
select pg_temp.check('37 NEGATIVE: anon can''t send pushes', 'error:42501',
  pg_temp.attempt(null, format('select public.send_push(array[%L]::uuid[], %L)', pg_temp.u('p1'), 'joined')));
select pg_temp.check('38 NEGATIVE: a user can''t run the clean-up', 'error:42501',
  pg_temp.attempt(pg_temp.u('p2'), 'select public.process_push_responses()'));
-- Clients reach the database only through the API, which doesn't expose the net schema. So the
-- way in would be a function clients can run in an exposed schema that calls pg_net or send_push().
create temp view client_paths_to_pg_net as select (select coalesce(string_agg(n.nspname || '.' || p.proname, ', ' order by p.proname), 'none')
   from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname in ('public', 'graphql_public')
     and p.prosrc ~* '(net\.http_|send_push)'
     and (has_function_privilege('anon', p.oid, 'EXECUTE') or has_function_privilege('authenticated', p.oid, 'EXECUTE'))) as found;
select pg_temp.check('39 NEGATIVE: no function clients can run reaches pg_net or send_push', 'none',
  (select found from client_paths_to_pg_net));
-- Prove check 39 would catch one: a client-runnable function that calls pg_net.
create function public.bad_example() returns bigint language sql as $f$ select net.http_post('https://example.com') $f$;
select pg_temp.check('40 check 39 catches a client-runnable function that calls pg_net', 'public.bad_example',
  (select found from client_paths_to_pg_net));
drop function public.bad_example();
select pg_temp.check('41 NEGATIVE: no client rights on the push tables', 'false',
  (select bool_or(has_table_privilege(r, t, p))
   from unnest(array['anon', 'authenticated']) r,
        unnest(array['public.push_in_flight', 'public.push_receipts', 'public.join_push_cooldowns']) t,
        unnest(array['SELECT', 'INSERT', 'UPDATE', 'DELETE']) p)::text);
select pg_temp.check('42 NEGATIVE: no client can execute the push functions', 'false',
  (select bool_or(has_function_privilege(r, f, 'EXECUTE'))
   from unnest(array['anon', 'authenticated']) r,
        unnest(array['public.send_push(uuid[],text,uuid)', 'public.process_push_responses()', 'public.push_on_join()']) f)::text);
select pg_temp.check('42a only one send_push exists (two would make every two-argument call ambiguous)', '1',
  (select count(*) from pg_proc where proname = 'send_push' and pronamespace = 'public'::regnamespace)::text);
select pg_temp.check('43 push_on_join is security definer with search_path pinned', 'true',
  (select prosecdef and proconfig @> array['search_path=""'] from pg_proc
   where oid = 'public.push_on_join()'::regprocedure)::text);

-- ---------- 9. Join cooldown (#54): one "joined" push per joiner per request per minute ----------
-- Everything here runs in one transaction, where now() doesn't move, so "a minute later" is done
-- by moving last_pushed_at back. Leaving is a delete as admin (the app goes through leave_request()).
create function pg_temp.cooldowns(who text) returns text language sql stable as $$
  select count(*)::text from public.join_push_cooldowns where member = pg_temp.u(who)
$$;
create function pg_temp.leave_as_admin(who text) returns void language sql as $$
  delete from public.joiners where member = pg_temp.u(who)
$$;
create function pg_temp.pushes_to_p6() returns text language sql stable as $$
  select count(*)::text from pg_temp.messages() m where m ->> 'to' = 'ExponentPushToken[p6a]'
$$;

select pg_temp.check('44 a join whose push failed (check 14) starts no cooldown', '0', pg_temp.cooldowns('p7'));

select pg_temp.leave_as_admin('p7');
select pg_temp.reset_mark();
select pg_temp.check('45 p7 rejoins p6', 'ok:1', pg_temp.join_as('p7', 'p6'));
select pg_temp.check('46 the requester gets the push', '1', pg_temp.pushes_to_p6());
select pg_temp.check('47 and p7''s cooldown starts', '1', pg_temp.cooldowns('p7'));

-- Leaves and rejoins 59 seconds after that push: muted.
update public.join_push_cooldowns set last_pushed_at = now() - interval '59 seconds' where member = pg_temp.u('p7');
select pg_temp.leave_as_admin('p7');
select pg_temp.reset_mark();
select pg_temp.check('48 p7 rejoins within the minute: the join still works', 'ok:1', pg_temp.join_as('p7', 'p6'));
select pg_temp.check('49 NEGATIVE: but nothing is sent', '0', (select count(*) from pg_temp.sent())::text);
select pg_temp.check('50 a muted join doesn''t restart the minute', 'true',
  (select last_pushed_at = now() - interval '59 seconds' from public.join_push_cooldowns where member = pg_temp.u('p7'))::text);

-- A different joiner, while p7 is still in cooldown.
select pg_temp.reset_mark();
select pg_temp.check('51 p13 joins p6 while p7 is muted', 'ok:1', pg_temp.join_as('p13', 'p6'));
select pg_temp.check('52 someone else''s cooldown never mutes p13', '1', pg_temp.pushes_to_p6());

-- A full minute after p7's last push: sends again.
update public.join_push_cooldowns set last_pushed_at = now() - interval '1 minute' where member = pg_temp.u('p7');
select pg_temp.leave_as_admin('p7');
select pg_temp.reset_mark();
select pg_temp.check('53 p7 rejoins a minute later', 'ok:1', pg_temp.join_as('p7', 'p6'));
select pg_temp.check('54 the push is sent again', '1', pg_temp.pushes_to_p6());
select pg_temp.check('55 and the minute restarts', 'true',
  (select last_pushed_at = now() from public.join_push_cooldowns where member = pg_temp.u('p7'))::text);

-- Clients can't touch the cooldown table (also in check 41).
select pg_temp.check('56 NEGATIVE: a user can''t read cooldowns', 'error:42501',
  pg_temp.attempt(pg_temp.u('p7'), 'select * from public.join_push_cooldowns'));
select pg_temp.check('57 NEGATIVE: anon can''t read cooldowns', 'error:42501',
  pg_temp.attempt(null, 'select * from public.join_push_cooldowns'));
select pg_temp.check('58 NEGATIVE: a user can''t clear their cooldown', 'error:42501',
  pg_temp.attempt(pg_temp.u('p7'), 'delete from public.join_push_cooldowns'));
select pg_temp.check('59 NEGATIVE: a user can''t plant a cooldown for someone else', 'error:42501',
  pg_temp.attempt(pg_temp.u('p7'), format('insert into public.join_push_cooldowns (request_id, member) values (%L, %L)',
    pg_temp.req('p1'), pg_temp.u('p2'))));

-- Nothing outlives the request or the joiner's account.
delete from auth.users where id = pg_temp.u('p13'); -- p13 deletes their account
select pg_temp.check('60 the joiner''s account deletion removes their cooldown', '0', pg_temp.cooldowns('p13'));
select pg_temp.check('61 NEGATIVE: and leaves p7''s alone', '1', pg_temp.cooldowns('p7'));
update public.requests set start_time = now() - interval '11 minutes' where id = pg_temp.req('p6');
select public.expire_requests();
select pg_temp.check('62 the request expiring removes its cooldowns', '0',
  (select count(*) from public.join_push_cooldowns where member in (pg_temp.u('p7'), pg_temp.u('p13')))::text);
-- Cancel, or the requester deleting their account, also deletes the request row: same cascade.
select pg_temp.check('63 p2 has a cooldown from joining p1 (check 1)', '1', pg_temp.cooldowns('p2'));
delete from public.requests where id = pg_temp.req('p1');
select pg_temp.check('64 a cancelled request takes its cooldowns with it', '0', pg_temp.cooldowns('p2'));

select test, expected, actual, case when expected = actual then 'pass' else 'FAIL' end as result
from results;

do $$
declare failed text;
begin
  select string_agg(test, '; ') into failed from results where expected is distinct from actual;
  if failed is not null then raise exception 'FAIL: %', failed; end if;
end $$;

rollback;
