import { beforeEach, describe, expect, it, jest } from "@jest/globals";

// clearLocalReminders (src/lib/reminderScheduler.ts), with expo-notifications mocked at the
// boundary. Signing out or deleting the account must leave nothing of the old account's
// reminders behind for the next person: not scheduled ones, and not ones already shown.

jest.mock("expo-notifications", () => ({
  cancelAllScheduledNotificationsAsync: jest.fn(async () => {}),
  dismissAllNotificationsAsync: jest.fn(async () => {}),
}));
jest.mock("@/lib/supabase", () => ({ supabase: {} }));
jest.mock("@/lib/notificationStore", () => ({
  forgetAllOnCopy: jest.fn(),
  readAllOnCopy: jest.fn(() => true),
  readLocalSwitches: jest.fn(),
}));

/* eslint-disable @typescript-eslint/no-require-imports -- the mocked modules, typed loosely */
const Notifications: { [k: string]: jest.Mock } = require("expo-notifications");
const { clearLocalReminders } = require("@/lib/reminderScheduler") as typeof import("@/lib/reminderScheduler");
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
