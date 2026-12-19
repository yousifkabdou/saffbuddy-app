/* In-app account deletion (required by the App Store).

   First leaves the user's request the way Leave does (leave_request_as in joiners.sql), so a
   request others joined is handed over to its earliest joiner instead of being deleted for
   everyone, and the others get the same "left" / "now yours" pushes as for a leave. This ignores the join cutoff: mid-prayer, handing over keeps the congregation (and
   its tally count) where the cascade would delete it. Then it deletes the caller's own
   auth.users row. Everything else goes with it through the "on delete cascade" foreign keys:
     auth.users -> profiles -> requests (their own request, if nobody joined: already cancelled above)
                            -> joiners (their own join: already removed above)
                            -> push_tokens (every phone they registered, push_tokens.sql)
                            -> notification_settings (their switches, notification_settings.sql)
   congregation_tally has no link to users, so the anonymous counts are untouched (docs/adr/0001).

   Why security definer: users have no rights on auth.users, so the function runs with its
   owner's rights. It is safe because it takes no arguments: the only row it can delete is
   auth.uid(), which comes from the caller's signed login token and can't be faked.

   Accepted limitation: nothing remembers a deleted account (keeping the email would be stored
   identity data), so someone can delete their account, sign up again with the same email, and
   choose a different gender. Gender separation still holds for every account that exists. */
create or replace function public.delete_my_account()
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform public.leave_request_as(auth.uid(), false);
  delete from auth.users where id = auth.uid();
end;
$$;

-- Postgres lets everyone (public) execute new functions by default. Only signed-in users may.
revoke execute on function public.delete_my_account() from public, anon;
grant execute on function public.delete_my_account() to authenticated;
