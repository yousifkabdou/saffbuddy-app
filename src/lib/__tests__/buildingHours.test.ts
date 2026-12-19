/// <reference types="node" />
import { describe, expect, it } from "@jest/globals";
import { readFileSync } from "fs";
import { join } from "path";
import { BUILDING_HOURS, BuildingHours, Week } from "@/data/buildingHours";
import { isOpenNow, parseDayHours, startWarning, todayHoursLabel } from "@/lib/buildingHours";

// Instants are written in UTC; Columbus is UTC-5 in winter (EST) and UTC-4 in summer (EDT).
// The expectations are campus times, so they hold whatever zone the phone is set to.
const at = (iso: string) => new Date(iso);

describe("startWarning: Dulles Hall over winter break (Mon-Fri 7 AM - 5 PM)", () => {
  const now = at("2026-12-21T21:00:00Z"); // Monday Dec 21, 4:00 PM

  it("no warning when the request starts well inside the hours", () => {
    expect(startWarning("Dulles Hall", at("2026-12-21T21:40:00Z"), now)).toBeNull(); // 4:40 PM
  });

  it("no warning at exactly 10 minutes before closing", () => {
    expect(startWarning("Dulles Hall", at("2026-12-21T21:50:00Z"), now)).toBeNull(); // 4:50 PM
  });

  it("warns at 9 minutes before closing", () => {
    expect(startWarning("Dulles Hall", at("2026-12-21T21:51:00Z"), now))
      .toBe("Dulles Hall usually closes at 5:00 PM, 9 minutes after your request starts.");
  });

  it("says '1 minute', not '1 minutes'", () => {
    expect(startWarning("Dulles Hall", at("2026-12-21T21:59:00Z"), now))
      .toBe("Dulles Hall usually closes at 5:00 PM, 1 minute after your request starts.");
  });

  it("warns after closing, with that day's hours", () => {
    expect(startWarning("Dulles Hall", at("2026-12-21T22:10:00Z"), now)) // 5:10 PM
      .toBe("Dulles Hall is usually closed at 5:10 PM. Today's hours: 7:00 AM – 5:00 PM.");
  });

  it("says 'tomorrow' for a request that starts after campus midnight", () => {
    // Posted 11:50 PM Monday for 12:20 AM Tuesday.
    expect(startWarning("Dulles Hall", at("2026-12-22T05:20:00Z"), at("2026-12-22T04:50:00Z")))
      .toBe("Dulles Hall is usually closed at 12:20 AM. Tomorrow's hours: 7:00 AM – 5:00 PM.");
  });
});

describe("startWarning: which hours apply on a date", () => {
  it("a weekday it's never open (Saturday, term hours)", () => {
    const noonSat = at("2026-12-19T17:00:00Z");
    expect(startWarning("Dulles Hall", noonSat, noonSat)).toBe("Dulles Hall is usually closed today.");
  });

  it("a holiday wins over the break's weekday hours (Thursday Dec 24)", () => {
    const noon = at("2026-12-24T17:00:00Z");
    expect(startWarning("Dulles Hall", noon, noon)).toBe("Dulles Hall is usually closed today.");
  });

  it("after the break, the term hours apply again (Monday Jan 11: open to 5:30 PM)", () => {
    const now = at("2027-01-11T22:00:00Z"); // 5:00 PM
    expect(startWarning("Dulles Hall", at("2027-01-11T22:20:00Z"), now)).toBeNull(); // 5:20 PM
    expect(startWarning("Dulles Hall", at("2027-01-11T22:25:00Z"), now))
      .toBe("Dulles Hall usually closes at 5:30 PM, 5 minutes after your request starts.");
  });

  it("no hours, no warning: a building that isn't listed", () => {
    const night = at("2026-12-21T08:00:00Z"); // 3:00 AM
    expect(startWarning("Nowhere Hall", night, night)).toBeNull();
  });
});

describe("18th Ave Library: 24 hours on weekdays, 7 AM - midnight at weekends", () => {
  it("3 AM on a Monday: open, no warning", () => {
    expect(startWarning("18th Ave Library", at("2027-01-11T08:00:00Z"), at("2027-01-11T07:40:00Z"))).toBeNull();
  });

  it("11:55 PM on a Sunday: no warning, it runs straight into Monday's 24 hours", () => {
    expect(startWarning("18th Ave Library", at("2027-01-11T04:55:00Z"), at("2027-01-11T04:30:00Z"))).toBeNull();
  });

  it("11:55 PM on a Friday: closes at midnight (Saturday opens at 7 AM)", () => {
    expect(startWarning("18th Ave Library", at("2027-01-16T04:55:00Z"), at("2027-01-16T04:30:00Z")))
      .toBe("18th Ave Library usually closes at midnight, 5 minutes after your request starts.");
  });

  it("6:30 AM on a Saturday: not open yet", () => {
    expect(startWarning("18th Ave Library", at("2027-01-16T11:30:00Z"), at("2027-01-16T11:00:00Z")))
      .toBe("18th Ave Library is usually closed at 6:30 AM. Today's hours: 7:00 AM – midnight.");
  });

  it("closed Dec 24 to Jan 3 (a Sunday), open again Monday Jan 4", () => {
    expect(todayHoursLabel("18th Ave Library", at("2026-12-24T17:00:00Z"))).toBe("Hours today: closed");
    expect(todayHoursLabel("18th Ave Library", at("2027-01-03T17:00:00Z"))).toBe("Hours today: closed");
    expect(todayHoursLabel("18th Ave Library", at("2027-01-04T17:00:00Z"))).toBe("Hours today: open 24 hours");
  });

  it("and its last night before the break ends at midnight Dec 23", () => {
    expect(startWarning("18th Ave Library", at("2026-12-24T04:55:00Z"), at("2026-12-24T04:30:00Z")))
      .toBe("18th Ave Library usually closes at midnight, 5 minutes after your request starts.");
  });
});

describe("Thompson Library", () => {
  it("Dec 18-23 are unlisted: no hours, no warning, pin as usual", () => {
    const night = at("2026-12-21T08:00:00Z"); // Monday Dec 21, 3:00 AM
    expect(todayHoursLabel("Thompson Library", night)).toBeNull();
    expect(isOpenNow("Thompson Library", night)).toBeNull();
    expect(startWarning("Thompson Library", night, night)).toBeNull();
  });

  it("closed Dec 24 to Jan 2", () => {
    expect(todayHoursLabel("Thompson Library", at("2026-12-24T17:00:00Z"))).toBe("Hours today: closed");
    expect(todayHoursLabel("Thompson Library", at("2027-01-02T17:00:00Z"))).toBe("Hours today: closed");
  });

  it("Sunday Jan 3: 11 AM - 6 PM; weekdays Jan 4-8: 7:30 AM - 6 PM; Jan 9-10: 11 AM - 6 PM", () => {
    expect(todayHoursLabel("Thompson Library", at("2027-01-03T17:00:00Z"))).toBe("Hours today: 11:00 AM – 6:00 PM");
    expect(todayHoursLabel("Thompson Library", at("2027-01-04T17:00:00Z"))).toBe("Hours today: 7:30 AM – 6:00 PM");
    expect(todayHoursLabel("Thompson Library", at("2027-01-08T17:00:00Z"))).toBe("Hours today: 7:30 AM – 6:00 PM");
    expect(todayHoursLabel("Thompson Library", at("2027-01-09T17:00:00Z"))).toBe("Hours today: 11:00 AM – 6:00 PM");
  });

  it("from Monday Jan 11: weekdays to midnight, Friday to 10 PM, Saturday 8-10, Sunday 11-midnight", () => {
    expect(todayHoursLabel("Thompson Library", at("2027-01-11T17:00:00Z"))).toBe("Hours today: 7:30 AM – midnight");
    expect(todayHoursLabel("Thompson Library", at("2027-01-15T17:00:00Z"))).toBe("Hours today: 7:30 AM – 10:00 PM");
    expect(todayHoursLabel("Thompson Library", at("2027-01-16T17:00:00Z"))).toBe("Hours today: 8:00 AM – 10:00 PM");
    expect(todayHoursLabel("Thompson Library", at("2027-01-17T17:00:00Z"))).toBe("Hours today: 11:00 AM – midnight");
  });

  it("a Friday request at 9:55 PM warns: it closes at 10", () => {
    expect(startWarning("Thompson Library", at("2027-01-16T02:55:00Z"), at("2027-01-16T02:30:00Z")))
      .toBe("Thompson Library usually closes at 10:00 PM, 5 minutes after your request starts.");
  });
});

describe("startWarning: hours across midnight", () => {
  const week = (h: string | null): Week => [h, h, h, h, h, h, h];
  const table: Record<string, BuildingHours> = {
    "Night Hall": { source: "test", term: week("07:30-02:00") },
    "Midnight Hall": { source: "test", term: week("10:00-00:00") },
    "Always Hall": { source: "test", term: week("24h") },
    // Open all of Sunday, then 7 AM - 5 PM on Monday: it closes at midnight Sunday night.
    "Sunday Hall": { source: "test", term: ["24h", "07:00-17:00", null, null, null, null, null] },
  };

  it("open until 2 AM: 11:55 PM is fine (over two hours left)", () => {
    expect(startWarning("Night Hall", at("2026-12-22T04:55:00Z"), at("2026-12-22T04:30:00Z"), table)).toBeNull();
  });

  it("open until 2 AM: 1:55 AM warns, counting from the night before", () => {
    expect(startWarning("Night Hall", at("2026-12-21T06:55:00Z"), at("2026-12-21T06:30:00Z"), table))
      .toBe("Night Hall usually closes at 2:00 AM, 5 minutes after your request starts.");
  });

  it("open until 2 AM: 2:30 AM is closed", () => {
    expect(startWarning("Night Hall", at("2026-12-21T07:30:00Z"), at("2026-12-21T07:00:00Z"), table))
      .toBe("Night Hall is usually closed at 2:30 AM. Today's hours: 7:30 AM – 2:00 AM.");
  });

  it("closing at midnight", () => {
    expect(startWarning("Midnight Hall", at("2026-12-22T04:55:00Z"), at("2026-12-22T04:30:00Z"), table))
      .toBe("Midnight Hall usually closes at midnight, 5 minutes after your request starts.");
  });

  it("open 24 hours every day: never warns", () => {
    expect(startWarning("Always Hall", at("2026-12-22T04:55:00Z"), at("2026-12-22T04:30:00Z"), table)).toBeNull();
  });

  it("open 24 hours, then a day that opens at 7 AM: closes at midnight", () => {
    // Sunday Dec 20, 11:55 PM.
    expect(startWarning("Sunday Hall", at("2026-12-21T04:55:00Z"), at("2026-12-21T04:30:00Z"), table))
      .toBe("Sunday Hall usually closes at midnight, 5 minutes after your request starts.");
  });
});

describe("todayHoursLabel and isOpenNow", () => {
  it("Ohio Union on a daylight-saving Sunday in spring break: break hours, in EDT", () => {
    const sunday11am = at("2027-03-14T15:00:00Z"); // Mar 14, 2027 is the day clocks go forward
    expect(todayHoursLabel("Ohio Union", sunday11am)).toBe("Hours today: 10:00 AM – 8:00 PM");
    expect(isOpenNow("Ohio Union", sunday11am)).toBe(true);
  });

  it("Ohio Union on Christmas Day: closed", () => {
    const noon = at("2026-12-25T17:00:00Z");
    expect(todayHoursLabel("Ohio Union", noon)).toBe("Hours today: closed");
    expect(isOpenNow("Ohio Union", noon)).toBe(false);
  });

  it("Dulles Hall: open on a break weekday at noon, shut at 6 PM", () => {
    expect(isOpenNow("Dulles Hall", at("2026-12-21T17:00:00Z"))).toBe(true);
    expect(isOpenNow("Dulles Hall", at("2026-12-21T23:00:00Z"))).toBe(false);
  });

  it("a building with no hours: no label, and null (not false) so its pin looks as usual", () => {
    expect(todayHoursLabel("Nowhere Hall", at("2026-12-21T17:00:00Z"))).toBeNull();
    expect(isOpenNow("Nowhere Hall", at("2026-12-21T17:00:00Z"))).toBeNull();
  });
});

// A typo in the data file would otherwise only show up as a crash or a silent mismatch on a phone.
describe("the hours data", () => {
  const seededBuildings = new Set(
    [...readFileSync(join(__dirname, "../../../supabase/rooms.sql"), "utf8").matchAll(/\('([^']+)', (?:true|false),/g)]
      .map((m) => m[1]));

  it("finds the seeded rooms (so the check below can't pass on an empty list)", () => {
    expect(seededBuildings.size).toBeGreaterThanOrEqual(10);
  });

  it.each(Object.keys(BUILDING_HOURS))("%s is a building name in the rooms table", (name) => {
    expect(seededBuildings.has(name)).toBe(true);
  });

  it.each(Object.entries(BUILDING_HOURS))("%s: every week has 7 days of valid hours, every date is valid", (_, b) => {
    for (const week of [b.term, ...(b.breaks ?? []).map((p) => p.week)]) {
      expect(week).toHaveLength(7);
      for (const day of week) if (day !== null) expect(() => parseDayHours(day)).not.toThrow();
    }
    const isDate = (d: string) => /^\d{4}-\d{2}-\d{2}$/.test(d) && !isNaN(Date.parse(d)) && new Date(d).toISOString().startsWith(d);
    const closed = (b.closed ?? []).map((c) => (typeof c === "string" ? { from: c, to: c } : c));
    for (const r of [...(b.breaks ?? []), ...closed, ...(b.unlisted ?? [])]) {
      expect(isDate(r.from) && isDate(r.to)).toBe(true);
      expect(r.from <= r.to).toBe(true);
    }
  });
});
