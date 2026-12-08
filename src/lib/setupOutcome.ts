import { CHECK_VIOLATION, isNetworkError, NO_CONNECTION, UNIQUE_VIOLATION, type AppError } from "@/lib/errors";

// Where the setup screen goes after trying to save the profile, or what it says if it can't.
// A pure function so each case can be tested without rendering the screen.
//   welcome: the profile was just created, so this is a new user (the only way to reach Welcome)
//   home:    a profile already existed (UNIQUE_VIOLATION), so they aren't new
export type SetupOutcome = { go: "welcome" } | { go: "home" } | { error: string };

// What setup does with getSession()'s result before saving:
//   userId:     signed in, go ahead and save
//   error:      the session couldn't be checked over the network, so stay and say so
//   go "login": the session really is gone (signed out elsewhere, refresh token refused)
export type SessionCheck = { userId: string } | { go: "login" } | { error: string };

// `name` is set on Supabase auth errors; "AuthRetryableFetchError" means the token refresh never
// got a usable answer (no network, timeout, or a 5xx). auth-js keeps the session on the phone in
// that case and returns session null for now, so login would be the wrong place to send them:
// with no network they couldn't get a code there either.
export type SessionError = AppError & { name?: string };

export function sessionCheck(userId: string | undefined, error: SessionError | null): SessionCheck {
  if (userId) return { userId };
  if (error && (error.name === "AuthRetryableFetchError" || isNetworkError(error))) return { error: NO_CONNECTION };
  return { go: "login" };
}

export function setupOutcome(insertError: AppError | null): SetupOutcome {
  if (!insertError) return { go: "welcome" };
  if (insertError.code === UNIQUE_VIOLATION) return { go: "home" };
  // A check constraint (the name rule, or the gender values) refused it.
  if (insertError.code === CHECK_VIOLATION) return { error: "Please check your name and try again" };
  if (isNetworkError(insertError)) return { error: NO_CONNECTION };
  return { error: "Something went wrong. Try again." };
}
