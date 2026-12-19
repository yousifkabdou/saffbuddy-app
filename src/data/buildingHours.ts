// When each building is usually open, in campus (Columbus) time. Used only for warnings: the app
// shows today's hours and warns before a request that starts outside them, but never blocks one,
// because these hours are unofficial and change (holidays, breaks, library weeks). A room the
// admin has closed for real uses rooms.is_open in the database instead (#68).
//
// Keys are the building names exactly as in the rooms table (supabase/rooms.sql); a building
// with no entry shows no hours and gets no warnings. buildingHours.test.ts checks every key
// matches a seeded room.
//
// How to read an entry:
//   week: [Sun, Mon, Tue, Wed, Thu, Fri, Sat]. "07:00-17:00" is 7 AM to 5 PM (24-hour clock).
//         A close time at or before the open time runs past midnight ("07:30-02:00" closes at
//         2 AM the next morning). "24h" is open all day. null is closed all day.
//   term:   the usual weekly hours, used on any date the lines below don't cover.
//   breaks: weekly hours for a date range (both dates included), e.g. winter break.
//   closed: dates (or ranges) when it's closed all day, e.g. university holidays.
//   unlisted: date ranges whose hours aren't known: no hours shown, no warnings (as if no entry).
// Dates are campus dates, "YYYY-MM-DD".
//
// Updating: when a new semester or break schedule comes out, add a breaks line (or change term),
// and add its holidays to closed. Past lines can stay; they never match again.

export type DayHours = string | null; // "HH:MM-HH:MM", "24h", or null (closed)
export type Week = [DayHours, DayHours, DayHours, DayHours, DayHours, DayHours, DayHours];
export type DateRange = { from: string; to: string };

export type BuildingHours = {
  source: string; // where the hours came from, so they can be checked again
  term: Week;
  breaks?: (DateRange & { week: Week })[];
  closed?: (string | DateRange)[];
  unlisted?: DateRange[];
};

// Registrar's Classroom Pool Building Schedule. Its "DAY HOURS" columns, Mon-Sun.
const REGISTRAR = "https://registrar.osu.edu/staff-resources/class-catalog-and-space/classroom-pool-building-schedule/";
// Winter Break 2026-2027 schedule: December 21, 2026 - January 10, 2027.
const WINTER_BREAK_2026 = { from: "2026-12-21", to: "2027-01-10" };
// The registrar's university holidays in that break ("no classes, offices closed").
const UNIVERSITY_HOLIDAYS_2026 = ["2026-12-24", "2026-12-25", { from: "2026-12-28", to: "2026-12-31" }, "2027-01-01"];
// Most classroom buildings over winter break: weekdays 7 AM to 5 PM, closed at weekends.
const WEEKDAYS_7_TO_5: Week = [null, "07:00-17:00", "07:00-17:00", "07:00-17:00", "07:00-17:00", "07:00-17:00", null];

// Term hours below are the Autumn 2026 schedule (August 25 - December 9, 2026). No Spring 2027
// schedule was published on 2026-12-18; from January 11 these stay in use until one is added.
export const BUILDING_HOURS: Record<string, BuildingHours> = {
  "Agricultural Administration": {
    source: REGISTRAR,
    term: [null, "07:00-20:00", "07:00-18:00", "07:00-18:00", "07:00-18:00", "07:00-17:00", null],
    breaks: [{ ...WINTER_BREAK_2026, week: [null, "07:00-18:00", "07:00-18:00", "07:00-18:00", "07:00-18:00", "07:00-17:00", null] }],
    closed: UNIVERSITY_HOLIDAYS_2026,
  },
  "Knowlton Hall": { // "Knowlton Architecture Building" on the registrar's page
    source: REGISTRAR,
    term: [null, "07:00-20:30", "07:00-19:30", "05:30-19:30", "07:00-20:00", "07:00-18:00", null],
    breaks: [{ ...WINTER_BREAK_2026, week: WEEKDAYS_7_TO_5 }],
    closed: UNIVERSITY_HOLIDAYS_2026,
  },
  "Arps Hall": {
    source: REGISTRAR,
    term: [null, "07:00-21:30", "07:00-21:30", "07:00-21:30", "07:00-20:30", "07:00-17:00", "08:30-16:00"],
    breaks: [{ ...WINTER_BREAK_2026, week: WEEKDAYS_7_TO_5 }],
    closed: UNIVERSITY_HOLIDAYS_2026,
  },
  "Denney Hall": {
    source: REGISTRAR,
    term: [null, "07:00-19:00", "07:00-20:00", "07:00-19:00", "07:00-20:00", "07:00-17:30", null],
    breaks: [{ ...WINTER_BREAK_2026, week: WEEKDAYS_7_TO_5 }],
    closed: UNIVERSITY_HOLIDAYS_2026,
  },
  "Dulles Hall": {
    source: REGISTRAR,
    term: [null, "07:00-17:30", "07:00-17:30", "06:30-17:30", "07:00-17:30", "07:00-17:30", null],
    breaks: [{ ...WINTER_BREAK_2026, week: WEEKDAYS_7_TO_5 }],
    closed: UNIVERSITY_HOLIDAYS_2026,
  },
  "University Hall": {
    source: REGISTRAR,
    term: [null, "07:00-20:00", "07:00-19:00", "07:00-19:00", "07:00-19:00", "07:00-17:00", null],
    breaks: [{ ...WINTER_BREAK_2026, week: WEEKDAYS_7_TO_5 }],
    closed: UNIVERSITY_HOLIDAYS_2026,
  },
  "PAES Building": { // "Physical Activity and Educational Services" on the registrar's page
    source: REGISTRAR,
    term: ["10:00-22:30", "05:00-22:30", "05:00-22:30", "05:00-22:30", "05:00-22:30", "05:00-20:30", null],
    breaks: [{ ...WINTER_BREAK_2026, week: [null, "05:00-19:00", "05:00-19:00", "05:00-19:00", "05:00-19:00", "05:00-19:00", null] }],
    closed: UNIVERSITY_HOLIDAYS_2026,
  },
  // Not on the registrar's schedule; hours given by the developer on 2026-12-18.
  "Gerlach Hall": {
    source: "developer, 2026-12-18",
    term: ["07:00-19:00", "07:00-22:00", "07:00-22:00", "07:00-22:00", "07:00-22:00", "07:00-18:00", "07:00-19:00"],
  },
  "Ohio Union": {
    source: "https://ohiounion.osu.edu/visiting/hours",
    // "Regular Building Hours"
    term: ["10:00-23:00", "08:00-23:00", "08:00-23:00", "08:00-23:00", "08:00-23:00", "08:00-23:00", "10:00-23:00"],
    // "Academic Break and Summer Hours", on its "2026-2027 Applicable Dates" (which include the
    // 8 PM close on the eve of holiday periods).
    breaks: [
      { from: "2026-12-17", to: "2027-01-09" }, // Winter Break
      { from: "2027-01-17", to: "2027-01-18" }, // MLK Jr Day
      { from: "2027-03-12", to: "2027-03-20" }, // Spring Break
      { from: "2027-05-04", to: "2027-08-20" }, // Summer
      { from: "2027-09-05", to: "2027-09-06" }, // Labor Day
      { from: "2027-10-13", to: "2027-10-16" }, // Fall Break
      { from: "2027-11-10", to: "2027-11-11" }, // Veterans Day
    ].map((r) => ({ ...r, week: ["10:00-20:00", "08:00-20:00", "08:00-20:00", "08:00-20:00", "08:00-20:00", "08:00-20:00", "10:00-20:00"] as Week })),
    // "Closed on the following federal and university holidays" (from 2026-12-18 on)
    closed: [
      { from: "2026-12-24", to: "2027-01-03" }, // Christmas, University Winter Recess, New Year's Day
      "2027-05-31",                             // Memorial Day
      { from: "2027-06-18", to: "2027-06-19" }, // Juneteenth
      { from: "2027-07-04", to: "2027-07-05" }, // Independence Day
    ],
  },
  // The libraries: library.osu.edu only shows the current week, so these were given by the
  // developer on 2026-12-18.
  "18th Ave Library": {
    source: "developer, 2026-12-18",
    // Open 24 hours on weekdays (Friday ends at midnight); 7 AM to midnight at weekends.
    // Sunday's midnight runs straight into Monday's 24 hours.
    term: ["07:00-00:00", "24h", "24h", "24h", "24h", "24h", "07:00-00:00"],
    closed: [{ from: "2026-12-24", to: "2027-01-03" }], // winter break; open again Monday Jan 4
  },
  "Thompson Library": {
    source: "developer, 2026-12-18",
    // From Monday Jan 11, 2027 (spring term).
    term: ["11:00-00:00", "07:30-00:00", "07:30-00:00", "07:30-00:00", "07:30-00:00", "07:30-22:00", "08:00-22:00"],
    breaks: [
      // Sunday Jan 3 opens at 11; the weekdays after it at 7:30.
      { from: "2027-01-03", to: "2027-01-08", week: ["11:00-18:00", "07:30-18:00", "07:30-18:00", "07:30-18:00", "07:30-18:00", "07:30-18:00", "07:30-18:00"] },
      { from: "2027-01-09", to: "2027-01-10", week: ["11:00-18:00", "11:00-18:00", "11:00-18:00", "11:00-18:00", "11:00-18:00", "11:00-18:00", "11:00-18:00"] },
    ],
    closed: [{ from: "2026-12-24", to: "2027-01-02" }], // open again Sunday Jan 3
    unlisted: [{ from: "2026-12-18", to: "2026-12-23" }], // abbreviated break hours, not tracked
  },
};
