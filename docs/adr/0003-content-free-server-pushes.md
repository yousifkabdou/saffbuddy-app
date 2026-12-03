# Server pushes carry no gender or IDs, and only new-request pushes name a room and time

Notifications sent from our server travel through Expo's push service and Apple (APNs) before reaching the phone, and both see the text alongside a token tied to that phone. So server pushes (new request, someone joined or left, handover) say only what kind of thing happened, never which room, what time, or "brother"/"sister": the user opens the app to see the details. Notifications the phone schedules for itself (request start reminder, prayer times) never leave the device, so they may name the room and time.

Changed 2026-12-03 for the "new request" push only; see the note at the end.

## Considered Options

- Rich pushes ("A brother is requesting at Thompson 057 at 1:45 PM"): more useful at a glance, but hands third parties a time and place linked to a specific person's phone, which is the kind of "who prayed where" record SaffBuddy avoids (see ADR 0001).

## Consequences

- The push payload carries no room or request ID either, since an ID can be mapped back to a room. Tapping a server push opens the Requests tab, and the app works out which request it concerns after loading.
- Expo and Apple still see that some notification reached a phone at a given time; that metadata is unavoidable with any push.
- Accepted (2026-11-29, #49): a "new request" push reaches every user of one gender at the same moment, so over time Expo or Apple could sort phones into two groups that match gender. That's timing metadata, not content; the alternative (delaying or mixing sends) wasn't worth it for v1.

## Note (2026-12-03): the "new request" push names the room and start time

The "new request" push now reads "SaffBuddy request at Thompson Library 057" / "Starts at 1:45 PM. Join and multiply your reward!". Testers had to open the app to find out whether a request was worth walking to, and the room and time are what decide that. Every other server push stays as above.

What still holds: no gender word, no request, room or user ID (the payload's data is only the kind), and nothing about who posted it. The text is built in the database from the request's fixed room and the time post_request chose, so a poster can't put their own words in it.

What Expo and Apple can now see: that a request exists at a given room and time, sent to a set of phones of one gender, all at once. The poster's phone isn't in that set, along with everyone already in a request, so it doesn't single the poster out, but it is the kind of where-and-when record the original decision avoided, accepted here for usefulness. For a room used by only one gender (the 18th Ave Library rooms), the room name also hints at the recipients' gender, which before this could only be guessed from timing.

A way to get the same text without Expo or Apple seeing it, a Notification Service Extension that fills in the room and time on the phone from a content-free push, needs a native build and is left for after launch.
