import { PrayerRequest } from "@/data/request";
import { ALREADY_STARTED_ERROR, AppError, HANDED_OVER_ERROR, NOTHING_DELETED_ERROR, TOO_SOON_ERROR } from "@/lib/errors";
import { isExpired, isInProgress } from "@/lib/requestTime";

// What the user is "in" right now, worked out from the loaded data and the clock.
// Every screen picks its buttons from this, so it's a pure function with tests
// (src/lib/__tests__/membership.test.ts) instead of logic buried in a hook.
export type Membership = {
  myRequestRow?: PrayerRequest;     // the user's own request, if it's in the list
  myJoinedRow?: PrayerRequest;      // the request the user joined, if it's in the list
  activeRequestRow?: PrayerRequest; // own request, not Done and not expired: show Cancel/Done
  activeJoinedRow?: PrayerRequest;  // joined request, not Done and not expired: show Leave/Done
  // Finished (Done or expired) but not yet deleted by the server. Until then the database
  // still sees the user in it, so posting or joining would be refused.
  finishingRow?: PrayerRequest;
};

export function membership({ requests, myRequestId, myJoinedId, doneId, now }: {
  requests: PrayerRequest[];
  myRequestId: string | null;
  myJoinedId: string | null;
  doneId: string | null; // the request the user tapped Done on (hidden on this phone only)
  now: number;
}): Membership {
  // undefined if they have none, or if the id is stale and that row is no longer in the list.
  const myRequestRow = requests.find((r) => r.id === myRequestId);
  const myJoinedRow = requests.find((r) => r.id === myJoinedId);

  const isFinished = (row: PrayerRequest) => row.id === doneId || isExpired(row.start_time, now);
  const activeRequestRow = myRequestRow && !isFinished(myRequestRow) ? myRequestRow : undefined;
  const activeJoinedRow = myJoinedRow && !isFinished(myJoinedRow) ? myJoinedRow : undefined;
  const finishingRow = (!activeRequestRow && myRequestRow) || (!activeJoinedRow && myJoinedRow) || undefined;

  return { myRequestRow, myJoinedRow, activeRequestRow, activeJoinedRow, finishingRow };
}

// What tapping the red button will do, so it can say so: "cancel" when the user is the requester
// and nobody has joined (leave_request() deletes the request), "leave" otherwise (a requester with
// joiners hands it over to the earliest joiner; a joiner just leaves). The database decides for
// real at the moment of the tap, so a join that lands just before still gets handed over.
export type LeaveKind = "cancel" | "leave";
export function leaveKind(isRequester: boolean, joiners: number): LeaveKind {
  return isRequester && joiners === 0 ? "cancel" : "leave";
}

// What leave_request() (supabase/joins.sql) answered for Leave/Cancel.
export type LeaveResult = "left" | "cancelled" | "handed_over" | "too_late" | "too_soon" | null;

// What the app does with that answer: whether the user is out of the request now, and what to tell them.
//   left / cancelled / handed_over: they're out. A handover after tapping Cancel gets a note: the
//     button said Cancel (nobody had shown up on this phone yet), but someone had just joined.
//   too_late: past the join cutoff; the server's clock decided, not the phone's. Still in it.
//   too_soon: a cancel within 2 minutes of posting (#67). Still in it.
//   null: they weren't in a request any more (cancelled or expired meanwhile).
export function leaveOutcome(result: LeaveResult, action: LeaveKind): { out: boolean; error: AppError | null } {
  switch (result) {
    case "left":
    case "cancelled":
      return { out: true, error: null };
    case "handed_over":
      return { out: true, error: action === "cancel" ? HANDED_OVER_ERROR : null };
    case "too_late":
      return { out: false, error: ALREADY_STARTED_ERROR };
    case "too_soon":
      return { out: false, error: TOO_SOON_ERROR };
    default:
      return { out: false, error: NOTHING_DELETED_ERROR };
  }
}

// The request the map should offer to Join in a room, instead of posting a second one there.
// Two requests in one room split one group of people into two (and the tally counts two
// congregations of 2 instead of one of 4), so joining is the default. Only requests that can
// still be joined count (before the join cutoff, which also rules out expired ones), never the
// user's own. If there are several, the one starting soonest: it's the group gathering first.
export function joinableInRoom(requests: PrayerRequest[], roomId: string, now: number,
  myIds: (string | null)[]): PrayerRequest | undefined {
  return requests
    .filter((r) => r.room_id === roomId && !myIds.includes(r.id) && !isInProgress(r.start_time, now))
    .sort((a, b) => new Date(a.start_time).getTime() - new Date(b.start_time).getTime())[0];
}
