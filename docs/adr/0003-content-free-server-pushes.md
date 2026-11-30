# Server pushes carry no room, time or gender

Notifications sent from our server travel through Expo's push service and Apple (APNs) before reaching the phone, and both see the text alongside a token tied to that phone. So server pushes (new request, someone joined or left, handover) say only what kind of thing happened, never which room, what time, or "brother"/"sister": the user opens the app to see the details. Notifications the phone schedules for itself (request start reminder, prayer times) never leave the device, so they may name the room and time.

## Considered Options

- Rich pushes ("A brother is requesting at Thompson 057 at 1:45 PM"): more useful at a glance, but hands third parties a time and place linked to a specific person's phone, which is the kind of "who prayed where" record SaffBuddy avoids (see ADR 0001).

## Consequences

- The push payload carries no room or request ID either, since an ID can be mapped back to a room. Tapping a server push opens the Requests tab, and the app works out which request it concerns after loading.
- Expo and Apple still see that some notification reached a phone at a given time; that metadata is unavoidable with any push.
- Accepted (2026-11-29, #49): a "new request" push reaches every user of one gender at the same moment, so over time Expo or Apple could sort phones into two groups that match gender. That's timing metadata, not content; the alternative (delaying or mixing sends) wasn't worth it for v1.
