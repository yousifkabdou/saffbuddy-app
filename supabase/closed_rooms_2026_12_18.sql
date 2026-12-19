/* Closed rooms (#68), 2026-12-18. Run ONCE on the live project in the SQL Editor, as a whole.
   Safe to run again: it drops and re-creates the policy and replaces the function.
   Same SQL as in joiners.sql (sqlDrift.test.ts checks they match).

   What changes for who can see or write what:
   - Nobody can post a new request in a room whose is_open is false, whether through
     post_request() or a direct insert (the requests insert policy refuses it).
   - post_request() refuses a closed room first, with its own error SB423, so the app can say
     "This room is closed right now". It runs as the caller, so it only sees rooms the caller
     can already see: it tells nobody anything about the other gender's rooms.
   - Requests already in a room when it closes are untouched: they can still be seen, joined
     and left, and they expire as usual. Nothing else changes.

   Close a room:  update public.rooms set is_open = false where building = '...' and room_num = '...';
   Afterwards: run supabase/tests/closed_rooms_checks.sql in the SQL Editor (it ends in rollback).

   Re-running hardening_2026_11_23.sql would put back the old post_request() (a closed room would
   then get the general "Couldn't post" message; the policy still refuses it). Run this file again
   after it if that ever happens. */

begin;

drop policy if exists "only insert as self, start time 5 to 45 mins ahead" on public.requests;
create policy "only insert as self, start time 5 to 45 mins ahead"
on public.requests
for insert
to authenticated
with check (gender = (select gender from public.profiles where id = auth.uid())
and (start_time between now() + interval '4 minutes' and now() + interval '46 minutes') -- app offers 5-45 min; 1 min slack each side for request delay
and requester = auth.uid()
and (gender = (select gender from public.rooms where id = requests.room_id) or exists (select gender from public.rooms where id = requests.room_id and gender is null))
and exists (select 1 from public.rooms where id = requests.room_id and is_open) -- #68: no new requests in a closed room
and (public.check_for_member_request() is null)
);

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
  -- #68: a clear error for a closed room. The insert policy refuses it anyway; this only names why.
  if exists (select 1 from public.rooms r where r.id = room and not r.is_open) then
    raise exception 'This room is closed' using errcode = 'SB423';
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

commit;
