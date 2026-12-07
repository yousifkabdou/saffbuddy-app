import { describe, expect, it } from "@jest/globals";
import { sessionCheck, setupOutcome } from "@/lib/setupOutcome";

// What setup does with getSession()'s result before saving (#73).
describe("sessionCheck", () => {
  it("saves for the signed-in user", () => {
    expect(sessionCheck("user-1", null)).toEqual({ userId: "user-1" });
  });

  // The token needed refreshing and the refresh never reached the server (captive portal,
  // timeout). auth-js keeps the session on the phone, so sending them to login, where they
  // can't get a code with no network, would be wrong: stay and say so.
  it("stays on setup with a connection message when the session refresh failed on the network", () => {
    expect(sessionCheck(undefined, { name: "AuthRetryableFetchError", message: "Network request failed" }))
      .toEqual({ error: "No connection. Check your internet and try again." });
  });

  // A 5xx comes back as AuthRetryableFetchError too, with a message that doesn't look like a
  // network failure. The session is still kept, so it must not go to login either.
  it("stays on setup when the refresh hit a server error", () => {
    expect(sessionCheck(undefined, { name: "AuthRetryableFetchError", message: "HTTP 503" }))
      .toEqual({ error: "No connection. Check your internet and try again." });
  });

  // Our own fetch timeout, if it ever surfaces as a plain error rather than the retryable one.
  it("stays on setup when the refresh timed out", () => {
    expect(sessionCheck(undefined, { message: "AbortError: Aborted" }))
      .toEqual({ error: "No connection. Check your internet and try again." });
  });

  // Signed out on another phone, or the refresh token was revoked: auth-js has already removed
  // the session, so the save would be refused. Back to login.
  it("goes to login when there is no session and no network problem", () => {
    expect(sessionCheck(undefined, null)).toEqual({ go: "login" });
  });

  it("goes to login when the refresh token was refused", () => {
    expect(sessionCheck(undefined, { name: "AuthApiError", code: "refresh_token_not_found", message: "Invalid Refresh Token: Refresh Token Not Found" }))
      .toEqual({ go: "login" });
  });
});

describe("setupOutcome", () => {
  it("sends a newly created profile to the welcome screen", () => {
    expect(setupOutcome(null)).toEqual({ go: "welcome" });
  });

  // 23505 = the profile row already exists (e.g. saved on another phone, or a retried save
  // that had actually gone through). They aren't new, so no welcome.
  it("sends someone whose profile already exists straight home", () => {
    expect(setupOutcome({ code: "23505", message: "duplicate key value" })).toEqual({ go: "home" });
  });

  // 23514 = a check constraint refused it (the database's name rule, or the gender values).
  it("stays on setup with a name message when the database refuses the values", () => {
    expect(setupOutcome({ code: "23514", message: "violates check constraint" }))
      .toEqual({ error: "Please check your name and try again" });
  });

  it("asks the user to check their connection when the save never reached the server", () => {
    expect(setupOutcome({ message: "TypeError: Network request failed" }))
      .toEqual({ error: "No connection. Check your internet and try again." });
  });

  // e.g. 42501 (row-level security refused it): no raw codes, they mean nothing to the user.
  it("shows a plain retry message for any other failure", () => {
    expect(setupOutcome({ code: "42501", message: "new row violates row-level security policy" }))
      .toEqual({ error: "Something went wrong. Try again." });
  });
});
