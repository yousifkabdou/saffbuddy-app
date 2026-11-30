/* Server pushes (#48). The database decides who gets a push; pg_net hands it to Expo's push
   service, which passes it on to Apple (APNs). First kind: "joined", to the requester when someone
   joins their request. Later kinds (#49) reuse send_push().

   Why pg_net and not an Edge Function: everything stays in SQL, so who gets what is tested by
   npm test (supabase/tests/push_checks.sql, with pg_net stubbed), and there's no extra service
   to deploy or secret to keep. Expo's API needs no key unless "enhanced push security" is on.

   pg_net queues each HTTP request and sends it only after the transaction commits:
   - a join that's rolled back sends nothing
   - the join never waits for Expo, and a failure to queue is caught (push_on_join), so a push
     problem can never block or undo a join.

   What a push contains (docs/adr/0003): only title, body, a kind for the app's tap routing, and
   the default sound. Never a room, request id, time, gender or user id.

   Cleaning up dead phones: Expo answers each request with one "ticket" per message, in order.
   A DeviceNotRegistered ticket means the app is gone from that phone: its token is deleted.
   An ok ticket gets a "receipt" after Apple has tried it; 15 minutes later we ask for it, and a
   DeviceNotRegistered receipt deletes the token too. process_push_responses() (every minute)
   does both. To match answers to tokens it keeps, briefly:
   - push_in_flight: the tokens of a request waiting for Expo's answer (usually under a minute)
   - push_receipts: ticket id -> token, until the receipt is checked (about 16 minutes, at most a day)
   Neither says what the push was about or who caused it: no kind, request, room or other user.
   pg_net itself keeps responses for 6 hours; we delete ours as soon as they're read.

   Who can do what: clients can do nothing here. No grants on the tables, no execute on the
   functions, and no use of pg_net. Only the trigger (as its owner) and the cron job send.

   Live project: run this whole file once in the SQL Editor, then supabase/tests/push_live_checks.sql.
   Safe to run again. */

-- pg_net: HTTP requests from SQL. The check is so npm test's stand-in (supabase/tests/local) is used
-- as is; on the live project this creates the extension if the dashboard hasn't already.
do $$
begin
  if not exists (select 1 from pg_namespace where nspname = 'net') then
    create extension pg_net;
  end if;
end $$;

-- Clients must never reach pg_net: it would let anyone make our server send requests anywhere.
-- Supabase's admin role lets everyone use the net schema and run net.http_post, and our postgres
-- role can't take that back (only the role that gave a grant can revoke it). What keeps clients out:
-- 1. The API only exposes the public and graphql_public schemas. NEVER add net to
--    Dashboard -> Project Settings -> Data API -> Exposed schemas.
-- 2. No function clients can run in those schemas calls pg_net or send_push()
--    (push_live_checks.sql check 4 and push_checks.sql check 39 look for one).

create table if not exists public.push_in_flight (
  request_id bigint primary key,      -- pg_net's id for the HTTP request
  purpose text not null check (purpose in ('send', 'receipts')),
  -- send: the tokens, in message order (Expo's tickets come back in the same order).
  -- receipts: the ticket ids asked about.
  items text[] not null,
  created_at timestamptz not null default now()
);

create table if not exists public.push_receipts (
  ticket_id text primary key,
  -- Signing out or deleting the account deletes the token, and its waiting receipts with it.
  token text not null references public.push_tokens(token) on delete cascade,
  sent_at timestamptz not null default now(),
  asked_at timestamptz                -- when we asked Expo for it; null = not yet
);

/* Join cooldown (#54): without it, someone could join, leave and rejoin over and over and send the
   requester a "joined" push every time. So each joiner gets at most one "joined" push per request
   per minute; a different joiner is never muted by someone else's cooldown.
   To recognise a rejoin, the row has to outlive the join itself (leaving deletes the joiners row),
   but never the request: it's deleted with the request (expiry, cancel, the requester deleting
   their account) or with the joiner's account. That's the one thing kept after someone leaves
   (docs/adr/0001, note of 2026-11-29). */
create table if not exists public.join_push_cooldowns (
  request_id uuid not null references public.requests(id) on delete cascade,
  member uuid not null references public.profiles(id) on delete cascade,
  last_pushed_at timestamptz not null default now(),
  primary key (request_id, member)
);

alter table public.push_in_flight enable row level security;
alter table public.push_receipts enable row level security;
alter table public.join_push_cooldowns enable row level security;
-- No policies and no grants: only the database itself (postgres) uses these.
revoke all on public.push_in_flight from anon, authenticated;
revoke all on public.push_receipts from anon, authenticated;
revoke all on public.join_push_cooldowns from anon, authenticated;


/* Sends one kind of push to every phone of the given users. Expo takes at most 100 messages per
   request, so it's split into batches. Users with no phones are simply skipped.
   Not security definer: only push_on_join() and future triggers (running as the owner) call it,
   and clients can't execute it (revoked below). Raises on an unknown kind; callers catch that. */
create or replace function public.send_push(recipients uuid[], kind text)
returns void
language plpgsql
set search_path = ''
as $$
declare
  msg_title text;
  msg_body text;
  batch text[];
  http_id bigint;
begin
  -- The copy for each kind (#45). No room, time or gender (docs/adr/0003).
  -- A new kind also needs adding to src/lib/pushRouting.ts if tapping it should open the user's request.
  case kind
    when 'joined' then
      msg_title := 'A Saffbuddy joined your request';
      msg_body := 'May Allah accept your prayer and multiply the reward!';
    else
      raise exception 'unknown push kind' using errcode = '22023';
  end case;

  for batch in
    select array_agg(token order by token)
    from (
      select token, (row_number() over (order by token) - 1) / 100 as chunk
      from public.push_tokens
      where owner = any (recipients)
    ) t
    group by chunk
    order by chunk
  loop
    http_id := net.http_post(
      url := 'https://exp.host/--/api/v2/push/send',
      body := (
        select jsonb_agg(jsonb_build_object(
                 'to', tok, 'title', msg_title, 'body', msg_body, 'sound', 'default',
                 'data', jsonb_build_object('kind', kind)) order by n)
        from unnest(batch) with ordinality as u(tok, n)
      ),
      headers := '{"Content-Type": "application/json", "Accept": "application/json"}'::jsonb
    );
    insert into public.push_in_flight (request_id, purpose, items) values (http_id, 'send', batch);
  end loop;
end;
$$;

revoke execute on function public.send_push(uuid[], text) from public, anon, authenticated;


/* "Someone joined": to the request's requester only. Not the joiner (they can't be the requester:
   one_role_on_join in joins.sql), nobody else, and never a requester whose gender isn't the
   request's (the join policy already makes that impossible; this keeps it true regardless).

   security definer: the joiner can't read the requester (requests.requester isn't granted) or
   their tokens (RLS), and can't execute send_push(); the function's owner can. It only ever
   sends the fixed "joined" push for the row just inserted, so the joiner controls nothing else.

   A rejoin within a minute of this joiner's last "joined" push for this request sends nothing
   (join_push_cooldowns above).

   Any error while queueing is caught here, so the join goes ahead without a push. The warning
   names only the error code: the message could include a token. */
create or replace function public.push_on_join()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  recipients uuid[];
  due boolean;
begin
  begin
    recipients := array(
      select r.requester
      from public.requests r
      join public.profiles p on p.id = r.requester and p.gender = r.gender
      where r.id = new.request_id and r.requester <> new.member
    );
    if cardinality(recipients) = 0 then
      return null;
    end if;

    -- One statement both checks and claims the cooldown: a first join inserts the row, a rejoin
    -- updates it only if the last push was at least a minute ago. Muted = no row returned, due
    -- stays null. Being one statement, two joins at once can't both get through.
    insert into public.join_push_cooldowns as c (request_id, member)
    values (new.request_id, new.member)
    on conflict (request_id, member) do update set last_pushed_at = now()
      where c.last_pushed_at <= now() - interval '1 minute'
    returning true into due;

    -- If send_push fails, the exception below undoes the cooldown update too, so a push that
    -- never went out doesn't mute the next join.
    if due then
      perform public.send_push(recipients, 'joined');
    end if;
  exception when others then
    raise warning 'joined push not sent (%)', sqlstate;
  end;
  return null; -- after trigger: the return value is ignored
end;
$$;

revoke execute on function public.push_on_join() from public, anon, authenticated;

drop trigger if exists push_on_join on public.joiners;
create trigger push_on_join
after insert on public.joiners
for each row execute function public.push_on_join();


/* Reads Expo's answers and removes dead phones (see the top of this file). Run by pg_cron every
   minute, as postgres. Best effort: a push Expo refused (an error status, a timeout) isn't retried.
   skip locked: if a run is slow and the next one starts, they don't handle the same answer twice. */
create or replace function public.process_push_responses()
returns void
language plpgsql
set search_path = ''
as $$
declare
  f public.push_in_flight%rowtype;
  answer record;
  ticket record;
  batch text[];
  http_id bigint;
begin
  for f in select * from public.push_in_flight order by request_id for update skip locked loop
    select status_code, content into answer from net._http_response where id = f.request_id;
    if not found then
      -- No answer yet. After an hour it's not coming (pg_net gave up): stop waiting.
      if f.created_at < now() - interval '1 hour' then
        delete from public.push_in_flight where request_id = f.request_id;
      end if;
      continue;
    end if;

    if answer.status_code = 200 then
      -- A malformed answer must not stop the other answers being handled.
      begin
        if f.purpose = 'send' then
          for ticket in
            select t.value, t.n from jsonb_array_elements(answer.content::jsonb -> 'data') with ordinality as t(value, n)
          loop
            if ticket.value ->> 'status' = 'ok' then
              -- Only if the phone is still registered: it may have signed out since.
              insert into public.push_receipts (ticket_id, token)
              select ticket.value ->> 'id', pt.token
              from public.push_tokens pt
              where pt.token = f.items[ticket.n::int] and ticket.value ->> 'id' is not null
              on conflict (ticket_id) do nothing;
            elsif ticket.value #>> '{details,error}' = 'DeviceNotRegistered' then
              delete from public.push_tokens where token = f.items[ticket.n::int];
            end if;
          end loop;
        else
          delete from public.push_tokens
          where token in (
            select pr.token
            from jsonb_each(answer.content::jsonb -> 'data') as r(ticket_id, receipt)
            join public.push_receipts pr on pr.ticket_id = r.ticket_id
            where r.receipt #>> '{details,error}' = 'DeviceNotRegistered'
          );
          -- Asked once. Missing from the answer = not ready or expired; either way, done with it.
          delete from public.push_receipts where ticket_id = any (f.items);
        end if;
      exception when others then
        raise warning 'push answer not processed (%)', sqlstate;
      end;
    end if;

    delete from public.push_in_flight where request_id = f.request_id;
    -- Expo's answer can quote a token (in error messages), so don't leave it in pg_net's table
    -- for 6 hours. If this isn't allowed, pg_net's own clean-up still removes it later.
    begin
      delete from net._http_response where id = f.request_id;
    exception when insufficient_privilege then
      null;
    end;
  end loop;

  -- Expo keeps receipts for about a day; anything older can never be checked.
  delete from public.push_receipts where sent_at < now() - interval '1 day';

  -- Ask for receipts at least 15 minutes old (Expo's advice), up to 1000 ids per request.
  for batch in
    select array_agg(ticket_id order by ticket_id)
    from (
      select ticket_id, (row_number() over (order by ticket_id) - 1) / 1000 as chunk
      from public.push_receipts
      where asked_at is null and sent_at <= now() - interval '15 minutes'
    ) t
    group by chunk
    order by chunk
  loop
    http_id := net.http_post(
      url := 'https://exp.host/--/api/v2/push/getReceipts',
      body := jsonb_build_object('ids', to_jsonb(batch)),
      headers := '{"Content-Type": "application/json", "Accept": "application/json"}'::jsonb
    );
    insert into public.push_in_flight (request_id, purpose, items) values (http_id, 'receipts', batch);
    update public.push_receipts set asked_at = now() where ticket_id = any (batch);
  end loop;
end;
$$;

revoke execute on function public.process_push_responses() from public, anon, authenticated;

-- Same name = the same job: running this file again updates it instead of adding a second one.
select cron.schedule(
  'process-push-responses',
  '* * * * *',  -- every minute
  $$select public.process_push_responses()$$
);
