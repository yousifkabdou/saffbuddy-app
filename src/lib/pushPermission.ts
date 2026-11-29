// What to do about notifications, from what iOS says about the permission. A pure function so
// every case can be tested without a phone. (Kept apart from pushTokens.ts, which needs native code.)

export type PushStep = "ask" | "register" | "remove";

export type PushPermission = {
  status: "granted" | "denied" | "undetermined";
  granted: boolean;
  canAskAgain: boolean;
};

export function pushStepFor(p: PushPermission): PushStep {
  // iOS keeps the answer itself and never shows its prompt twice, so "undetermined" is exactly
  // "never asked": the first map visit after the welcome screen, or an existing user's next launch.
  // No flag of our own is needed.
  if (p.status === "undetermined" && p.canAskAgain) return "ask";
  if (p.granted) return "register";
  // Refused, or turned off later in iOS Settings: the server shouldn't keep a token for this phone.
  return "remove";
}
