import Constants from "expo-constants";
import * as Notifications from "expo-notifications";
import { REQUEST_TIMEOUT_MS, supabase } from "@/lib/supabase";
import { isOffline } from "@/lib/network";
import { pushStepFor } from "@/lib/pushPermission";

// This phone's push token, as last saved to the server. Kept on the phone (the same storage as
// the login) so sign-out knows which row to delete without asking Expo again.
const STORED_TOKEN_KEY = "saffbuddy.pushToken";

// One sync at a time. The iOS prompt briefly sends the app to the background, and coming back
// starts another sync (the map re-checks permissions whenever the app becomes active).
// running: the whole sync, which Sign Out waits for. permissionSettled: just its first part.
let running: Promise<void> | null = null;
let permissionSettled: Promise<void> = Promise.resolve();

// Ask for permission if the user has never answered, then save or remove this phone's token.
// Runs on every launch and return to the app: tokens can change, and the user can turn
// notifications on or off in iOS Settings. Never throws: refusing or a failure here must not
// affect anything else in the app.
// Resolves as soon as the permission is settled (asked and answered, or no need to ask); the
// token is saved in the background. Callers only need the permission (to plan the reminders),
// and a slow token save on bad Wi-Fi mustn't hold the reminders back.
export function syncPushToken(): Promise<void> {
  if (!running) {
    let settle!: () => void;
    permissionSettled = new Promise((resolve) => { settle = resolve; });
    // settle() again at the end covers a sync that failed before reaching it.
    running = doSync(settle).finally(() => { settle(); running = null; });
  }
  return permissionSettled;
}

async function doSync(permissionDone: () => void) {
  try {
    let perm = await Notifications.getPermissionsAsync();
    let step = pushStepFor(perm);
    if (step === "ask") {
      perm = await Notifications.requestPermissionsAsync();
      step = perm.granted ? "register" : "remove";
    }
    permissionDone();
    if (step === "remove") {
      await removeStoredToken();
      return;
    }

    // projectId tells Expo which app the token is for; it comes from app.json (extra.eas).
    const projectId = Constants.expoConfig?.extra?.eas?.projectId;
    const { data: token } = await withTimeout(Notifications.getExpoPushTokenAsync({ projectId }));
    const { error } = await supabase.rpc("register_push_token", { p_token: token });
    // Never log the token itself: it's the address for this phone's notifications.
    if (error) {
      console.log("couldn't save push token:", error.message);
      return; // tried again on the next launch
    }
    // The token changed: delete the old row so nothing is sent to an address that no longer works.
    // The new token is only stored once that worked; otherwise the phone would forget the old
    // one and its row could never be cleaned up. Next launch tries again.
    const previous = localStorage.getItem(STORED_TOKEN_KEY);
    if (previous && previous !== token) {
      const { error: oldError } = await supabase.from("push_tokens").delete().eq("token", previous);
      if (oldError) {
        console.log("couldn't delete old push token:", oldError.message);
        return;
      }
    }
    localStorage.setItem(STORED_TOKEN_KEY, token);
  } catch (e) {
    // Expo Go, a simulator, or Expo's token service unreachable. Notifications just stay off.
    console.log("push setup failed:", e instanceof Error ? e.message : String(e));
  }
}

// The token fetch asks Expo's servers and has no timeout of its own: on bad Wi-Fi or a captive
// portal it can wait forever, and Sign Out waits for this sync. Give up after the same time as
// any other request (the Supabase calls already time out through fetchWithTimeout). A token that
// arrives later is ignored: by then this sync has ended, and Sign Out may have deleted the row.
function withTimeout<T>(promise: Promise<T>): Promise<T> {
  let timer: ReturnType<typeof setTimeout> | undefined;
  const timeout = new Promise<never>((_resolve, reject) => {
    timer = setTimeout(() => reject(new Error("push token request timed out")), REQUEST_TIMEOUT_MS);
  });
  return Promise.race([promise, timeout]).finally(() => clearTimeout(timer));
}

// Delete this phone's token from the server, so the account's pushes stop coming here.
// Called before signing out, while the session can still prove whose row it is.
// If it fails (offline), sign-out goes ahead anyway: the row is taken over by whoever signs in
// on this phone next (register_push_token in supabase/push_tokens.sql).
export async function removeThisDeviceToken(): Promise<void> {
  // Let a sync that's already running finish first. Otherwise it could save the token again
  // just after this deleted it, and the signed-out account's pushes would keep coming here.
  if (running) await running;
  await removeStoredToken();
}

// The delete itself. doSync calls this directly: waiting on `running` from inside the
// running sync would wait for itself forever.
async function removeStoredToken() {
  const token = localStorage.getItem(STORED_TOKEN_KEY);
  if (!token) return;
  // Offline, skip straight away instead of making sign-out wait for a request that can't work.
  if (await isOffline()) return;
  const { error } = await supabase.from("push_tokens").delete().eq("token", token);
  if (error) {
    console.log("couldn't delete push token:", error.message);
    return; // keep it stored, so a later attempt still knows which row
  }
  localStorage.removeItem(STORED_TOKEN_KEY);
}

// After account deletion: the database already deleted the rows with the account, so only
// the copy on the phone is left to clear.
export function forgetThisDeviceToken() {
  localStorage.removeItem(STORED_TOKEN_KEY);
}
