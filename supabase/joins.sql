create table joiners(

member uuid primary key not null references profiles(id) on delete cascade,
request_id uuid not null references requests(id) on delete cascade,
-- When they joined, so a handover can pick the earliest joiner (leave_request_as below).
-- Set by the database: the insert grant leaves this column out, so a client can't backdate
-- itself to the front of the queue. Deleted with the join row, so it isn't history.
joined_at timestamptz not null default now()
);
 alter table joiners enable row level security;

 -- Revoke first (see requests.sql): Supabase's default privileges would otherwise allow update too.
 -- No delete: leaving goes through leave_request() below (since 2026-11-28, request handover).
 revoke all on joiners from anon, authenticated;
 grant select on joiners to authenticated;
 grant insert (member, request_id) on joiners to authenticated;

create policy "Insert as self, same gender, no existing request "
on joiners
for insert
to authenticated
with check (member = auth.uid()
and my_request_id() is null
and ( select gender from requests where id = request_id ) = ( select gender from profiles where id = auth.uid() )
and (now() - interval '2 minutes' < (select start_time from requests where id = request_id))
);

create policy "users can only read their own rows"
on joiners
for select
to authenticated
using (member = auth.uid());


create or replace function public.request_count()
returns table(request_id uuid, count bigint)
language sql
security definer
set search_path = ''
as $$
select request_id, count(*)
from public.joiners
join public.requests on request_id = id
where requests.gender = (select gender from public.profiles where id = auth.uid())
group by request_id
$$;

grant execute on function public.request_count() to authenticated;
revoke execute on function public.request_count() from anon, public;

/*
returns the member's request id(join id) or null if it doesnt exist
*/
create or replace function public.check_for_member_request()
returns uuid
language sql
security definer
set search_path = ''
as $$
select request_id from public.joiners where member = auth.uid()
$$;

grant execute on function public.check_for_member_request() to authenticated;
revoke execute on function public.check_for_member_request() from anon, public;


/* ---------- Posting a request ----------
   Lives here, not in requests.sql, because it needs check_for_member_request() above. */

create policy "only insert as self, start time 5 to 45 mins ahead"
on requests
for insert
to authenticated
with check (gender = (select gender from profiles where id = auth.uid())
and (start_time between now() + interval '4 minutes' and now() + interval '46 minutes') -- app offers 5-45 min; 1 min slack each side for request delay
and requester = auth.uid()
and (gender = (select gender from rooms where id = requests.room_id) or exists (select gender from rooms where id = requests.room_id and gender is null))
and (public.check_for_member_request() is null)
);

/* The app posts through this, so the start time comes from the server's clock, not the
   phone's (a phone a couple of minutes off would fall outside the policy's window).
   Not security definer on purpose: it runs as the caller, so the insert policy above
   still checks gender, room and everything else. It only fills in the values.
   minutes must be one of START_OFFSETS in src/lib/requestTime.ts. */
create or replace function public.post_request(room uuid, minutes integer)
returns uuid
language plpgsql
set search_path = ''
as $$
declare
  new_id uuid;
begin
  if minutes is null or minutes not in (5, 10, 15, 30, 45) then
    raise exception 'minutes must be 5, 10, 15, 30 or 45' using errcode = '22023';
  end if;
  insert into public.requests (room_id, requester, gender, start_time)
  values (room, auth.uid(), (select gender from public.profiles where id = auth.uid()),
          now() + make_interval(mins => minutes))
  returning id into new_id;
  return new_id;
end;
$$;

revoke execute on function public.post_request(uuid, integer) from public, anon;
grant execute on function public.post_request(uuid, integer) to authenticated;


/* ---------- One role at a time ----------
   The policies say "can't post while joined" and "can't join while holding a request", but each
   only sees rows already committed. Two inserts at the same instant (two phones, or a script)
   would both pass. These triggers take a per-user lock first, so the second insert waits for the
   first to finish, then check again and see it.
   security definer: the check must see the user's row in the other table whatever its policies. */
create or replace function public.one_role_on_request()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform pg_advisory_xact_lock(hashtext('saffbuddy-member:' || new.requester::text));
  if exists (select 1 from public.joiners where member = new.requester) then
    raise exception 'Already joined a request' using errcode = 'check_violation';
  end if;
  return new;
end;
$$;

create or replace function public.one_role_on_join()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform pg_advisory_xact_lock(hashtext('saffbuddy-member:' || new.member::text));
  if exists (select 1 from public.requests where requester = new.member) then
    raise exception 'Already holding a request' using errcode = 'check_violation';
  end if;
  return new;
end;
$$;

revoke execute on function public.one_role_on_request() from public, anon, authenticated;
revoke execute on function public.one_role_on_join() from public, anon, authenticated;

drop trigger if exists one_role_on_request on public.requests;
create trigger one_role_on_request
before insert on public.requests
for each row execute function public.one_role_on_request();

drop trigger if exists one_role_on_join on public.joiners;
create trigger one_role_on_join
before insert on public.joiners
for each row execute function public.one_role_on_join();


/* ---------- Leaving: leave, cancel and handover (2026-11-28) ----------
   Every way out of a request goes through here, so a client can't skip the handover by deleting
   rows itself (clients have no delete grant on requests or joiners).
     requester with joiners -> handover: the earliest joiner becomes requester, their join row goes
     requester alone        -> cancel: the request is deleted
     joiner                 -> leave: their join row is deleted
   Returns 'handed_over', 'cancelled', 'left', 'too_late' (past the join cutoff, nothing changed),
   'too_soon' (a cancel within 2 minutes of posting, nothing changed), or null (not in a request).
   A leave or handover also queues the "left" / "now yours" pushes (push_on_leave and
   push_on_handover in pushes.sql; they never fail the leave). A cancel tells nobody: nobody's left.

   enforce_cutoff: the app's Leave/Cancel refuse after start + 2 min, like the join cutoff. Account
   deletion passes false: the user is going either way, and handing over keeps the congregation
   (and its tally count, docs/adr/0001) instead of the cascade deleting it.
   It also turns on the Cancel cooldown (#67): a cancel (requester alone) is refused until 2 minutes
   after posting. Every new request pushes everyone of that gender, and cancelling is what lets a
   user post again, so without it a post/cancel loop could send those pushes as fast as it runs.
   A handover or a joiner leaving deletes no request, so they're never held back.

   Clients can't call this one (it takes any user id); they call leave_request() below.

   Locks, so a handover can't race with the new requester (the earliest joiner) doing something
   at the same instant:
   - the same per-user lock as the one-role triggers, first for who, then for the new requester.
     While we hold theirs, they can't post or join, so they never end up requester and joiner at once.
   - the request row, for update: a new join waits until we commit, so joiners can only leave meanwhile.
   The new requester's join row is read without a lock and only deleted after taking their lock. If
   they're leaving at that moment, we wait for them to finish, then find their row gone and try the
   next joiner. (Locking the row first, then waiting on their lock, would deadlock with their leave.) */
create or replace function public.leave_request_as(who uuid, enforce_cutoff boolean)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  mine public.requests%rowtype;
  new_requester uuid;
  joined_request uuid;
  joined_start timestamptz;
  joined_time timestamptz;
begin
  if who is null then
    return null;
  end if;
  perform pg_advisory_xact_lock(hashtext('saffbuddy-member:' || who::text));

  select * into mine from public.requests where requester = who for update;
  if found then
    if enforce_cutoff and mine.start_time <= now() - interval '2 minutes' then
      return 'too_late';
    end if;
    loop
      -- Earliest joiner; member breaks a tie so the choice never depends on row order.
      select member into new_requester from public.joiners
      where request_id = mine.id
      order by joined_at, member
      limit 1;
      exit when new_requester is null; -- nobody (left) in it: cancel below
      perform pg_advisory_xact_lock(hashtext('saffbuddy-member:' || new_requester::text));
      delete from public.joiners where member = new_requester and request_id = mine.id;
      if found then
        update public.requests set requester = new_requester where id = mine.id;
        perform public.push_on_handover(mine.id, new_requester); -- supabase/pushes.sql
        return 'handed_over';
      end if;
      -- They left while we waited for their lock: try the next earliest.
    end loop;
    -- Nobody to hand over to, so this is a cancel. posted_at is the original post time, so after a
    -- handover the new holder waits out the rest of the same 2 minutes.
    if enforce_cutoff and mine.posted_at > now() - interval '2 minutes' then
      return 'too_soon';
    end if;
    delete from public.requests where id = mine.id;
    return 'cancelled';
  end if;

  select r.id, r.start_time, j.joined_at into joined_request, joined_start, joined_time
  from public.joiners j join public.requests r on r.id = j.request_id
  where j.member = who
  for update of j;
  if not found then
    return null;
  end if;
  if enforce_cutoff and joined_start <= now() - interval '2 minutes' then
    return 'too_late';
  end if;
  delete from public.joiners where member = who;
  perform public.push_on_leave(joined_request, who, joined_time); -- supabase/pushes.sql
  return 'left';
end;
$$;

revoke execute on function public.leave_request_as(uuid, boolean) from public, anon, authenticated;

/* What the app calls for Leave and Cancel. The user comes from their login token (auth.uid()),
   never from an argument, so nobody can leave on someone else's behalf.
   security definer: it needs to call leave_request_as(), which users can't. */
create or replace function public.leave_request()
returns text
language sql
security definer
set search_path = ''
as $$
  select public.leave_request_as(auth.uid(), true)
$$;

revoke execute on function public.leave_request() from public, anon;
grant execute on function public.leave_request() to authenticated;
