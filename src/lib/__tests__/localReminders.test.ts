import { describe, expect, it } from "@jest/globals";
import { formatCampusDate, formatCampusTime } from "@/lib/campusTime";
import { MAX_PRAYER_REMINDERS, planPrayerReminders, prayerIdsToCancel, startIdsToCancel, startReminderFor } from "@/lib/localReminders";

const MINUTE = 60 * 1000;
// 1:40 PM in Columbus (EST in November).
const START = "2026-11-23T18:40:00Z";
const startMs = new Date(START).getTime();
const request = { id: "req-1", room_id: "room-1", start_time: START };

describe("start reminder", () => {
  it("is scheduled 5 minutes before the start when the start is further away", () => {
    const r = startReminderFor(request, "Thompson Library", startMs - 10 * MINUTE);
    expect(r?.fireAt.toISOString()).toBe("2026-11-23T18:35:00.000Z");
  });

  it("is skipped when the start is exactly 5 minutes away", () => {
    expect(startReminderFor(request, "Thompson Library", startMs - 5 * MINUTE)).toBeNull();
  });

  it("is skipped when the start is less than 5 minutes away, or has passed", () => {
    expect(startReminderFor(request, "Thompson Library", startMs - 4 * MINUTE)).toBeNull();
    expect(startReminderFor(request, "Thompson Library", startMs + MINUTE)).toBeNull();
  });

  it("names the room and the start in campus time, as in the copy decided on #50", () => {
    const r = startReminderFor(request, "Thompson Library", startMs - 10 * MINUTE);
    expect(r?.title).toBe("Your request starts in 5 minutes");
    expect(r?.body).toBe("Thompson Library at 1:40 PM, in 5 minutes.");
  });

  it("carries the room for the tap", () => {
    const r = startReminderFor(request, "Thompson Library", startMs - 10 * MINUTE);
    expect(r?.data).toEqual({ kind: "start_reminder", roomId: "room-1" });
  });

  it("each request's reminder has its own id (a tap is ignored if its id was the last one handled)", () => {
    const r = startReminderFor(request, "Thompson Library", startMs - 10 * MINUTE);
    const other = startReminderFor({ ...request, id: "req-2" }, "Hagerty Hall", startMs - 10 * MINUTE);
    expect(other?.id).not.toBe(r?.id);
  });

  it("is scheduled one second past the boundary", () => {
    expect(startReminderFor(request, "Thompson Library", startMs - 5 * MINUTE - 1000)).not.toBeNull();
  });
});

const DEFAULTS = { atPrayerTime: true, before30: false };
const BOTH = { atPrayerTime: true, before30: true };
const campusClock = (d: Date) => formatCampusTime(d);
const campusDate = (d: Date) => formatCampusDate(d);

describe("prayer reminders", () => {
  // Sat Oct 31, 2026, 3:00 AM in Columbus (EDT), before Fajr. Clocks fall back on Sun Nov 1.
  const now = new Date("2026-10-31T07:00:00Z");

  it("by default: one at each of the five prayers, Fajr included, and nothing 30 minutes before", () => {
    const plan = planPrayerReminders(now, DEFAULTS);
    const firstDay = plan.filter((r) => campusDate(r.fireAt) === "Saturday, October 31");
    expect(firstDay.map((r) => r.title)).toEqual([
      "It's Fajr time", "It's Dhuhr time", "It's Asr time", "It's Maghrib time", "It's Isha time",
    ]);
    expect(plan.every((r) => r.body === "Request a SaffBuddy and multiply your reward!")).toBe(true);
    expect(plan.some((r) => r.title.includes("30 minutes"))).toBe(false);
  });

  it("covers about 6 days ahead, and nothing is in the past", () => {
    const plan = planPrayerReminders(now, DEFAULTS);
    expect(plan.length).toBe(30); // 6 days x 5 prayers
    expect(plan.every((r) => r.fireAt.getTime() > now.getTime())).toBe(true);
    expect(plan.every((r) => r.fireAt.getTime() <= now.getTime() + 6 * 24 * 60 * MINUTE)).toBe(true);
  });

  it("skips today's prayers that have already started", () => {
    // 2:00 PM on Oct 31: Fajr and Dhuhr have passed, Asr (4:06 PM) is next.
    const plan = planPrayerReminders(new Date("2026-10-31T18:00:00Z"), DEFAULTS);
    expect(plan[0].title).toBe("It's Asr time");
    expect(campusClock(plan[0].fireAt)).toBe("4:06 PM");
  });

  it("stays at the campus prayer times across the daylight-saving change", () => {
    const plan = planPrayerReminders(now, DEFAULTS);
    const fajrs = plan.filter((r) => r.title === "It's Fajr time");
    // One Fajr per campus day (no day doubled or dropped by the extra hour), at the timetable's time.
    expect(fajrs.map((r) => `${campusDate(r.fireAt)} ${campusClock(r.fireAt)}`).slice(0, 3)).toEqual([
      "Saturday, October 31 6:44 AM",
      "Sunday, November 1 5:45 AM",
      "Monday, November 2 5:46 AM",
    ]);
    const nov1Dhuhr = plan.find((r) => r.title === "It's Dhuhr time" && campusDate(r.fireAt) === "Sunday, November 1");
    expect(campusClock(nov1Dhuhr!.fireAt)).toBe("12:17 PM");
  });

  it("with the 30-minute type on: '<Prayer> is in 30 minutes!' half an hour before each", () => {
    const plan = planPrayerReminders(now, BOTH);
    const before = plan.find((r) => r.title === "Fajr is in 30 minutes!");
    expect(campusClock(before!.fireAt)).toBe("6:14 AM"); // Fajr 6:44 AM
    expect(before!.body).toBe("Request a SaffBuddy and multiply your reward!");
  });

  it("stays under iOS's 64 pending notifications with both types on, leaving room for the start reminder", () => {
    for (const at of [now, new Date("2026-11-23T17:00:00Z"), new Date("2026-03-07T12:00:00Z")]) {
      const plan = planPrayerReminders(at, BOTH);
      expect(plan.length).toBeLessThanOrEqual(MAX_PRAYER_REMINDERS);
      expect(plan.length + 1).toBeLessThan(64);
    }
  });

  it("plans nothing with both types off", () => {
    expect(planPrayerReminders(now, { atPrayerTime: false, before30: false })).toEqual([]);
  });

  it("every reminder has its own id and taps through to the map", () => {
    const plan = planPrayerReminders(now, BOTH);
    expect(new Set(plan.map((r) => r.id)).size).toBe(plan.length);
    expect(plan.every((r) => r.data.kind === "prayer")).toBe(true);
  });
});

describe("keeping one start reminder at a time", () => {
  const r = startReminderFor(request, "Thompson Library", startMs - 10 * MINUTE)!;
  const old = startReminderFor({ ...request, id: "req-0" }, "Hagerty Hall", startMs - 10 * MINUTE)!;

  it("scheduling a new request's reminder cancels the old request's", () => {
    expect(startIdsToCancel([old.id, r.id], r)).toEqual([old.id]);
  });

  it("in no request: cancels any start reminder, and leaves prayer reminders alone", () => {
    expect(startIdsToCancel([old.id, "prayer:at:Fajr:2026-11-23T11:00:00.000Z"], null)).toEqual([old.id]);
  });
});

describe("re-planning prayer reminders on app open", () => {
  const monday = new Date("2026-11-23T12:00:00Z");
  const tuesday = new Date("2026-11-24T12:00:00Z");

  it("opening twice changes nothing: same ids, nothing extra to cancel, so no duplicates", () => {
    const first = planPrayerReminders(monday, DEFAULTS);
    const again = planPrayerReminders(monday, DEFAULTS);
    expect(again.map((r) => r.id)).toEqual(first.map((r) => r.id));
    expect(prayerIdsToCancel(first.map((r) => r.id), again)).toEqual([]);
  });

  it("a later open keeps the overlap and cancels only what the new plan dropped", () => {
    const old = planPrayerReminders(monday, BOTH);
    const fresh = planPrayerReminders(tuesday, DEFAULTS); // and the 30-minute type was switched off
    const cancel = prayerIdsToCancel(old.map((r) => r.id), fresh);
    const pending = [...old.map((r) => r.id).filter((id) => !cancel.includes(id)), ...fresh.map((r) => r.id)];
    expect(new Set(pending).size).toBe(fresh.length);
    expect(cancel.length).toBeGreaterThan(0);
  });

  it("never cancels the start reminder", () => {
    const start = startReminderFor(request, "Thompson Library", startMs - 10 * MINUTE)!;
    expect(prayerIdsToCancel([start.id], [])).toEqual([]);
  });
});
