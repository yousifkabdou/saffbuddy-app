/* Push tokens: which phones the server may send a user's notifications to (#47).

   One row per phone. The token is Expo's address for one app install on one phone, so it is the
   primary key: a phone belongs to one account at a time, while a user can have several phones.
   Nothing here says where or when anyone prays (docs/adr/0001); registered_at is only used to
   drop a user's oldest phone when they go over the cap below.

   Who can do what:
   - Read and delete: only your own rows (RLS). The app deletes this phone's row on sign-out.
   - Add: only through register_push_token() below, which always saves the row for the caller.
     There's no insert or update grant, so a client can't save a token under someone else.
   - anon: nothing.
   - Account deletion: rows go with the profile (on delete cascade).
   Safe to run more than once. */
create table if not exists public.push_tokens (
  token text primary key,
  owner uuid not null references public.profiles(id) on delete cascade,
  registered_at timestamptz not null default now(),
  -- Only things shaped like an Expo push token, with a length cap, so the table can't be used
  -- to store arbitrary text. The part in brackets is Expo's, so any non-bracket characters are allowed.
  constraint push_token_shape check (
    char_length(token) <= 200 and token ~ '^Expo(nent)?PushToken\[[^][[:space:]]+\]$'
  )
);

-- Finds a user's tokens quickly (sending to them, the cap below).
create index if not exists push_tokens_owner_idx on public.push_tokens (owner);

alter table public.push_tokens enable row level security;

-- Supabase grants everything on new tables by default: revoke first, then grant only what's needed.
revoke all on public.push_tokens from anon, authenticated;
grant select, delete on public.push_tokens to authenticated;

drop policy if exists "users read only their own push tokens" on public.push_tokens;
create policy "users read only their own push tokens"
on public.push_tokens
for select
to authenticated
using (owner = auth.uid());

drop policy if exists "users delete only their own push tokens" on public.push_tokens;
create policy "users delete only their own push tokens"
on public.push_tokens
for delete
to authenticated
using (owner = auth.uid());

/* Saves this phone's token for the signed-in user. Called on every launch, since tokens can change.

   If another account already has this token, it moves to the caller: the phone now belongs to
   whoever signed in on it last. That covers a sign-out that couldn't delete the old row
   (offline); without the move, the old account's pushes would keep arriving on this phone.

   Why security definer: moving the row means touching another user's row, which RLS hides.
   It's safe because it only ever writes auth.uid() (from the signed login token) as the owner.
   Accepted risk: someone who knew another user's token could take over that phone's pushes.
   Tokens are never readable by other users, and pushes carry no room, time or gender (ADR 0003).

   Each user keeps at most 10 phones; registering an 11th drops their oldest. This stops one
   account filling the table with fake tokens. */
create or replace function public.register_push_token(p_token text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := auth.uid();
begin
  if me is null then
    raise exception 'not signed in' using errcode = '42501';
  end if;

  insert into public.push_tokens (token, owner) values (p_token, me)
  on conflict (token) do update set owner = excluded.owner, registered_at = now();

  delete from public.push_tokens
  where owner = me
    and token not in (
      select token from public.push_tokens
      where owner = me
      order by registered_at desc, token
      limit 10
    );
end;
$$;

-- New functions are executable by everyone (public) by default. Only signed-in users may.
revoke execute on function public.register_push_token(text) from public, anon;
grant execute on function public.register_push_token(text) to authenticated;
