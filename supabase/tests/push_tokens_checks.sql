/* Checks for supabase/push_tokens.sql. Run the whole file in the SQL Editor.
   Ends in rollback, so the fake users and tokens aren't saved.
   "Success. No rows returned" = every check passed; a failure stops with "FAIL: <checks>".

   Fake users:
     t1 = registers two phones, then loses one to t2
     t2 = tries to read/delete/insert t1's tokens, takes over a phone, deletes their account
     t3 = already has 10 phones and registers an 11th (the cap) */
begin;

insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-0000000000e1', 'e1@osu.edu'),
  ('00000000-0000-0000-0000-0000000000e2', 'e2@osu.edu'),
  ('00000000-0000-0000-0000-0000000000e3', 'e3@osu.edu');
insert into public.profiles (id, first_name, gender) values
  ('00000000-0000-0000-0000-0000000000e1', 'Test', 'Men'),
  ('00000000-0000-0000-0000-0000000000e2', 'Test', 'Men'),
  ('00000000-0000-0000-0000-0000000000e3', 'Test', 'Women');

-- t3's 10 existing phones, oldest = number 1. Inserted as postgres to set registered_at.
insert into public.push_tokens (token, owner, registered_at)
select 'ExponentPushToken[cap' || n || ']', '00000000-0000-0000-0000-0000000000e3', now() - (11 - n) * interval '1 day'
from generate_series(1, 10) as n;

create temp table results (test text, expected text, actual text);
grant insert on results to authenticated, anon; -- so checks can record results while acting as those roles

-- t1 registers phone A twice (a relaunch) and phone B.
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000000e1","role":"authenticated"}', true);
set local role authenticated;
select public.register_push_token('ExponentPushToken[phoneA]');
select public.register_push_token('ExponentPushToken[phoneA]');
select public.register_push_token('ExpoPushToken[phoneB-1_x]');
insert into results select '1 t1 reads both of their phones', '2', (select count(*) from public.push_tokens)::text;
reset role;

insert into results select '2 relaunch did not duplicate phone A', '1',
  (select count(*) from public.push_tokens where token = 'ExponentPushToken[phoneA]')::text;
insert into results select '3 phone A saved for t1', '00000000-0000-0000-0000-0000000000e1',
  (select owner::text from public.push_tokens where token = 'ExponentPushToken[phoneA]');

-- t2 tries to read, delete and insert t1's tokens.
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000000e2","role":"authenticated"}', true);
set local role authenticated;
insert into results select '4 NEGATIVE: t2 reads zero rows', '0', (select count(*) from public.push_tokens)::text;
do $$
declare n int;
begin
  delete from public.push_tokens where token = 'ExponentPushToken[phoneA]';
  get diagnostics n = row_count;
  insert into results values ('5 NEGATIVE: t2 deletes none of t1''s rows', '0', n::text);
end $$;
do $$
begin
  insert into public.push_tokens (token, owner) values ('ExponentPushToken[sneaky]', '00000000-0000-0000-0000-0000000000e1');
  insert into results values ('6 NEGATIVE: t2 can''t insert directly (for anyone)', 'denied', 'allowed');
exception when insufficient_privilege then
  insert into results values ('6 NEGATIVE: t2 can''t insert directly (for anyone)', 'denied', 'denied');
end $$;
do $$
begin
  update public.push_tokens set owner = '00000000-0000-0000-0000-0000000000e2';
  insert into results values ('7 NEGATIVE: t2 can''t update', 'denied', 'allowed');
exception when insufficient_privilege then
  insert into results values ('7 NEGATIVE: t2 can''t update', 'denied', 'denied');
end $$;
do $$
begin
  perform public.register_push_token('not a token');
  insert into results values ('8 NEGATIVE: a junk token is refused', 'refused', 'allowed');
exception when check_violation then
  insert into results values ('8 NEGATIVE: a junk token is refused', 'refused', 'refused');
end $$;
do $$
begin
  perform public.register_push_token('ExponentPushToken[' || repeat('x', 200) || ']');
  insert into results values ('9 NEGATIVE: an over-long token is refused', 'refused', 'allowed');
exception when check_violation then
  insert into results values ('9 NEGATIVE: an over-long token is refused', 'refused', 'refused');
end $$;
-- t2 signs in on phone A (t1's sign-out never reached the server): it moves to t2.
select public.register_push_token('ExponentPushToken[phoneA]');
insert into results select '10 t2 now reads phone A only', 'ExponentPushToken[phoneA]',
  (select string_agg(token, ',') from public.push_tokens);
reset role;

insert into results select '11 phone A belongs to t2 alone', '00000000-0000-0000-0000-0000000000e2',
  (select string_agg(owner::text, ',') from public.push_tokens where token = 'ExponentPushToken[phoneA]');

-- t1 deletes their own phone B (signing out on it).
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000000e1","role":"authenticated"}', true);
set local role authenticated;
insert into results select '12 t1 lost phone A to t2, still reads phone B', 'ExpoPushToken[phoneB-1_x]',
  (select string_agg(token, ',') from public.push_tokens);
delete from public.push_tokens where token = 'ExpoPushToken[phoneB-1_x]';
insert into results select '13 t1 deleted their own phone B', '0', (select count(*) from public.push_tokens)::text;
reset role;

-- t3 registers an 11th phone: their oldest (cap1) is dropped.
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000000e3","role":"authenticated"}', true);
set local role authenticated;
select public.register_push_token('ExponentPushToken[newest]');
reset role;
insert into results select '14 t3 capped at 10 phones', '10',
  (select count(*) from public.push_tokens where owner = '00000000-0000-0000-0000-0000000000e3')::text;
insert into results select '15 the oldest went, the newest stayed', '0/1',
  (select count(*) filter (where token = 'ExponentPushToken[cap1]') || '/' ||
          count(*) filter (where token = 'ExponentPushToken[newest]')
   from public.push_tokens where owner = '00000000-0000-0000-0000-0000000000e3');
insert into results select '16 NEGATIVE: the cap only touched t3''s rows', '1',
  (select count(*) from public.push_tokens where owner <> '00000000-0000-0000-0000-0000000000e3')::text;

-- Anonymous caller: no reading, no registering.
select set_config('request.jwt.claims', '{}', true);
set local role anon;
do $$
begin
  perform count(*) from public.push_tokens;
  insert into results values ('17 NEGATIVE: anon can''t read', 'denied', 'allowed');
exception when insufficient_privilege then
  insert into results values ('17 NEGATIVE: anon can''t read', 'denied', 'denied');
end $$;
do $$
begin
  perform public.register_push_token('ExponentPushToken[anon]');
  insert into results values ('18 NEGATIVE: anon can''t register', 'denied', 'allowed');
exception when insufficient_privilege then
  insert into results values ('18 NEGATIVE: anon can''t register', 'denied', 'denied');
end $$;
reset role;

-- A signed-in role with no user id (a broken token) is refused too, rather than saving owner = null.
set local role authenticated;
do $$
begin
  perform public.register_push_token('ExponentPushToken[nobody]');
  insert into results values ('19 NEGATIVE: no user id is refused', 'denied', 'allowed');
exception when insufficient_privilege then
  insert into results values ('19 NEGATIVE: no user id is refused', 'denied', 'denied');
end $$;
reset role;

-- t2 deletes their account: their tokens go with it.
select set_config('request.jwt.claims', '{"sub":"00000000-0000-0000-0000-0000000000e2","role":"authenticated"}', true);
set local role authenticated;
select public.delete_my_account();
reset role;
insert into results select '20 deleting the account removed its tokens', '0',
  (select count(*) from public.push_tokens where token = 'ExponentPushToken[phoneA]')::text;

insert into results select '21 register_push_token is security definer with search_path pinned', 'true',
  (select prosecdef and proconfig @> array['search_path=""'] from pg_proc
   where oid = 'public.register_push_token(text)'::regprocedure)::text;
insert into results select '22 NEGATIVE: anon has no execute on it', 'false',
  has_function_privilege('anon', 'public.register_push_token(text)', 'EXECUTE')::text;
insert into results select '23 NEGATIVE: anon has no rights on the table', 'false',
  (has_table_privilege('anon', 'public.push_tokens', 'SELECT')
   or has_table_privilege('anon', 'public.push_tokens', 'INSERT')
   or has_table_privilege('anon', 'public.push_tokens', 'UPDATE')
   or has_table_privilege('anon', 'public.push_tokens', 'DELETE'))::text;

select test, expected, actual, case when expected = actual then 'pass' else 'FAIL' end as result
from results;

-- Stop with an error naming any failed check, so a failure can't be missed (and npm test fails).
do $$
declare failed text;
begin
  select string_agg(test, '; ') into failed from results where expected::text is distinct from actual::text;
  if failed is not null then raise exception 'FAIL: %', failed; end if;
end $$;

rollback;
