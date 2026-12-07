# Keep aggregate congregation counts despite storing no prayer history

SaffBuddy stores no location or prayer history: requests are deleted when they expire or are cancelled. We still need usage metrics, so when a request expires with at least one joiner we add to a per-room, per-day tally (number of congregations and number of people) before deleting it. The tally holds no user IDs, no request IDs and no times of day, so no individual can be traced from it. Day-level granularity is deliberate: finer buckets (e.g. "Thompson, 1:42pm, 2 people") could identify someone.

## Consequences

- The counts measure commitments, not attendance: a joiner who never showed up is still counted.
- Cancelled requests are never counted.

Note (2026-11-23): live updates (supabase/live_updates.sql) also leave rows in `realtime.messages`: one per ping, holding only the gender channel and a timestamp (no account, room or request). Supabase deletes them after a few days. They can't identify anyone, but they are a per-gender record of when requests changed, so the privacy policy lists them.

Note (2026-11-29): to stop join/leave loops flooding a requester with "joined" pushes, the server remembers who joined a request and when their last "joined" push went out, even after they leave, until the request itself is deleted (expiry, cancel or account deletion). Clients can never read it, and it never outlives the request, so no history is kept past the request's end. Since #49 the same row also decides whether that joiner's leave is announced (only if their join was), so join/leave loops can't flood with "left" pushes either; nothing more is stored.

Note (2026-11-30): server pushes (supabase/pushes.sql) keep two short-lived records, neither with a room or time of prayer:
- `join_push_cooldowns`: which joiner was last announced in which request, and when. It outlives a leave so a rejoin within a minute isn't announced again, but is deleted with the request (expiry, cancel, account deletion) or the joiner's account. While the request exists, the same fact is already in `joiners`.
- `push_receipts`: the push token and Expo's delivery id for each push sent, so tokens of phones that no longer have the app can be removed. Deleted once checked (about 15 minutes), and after a day at most. Since a token belongs to an account, a receipt briefly shows that the account was sent some push at that time, but not which kind or about what.
Both are listed in the privacy policy.

Note (2026-12-06): to stop post/cancel loops flooding everyone of a gender with "new request" pushes (#67), a user can post at most one request every 2 minutes. The server keeps one row per user who posted in the last 2 minutes (`post_cooldowns`), holding only when they can post again: no room or request. A job deletes it once that time has passed (every minute), and account deletion deletes it. Clients can't read or write it. Listed in the privacy policy. (A first version refused Cancel for 2 minutes instead, storing the posting time on the request. It ran on the live database briefly and was undone by undo_cancel_cooldown_2026_12_06.sql, which also deleted those posting times.)
