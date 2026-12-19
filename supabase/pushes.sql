/* Server pushes (#48). The database decides who gets a push; pg_net hands it to Expo's push
   service, which passes it on to Apple (APNs). Kinds: "joined" (#48), and "new_request", "left" and
   "now_yours" (#49), the last two with an "_alone" variant. All go through send_push().
   Who gets each one is in push_on_join, push_on_request, push_on_leave and push_on_handover below;
   leaves and handovers are sent from leave_request_as() in joiners.sql, the one way out of a request.

   Why pg_net and not an Edge Function: everything stays in SQL, so who gets what is tested by
   npm test (supabase/tests/push_checks.sql, with pg_net stubbed), and there's no extra service
   to deploy or secret to keep. Expo's API needs no key unless "enhanced push security" is on.

   pg_net queues each HTTP request and sends it only after the transaction commits:
   - a join that's rolled back sends nothing
   - the join never waits for Expo, and a failure to queue is caught (push_on_join), so a push
     problem can never block or undo a join.

   What a push contains (docs/adr/0003): only title, body, a kind for the app's tap routing, and
   the default sound. Never a request id, room id, gender or user id. Only "new_request" names a
   room and start time, in its text (decided 2026-12-03); every other kind names neither.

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
   Safe to run again. For #49, run it again, then request_pushes_2026_11_29.sql. */
-- (2026-12-03: run this whole file again for the room and time in "new_request", then push_live_checks.sql.)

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
   (docs/adr/0001, note of 2026-11-30). */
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
   request, so it's split into batches. Users with no phones are simply skipped, and so are users
   who turned this kind off on the Notifications screen (notification_settings.sql, #51).
   The switches are applied here, the one place every push goes through, rather than in each
   trigger: the triggers still decide who *could* be told (push_on_join's flood cooldown relies on
   that), and a new kind can't forget the switches, because it has to be added to the case below.
   Not security definer: only push_on_join() and future triggers (running as the owner) call it,
   and clients can't execute it (revoked below). Raises on an unknown kind; callers catch that.

   req: the request a "new_request" push is about, so its text can name the room and start time.
   Only the text: the id itself is never sent. Other kinds ignore it.

   The old two-argument version is dropped first: left next to this one, a two-argument call would
   match both and fail as ambiguous, and every push would silently stop. */
drop function if exists public.send_push(uuid[], text);

create or replace function public.send_push(recipients uuid[], kind text, req uuid default null)
returns void
language plpgsql
set search_path = ''
as $$
declare
  msg_title text;
  msg_body text;
  room_label text;
  start_label text;
  -- Which switch stops this kind: 'new_request', 'joined', 'someone_left', or 'master' for
  -- "now yours", which only the "All notifications" switch stops (see notification_settings.sql).
  switch text;
  batch text[];
  http_id bigint;
begin
  -- The copy for each kind (#45). Never gender; only "new_request" names a room and time (docs/adr/0003).
  -- A new kind also needs adding to src/lib/pushRouting.ts if tapping it should open the user's request.
  case kind
    when 'joined' then
      msg_title := 'A SaffBuddy joined!';
      msg_body := 'May Allah accept your prayer and multiply the reward!';
      switch := 'joined';
    when 'new_request' then
      -- "Thompson Library 057" and "1:45 PM". The time is campus (Columbus) time, like the app
      -- shows it: the database's own clock is UTC, so the zone has to be named. FM drops the
      -- leading zero ("1:45", not "01:45").
      select ro.building || ' ' || ro.room_num,
             to_char(rq.start_time at time zone 'America/New_York', 'FMHH12:MI AM')
        into room_label, start_label
        from public.requests rq
        join public.rooms ro on ro.id = rq.room_id
       where rq.id = req;
      if room_label is null or start_label is null then
        -- No request to describe: send nothing rather than a push with a blank room.
        raise exception 'new_request push needs its request' using errcode = '22023';
      end if;
      msg_title := 'SaffBuddy request at ' || room_label;
      msg_body := 'Starts at ' || start_label || '. Join and multiply your reward!';
      switch := 'new_request';
    when 'left' then
      msg_title := 'Someone left your request';
      msg_body := 'Stay with your SaffBuddies to multiply your reward!';
      switch := 'someone_left';
    when 'left_alone' then
      msg_title := 'Everyone else left your request';
      msg_body := 'InshaAllah others join.';
      switch := 'someone_left';
    when 'now_yours' then
      msg_title := 'This request is now yours';
      msg_body := 'The original requester left. Stay with your SaffBuddies to multiply your reward!';
      switch := 'master';
    when 'now_yours_alone' then
      msg_title := 'This request is now yours';
      msg_body := 'The original requester left. InshaAllah others join.';
      switch := 'master';
    else
      raise exception 'unknown push kind' using errcode = '22023';
  end case;

  for batch in
    select array_agg(token order by token)
    from (
      select token, (row_number() over (order by token) - 1) / 100 as chunk
      from public.push_tokens pt
      where pt.owner = any (recipients)
        -- Skip users who switched it off. "not exists ... off" rather than "exists ... on", so a
        -- user without a settings row gets the defaults (everything on) instead of nothing.
        and not exists (
          select 1 from public.notification_settings s
          where s.owner = pt.owner
            and not (s.enabled and case switch
                                     when 'new_request' then s.new_request
                                     when 'joined' then s.joined
                                     when 'someone_left' then s.someone_left
                                     else true -- 'master': only enabled counts
                                   end)
        )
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

revoke execute on function public.send_push(uuid[], text, uuid) from public, anon, authenticated;


/* "Someone joined": to the request's requester only. Not the joiner (they can't be the requester:
   one_role_on_join in joiners.sql), nobody else, and never a requester whose gender isn't the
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


/* "New request" (#49): to every user of the request's gender, except the poster and anyone already
   holding or joined to a request (they can't join another). Users of the other gender never get
   it, so the push can't hint at the other gender's requests.

   security definer: the poster can't read other users' profiles or tokens; the owner can. It only
   ever sends the "new_request" push for the row just inserted. Its text names that row's room and
   start time, both chosen through post_request's fixed rooms and offsets, so the poster can't put
   words of their own in it.
   Errors are caught like push_on_join: posting never fails because of a push. */
create or replace function public.push_on_request()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  begin
    perform public.send_push(array(
      select p.id
      from public.profiles p
      where p.gender = new.gender
        and p.id <> new.requester -- also excluded by the next line (their request exists now); kept to be explicit
        and not exists (select 1 from public.requests r where r.requester = p.id)
        and not exists (select 1 from public.joiners j where j.member = p.id)
    ), 'new_request', new.id);
  exception when others then
    raise warning 'new request push not sent (%)', sqlstate;
  end;
  return null; -- after trigger: the return value is ignored
end;
$$;

revoke execute on function public.push_on_request() from public, anon, authenticated;

drop trigger if exists push_on_request on public.requests;
create trigger push_on_request
after insert on public.requests
for each row execute function public.push_on_request();


/* Everyone in a request: its requester and its joiners, of the request's gender only (the join
   policy already makes any other impossible; this keeps it true regardless). */
create or replace function public.request_member_ids(req uuid)
returns uuid[]
language sql
stable
set search_path = ''
as $$
  select array(
    select p.id
    from public.requests r
    join public.profiles p on p.gender = r.gender
    where r.id = req
      and (p.id = r.requester or exists (select 1 from public.joiners j where j.request_id = r.id and j.member = p.id))
  )
$$;

revoke execute on function public.request_member_ids(uuid) from public, anon, authenticated;


/* "Someone left" (#49): after a joiner leaves (leave_request_as in joiners.sql, which is also how
   account deletion leaves), to everyone still in the request. If only one person is left, they
   get "Everyone else left" instead. Expiry and cascade deletes don't go through leave_request_as,
   so they send nothing.

   A leave is announced only if the join before it was (a join is unannounced when the cooldown
   muted it, or, rarely, when its push failed). Otherwise a join/leave loop would get past the
   join cooldown (#54): the joins would be muted but every leave would still push.
   The cooldown row says when this joiner's last "joined" push for this request went out;
   push_on_join sets it in the join's own transaction, where now() is the same as
   joiners.joined_at. So last_pushed_at >= joined_at means "their latest join was announced".
   Nothing new is stored.

   Known gap: if a muted rejoiner is the last to leave, the one person left isn't told "Everyone
   else left" (they see it when they open the app).

   Not security definer: only leave_request_as (running as the owner) calls it, and clients can't
   execute it. Errors are caught: leaving never fails because of a push. */
create or replace function public.push_on_leave(req uuid, leaver uuid, leaver_joined_at timestamptz)
returns void
language plpgsql
set search_path = ''
as $$
declare
  members uuid[];
begin
  begin
    if not exists (
      select 1 from public.join_push_cooldowns c
      where c.request_id = req and c.member = leaver and c.last_pushed_at >= leaver_joined_at
    ) then
      return;
    end if;
    members := public.request_member_ids(req);
    if cardinality(members) = 1 then
      perform public.send_push(members, 'left_alone');
    elsif cardinality(members) > 1 then
      perform public.send_push(members, 'left');
    end if;
  exception when others then
    raise warning 'left push not sent (%)', sqlstate;
  end;
end;
$$;

revoke execute on function public.push_on_leave(uuid, uuid, timestamptz) from public, anon, authenticated;


/* Handover (#49): the requester left a request with joiners and new_requester now holds it
   (leave_request_as in joiners.sql). The new requester gets "This request is now yours" (the alone
   variant if nobody else is left); every other joiner gets "Someone left", the same push as for
   a joiner leaving, since joiners can't see who the requester was.
   "now yours" ignores the "someone leaves" switch (#51): nobody should miss becoming responsible
   for a request. Only "All notifications" off stops it (send_push). Same rules as push_on_leave otherwise. */
create or replace function public.push_on_handover(req uuid, new_requester uuid)
returns void
language plpgsql
set search_path = ''
as $$
declare
  members uuid[];
  others uuid[];
begin
  begin
    members := public.request_member_ids(req);
    if not new_requester = any (members) then
      return; -- the new requester isn't of the request's gender: send nothing
    end if;
    others := array_remove(members, new_requester);
    if cardinality(others) = 0 then
      perform public.send_push(array[new_requester], 'now_yours_alone');
    else
      perform public.send_push(array[new_requester], 'now_yours');
      perform public.send_push(others, 'left');
    end if;
  exception when others then
    raise warning 'handover push not sent (%)', sqlstate;
  end;
end;
$$;

revoke execute on function public.push_on_handover(uuid, uuid) from public, anon, authenticated;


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
