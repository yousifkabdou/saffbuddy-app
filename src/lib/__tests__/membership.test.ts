import { describe, expect, it } from "@jest/globals";
import { PrayerRequest } from "@/data/request";
import { joinableInRoom, leaveKind, leaveOutcome, membership } from "@/lib/membership";
import { ALREADY_STARTED_ERROR, HANDED_OVER_ERROR, NOTHING_DELETED_ERROR, TOO_SOON_ERROR } from "@/lib/errors";

const MINUTE = 60 * 1000;
const now = Date.UTC(2026, 10, 23, 18, 0); // fixed instant, so the tests don't depend on the real clock
const startingIn = (minutes: number) => new Date(now + minutes * MINUTE).toISOString();

const mine: PrayerRequest = { id: "mine", room_id: "r1", start_time: startingIn(10) };
const theirs: PrayerRequest = { id: "theirs", room_id: "r2", start_time: startingIn(10) };
const none = { myRequestId: null, myJoinedId: null, doneId: null, now };

describe("membership", () => {
  it("own request before it starts is active", () => {
    const m = membership({ ...none, requests: [mine, theirs], myRequestId: "mine" });
    expect(m.activeRequestRow).toBe(mine);
    expect(m.finishingRow).toBeUndefined();
  });

  it("own request after Done is finishing, not active (no Cancel on a prayer that happened)", () => {
    const m = membership({ ...none, requests: [mine], myRequestId: "mine", doneId: "mine" });
    expect(m.activeRequestRow).toBeUndefined();
    expect(m.finishingRow).toBe(mine);
  });

  it("joined request past expiry (8 min) is finishing", () => {
    const old = { ...theirs, start_time: startingIn(-8) };
    const m = membership({ ...none, requests: [old], myJoinedId: "theirs" });
    expect(m.activeJoinedRow).toBeUndefined();
    expect(m.finishingRow).toBe(old);
  });

  it("joined request just before expiry is still active", () => {
    const recent = { ...theirs, start_time: new Date(now - 8 * MINUTE + 1).toISOString() };
    expect(membership({ ...none, requests: [recent], myJoinedId: "theirs" }).activeJoinedRow).toBe(recent);
  });

  it("an id pointing at a row that's no longer in the list gives nothing", () => {
    const m = membership({ ...none, requests: [theirs], myRequestId: "gone", myJoinedId: "gone too" });
    expect(m).toEqual({
      myRequestRow: undefined, myJoinedRow: undefined,
      activeRequestRow: undefined, activeJoinedRow: undefined, finishingRow: undefined,
    });
  });

  it("holding both a request and a join: both show as active (the database now prevents this)", () => {
    const m = membership({ ...none, requests: [mine, theirs], myRequestId: "mine", myJoinedId: "theirs" });
    expect(m.activeRequestRow).toBe(mine);
    expect(m.activeJoinedRow).toBe(theirs);
  });

  it("with nothing loaded, the user is in nothing", () => {
    expect(membership({ ...none, requests: [] }).finishingRow).toBeUndefined();
  });
});

// The red button's wording follows what leave_request() (supabase/joins.sql) will do.
describe("leaveKind", () => {
  it("a requester alone cancels (the request is deleted for everyone)", () => {
    expect(leaveKind(true, 0)).toBe("cancel");
  });

  it("a requester with joiners leaves (the earliest joiner takes over)", () => {
    expect(leaveKind(true, 1)).toBe("leave");
    expect(leaveKind(true, 3)).toBe("leave");
  });

  it("a joiner always leaves, whatever the count", () => {
    expect(leaveKind(false, 0)).toBe("leave");
    expect(leaveKind(false, 2)).toBe("leave");
  });
});

describe("joinableInRoom", () => {
  const at = (id: string, room: string, minutes: number): PrayerRequest => ({ id, room_id: room, start_time: startingIn(minutes) });

  it("offers someone else's request in the room", () => {
    const r = at("a", "r1", 10);
    expect(joinableInRoom([r], "r1", now, [null, null])).toBe(r);
  });

  it("offers nothing when the room has no requests (the panel shows Request)", () => {
    expect(joinableInRoom([at("a", "r2", 10)], "r1", now, [null, null])).toBeUndefined();
    expect(joinableInRoom([], "r1", now, [null, null])).toBeUndefined();
  });

  it("never offers the user's own request or the one they joined", () => {
    expect(joinableInRoom([at("mine", "r1", 10)], "r1", now, ["mine", null])).toBeUndefined();
    expect(joinableInRoom([at("joined", "r1", 10)], "r1", now, [null, "joined"])).toBeUndefined();
  });

  it("still offers one that started under 2 minutes ago, but not past the join cutoff", () => {
    const justStarted = at("a", "r1", -1);
    expect(joinableInRoom([justStarted], "r1", now, [null, null])).toBe(justStarted);
    expect(joinableInRoom([at("b", "r1", -2)], "r1", now, [null, null])).toBeUndefined();
  });

  it("picks the soonest when the room already has several", () => {
    const later = at("later", "r1", 30);
    const sooner = at("sooner", "r1", 5);
    expect(joinableInRoom([later, sooner], "r1", now, [null, null])).toBe(sooner);
  });

  it("skips a closed one and offers the next that can still be joined", () => {
    const started = at("started", "r1", -5);
    const next = at("next", "r1", 15);
    expect(joinableInRoom([started, next], "r1", now, [null, null])).toBe(next);
  });
});

// What the app does with leave_request()'s answer (supabase/joins.sql).
describe("leaveOutcome", () => {
  it("left and cancelled: out of it, no message", () => {
    expect(leaveOutcome("left", "leave")).toEqual({ out: true, error: null });
    expect(leaveOutcome("cancelled", "cancel")).toEqual({ out: true, error: null });
  });

  it("handed over after tapping Leave: out of it, no message (that's what Leave said it would do)", () => {
    expect(leaveOutcome("handed_over", "leave")).toEqual({ out: true, error: null });
  });

  it("handed over after tapping Cancel: out of it, but told it carries on with someone else", () => {
    expect(leaveOutcome("handed_over", "cancel")).toEqual({ out: true, error: HANDED_OVER_ERROR });
  });

  it("too_late: still in it, told it's already started", () => {
    expect(leaveOutcome("too_late", "cancel")).toEqual({ out: false, error: ALREADY_STARTED_ERROR });
    expect(leaveOutcome("too_late", "leave")).toEqual({ out: false, error: ALREADY_STARTED_ERROR });
  });

  // #67: a cancel within 2 minutes of posting is refused; nothing changed on the server.
  it("too_soon: still in it, told to wait", () => {
    expect(leaveOutcome("too_soon", "cancel")).toEqual({ out: false, error: TOO_SOON_ERROR });
  });

  // The button said Leave (a joiner was showing), but they left just before the tap, so the server
  // treated it as a cancel and refused it as too soon.
  it("too_soon after tapping Leave: same", () => {
    expect(leaveOutcome("too_soon", "leave")).toEqual({ out: false, error: TOO_SOON_ERROR });
  });

  it("null (wasn't in a request any more): told nothing was removed", () => {
    expect(leaveOutcome(null, "cancel")).toEqual({ out: false, error: NOTHING_DELETED_ERROR });
  });
});
