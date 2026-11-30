import { LOCAL_KINDS } from "@/lib/localReminders";

// Where tapping a notification takes the user, from the "kind" in its data. A pure function so
// every kind can be tested without a phone (the tap itself is wired up in src/hooks/usePushTaps.ts).
//
// Server pushes carry only title, body and kind (docs/adr/0003): no room or request id. So "show
// mine" can't name the request; the Requests tab works out which one is the user's after loading.

// show=mine: scroll to the user's own request (or the one they joined), if they're still in one.
export type RequestsTabParams = { show?: "mine" };
// room: open that room's panel on the map (the start reminder's room), once the rooms have loaded.
export type MapParams = { room?: string };

export type PushDestination =
  | { pathname: "/requests"; params: RequestsTabParams }
  | { pathname: "/"; params: MapParams }; // "/" is the map

// Kinds about a request the user is in. The rest ("new_request": they aren't in one) just open the list.
// The kinds the server sends, and their copy, are in send_push() in supabase/pushes.sql.
const ABOUT_MY_REQUEST = new Set(["joined", "left", "left_alone", "now_yours", "now_yours_alone"]);

export function pushDestination(data: unknown): PushDestination | null {
  const kind = typeof data === "object" && data !== null ? (data as { kind?: unknown }).kind : undefined;
  // No kind: not one of ours, so leave the app wherever it opens.
  if (typeof kind !== "string" || kind === "") return null;
  if (ABOUT_MY_REQUEST.has(kind)) return { pathname: "/requests", params: { show: "mine" } };
  // Reminders the phone scheduled itself (src/lib/localReminders.ts), so they may name the room.
  if (kind === LOCAL_KINDS.startReminder) {
    const roomId = (data as { roomId?: unknown }).roomId;
    return { pathname: "/", params: typeof roomId === "string" && roomId !== "" ? { room: roomId } : {} };
  }
  if (kind === LOCAL_KINDS.prayer) return { pathname: "/", params: {} };
  // A kind this version doesn't know (a newer server): every server push is about requests.
  return { pathname: "/requests", params: {} };
}
