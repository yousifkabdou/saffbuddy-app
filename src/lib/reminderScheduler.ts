import * as Notifications from "expo-notifications";
import {
  DEFAULT_PRAYER_SWITCHES, LocalReminder, planPrayerReminders, prayerIdsToCancel, startIdsToCancel,
} from "@/lib/localReminders";
import { supabase } from "@/lib/supabase";

// Hands the reminders worked out in src/lib/localReminders.ts to iOS. Nothing here decides what
// to schedule; that's all in the tested pure functions. None of these throw: a reminder failing
// to schedule must never break posting, joining or opening the app.

// One change at a time, in the order asked. Without this, "join then leave" in quick succession
// could cancel first and schedule second, leaving a reminder for a request the user left. Sign-out
// goes through the same queue, so nothing queued before it can schedule after it.
let queue: Promise<void> = Promise.resolve();
function enqueue(label: string, work: () => Promise<void>): Promise<void> {
  queue = queue.then(work).catch((e) => {
    console.log(`${label} failed:`, e instanceof Error ? e.message : String(e));
  });
  return queue;
}

// Only schedule if the user allowed notifications. Never asks: asking happens once, on the map,
// in syncPushToken (src/lib/pushTokens.ts).
async function allowed() {
  return (await Notifications.getPermissionsAsync()).granted;
}

function schedule(r: LocalReminder) {
  return Notifications.scheduleNotificationAsync({
    identifier: r.id, // same id = replaces the pending one (src/lib/localReminders.ts)
    content: { title: r.title, body: r.body, data: r.data, sound: "default" }, // the iOS default sound, like server pushes
    trigger: { type: Notifications.SchedulableTriggerInputTypes.DATE, date: r.fireAt },
  });
}

// The ids of every notification this app has pending.
async function pendingIds() {
  return (await Notifications.getAllScheduledNotificationsAsync()).map((n) => n.identifier);
}

// Make the pending start reminder match the request the user is in: schedule it and cancel any
// other request's, or cancel them all when they're in none or it's too late (reminder = null).
export function syncStartReminder(reminder: LocalReminder | null): Promise<void> {
  return enqueue("start reminder", async () => {
    const wanted = reminder && (await allowed()) ? reminder : null;
    for (const id of startIdsToCancel(await pendingIds(), wanted)) {
      await Notifications.cancelScheduledNotificationAsync(id);
    }
    if (wanted) await schedule(wanted);
  });
}

// Plan the next ~6 days of prayer reminders again. Called on every app open (the map's
// permission check), so the plan keeps rolling forward. Drops the ones the new plan no longer
// has, then schedules the plan; ids that are already pending are just replaced, never doubled.
export function replanPrayerReminders(): Promise<void> {
  return enqueue("prayer reminders", async () => {
    // Refused, or signed out while this was waiting in the queue (sign-out during the map's
    // permission check): plan nothing, which also clears any left over.
    const { data } = await supabase.auth.getSession();
    const wanted = data.session !== null && (await allowed());
    const plan = wanted ? planPrayerReminders(new Date(), DEFAULT_PRAYER_SWITCHES) : [];
    const stale = prayerIdsToCancel(await pendingIds(), plan);
    for (const id of stale) await Notifications.cancelScheduledNotificationAsync(id);
    for (const r of plan) await schedule(r);
  });
}

// Signing out or deleting the account: remove every reminder this phone scheduled. The start
// reminder names the user's room, and the next person to sign in here shouldn't get it. Prayer
// reminders come back on that person's first map visit.
export function clearLocalReminders(): Promise<void> {
  return enqueue("clear reminders", () => Notifications.cancelAllScheduledNotificationsAsync());
}
