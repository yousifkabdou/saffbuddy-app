// Where tapping a notification takes the user, from the "kind" in its data. A pure function so
// every kind can be tested without a phone (the tap itself is wired up in src/hooks/usePushTaps.ts).
//
// Server pushes carry only title, body and kind (docs/adr/0003): no room or request id. So "show
// mine" can't name the request; the Requests tab works out which one is the user's after loading.

export type PushDestination = {
  pathname: "/requests";
  // show=mine: scroll to the user's own request (or the one they joined), if they're still in one.
  params: { show?: "mine" };
};

// Kinds about a request the user is in. The rest ("new_request": they aren't in one) just open the list.
// The kinds the server sends, and their copy, are in send_push() in supabase/pushes.sql.
const ABOUT_MY_REQUEST = new Set(["joined", "left", "left_alone", "now_yours", "now_yours_alone"]);

export function pushDestination(data: unknown): PushDestination | null {
  const kind = typeof data === "object" && data !== null ? (data as { kind?: unknown }).kind : undefined;
  // No kind: not one of ours, so leave the app wherever it opens.
  if (typeof kind !== "string" || kind === "") return null;
  if (ABOUT_MY_REQUEST.has(kind)) return { pathname: "/requests", params: { show: "mine" } };
  // A kind this version doesn't know (a newer server): every server push is about requests.
  return { pathname: "/requests", params: {} };
}
