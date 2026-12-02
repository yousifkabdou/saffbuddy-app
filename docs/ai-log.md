# AI log

Times Claude's code or review was wrong, and how it was caught.

- **2026-11-15:** Claude's review called the `joiners` RLS complete, with Leave covered by the delete policy, but missed that a delete can only reach rows the user can `select`, and `joiners` had no select policy.
  Caught by the phone test: Leave silently deleted 0 rows. Fixed with a select policy limited to the user's own row.
- **2026-11-18:** Claude's Done button (#6) deleted the request, so a finished congregation would never reach the tally from ADR 0001, and a joiner tapping Done lowered the headcount.
  Caught while building the #8 expiry job, before release. Fixed by making Done hide the request on the phone only and letting the server delete and count it.
- **2026-11-20:** Claude's TAP_WINS_MS guard (500ms) was tuned to Apple's default marker. After the switch to a custom marker view, the stray selection arrived at ~492ms and sometimes slipped past, opening the wrong room's panel.
  Caught by the phone test; timestamped logs in onPress/onSelect showed the gap. Fixed by widening the window to 1000ms.
- **2026-11-21:** Claude's recenter button relied on `onRegionChange`'s `isGesture` to stop following the user, but `isGesture` is Google Maps only. On Apple Maps following never turned off: every drag snapped back to the user and the button did nothing.
  Caught by the phone test; confirmed in the react-native-maps docs. Fixed by following only until the recenter move finishes.
- **2026-11-22:** Claude's fix for the zoomed-out marker highlight jumping to a neighbour (delay untapped selections 200ms so a tap can cancel them) was built on an unconfirmed theory of the event order, without timing logs first.
  Caught by the phone test: the highlight still jumps sometimes. Not fixed yet; next step is logging the real onPress/onSelect order.
- **2026-11-23:** Claude's first "phone in another time zone" prayer tests set `process.env.TZ` inside the test file, which does nothing in Jest (each file gets its own copy of `process.env`), so they passed with or without the fix.
  Caught by a mutation check (putting the old code back and seeing the tests still pass). Fixed by rerunning the tests in a separate process per zone, each asserting the zone it runs in.
- **2026-11-23:** Claude's auto-retry change passed the banner's tap event into `retryLoads(auto)`, which would have silenced the "Still offline" message for every tap.
  Caught by Claude's own review before commit. Fixed with `onPress={() => retryLoads()}`.
- **2026-11-24:** The timing logs showed the 2026-11-22 theory was wrong: the tap came first, and the "jump" was a stray Apple selection of a neighbour ~500ms later, which react-native-maps lifts to zIndex +999, above the open room's zIndex 1. They also showed Claude's "already open" check read `selectedRoom`, still stale 2ms after the tap, so the panel reopened and reset.
  Caught by dev-only event logs on the phone plus reading react-native-maps' AIRMapMarker.m. Fixed by giving the open room a zIndex above that boost (10,000), a fixed resting zIndex per marker, and comparing against the tapped room id.
- **2026-11-24:** Claude's Report a problem email template used bare `\n` line breaks in the mailto body, so the mail app showed the whole template on one line. The mailto standard (RFC 6068) requires CRLF (`%0D%0A`).
  Caught by the user's phone test. Fixed by using `\r\n` and a test that fails on any bare `%0A`.
- **2026-11-24:** Claude's first unchecked-Supabase-error lint rule used `:has(> ObjectPattern > Property[key.name='error'])`, which this esquery version silently never matches, so it flagged every database call, even ones that did check `error`.
  Caught by the rule's own tests (the "allows destructuring error" case failed). Fixed by making the braces the subject, so only a one-step `:has(> Property)` is needed.
- **2026-11-25:** Claude's `is_osu_email` used `like '%@osu.edu'`, which only checks the ending, so `x@evil.com@osu.edu` passed the sign-up check.
  Caught by the overnight edge-case SQL test O31. Fixed with an anchored regex `^[^@\s]+@osu\.edu$`, the same rule the app already used.
- **2026-11-27:** Claude's welcome-screen change routed setup's successful save to Welcome but kept `setSaving(false)` in `finally`, so the Save button re-enabled while the screen animated away; a quick second tap got "already exists" and replaced Welcome with the map.
  Caught by the /code-review standards sub-agent. Fixed by keeping the button disabled once setup navigates away, the same pattern login.tsx uses.
- **2026-11-28:** Claude's first handover SQL checks ran an action and checked its result in the same statement (e.g. `leave_request() || '/' || request_of(...)`). A statement only sees data as it was when it started, so the state half could never see the change, and a negative "nothing changed" check would always pass.
  Caught by the new checks failing on the first run (S5, S8, D5, D6), and by spotting one negative check (B10) that couldn't fail. Fixed by splitting every action and its check into separate statements, with a note at the top of the file; mutation runs then showed the checks catch 5 deliberate bugs.
- **2026-11-29:** Claude's push-token sign-out didn't wait for a token sync already in flight, so the sync could save the token again right after sign-out deleted it, leaving the signed-out account's pushes going to the phone. It also stored a changed token before deleting the old row, so a failed delete lost track of the old row for good.
  Caught by the /code-review spec and standards sub-agents. Fixed by having sign-out wait for the running sync, and storing the new token only after the old row is gone.
- **2026-11-29:** Claude's first fix for that race made the sync's own "remove" path wait for the running sync, which is itself, so it would have hung forever when permission was refused.
  Caught by Claude rereading the fix before running it. Fixed by splitting a public remove (waits) from the internal delete (doesn't).
- **2026-11-29:** Claude's #47 phone test 7 expected no token row after deleting the app, reinstalling and tapping Don't Allow. Deleting the app also deletes the phone's stored copy of the token, so the app couldn't know which server row to remove; the row from before the reinstall stayed.
  Caught by the user's phone test. No code change: the row is the same user's own phone and iOS shows nothing without permission. If the token changed, #48's removal of tokens Expo reports as unregistered cleans it up. The test plan was wrong, not the access rules.
- **2026-11-29:** Claude's #48 tap handler used `getLastNotificationResponseAsync()`, which SDK 58 marks deprecated, and focusing the user's room from a push landed on a collapsed section if they had collapsed it.
  Caught by the /code-review spec sub-agent. Fixed by switching to `getLastNotificationResponse()` and opening the section when focusing it.
- **2026-11-29:** Claude's #48 "joined" push had no limit, so a same-gender user could join, leave and rejoin to spam a requester with pushes; its comment claimed the joiner "controls nothing else".
  Caught by the /code-review standards sub-agent. Split into its own ticket (a per-request cooldown) at the user's decision.
- **2026-11-29:** Claude's draft for the join-spam ticket put the "joined" push cooldown on the request, which would also mute a different user joining within the minute.
  Caught by the user walking through an example (A requests, B joins/leaves twice, C joins). Changed to a per-joiner cooldown, kept only until the request is deleted, with ADR 0001 and the privacy policy updated to say so.
- **2026-11-29:** Claude's #48 `pushes.sql` revoked client access to pg_net's `net` schema, but on Supabase those grants come from `supabase_admin`, and the SQL Editor's `postgres` role can't revoke another role's grants, so it silently did nothing. The local test passed because its stand-in database didn't copy who gave the grant.
  Caught by `push_live_checks.sql` check 4 on the live project. Confirmed with the grant list and an API call showing `net` isn't exposed (only `public` and `graphql_public`), so clients still can't call pg_net.
- **2026-11-29:** Claude's #54 phone-test SQL gave fake user F the first name "F", which the `first_name_valid` check rejects (names must be 2-20 letters).
  Caught by the database when the user ran the setup step in the SQL Editor; the name was changed to "Fakeuser". The constraint did its job, so no code change.
- **2026-11-29:** Claude's #49 leave mute (a leave is announced only if its join was) means that if a muted rejoiner is the last to leave, the one person left never gets "Everyone else left". Its comment also said the mute applied only to cooldown-muted joins, when a failed join push mutes the leave too.
  Caught by the /code-review spec sub-agent. Comment corrected and the gap documented in pushes.sql; whether to close it was left to the user, since "never mute the last leave" would reopen join/leave spam on a lone requester.
- **2026-11-29:** Claude's first #49 SQL checks never tested that leave and handover pushes skip a member of the other gender, so dropping the gender filter in the member lookup would have passed.
  Caught by Claude's mutation run (10 deliberate bugs, one missed). Fixed with checks 55-60, which put a Woman in a Men's request as admin.
- **2026-11-29:** Claude's #50 start reminder used one fixed notification id for every request. Tap handling skips a tap whose id it just handled, so while the app stayed open, the next request's reminder couldn't be tapped. Claude also cleared reminders only on the Sign Out button, so a session that ended by token expiry kept a reminder naming the room.
  Caught by the /code-review sub-agents (spec and standards) before commit. Fixed with one id per request (old ones cancelled by prefix) and clearing in the tabs layout's SIGNED_OUT listener.
- **2026-11-29:** Claude's #51 applied an "All notifications" change from another phone only to prayer reminders, so a pending start reminder still fired. The settings screen also hid the phone-only reminder switches whenever the account's switches couldn't load (offline), and a sign-out during a settings load could write the old account's master switch back for the next user.
  Caught by the /code-review sub-agents (spec and standards) before commit. Fixed by applying both reminder kinds on every app open, always showing the reminder switches, and only saving the master copy if the same user is still signed in.
- **2026-11-30:** After building #51, Claude told the user the new screen needed a native build because "the typed route changed". Typed routes only affect TypeScript checking, and #51 adds no native modules, so it ships with an EAS Update like any JS-only change.
  Caught by the user questioning why a build was needed. Corrected before any build was made.
- **2026-11-30:** Claude's handover migration (#46) took direct deletes away, but left hardening_2026_11_23.sql granting them, with only a comment warning not to re-run it; a re-run would also have let joiners set their own join time. Claude's leave flow also showed a handover as a plain cancel when someone joined just before the requester tapped Cancel, and pushes.sql cited an ADR 0001 note that was never written.
  Caught by a /code-review of the whole #45 spec. Fixed by matching the old migration's grants to the schema (with a test that every migration's grants appear in the schema files), a "handed over to them" message, and the missing ADR note.
- **2026-12-01:** Claude's "How SaffBuddy works" menu item (#66) made the welcome screen's Done call router.back() whenever ?from=menu was set, so opening that link cold (nothing underneath in the stack) left Done doing nothing.
  Caught by the overnight bug-sweep reviewer for auth. Fixed by going back only when canGoBack(), and to the map otherwise.
