/* Checks for supabase/notification_settings.sql (#51): who can read and change a user's
   notification switches. Run the whole file in the SQL Editor too (it needs no pg_net stand-in).
   Ends in rollback, so the fake users aren't saved.
   "Success. No rows returned" = every check passed; a failure stops with "FAIL: <checks>".
   Which pushes the switches stop is checked in notification_switch_pushes_checks.sql.

   Fake users:
     s1 = signs up, changes their own switches
     s2 = tries to read and change s1's row, then deletes their account
     anon = signed out */
begin;

create temp table results (test text, expected text, actual text);
create function pg_temp.check(test text, expected text, actual text) returns void language sql as $$
  insert into results values (test, expected, coalesce(actual, 'null'))
$$;
grant insert on results to authenticated, anon;

-- Run a statement as a user (null = anon); 'ok:<rows>' or 'error:<sqlstate>'.
create function pg_temp.attempt(who uuid, stmt text) returns text language plpgsql as $$
declare n bigint;
begin
  if who is null then
    perform set_config('request.jwt.claims', '{}', true);
    set local role anon;
  else
    perform set_config('request.jwt.claims', json_build_object('sub', who, 'role', 'authenticated')::text, true);
    set local role authenticated;
  end if;
  execute stmt;
  get diagnostics n = row_count;
  reset role;
  return 'ok:' || n;
exception when others then
  reset role;
  return 'error:' || sqlstate;
end $$;

-- What a user sees of the table: their rows as 'owner-suffix:enabled,new_request,joined,someone_left'.
create function pg_temp.seen_by(who uuid) returns text language plpgsql as $$
declare out text;
begin
  perform set_config('request.jwt.claims', json_build_object('sub', who, 'role', 'authenticated')::text, true);
  set local role authenticated;
  select coalesce(string_agg(right(owner::text, 2) || ':' || enabled || ',' || new_request || ',' || joined || ',' || someone_left, ';'), 'none')
    into out from public.notification_settings;
  reset role;
  return out;
end $$;

-- On the live project: every account made before this file ran got a row too (the backfill).
select pg_temp.check('1 every existing profile has a settings row', '0',
  (select count(*) from public.profiles p
   where not exists (select 1 from public.notification_settings s where s.owner = p.id))::text);

insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-0000000005a1', 's1@osu.edu'),
  ('00000000-0000-0000-0000-0000000005a2', 's2@osu.edu');

-- Each user creates their profile the way setup does (as themselves): that alone creates the row.
select pg_temp.check('2 s1 creates their profile', 'ok:1', pg_temp.attempt('00000000-0000-0000-0000-0000000005a1',
  $q$insert into public.profiles (id, first_name, gender) values ('00000000-0000-0000-0000-0000000005a1', 'Test', 'Men')$q$));
select pg_temp.check('3 s2 creates their profile', 'ok:1', pg_temp.attempt('00000000-0000-0000-0000-0000000005a2',
  $q$insert into public.profiles (id, first_name, gender) values ('00000000-0000-0000-0000-0000000005a2', 'Test', 'Men')$q$));

select pg_temp.check('4 s1 sees only their own row, everything on by default', 'a1:true,true,true,true',
  pg_temp.seen_by('00000000-0000-0000-0000-0000000005a1'));

-- s1 changes their own switches.
select pg_temp.check('5 s1 turns "someone posts" off', 'ok:1', pg_temp.attempt('00000000-0000-0000-0000-0000000005a1',
  'update public.notification_settings set new_request = false'));
select pg_temp.check('6 s1 turns the master switch off', 'ok:1', pg_temp.attempt('00000000-0000-0000-0000-0000000005a1',
  'update public.notification_settings set enabled = false'));
select pg_temp.check('7 both saved', 'a1:false,false,true,true', pg_temp.seen_by('00000000-0000-0000-0000-0000000005a1'));

-- s2 goes after s1's row.
select pg_temp.check('8 NEGATIVE: s2 sees only their own row, not s1''s', 'a2:true,true,true,true',
  pg_temp.seen_by('00000000-0000-0000-0000-0000000005a2'));
select pg_temp.check('9 NEGATIVE: s2 changes none of s1''s switches', 'ok:0', pg_temp.attempt('00000000-0000-0000-0000-0000000005a2',
  $q$update public.notification_settings set joined = false where owner = '00000000-0000-0000-0000-0000000005a1'$q$));
select pg_temp.check('10 NEGATIVE: s2 can''t move their row to s1 (no update on owner)', 'error:42501',
  pg_temp.attempt('00000000-0000-0000-0000-0000000005a2',
  $q$update public.notification_settings set owner = '00000000-0000-0000-0000-0000000005a1'$q$));
select pg_temp.check('11 NEGATIVE: s2 can''t insert a row (for anyone)', 'error:42501',
  pg_temp.attempt('00000000-0000-0000-0000-0000000005a2',
  $q$insert into public.notification_settings (owner) values ('00000000-0000-0000-0000-0000000005a2')$q$));
select pg_temp.check('12 NEGATIVE: s2 can''t delete rows (not even their own)', 'error:42501',
  pg_temp.attempt('00000000-0000-0000-0000-0000000005a2', 'delete from public.notification_settings'));
select pg_temp.check('13 NEGATIVE: a switch can''t be set to null', 'error:23502',
  pg_temp.attempt('00000000-0000-0000-0000-0000000005a2', 'update public.notification_settings set joined = null'));
select pg_temp.check('14 s1''s row is unchanged', 'a1:false,false,true,true', pg_temp.seen_by('00000000-0000-0000-0000-0000000005a1'));

-- Signed out: nothing at all.
select pg_temp.check('15 NEGATIVE: anon can''t read', 'error:42501',
  pg_temp.attempt(null, 'select * from public.notification_settings'));
select pg_temp.check('16 NEGATIVE: anon can''t change anything', 'error:42501',
  pg_temp.attempt(null, 'update public.notification_settings set enabled = false'));

-- Account deletion takes the row with it.
select pg_temp.check('17 s2 deletes their account', 'ok:1',
  pg_temp.attempt('00000000-0000-0000-0000-0000000005a2', 'select public.delete_my_account()'));
select pg_temp.check('18 their row is gone', '0',
  (select count(*) from public.notification_settings where owner = '00000000-0000-0000-0000-0000000005a2')::text);

-- The function that creates the row.
select pg_temp.check('19 create_notification_settings is security definer with search_path pinned', 'true',
  (select prosecdef and proconfig @> array['search_path=""'] from pg_proc
   where oid = 'public.create_notification_settings()'::regprocedure)::text);
select pg_temp.check('20 NEGATIVE: no client can execute it', 'false',
  (select bool_or(has_function_privilege(r, 'public.create_notification_settings()', 'EXECUTE'))
   from unnest(array['anon', 'authenticated']) r)::text);
select pg_temp.check('21 NEGATIVE: anon has no rights on the table', 'false',
  (has_table_privilege('anon', 'public.notification_settings', 'SELECT')
   or has_table_privilege('anon', 'public.notification_settings', 'INSERT')
   or has_table_privilege('anon', 'public.notification_settings', 'UPDATE')
   or has_table_privilege('anon', 'public.notification_settings', 'DELETE'))::text);

select test, expected, actual, case when expected = actual then 'pass' else 'FAIL' end as result
from results;

do $$
declare failed text;
begin
  select string_agg(test, '; ') into failed from results where expected is distinct from actual;
  if failed is not null then raise exception 'FAIL: %', failed; end if;
end $$;

rollback;
