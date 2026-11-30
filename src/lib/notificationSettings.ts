import type { LocalReminder } from "@/lib/localReminders";

// The notification switches as plain data and rules, so they can be tested without a phone.
// Reading and saving them is in src/lib/notificationStore.ts.
//
// Two kinds of switch (#51):
// - Server-sent pushes (someone posts, joins, leaves) plus "All notifications": saved to the user's
//   account (supabase/notification_settings.sql), because the database decides who gets a push.
// - Phone-only reminders (below): saved on this phone. The phone schedules them itself, so the
//   server never needs to know, and they never leave the phone.

export type LocalSwitches = {
  startReminder: boolean; // "Request start reminder", 5 minutes before
  atPrayerTime: boolean;  // "At each prayer time"
  before30: boolean;      // "30 minutes before each prayer"
};

// The defaults decided in #45: everything on except "30 minutes before".
export const DEFAULT_LOCAL_SWITCHES: LocalSwitches = { startReminder: true, atPrayerTime: true, before30: false };

// What's stored on the phone (JSON text, or null on a new install) back into switches. Anything
// missing or unreadable gets its default rather than failing, so a storage problem can't stop
// reminders being planned.
export function parseLocalSwitches(stored: string | null): LocalSwitches {
  let saved: unknown = null;
  try {
    saved = stored === null ? null : JSON.parse(stored);
  } catch {
    // unreadable: use the defaults
  }
  const out = { ...DEFAULT_LOCAL_SWITCHES };
  if (saved && typeof saved === "object") {
    for (const key of Object.keys(out) as (keyof LocalSwitches)[]) {
      const value = (saved as Record<string, unknown>)[key];
      if (typeof value === "boolean") out[key] = value;
    }
  }
  return out;
}

// What actually gets scheduled. "All notifications" off turns every reminder off, but the user's
// own choices are kept underneath, so turning it back on restores them.
export function effectiveLocalSwitches(local: LocalSwitches, allOn: boolean): LocalSwitches {
  return allOn ? local : { startReminder: false, atPrayerTime: false, before30: false };
}

// The start reminder to keep scheduled: the one for the user's request (null = in none, or too
// late), if its switch is on and its time hasn't come. The time check matters when the switch is
// turned back on: the reminder was worked out earlier, and scheduling one that's already due
// would make iOS show it straight away.
export function wantedStartReminder(reminder: LocalReminder | null, switches: LocalSwitches, now: number): LocalReminder | null {
  if (!reminder || !switches.startReminder) return null;
  return reminder.fireAt.getTime() > now ? reminder : null;
}
