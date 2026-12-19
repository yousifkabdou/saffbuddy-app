import { BUILDING_HOURS, BuildingHours, DayHours } from "@/data/buildingHours";
import { CAMPUS_TIME_ZONE } from "@/lib/campusTime";

// Reads src/data/buildingHours.ts: what a building's hours are on a given day, whether it's open
// now, and whether a request's start time needs a warning. Warnings only, never a block (see the
// data file for why). Everything is in campus time, whatever zone the phone is set to.

// A request should leave this long before the building closes: about the length of a prayer.
export const CLOSING_MARGIN_MINUTES = 10;

const DAY_MINUTES = 24 * 60;

type Table = Record<string, BuildingHours>;
type Interval = [number, number]; // minutes after campus midnight, start included, end not

// The campus date ("YYYY-MM-DD") and minutes after campus midnight of an instant.
// hourCycle h23 so midnight reads 0, not 24.
const clockParts = new Intl.DateTimeFormat("en-US", {
  timeZone: CAMPUS_TIME_ZONE, year: "numeric", month: "2-digit", day: "2-digit",
  hour: "2-digit", minute: "2-digit", hourCycle: "h23",
});
function campusClock(at: Date): { date: string; minutes: number } {
  const parts = clockParts.formatToParts(at);
  const get = (type: string) => parts.find((p) => p.type === type)?.value ?? "";
  return {
    date: `${get("year")}-${get("month")}-${get("day")}`,
    minutes: Number(get("hour")) * 60 + Number(get("minute")),
  };
}

// Calendar arithmetic on "YYYY-MM-DD" strings, done in UTC so no time zone or DST is involved.
function toUtc(date: string) {
  const [y, m, d] = date.split("-").map(Number);
  return new Date(Date.UTC(y, m - 1, d));
}
function addDays(date: string, days: number) {
  const t = toUtc(date);
  t.setUTCDate(t.getUTCDate() + days);
  return t.toISOString().slice(0, 10);
}
const weekday = (date: string) => toUtc(date).getUTCDay(); // 0 = Sunday

// "07:30-02:00" -> [450, 120]; "24h" -> "all day". Exported for the data file's test.
export function parseDayHours(hours: string): Interval | "all day" {
  if (hours === "24h") return "all day";
  const match = /^(\d\d):(\d\d)-(\d\d):(\d\d)$/.exec(hours);
  if (!match) throw new Error(`Bad building hours: "${hours}"`);
  const [h1, m1, h2, m2] = match.slice(1).map(Number);
  if (h1 > 23 || h2 > 23 || m1 > 59 || m2 > 59) throw new Error(`Bad building hours: "${hours}"`);
  return [h1 * 60 + m1, h2 * 60 + m2];
}

const inRange = (date: string, from: string, to: string) => date >= from && date <= to; // ISO dates sort as text

// Closed all day by date (a holiday), as opposed to a weekday it's never open.
function closedOnDate(b: BuildingHours, date: string) {
  return (b.closed ?? []).some((c) => (typeof c === "string" ? c === date : inRange(date, c.from, c.to)));
}

// The building's own hours for a date: a closed date wins, then a break covering it, then term.
function hoursOn(b: BuildingHours, date: string): DayHours {
  if (closedOnDate(b, date)) return null;
  const period = (b.breaks ?? []).find((p) => inRange(date, p.from, p.to));
  return (period?.week ?? b.term)[weekday(date)];
}

// When the building is open during a date, as intervals within that day. Includes the end of the
// day before's hours when they ran past midnight (open until 2 AM covers 00:00-02:00 today).
function openIntervals(b: BuildingHours, date: string): Interval[] {
  const out: Interval[] = [];
  const yesterday = hoursOn(b, addDays(date, -1));
  if (yesterday) {
    const y = parseDayHours(yesterday);
    if (y !== "all day" && y[1] <= y[0] && y[1] > 0) out.push([0, y[1]]);
  }
  const today = hoursOn(b, date);
  if (today) {
    const t = parseDayHours(today);
    if (t === "all day") out.push([0, DAY_MINUTES]);
    else out.push([t[0], t[1] > t[0] ? t[1] : DAY_MINUTES]); // past midnight: open to the end of today
  }
  return out;
}

// "7:00 AM", "midnight". Built from minutes, so it's campus time whatever the phone's zone.
function timeLabel(minutes: number) {
  const m = minutes % DAY_MINUTES;
  if (m === 0) return "midnight";
  const h = Math.floor(m / 60);
  return `${h % 12 === 0 ? 12 : h % 12}:${String(m % 60).padStart(2, "0")} ${h < 12 ? "AM" : "PM"}`;
}

// "7:00 AM – 5:00 PM", "open 24 hours" or "closed": a date's own hours.
function dayLabel(hours: DayHours) {
  if (!hours) return "closed";
  const h = parseDayHours(hours);
  return h === "all day" ? "open 24 hours" : `${timeLabel(h[0])} – ${timeLabel(h[1])}`;
}

// How long the building stays open after `minutes` on `date`, and when it closes; null if it's
// closed then. Follows on into the next day when it's open across midnight.
function untilClose(b: BuildingHours, date: string, minutes: number): { left: number; closesAt: number } | null {
  const now = openIntervals(b, date).find(([s, e]) => minutes >= s && minutes < e);
  if (!now) return null;
  if (now[1] < DAY_MINUTES) return { left: now[1] - minutes, closesAt: now[1] };
  // Open to the end of the day: it closes at midnight unless the next day carries on from 00:00.
  const next = openIntervals(b, addDays(date, 1)).find(([s]) => s === 0);
  if (!next) return { left: DAY_MINUTES - minutes, closesAt: 0 };
  // Open past midnight. Two days of 24 hours is far enough to say "not closing soon".
  return { left: DAY_MINUTES - minutes + next[1], closesAt: next[1] };
}

// The building's hours for that date, or undefined when it has none: no entry at all, or the date
// is in one of its unlisted ranges. Either way the app shows nothing and warns about nothing.
function knownHours(table: Table, building: string, date: string): BuildingHours | undefined {
  const b = table[building];
  if (!b || (b.unlisted ?? []).some((r) => inRange(date, r.from, r.to))) return undefined;
  return b;
}

// For the room panel: "Hours today: 7:00 AM – 5:00 PM". null when the building has no hours.
export function todayHoursLabel(building: string, now: Date, table: Table = BUILDING_HOURS): string | null {
  const { date } = campusClock(now);
  const b = knownHours(table, building, date);
  if (!b) return null;
  return `Hours today: ${dayLabel(hoursOn(b, date))}`;
}

// For the map pin: true or false, or null when the building has no hours (show it as usual).
export function isOpenNow(building: string, now: Date, table: Table = BUILDING_HOURS): boolean | null {
  const { date, minutes } = campusClock(now);
  const b = knownHours(table, building, date);
  if (!b) return null;
  return untilClose(b, date, minutes) !== null;
}

// A warning to show before posting a request that starts at `start`, or null if there's nothing
// to say: the building is open then and stays open CLOSING_MARGIN_MINUTES or more, or it has no hours.
export function startWarning(building: string, start: Date, now: Date, table: Table = BUILDING_HOURS): string | null {
  const { date, minutes } = campusClock(start);
  const b = knownHours(table, building, date);
  if (!b) return null;
  const open = untilClose(b, date, minutes);
  if (open) {
    if (open.left >= CLOSING_MARGIN_MINUTES) return null;
    return `${building} usually closes at ${timeLabel(open.closesAt)}, ` +
      `${open.left} minute${open.left === 1 ? "" : "s"} after your request starts.`;
  }
  // Closed at the start time. Requests start at most 45 minutes ahead, so it's today or tomorrow.
  const day = date === campusClock(now).date ? "today" : "tomorrow";
  const hours = hoursOn(b, date);
  if (!hours) return `${building} is usually closed ${day}.`;
  const dayName = day === "today" ? "Today's" : "Tomorrow's";
  return `${building} is usually closed at ${timeLabel(minutes)}. ${dayName} hours: ${dayLabel(hours)}.`;
}
