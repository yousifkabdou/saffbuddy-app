import { supabase } from "@/lib/supabase";
import { isOffline } from "@/lib/network";
import { LocalSwitches, parseLocalSwitches } from "@/lib/notificationSettings";

// Reading and saving the notification switches (the rules are in src/lib/notificationSettings.ts).

// --- On the phone ---
// The phone-only switches, in the same on-phone storage as the login.
const LOCAL_KEY = "saffbuddy.notificationSwitches";
// A copy of the account's "All notifications" switch. The reminders are planned on every app
// open, sometimes offline, so they read this copy instead of asking the server each time.
// Refreshed from the server on every open (refreshAllOnCopy). Missing = on, the default.
const ALL_ON_KEY = "saffbuddy.allNotificationsOn";

export function readLocalSwitches(): LocalSwitches {
  return parseLocalSwitches(localStorage.getItem(LOCAL_KEY));
}

export function saveLocalSwitches(switches: LocalSwitches) {
  localStorage.setItem(LOCAL_KEY, JSON.stringify(switches));
}

export function readAllOnCopy(): boolean {
  return localStorage.getItem(ALL_ON_KEY) !== "false";
}

export function saveAllOnCopy(on: boolean) {
  localStorage.setItem(ALL_ON_KEY, on ? "true" : "false");
}

// Signing out: the copy belongs to the account, so the next person to sign in here starts from
// the default until their own is fetched. The phone-only switches stay: they're this phone's.
export function forgetAllOnCopy() {
  localStorage.removeItem(ALL_ON_KEY);
}

// --- On the account (supabase/notification_settings.sql) ---
export type ServerSwitches = {
  enabled: boolean;      // "All notifications"
  new_request: boolean;  // "Someone posts a request"
  joined: boolean;       // "Someone joins your request"
  someone_left: boolean; // "Someone leaves your request"
};

// The signed-in user's switches, or null if they couldn't be loaded. RLS only returns their own
// row. Also updates this phone's "All notifications" copy.
export async function loadServerSwitches(): Promise<ServerSwitches | null> {
  const before = await signedInUser();
  const { data, error } = await supabase.from("notification_settings")
    .select("enabled, new_request, joined, someone_left").maybeSingle();
  if (error || !data) {
    console.log("couldn't load notification settings:", error?.message ?? "no row");
    return null;
  }
  // Signed out (or someone else signed in) while this was loading: the answer is the old
  // account's, and sign-out already cleared the copy. Don't put it back for the next person.
  if (!before || (await signedInUser()) !== before) return null;
  saveAllOnCopy(data.enabled);
  return data;
}

async function signedInUser(): Promise<string | undefined> {
  const { data } = await supabase.auth.getSession();
  return data.session?.user.id;
}

// Save one switch. Returns whether it was saved. No row updated (RLS hid it, or the row is
// missing) counts as a failure: the screen must not show a switch the server never got.
export async function saveServerSwitch(key: keyof ServerSwitches, value: boolean): Promise<boolean> {
  if (await isOffline()) return false;
  const me = await signedInUser();
  if (!me) return false;
  const { data, error } = await supabase.from("notification_settings")
    .update({ [key]: value }).eq("owner", me).select("owner");
  if (error || !data || data.length === 0) {
    console.log("couldn't save notification setting:", error?.message ?? "no row updated");
    return false;
  }
  // Same check as loadServerSwitches: only keep the copy if this user is still the one signed in.
  if (key === "enabled" && (await signedInUser()) === me) saveAllOnCopy(value);
  return true;
}

// Refresh the "All notifications" copy, so a change made on another phone (or before a reinstall)
// reaches this one's reminders. Called on every app open, before re-planning. If it can't be
// fetched, the last copy is used. Never throws: the re-plan after it must still run.
export async function refreshAllOnCopy(): Promise<void> {
  try {
    if (await isOffline()) return;
    await loadServerSwitches();
  } catch (e) {
    console.log("couldn't refresh notification settings:", e instanceof Error ? e.message : String(e));
  }
}
