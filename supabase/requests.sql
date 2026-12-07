create table requests(
  id uuid primary key default gen_random_uuid(),
  room_id uuid not null references rooms(id) on delete cascade,
  requester uuid not null references profiles(id) on delete cascade unique,
  gender text not null check (gender in ('Men' , 'Women')),
  start_time timestamptz  not null,
  -- When it was posted (#67). Only used to refuse a Cancel in the first 2 minutes (see
  -- leave_request_as in joins.sql); deleted with the request like everything else here.
  -- Not in the select grant below, and set_posted_at() overwrites whatever a client sends.
  posted_at timestamptz not null default now()
);

alter table requests enable row level security;

/* Revoke first: Supabase's default privileges give anon and authenticated every privilege
   on new tables, and a table-wide select would cover every column, including requester.
   requester is left out of the select grant on purpose: no one can read who posted
   (a user id is a stable pseudonym that would reveal someone's prayer pattern). */
revoke all on requests from anon, authenticated;
-- No delete: Cancel goes through leave_request() in joins.sql, which hands the request over
-- instead when others have joined (2026-11-28). A direct delete would skip that.
grant insert on requests to authenticated;
grant select (id, room_id, start_time, gender) on requests to authenticated;

/* The insert policy is in joins.sql: it calls check_for_member_request(), which needs the
   joiners table, and joiners needs this table. Run the files in the order the README lists. */

/* The insert grant covers every column, so a client could send an old posted_at to skip the
   Cancel cooldown. This sets it to the server's time on every insert, whatever was sent. */
create or replace function public.set_posted_at()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.posted_at := now();
  return new;
end;
$$;

revoke execute on function public.set_posted_at() from public, anon, authenticated;

drop trigger if exists set_posted_at on public.requests;
create trigger set_posted_at
before insert on public.requests
for each row execute function public.set_posted_at();

create policy "read same gender as user"
on requests
for select
to authenticated
using (gender = (select gender from profiles where id = auth.uid()));

/* Cancelling and leaving: leave_request() in joins.sql (it needs the joiners table). Like
   joining, it's refused after the join cutoff (start + 2 min): the prayer is happening, and
   deleting it then would keep it out of the tally (docs/adr/0001), so the app offers Done instead. */

/* No update: to change a request, cancel it and post a new one */

/* Expiry: a pg_cron job (supabase/expiry.sql) deletes requests 10 minutes
   after their start time and adds them to the per-room daily tally
   (docs/adr/0001), so no request history is kept. */

/* Returns the caller's own request id (or null), so the app can mark it "Yours"
   without being able to read anyone's requester column */
create or replace function public.my_request_id()
returns uuid
language sql
security definer
set search_path = ''
as $$
  select id from public.requests where requester = auth.uid()
$$;

revoke execute on function public.my_request_id() from public, anon;
grant execute on function public.my_request_id() to authenticated;
