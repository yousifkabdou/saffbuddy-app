import { beforeEach, describe, expect, it, jest } from "@jest/globals";

// src/lib/reminderScheduler.ts, with expo-notifications and Supabase auth mocked at the boundary.
// Signing out or deleting the account must leave nothing of the old account's reminders behind
// for the next person: not scheduled ones, and not ones already shown. But a session that only
// couldn't be checked (offline) must not be treated as a sign-out.

jest.mock("expo-notifications", () => ({
  cancelAllScheduledNotificationsAsync: jest.fn(async () => {}),
  dismissAllNotificationsAsync: jest.fn(async () => {}),
  getPermissionsAsync: jest.fn(async () => ({ granted: true })),
  getAllScheduledNotificationsAsync: jest.fn(async () => [{ identifier: "prayer:old" }]),
  cancelScheduledNotificationAsync: jest.fn(async () => {}),
  scheduleNotificationAsync: jest.fn(async () => "id"),
  SchedulableTriggerInputTypes: { DATE: "date" },
}));
// "mock" prefix: jest only lets a mock factory use outside variables named like this.
const mockGetSession = jest.fn<() => Promise<{ data: { session: unknown }; error: unknown }>>();
jest.mock("@/lib/supabase", () => ({ supabase: { auth: { getSession: () => mockGetSession() } } }));
jest.mock("@/lib/notificationStore", () => ({
  forgetAllOnCopy: jest.fn(),
  readAllOnCopy: jest.fn(() => true),
  readLocalSwitches: jest.fn(() => ({ startReminder: true, atPrayerTime: true, before30: false })),
}));

/* eslint-disable @typescript-eslint/no-require-imports -- the mocked modules, typed loosely */
const Notifications: { [k: string]: jest.Mock } = require("expo-notifications");
const { applyNotificationSwitches, clearLocalReminders } = require("@/lib/reminderScheduler") as typeof import("@/lib/reminderScheduler");
/* eslint-enable @typescript-eslint/no-require-imports */

beforeEach(() => {
  jest.clearAllMocks();
});

describe("clearLocalReminders (sign-out, account deletion)", () => {
  it("cancels scheduled reminders and removes ones already shown in Notification Center", async () => {
    await clearLocalReminders();
    expect(Notifications.cancelAllScheduledNotificationsAsync).toHaveBeenCalled();
    expect(Notifications.dismissAllNotificationsAsync).toHaveBeenCalled();
  });

  it("still removes shown ones when cancelling the scheduled ones fails", async () => {
    Notifications.cancelAllScheduledNotificationsAsync.mockImplementationOnce(async () => { throw new Error("native"); });
    await clearLocalReminders();
    expect(Notifications.dismissAllNotificationsAsync).toHaveBeenCalled();
  });
});

// The map runs this on every app open. Coming back after more than an hour with no signal, the
// token refresh fails on the network: auth-js keeps the login but returns session null with an
// AuthRetryableFetchError. That isn't a sign-out, so the reminders must stay (#94).
describe("applyNotificationSwitches (prayer reminders) and the session check", () => {
  it("leaves pending prayer reminders alone when the session can't be checked offline", async () => {
    mockGetSession.mockResolvedValueOnce({
      data: { session: null },
      error: { name: "AuthRetryableFetchError", message: "Failed to fetch" },
    });
    await applyNotificationSwitches();
    expect(Notifications.cancelScheduledNotificationAsync).not.toHaveBeenCalled();
    expect(Notifications.scheduleNotificationAsync).not.toHaveBeenCalled();
  });

  it("cancels them when the session is really gone (signed out)", async () => {
    mockGetSession.mockResolvedValueOnce({ data: { session: null }, error: null });
    await applyNotificationSwitches();
    expect(Notifications.cancelScheduledNotificationAsync).toHaveBeenCalledWith("prayer:old");
    expect(Notifications.scheduleNotificationAsync).not.toHaveBeenCalled();
  });

  it("plans them when signed in", async () => {
    mockGetSession.mockResolvedValueOnce({ data: { session: { user: { id: "u1" } } }, error: null });
    await applyNotificationSwitches();
    expect(Notifications.scheduleNotificationAsync).toHaveBeenCalled();
  });
});
