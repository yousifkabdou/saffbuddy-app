// The two parts of supabase.auth this needs. Passed in (rather than imported) so tests can
// use a stand-in instead of the real Supabase client.
export type SignOutAuth = {
  signOut(options?: { scope?: "global" | "local" | "others" }): Promise<{ error: unknown }>;
  onAuthStateChange(callback: (event: string) => void): { data: { subscription: { unsubscribe(): void } } };
};

// Signs out of this phone only (other phones stay signed in). Resolves true when the phone
// no longer has a login, false when it's still signed in.
//
// Why not just check signOut's error: auth-js returns an error in two different situations.
//   - Offline with a fresh token: the server logout call fails, but it clears the phone anyway.
//     (Right after sign-in, which is when setup is shown, this is the usual offline case.)
//   - Offline with an expired token: it can't load the session, so it returns before clearing.
// What tells them apart is the SIGNED_OUT event, which auth-js sends only when it actually
// clears the phone, and before signOut resolves.
export async function signOutThisPhone(auth: SignOutAuth): Promise<boolean> {
  let cleared = false;
  const { data } = auth.onAuthStateChange(event => {
    if (event === "SIGNED_OUT") cleared = true;
  });
  try {
    const { error } = await auth.signOut({ scope: "local" });
    return cleared || !error;
  } finally {
    data.subscription.unsubscribe();
  }
}
