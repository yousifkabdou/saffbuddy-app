/* Live-project checks for supabase/pushes.sql. Safe for the SQL Editor: it sends nothing and changes
   nothing (push_checks.sql needs npm test's stand-in for pg_net, so it only runs locally).
   "Success. No rows returned" = every check passed; a failure stops with "FAIL: <checks>". */
begin;

create temp table results (test text, expected text, actual text);

insert into results select '1 pg_net is installed', 'true',
  exists (select 1 from pg_extension where extname = 'pg_net')::text;
insert into results select '2 the clean-up job runs every minute', '* * * * *',
  (select schedule from cron.job where jobname = 'process-push-responses');
insert into results select '3 the join trigger is on joiners', 'push_on_join',
  (select tgname::text from pg_trigger where tgrelid = 'public.joiners'::regclass and tgname = 'push_on_join');
insert into results select '3b the new request trigger is on requests', 'push_on_request',
  (select tgname::text from pg_trigger where tgrelid = 'public.requests'::regclass and tgname = 'push_on_request');
-- #49: leaving queues the leave/handover pushes (request_pushes_2026_11_29.sql was run after the handover one).
insert into results select '3c leave_request_as sends the leave and handover pushes', 'true',
  (select prosrc ~ 'push_on_leave' and prosrc ~ 'push_on_handover' from pg_proc
   where oid = 'public.leave_request_as(uuid,boolean)'::regprocedure)::text;
-- Clients may use the net schema (Supabase grants it; see the top of pushes.sql), but the API doesn't
-- expose it. So they could only reach pg_net through a function they can run in an exposed schema.
insert into results select '4 NEGATIVE: no function clients can run reaches pg_net or send_push', 'none',
  (select coalesce(string_agg(n.nspname || '.' || p.proname, ', ' order by p.proname), 'none')
   from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname in ('public', 'graphql_public')
     and p.prosrc ~* '(net\.http_|send_push)'
     and (has_function_privilege('anon', p.oid, 'EXECUTE') or has_function_privilege('authenticated', p.oid, 'EXECUTE')));
insert into results select '5 NEGATIVE: no client rights on the push tables', 'false',
  (select bool_or(has_table_privilege(r, t, p))
   from unnest(array['anon', 'authenticated']) r,
        unnest(array['public.push_in_flight', 'public.push_receipts', 'public.join_push_cooldowns']) t,
        unnest(array['SELECT', 'INSERT', 'UPDATE', 'DELETE']) p)::text;
insert into results select '6 NEGATIVE: no client can execute the push functions', 'false',
  (select bool_or(has_function_privilege(r, f, 'EXECUTE'))
   from unnest(array['anon', 'authenticated']) r,
        unnest(array['public.send_push(uuid[],text,uuid)', 'public.process_push_responses()', 'public.push_on_join()',
                     'public.push_on_request()', 'public.push_on_leave(uuid,uuid,timestamptz)',
                     'public.push_on_handover(uuid,uuid)', 'public.request_member_ids(uuid)']) f)::text;
-- 2026-12-03: send_push gained a third argument. If the old two-argument version were still there,
-- every push call would be ambiguous and fail (caught, so silently: no pushes at all).
insert into results select '6a only one send_push exists', '1',
  (select count(*) from pg_proc where proname = 'send_push' and pronamespace = 'public'::regnamespace)::text;
insert into results select '7 the push triggers are security definer with search_path pinned', 'true',
  (select bool_and(prosecdef and proconfig @> array['search_path=""']) from pg_proc
   where oid in ('public.push_on_join()'::regprocedure, 'public.push_on_request()'::regprocedure))::text;
insert into results select '8 RLS is on for the push tables', 'true',
  (select bool_and(relrowsecurity) from pg_class
   where oid in ('public.push_in_flight'::regclass, 'public.push_receipts'::regclass,
                 'public.join_push_cooldowns'::regclass))::text;
-- #54: cooldown rows must never outlive the request or the joiner's account.
insert into results select '9 cooldowns are deleted with the request and with the joiner', 'profiles:c,requests:c',
  (select string_agg(confrelid::regclass::text || ':' || confdeltype::text, ',' order by confrelid::regclass::text)
   from pg_constraint where conrelid = 'public.join_push_cooldowns'::regclass and contype = 'f');

select test, expected, actual, case when expected = actual then 'pass' else 'FAIL' end as result
from results;

do $$
declare failed text;
begin
  select string_agg(test, '; ') into failed from results where expected is distinct from coalesce(actual, 'null');
  if failed is not null then raise exception 'FAIL: %', failed; end if;
end $$;

rollback;
