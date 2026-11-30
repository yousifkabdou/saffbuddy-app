import { PrayerRequest } from "@/data/request";
import { campusDay } from "@/lib/campusTime";
import { prayersOn } from "@/lib/prayerTimes";
import { formatTime } from "@/lib/requestTime";

// Notifications the phone schedules for itself (expo-notifications), worked out as plain data so
// every rule can be tested without a phone. The scheduling itself is in src/lib/reminderScheduler.ts.
// These never leave the phone, so unlike server pushes (docs/adr/0003) they may name the room and time.

const MINUTE = 60 * 1000;

// The "kind" in each reminder's data, which src/lib/pushRouting.ts reads to route a tap.
export const LOCAL_KINDS = { startReminder: "start_reminder", prayer: "prayer" } as const;

// How long before the start the start reminder fires.
export const START_REMINDER_MINUTES = 5;
// Every start reminder's id starts with this; the rest is the request id.
export const START_ID_PREFIX = "start:";

export type LocalReminder = {
  id: string; // the notification's identifier: scheduling the same id again replaces it
  fireAt: Date;
  title: string;
  body: string;
  data: Record<string, string>; // read by src/lib/pushRouting.ts when it's tapped
};

// The reminder for the request the user is in (as requester or joiner), or null if it's too late
// for one. "More than 5 minutes away", not "at least": a request posted for 5 minutes from now
// starts in a bit under 5 by the time it's saved, and the user doesn't need telling what they just did.
export function startReminderFor(request: PrayerRequest, roomName: string, now: number): LocalReminder | null {
  const fireAt = new Date(new Date(request.start_time).getTime() - START_REMINDER_MINUTES * MINUTE);
  if (fireAt.getTime() <= now) return null;
  return {
    // One id per request: scheduling the same request again (after a relaunch) replaces its
    // reminder, and startIdsToCancel removes other requests' ones. Not one fixed id for all: tap
    // handling skips a tap whose id it just handled (src/hooks/usePushTaps.ts), so the next
    // request's reminder would be untappable while the app stayed open.
    id: `${START_ID_PREFIX}${request.id}`,
    fireAt,
    title: `Your request starts in ${START_REMINDER_MINUTES} minutes`,
    body: `${roomName} at ${formatTime(request.start_time)}, in ${START_REMINDER_MINUTES} minutes.`,
    // The room, so tapping opens it on the map. Stays on the phone like the rest of the notification.
    data: { kind: LOCAL_KINDS.startReminder, roomId: request.room_id },
  };
}

// The prayer reminder types. Stored on the phone; the Notifications screen (#51) will let the user
// change them. Until then the defaults decided in #45 apply: at prayer time on, 30 minutes before off.
export type PrayerReminderSwitches = { atPrayerTime: boolean; before30: boolean };
export const DEFAULT_PRAYER_SWITCHES: PrayerReminderSwitches = { atPrayerTime: true, before30: false };

// iOS keeps at most 64 pending notifications per app and silently drops the rest. Both prayer types
// for 6 days is 60, which leaves room for the start reminder.
export const MAX_PRAYER_REMINDERS = 60;
// How far ahead to plan. The plan is redone every time the app opens, so reminders only stop if
// the user hasn't opened the app for this long (accepted in #45, story 39).
const PLAN_DAYS = 6;
const DAY = 24 * 60 * MINUTE;

const PRAYER_BODY = "Request a SaffBuddy and multiply your reward!";

// Every prayer reminder from now to PLAN_DAYS ahead, earliest first. The times are the campus ones
// the Prayer Times tab shows (src/lib/prayerTimes.ts), so they follow daylight-saving changes the
// same way: each campus day gets its own timetable, and the instant is what's scheduled.
export function planPrayerReminders(now: Date, switches: PrayerReminderSwitches): LocalReminder[] {
  const end = now.getTime() + PLAN_DAYS * DAY;
  const reminders: LocalReminder[] = [];
  // Campus today and the next PLAN_DAYS days; the window below trims the part-days at each end.
  for (let offset = 0; offset <= PLAN_DAYS; offset++) {
    for (const prayer of prayersOn(campusDay(now, offset))) {
      if (switches.before30) {
        reminders.push(prayerReminder("before30", prayer.name, new Date(prayer.time.getTime() - 30 * MINUTE),
          `${prayer.name} is in 30 minutes!`));
      }
      if (switches.atPrayerTime) {
        reminders.push(prayerReminder("at", prayer.name, prayer.time, `It's ${prayer.name} time`));
      }
    }
  }
  return reminders
    .filter((r) => r.fireAt.getTime() > now.getTime() && r.fireAt.getTime() <= end)
    .sort((a, b) => a.fireAt.getTime() - b.fireAt.getTime())
    .slice(0, MAX_PRAYER_REMINDERS);
}

// Every prayer reminder's id starts with this, so a re-plan can find the old ones.
export const PRAYER_ID_PREFIX = "prayer:";

function prayerReminder(type: "at" | "before30", name: string, fireAt: Date, title: string): LocalReminder {
  return {
    // Made from what the reminder is, so planning the same reminder twice gives the same id and
    // iOS replaces it instead of keeping two.
    id: `${PRAYER_ID_PREFIX}${type}:${name}:${fireAt.toISOString()}`,
    fireAt,
    title,
    body: PRAYER_BODY,
    data: { kind: LOCAL_KINDS.prayer },
  };
}

// The start reminders to cancel so that only `reminder` is left (null: the user is in no request,
// or it's too late for one). A user is in at most one request at a time.
export function startIdsToCancel(scheduledIds: string[], reminder: LocalReminder | null): string[] {
  return scheduledIds.filter((id) => id.startsWith(START_ID_PREFIX) && id !== reminder?.id);
}

// Which already-scheduled prayer reminders a new plan no longer has (a day passed, a switch went
// off, the times moved). Everything in the plan is then scheduled again under its own id, which
// replaces any copy already pending, so a re-plan never leaves duplicates. Ids without the prayer
// prefix (the start reminder) are left alone.
export function prayerIdsToCancel(scheduledIds: string[], plan: LocalReminder[]): string[] {
  const keep = new Set(plan.map((r) => r.id));
  return scheduledIds.filter((id) => id.startsWith(PRAYER_ID_PREFIX) && !keep.has(id));
}
