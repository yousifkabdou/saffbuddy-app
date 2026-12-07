# SaffBuddy Privacy Policy

<!-- Published at https://saffbuddy.app/privacy from the saffbuddy-site repo (public/privacy.html).
     Change both together, and update the effective date.
     Every claim here must match the code and the live database. Re-check this file whenever
     a change touches what is stored, who can read it, or which outside service receives it. -->

**Effective date:** December 6, 2026

SaffBuddy helps Ohio State students find people on campus to pray in congregation with. Most people who use it are Ohio State students, but not all of them: we also invite a small number of people who don't have an @osu.edu email address. It is run by Yousif Khalid Abdou, an individual developer ("SaffBuddy", "we", "us"), and is not affiliated with The Ohio State University. This policy explains what the app collects, why, who can see it, how long it's kept, and how to delete it. It applies to the SaffBuddy app and the website saffbuddy.app. Using SaffBuddy is also governed by our [Terms of Use](https://saffbuddy.app/terms).

We collect as little as we can: SaffBuddy never keeps a record of who prayed where.

## What we collect

| Data | Why | How long we keep it |
| --- | --- | --- |
| Your email address (an @osu.edu address for most users) | To sign you in with a one-time code. Only @osu.edu addresses can sign up, plus a small number of people we invite and one account we run for Apple's app review. | Until you delete your account |
| If we invite you without an @osu.edu address: your email address, on our invite list (never shown to anyone) | So you can sign up | Until you delete your account or ask us to remove it. If you never sign up, until you ask us to remove it or we remove it ourselves |
| Your first name | Shown to you on your profile | Until you delete your account |
| Your gender (brother or sister) | To keep brothers' and sisters' requests and rooms separate | Until you delete your account |
| Your current request or the request you joined (room and start time) | So others can see there is a congregation and join it | Deleted automatically about 10 minutes after the start time, or sooner if you cancel it. If you leave, you're removed from it; a request you posted that others joined carries on with them instead of being deleted (see the next row for the one thing kept after you leave) |
| When you can next post a request (just that time: no room or request; never shown to anyone) | To stop repeated posting from flooding others with new-request notifications: you can post at most one request every 2 minutes | Deleted about 2 minutes after you post, or when you delete your account |
| A record that you joined a request, kept if you leave it (which request, and when you last joined; never shown to anyone) | To stop someone joining and leaving over and over to flood the requester with notifications | Deleted with the request: about 10 minutes after its start time, or when it's cancelled |
| Sign-in records kept by our login provider (such as the time and IP address of a sign-in) | Security and abuse prevention | Kept by Supabase under its own retention rules, which may extend after your account is deleted |
| Technical logs of requests to our server (time, IP address and account ID; never which room) | Security and debugging | A few days, under Supabase's log retention |
| Live-update signals (a timestamp and the brothers' or sisters' channel; no account or room) | Telling open screens to refresh | A few days, then deleted by Supabase |
| Your phone's push token, if you allow notifications (an address Expo gives the app on your phone so notifications can reach it) | To send you notifications, such as when someone joins your request | Until you sign out on that phone or delete your account, the next time you open the app after turning notifications off, or when Expo tells us the app is no longer on that phone |
| Your notification settings (on or off for all notifications, and for new requests, joins and leaves) | So we only send you the notifications you want | Until you delete your account |
| Delivery records for notifications we send (the push token and Expo's delivery ID; never what the notification was about) | To find and remove phones the app is no longer on | Usually about 15 minutes, at most a day |
| Emails you send us, for example through **Report a problem** (your email address, what you write, and your phone's operating system and version, which the app adds to the draft so you can see it before sending) | To answer you and fix problems | As long as needed to answer you and keep a record of the conversation. You can ask us to delete it. |

We also keep **anonymous daily counts** per prayer room: how many congregations happened in a room on a day and how many people joined them. These counts contain no names, accounts, email addresses, or times of day, only the room and the date, and aren't linked to any account.

If you've chosen in your iPhone's settings to share analytics with app developers, Apple may send us crash reports for SaffBuddy. Apple decides what these contain; they don't include your name or email address.

On your phone, the app keeps your sign-in so you stay logged in, its push token so it can remove it from our server when you sign out, the reminders it has scheduled (see Notifications), a copy of your "all notifications" setting so reminders follow it, and your reminder settings (start and prayer-time reminders on or off). All of these are removed when you sign out or delete your account, except the reminder settings, which stay on the phone until you delete the app.

**Notifications.** Most notifications we send say only what kind of thing happened (for example, "A SaffBuddy joined!"). The exception is the notification about a new request, which names its room and start time (for example, "SaffBuddy request at Thompson Library 057. Starts at 1:45 PM."). It goes to everyone of the poster's gender who isn't already in a request, and never says who posted it. No notification we send says whether you're a brother or a sister, though a room used by only one gender can hint at it. They pass through Expo's push service and Apple Push Notification service, which see the notification's text and your phone's push token. **Reminders** the app schedules on your phone itself, such as "Your request starts in 5 minutes" and prayer-time reminders, can name the room and time, because they're created on your phone and never sent to us, Expo, or Apple's push service. You can turn each kind of notification on or off on the app's Notifications screen, or turn them all off at any time in your iPhone's settings.

## What we don't collect

- **Your location.** If you allow it, the map shows where you are. Your location stays on your phone: SaffBuddy uses it only to move the map, and never sends it to our servers, saves it, or logs it. The map itself is provided by Apple Maps (or Google Maps on Android) under their own privacy policies. You can turn location off at any time in your phone's settings, and the app still works.
- **Prayer or location history.** Once a request expires, it's deleted. We don't record which rooms you went to or when.
- **Contacts, photos, or advertising identifiers.** The app has no ads and no analytics or tracking tools of its own, and we don't track you across other apps or websites.

## Who can see your information

- **Other users never see your name or email.** A request shows only the room, the start time, and how many people have joined. Requests from the other gender aren't shown to you, and yours aren't shown to them.
- **Our service providers** handle data only to run SaffBuddy:
  - [Supabase](https://supabase.com/privacy) hosts the database and handles sign-in. Data is stored in the United States (US East).
  - [Resend](https://resend.com/legal/privacy-policy) sends the sign-in code to your email address.
  - Apple Maps (and Google Maps on Android) show the campus map. If you tap Directions, the room's location opens in Apple Maps or Google Maps, which use your location to plan the route under their own privacy policies.
  - [Expo](https://expo.dev/privacy) delivers our notifications to your phone. It receives your push token and the notification's text.
  - Apple Push Notification service delivers notifications to your iPhone under [Apple's privacy policy](https://www.apple.com/legal/privacy/).
  - Cloudflare forwards emails sent to support@saffbuddy.app to our inbox.
- **We don't sell or rent your information, share it for advertising, or give it to anyone else**, except as described here.
- **Legal reasons.** We may disclose information if we believe in good faith that it's required by law, a court order, or other legal process, or that it's necessary to protect someone from serious harm. Because of how SaffBuddy is built, we don't have location or prayer history to disclose.
- **If SaffBuddy changes hands.** If someone else takes over running SaffBuddy, your information may move with it, and this policy will keep applying to it unless you're told otherwise and given the chance to delete your account.

The database itself enforces who can read which rows and columns, so these rules don't depend on the app behaving correctly.

## Security

We protect your information with access rules enforced by the database and with encrypted connections (HTTPS) between the app and our servers. No method of storing or sending information is completely secure, so we can't guarantee that your information will never be accessed, disclosed, changed, or lost through a breach of our or our providers' safeguards. If a breach affects your personal information, we'll notify you as the law requires.

## Deleting your account

In the app, open the menu, then **Profile → Delete account**. This immediately deletes your account, name, gender, email (and removes it from our invite list, if we invited you), and your phones' push tokens, and removes you from any request you're in. If others had joined a request you posted, it's handed over to the earliest of them instead of being cancelled, with nothing about you left on it. Sign-in records held by Supabase and copies in backups may remain for a limited time before they're removed under those providers' policies. The anonymous daily counts stay, because they don't contain anything about you.

You can also email support@saffbuddy.app from your account's email address to ask for deletion, for a copy of your data, or for a correction. We'll respond within 30 days.

## Children

SaffBuddy is meant for Ohio State students and the people we invite, and isn't directed at children under 13. We don't knowingly collect information from anyone under 13. If we learn that we have, we'll delete it. Users under 18 need permission from a parent or legal guardian (see our Terms of Use).

## Changes

If this policy changes, we'll update the effective date at the top. If a change significantly affects how your information is used, we'll make reasonable efforts to let you know in the app or by email before it takes effect.

## Contact

Questions or requests: support@saffbuddy.app
