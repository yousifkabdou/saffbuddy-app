import { describe, expect, it } from "@jest/globals";
import { DEFAULT_LOCAL_SWITCHES, effectiveLocalSwitches, parseLocalSwitches, wantedStartReminder } from "@/lib/notificationSettings";
import { planPrayerReminders, startReminderFor } from "@/lib/localReminders";

const MINUTE = 60 * 1000;

describe("phone-only switches", () => {
  it("default to everything on except 30 minutes before (#45)", () => {
    expect(DEFAULT_LOCAL_SWITCHES).toEqual({ startReminder: true, atPrayerTime: true, before30: false });
  });

  it("are the defaults when nothing is stored yet (a new install)", () => {
    expect(parseLocalSwitches(null)).toEqual({ startReminder: true, atPrayerTime: true, before30: false });
  });

  it("read back what was stored", () => {
    expect(parseLocalSwitches('{"startReminder":false,"atPrayerTime":false,"before30":true}'))
      .toEqual({ startReminder: false, atPrayerTime: false, before30: true });
  });

  it("fall back to the default for any one that's missing or isn't a boolean", () => {
    expect(parseLocalSwitches('{"before30":true,"atPrayerTime":"no"}'))
      .toEqual({ startReminder: true, atPrayerTime: true, before30: true });
  });

  it("fall back to the defaults if what's stored is unreadable", () => {
    expect(parseLocalSwitches("not json")).toEqual({ startReminder: true, atPrayerTime: true, before30: false });
    expect(parseLocalSwitches("null")).toEqual({ startReminder: true, atPrayerTime: true, before30: false });
  });
});

describe("the All notifications switch", () => {
  const all = { startReminder: true, atPrayerTime: true, before30: true };

  it("off turns every phone reminder off", () => {
    expect(effectiveLocalSwitches(all, false)).toEqual({ startReminder: false, atPrayerTime: false, before30: false });
  });

  it("on leaves the user's own choices as they are", () => {
    const mine = { startReminder: false, atPrayerTime: true, before30: true };
    expect(effectiveLocalSwitches(mine, true)).toEqual(mine);
  });

  it("off means no prayer reminders get planned at all", () => {
    const now = new Date("2026-11-23T12:00:00Z");
    expect(planPrayerReminders(now, effectiveLocalSwitches(all, false))).toEqual([]);
  });
});

describe("prayer reminders with the switches", () => {
  const now = new Date("2026-11-23T12:00:00Z");
  const kinds = (on: { atPrayerTime: boolean; before30: boolean }) => {
    const titles = planPrayerReminders(now, on).map((r) => r.title);
    return { at: titles.filter((t) => t.endsWith(" time")).length, before: titles.filter((t) => t.includes("30 minutes")).length };
  };

  it("30 minutes before can be turned on, alongside or instead of at prayer time", () => {
    expect(kinds({ atPrayerTime: true, before30: true })).toEqual({ at: 30, before: 30 });
    expect(kinds({ atPrayerTime: false, before30: true })).toEqual({ at: 0, before: 30 });
  });

  it("both off plans nothing", () => {
    expect(kinds({ atPrayerTime: false, before30: false })).toEqual({ at: 0, before: 0 });
  });
});

describe("start reminder with the switches", () => {
  const start = "2026-11-23T18:40:00Z";
  const now = new Date(start).getTime() - 20 * MINUTE;
  const reminder = startReminderFor({ id: "req-1", room_id: "room-1", start_time: start }, "Thompson Library", now);
  const on = { startReminder: true, atPrayerTime: true, before30: false };

  it("is kept while its switch is on", () => {
    expect(wantedStartReminder(reminder, on, now)).toBe(reminder);
  });

  it("is dropped when its switch is off", () => {
    expect(wantedStartReminder(reminder, { ...on, startReminder: false }, now)).toBeNull();
  });

  it("is dropped when the user isn't in a request", () => {
    expect(wantedStartReminder(null, on, now)).toBeNull();
  });

  // Turning the switch back on reschedules the reminder worked out earlier; by then it may be due.
  it("is dropped once its time has come, so turning the switch on late never fires it at once", () => {
    expect(wantedStartReminder(reminder, on, now + 15 * MINUTE)).toBeNull();
    expect(wantedStartReminder(reminder, on, now + 15 * MINUTE - 1000)).toBe(reminder);
  });
});
