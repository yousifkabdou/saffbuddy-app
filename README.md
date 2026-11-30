# SaffBuddy

**Find someone on campus to pray with.**

SaffBuddy is an iOS app that helps Ohio State students pray in congregation. Pick a campus prayer room on the map, post a request to pray there in 5–45 minutes, and other students can join. Everyone sees how many people are coming before they walk over.

*Saff* (صف) is the Arabic word for the row worshippers stand in.

**Status:** TestFlight beta on iOS · external testing next, then the App Store
**Website:** [saffbuddy.app](https://saffbuddy.app)

<p align="center">
  <img src="docs/screenshots/map.png" width="200" alt="Campus map with prayer room markers and a countdown to the next prayer" />
  &nbsp;
  <img src="docs/screenshots/room-panel.png" width="200" alt="Room panel for 18th Ave Library with directions and Request buttons" />
  &nbsp;
  <img src="docs/screenshots/requests.png" width="200" alt="Requests tab listing each prayer room and its requests" />
  &nbsp;
  <img src="docs/screenshots/prayer-times.png" width="200" alt="Today's campus prayer times" />
</p>

---

## Features

- **Campus map** of every prayer room, with floor, room number and walking directions (hands off to Apple Maps or Google Maps)
- **Requests:** post, join, leave or cancel; one request at a time per user
- **Handover:** if the requester leaves after others joined, the earliest joiner takes over so the group can still pray
- **Live updates:** requests and joins appear on every open phone within about a second, with no refresh
- **Prayer times** for campus, calculated on the phone with a live countdown, always in Columbus time
- **Notifications:** server pushes (new request, someone joined or left, handover) and on-device reminders (5 minutes before your request, each prayer time, optional 30-minute heads-up), each with its own switch
- **Sign-in** with a one-time email code, limited to `@osu.edu` addresses

## Privacy and security

Privacy is the core design rule, and it's enforced by the database, not the app. A modified client still can't get around it.

- **Rules live in Postgres.** Row Level Security policies, column grants, triggers and `security definer` functions control every read and write. Clients can't delete rows directly.
- **Gender-separated.** Users only ever see requests, counts and live-update channels of their own gender; everyone else gets zero rows.
- **Anonymous until you join.** Before joining, you see a request's room, start time and joiner count, never who posted it.
- **No location or prayer history.** Prayer rooms are fixed, so there's no GPS matching. Your location stays on your phone to move the map and is never sent or stored. Requests are deleted when they end.
- **Content-free pushes.** Server notifications carry no room, time, gender or ID, so Expo and Apple never learn where or when anyone prays. Reminders that name the room are scheduled on the phone and never leave it.
- **Anonymous metrics only.** The one thing kept is a count of congregations per room per day, with no user IDs or times.

## How it works

```
iOS app (React Native / Expo)
   │  queries through supabase-js (RLS-checked)
   ▼
Supabase Postgres ── RLS, grants, security-definer functions
   ├─ pg_cron   → deletes expired requests every minute, records anonymous count
   ├─ triggers  → Realtime "changed" ping per gender (no data) → clients refetch
   └─ triggers  → pg_net → Expo push API → APNs (content-free messages)
```

- Leaving, cancelling and handover run as **one database function** with per-user advisory locks, so simultaneous actions can't break the one-request rule.
- Live updates send an **empty ping**; clients refetch through the normal access-checked queries, so the channel can't leak data.
- Pushes are sent **asynchronously** with `pg_net`, so a slow push never blocks or rolls back the user's action.

## Tech stack

**App:** TypeScript, React Native, Expo SDK 58 (Router, Notifications, Location), React context and hooks
**Backend:** Supabase: PostgreSQL (RLS, PL/pgSQL, triggers, pg_cron, pg_net), Auth, Realtime
**Testing and CI:** Jest, PGlite, ESLint (including a custom rule), GitHub Actions
**Delivery:** EAS Build and EAS Update, App Store Connect, TestFlight
**Other:** Resend (login email over custom SMTP), Cloudflare (website)

## Testing

- **~265 Jest unit tests** for request timing and expiry, membership, prayer times, notification planning, tap routing and time zones (also run with the phone set to Paris, Los Angeles, Riyadh and UTC).
- **SQL security tests** against a real Postgres engine in-process (PGlite). They cover RLS, grants, handover, expiry, account deletion, live updates and push recipients, including negative cases. They were mutation-tested by planting bugs to confirm the tests catch them.
- **A custom ESLint rule** fails the build if code ignores a Supabase query error. It was added after a real bug sent offline users to the sign-up screen.
- **CI** runs typecheck, lint and all tests on every pull request.

```bash
npm install
npm test        # unit tests + SQL security tests (no Supabase project needed)
npx expo start  # run the app (requires your own Supabase project)
```

## How it was built

SaffBuddy is a solo project, built in November 2026 with AI-assisted development (Claude Code). I owned the product idea, every product and privacy decision, the test plans, testing on a real phone, all service setup, and the App Store submission. The AI wrote most of the code under rules I set: security enforced in the database, tests for every security rule (including negative cases), one small PR per ticket, and CI gates on every merge. I keep a log of AI mistakes caught by tests, review and phone testing.

## License

[MIT](LICENSE)