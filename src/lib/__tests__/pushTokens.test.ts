import { afterEach, beforeEach, describe, expect, it, jest } from "@jest/globals";

// syncPushToken / removeThisDeviceToken (src/lib/pushTokens.ts), with Expo and Supabase mocked at
// the boundary. What matters: a slow or hanging token fetch must not freeze Sign Out, and Sign Out
// must still wait for a save that's running, so the token isn't saved again just after it's deleted.

const TIMEOUT = 15_000; // REQUEST_TIMEOUT_MS in src/lib/supabase.ts

jest.mock("expo-constants", () => ({ expoConfig: { extra: { eas: { projectId: "project" } } } }));
jest.mock("expo-notifications", () => ({
  getPermissionsAsync: jest.fn(),
  requestPermissionsAsync: jest.fn(),
  getExpoPushTokenAsync: jest.fn(),
}));
jest.mock("@/lib/network", () => ({ isOffline: jest.fn(async () => false) }));
jest.mock("@/lib/supabase", () => ({
  REQUEST_TIMEOUT_MS: 15_000,
  supabase: { rpc: jest.fn(), from: jest.fn() },
}));

type Mod = typeof import("@/lib/pushTokens");
let mod: Mod;
let Notifications: { [k: string]: jest.Mock };
let supabase: { rpc: jest.Mock; from: jest.Mock };
let deletedTokens: string[];
let store: Map<string, string>;

const GRANTED = { status: "granted", granted: true, canAskAgain: true };
const UNDETERMINED = { status: "undetermined", granted: false, canAskAgain: true };
const never = () => new Promise<never>(() => {});

beforeEach(() => {
  jest.resetModules();
  jest.useFakeTimers();
  store = new Map();
  (globalThis as { localStorage?: object }).localStorage = {
    getItem: (k: string) => store.get(k) ?? null,
    setItem: (k: string, v: string) => { store.set(k, v); },
    removeItem: (k: string) => { store.delete(k); },
  };
  /* eslint-disable @typescript-eslint/no-require-imports -- fresh module state (the running sync) per test */
  Notifications = require("expo-notifications");
  supabase = require("@/lib/supabase").supabase;
  mod = require("@/lib/pushTokens");
  /* eslint-enable @typescript-eslint/no-require-imports */
  Notifications.getPermissionsAsync.mockImplementation(async () => GRANTED);
  supabase.rpc.mockImplementation(async () => ({ error: null }));
  deletedTokens = [];
  supabase.from.mockImplementation(() => ({
    delete: () => ({
      eq: async (_col: string, token: string) => { deletedTokens.push(token); return { error: null }; },
    }),
  }));
});

afterEach(() => {
  jest.useRealTimers();
});

describe("removeThisDeviceToken (Sign Out)", () => {
  it("goes ahead after REQUEST_TIMEOUT_MS when the token fetch never answers", async () => {
    store.set("saffbuddy.pushToken", "ExponentPushToken[old]");
    Notifications.getExpoPushTokenAsync.mockImplementation(never);
    mod.syncPushToken();
    let done = false;
    mod.removeThisDeviceToken().then(() => { done = true; });

    await jest.advanceTimersByTimeAsync(TIMEOUT);

    expect(done).toBe(true);
    expect(deletedTokens).toEqual(["ExponentPushToken[old]"]);
  });

  it("never saves a token that arrives after the timeout (Sign Out may have deleted the row)", async () => {
    Notifications.getExpoPushTokenAsync.mockImplementation(
      () => new Promise((resolve) => setTimeout(() => resolve({ data: "ExponentPushToken[late]" }), TIMEOUT + 5_000)),
    );
    mod.syncPushToken();
    await jest.advanceTimersByTimeAsync(TIMEOUT + 10_000);
    expect(supabase.rpc).not.toHaveBeenCalled();
    expect(store.get("saffbuddy.pushToken")).toBeUndefined();
  });

  it("still waits for a save that's running, so the token isn't saved again after it's deleted", async () => {
    Notifications.getExpoPushTokenAsync.mockImplementation(async () => ({ data: "ExponentPushToken[new]" }));
    let finishSave!: () => void;
    supabase.rpc.mockImplementation(() => new Promise((resolve) => { finishSave = () => resolve({ error: null }); }));
    mod.syncPushToken();
    await jest.advanceTimersByTimeAsync(0); // the sync reaches the save

    let done = false;
    mod.removeThisDeviceToken().then(() => { done = true; });
    await jest.advanceTimersByTimeAsync(0);
    expect(done).toBe(false);

    finishSave();
    await jest.advanceTimersByTimeAsync(0);
    expect(done).toBe(true);
    expect(deletedTokens).toEqual(["ExponentPushToken[new]"]);
    expect(store.get("saffbuddy.pushToken")).toBeUndefined();
  });
});

describe("syncPushToken (the map's every-open check)", () => {
  it("resolves once permission is settled, without waiting for the token save", async () => {
    Notifications.getExpoPushTokenAsync.mockImplementation(never);
    let settled = false;
    mod.syncPushToken().then(() => { settled = true; });
    await jest.advanceTimersByTimeAsync(0);
    expect(settled).toBe(true);
  });

  it("waits for the user to answer the iOS prompt first", async () => {
    Notifications.getPermissionsAsync.mockImplementation(async () => UNDETERMINED);
    let answer!: () => void;
    Notifications.requestPermissionsAsync.mockImplementation(
      () => new Promise((resolve) => { answer = () => resolve(GRANTED); }),
    );
    Notifications.getExpoPushTokenAsync.mockImplementation(never);
    let settled = false;
    mod.syncPushToken().then(() => { settled = true; });
    await jest.advanceTimersByTimeAsync(60_000); // the prompt has no timeout: the user may take a while
    expect(settled).toBe(false);

    answer();
    await jest.advanceTimersByTimeAsync(0);
    expect(settled).toBe(true);
  });

  it("resolves even if reading the permission fails", async () => {
    Notifications.getPermissionsAsync.mockImplementation(async () => { throw new Error("Expo Go"); });
    await expect(mod.syncPushToken()).resolves.toBeUndefined();
  });
});
