import { describe, expect, it } from "@jest/globals";
import { signOutThisPhone, type SignOutAuth } from "@/lib/signOutThisPhone";

// A stand-in for supabase.auth that behaves like auth-js's signOut
// (node_modules/@supabase/auth-js/dist/main/GoTrueClient.js, _signOut):
//   clears: whether it removes the login saved on the phone (which fires SIGNED_OUT)
//   error:  what it returns
function fakeAuth({ clears, error }: { clears: boolean; error: { message: string } | null }) {
  const listeners = new Set<(event: string) => void>();
  const scopes: unknown[] = [];
  const auth: SignOutAuth = {
    onAuthStateChange(callback) {
      listeners.add(callback);
      return { data: { subscription: { unsubscribe: () => listeners.delete(callback) } } };
    },
    async signOut(options) {
      scopes.push(options?.scope);
      if (clears) listeners.forEach(l => l("SIGNED_OUT"));
      return { error };
    },
  };
  return { auth, scopes, listenerCount: () => listeners.size };
}

describe("signOutThisPhone", () => {
  it("signs out of this phone only and reports success when online", async () => {
    const { auth, scopes } = fakeAuth({ clears: true, error: null });
    expect(await signOutThisPhone(auth)).toBe(true);
    expect(scopes).toEqual(["local"]);
  });

  // The usual case on the setup screen: the user only just signed in, so the token is fresh.
  // auth-js then tries the server's logout, which fails offline; it clears the phone anyway
  // but still returns that network error. That must count as signed out.
  it("reports success offline when the phone's login was cleared despite the error", async () => {
    const { auth } = fakeAuth({ clears: true, error: { message: "Network request failed" } });
    expect(await signOutThisPhone(auth)).toBe(true);
  });

  // Left on setup for over an hour, then offline: the token needs a refresh that can't happen,
  // so auth-js gives up before clearing anything. The phone is still signed in, and the screen
  // must not pretend otherwise (relaunching would land back on setup).
  it("reports failure when the phone is still signed in", async () => {
    const { auth } = fakeAuth({ clears: false, error: { message: "Network request failed" } });
    expect(await signOutThisPhone(auth)).toBe(false);
  });

  it("stops listening for auth events once it's done", async () => {
    const { auth, listenerCount } = fakeAuth({ clears: true, error: null });
    await signOutThisPhone(auth);
    expect(listenerCount()).toBe(0);
  });

  // e.g. the phone's storage failing while auth-js removes the login. The setup screen catches
  // the error and shows a message, so it must reach the caller, and the listener must not leak.
  it("passes on an unexpected failure and still stops listening", async () => {
    const { auth, listenerCount } = fakeAuth({ clears: false, error: null });
    auth.signOut = async () => { throw new Error("storage unavailable"); };
    await expect(signOutThisPhone(auth)).rejects.toThrow("storage unavailable");
    expect(listenerCount()).toBe(0);
  });
});
