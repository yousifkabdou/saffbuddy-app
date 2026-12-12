import * as Notifications from "expo-notifications";
import { LocalReminder, planPrayerReminders, prayerIdsToCancel, startIdsToCancel } from "@/lib/localReminders";
import { effectiveLocalSwitches, wantedStartReminder } from "@/lib/notificationSettings";
import { forgetAllOnCopy, readAllOnCopy, readLocalSwitches } from "@/lib/notificationStore";
import { sessionCheck } from "@/lib/setupOutcome"; // same "offline vs really signed out" rule as setup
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

// The switches as they apply right now (src/lib/notificationSettings.ts), read when each change
// runs, so a change waiting in the queue uses the latest ones.
function currentSwitches() {
  return effectiveLocalSwitches(readLocalSwitches(), readAllOnCopy());
}

// The start reminder for the request the user is in, as RequestsContext last gave it. Kept so
// that turning the start reminder switch back on (applyNotificationSwitches) can schedule it
// without waiting for the request to change. startKnown: whether RequestsContext has said yet.
// Until it has (just after launch, or requests failed to load), null means "don't know", and
// the pending reminder must be left alone rather than cancelled.
let startReminder: LocalReminder | null = null;
let startKnown = false;

// Make the pending start reminder match the request the user is in: schedule it and cancel any
// other request's, or cancel them all when they're in none or it's too late (reminder = null).
export function syncStartReminder(reminder: LocalReminder | null): Promise<void> {
  startReminder = reminder;
  startKnown = true;
  return enqueue("start reminder", () => applyStartReminder(reminder));
}

async function applyStartReminder(reminder: LocalReminder | null) {
  const wanted = (await allowed()) ? wantedStartReminder(reminder, currentSwitches(), Date.now()) : null;
  for (const id of startIdsToCancel(await pendingIds(), wanted)) {
    await Notifications.cancelScheduledNotificationAsync(id);
  }
  if (wanted) await schedule(wanted);
}

// Plan the next ~6 days of prayer reminders again. Run on every app open (the map's permission
// check, through applyNotificationSwitches), so the plan keeps rolling forward. Drops the ones the
// new plan no longer has, then schedules the plan; ids already pending are replaced, never doubled.
async function applyPrayerReminders() {
  const { data, error } = await supabase.auth.getSession();
  const session = sessionCheck(data.session?.user.id, error);
  // Couldn't check (offline, or the token refresh failed on the network): auth-js keeps the login
  // but returns no session for now. Not a sign-out, so leave the pending reminders as they are;
  // the next open with a connection re-plans them (#94).
  if ("error" in session) return;
  // Refused, or really signed out while this was waiting in the queue (sign-out during the map's
  // permission check): plan nothing, which also clears any left over.
  const wanted = "userId" in session && (await allowed());
  const plan = wanted ? planPrayerReminders(new Date(), currentSwitches()) : [];
  const stale = prayerIdsToCancel(await pendingIds(), plan);
  for (const id of stale) await Notifications.cancelScheduledNotificationAsync(id);
  for (const r of plan) await schedule(r);
}

// The switches may have changed (on the Notifications screen, or "All notifications" on another
// phone): schedule or cancel both kinds straight away. Also the every-open re-plan (the map).
export function applyNotificationSwitches(): Promise<void> {
  // Read when it runs, not now: a request change queued before this one has updated it by then.
  return enqueue("notification switches", async () => {
    if (startKnown) await applyStartReminder(startReminder);
    await applyPrayerReminders();
  });
}

// Signing out or deleting the account: remove every reminder this phone scheduled. The start
// reminder names the user's room, and the next person to sign in here shouldn't get it. Prayer
// reminders come back on that person's first map visit.
export function clearLocalReminders(): Promise<void> {
  startReminder = null;
  startKnown = false;
  // The account's "All notifications" copy goes too; the phone-only switches stay (this phone's).
  forgetAllOnCopy();
  enqueue("clear reminders", () => Notifications.cancelAllScheduledNotificationsAsync());
  // Ones already shown too: a "Thompson Library at 1:40 PM" left in Notification Center would
  // tell the next person where this account prays. A separate step, so it runs even if the
  // cancel above fails. This also removes shown server pushes, which belonged to the account too.
  return enqueue("clear shown notifications", () => Notifications.dismissAllNotificationsAsync());
}
