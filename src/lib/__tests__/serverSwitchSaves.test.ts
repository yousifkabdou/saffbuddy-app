import { describe, expect, it, jest } from "@jest/globals";
import { createServerSwitchSaves } from "@/lib/serverSwitchSaves";

// The Notifications screen's account switches (src/app/notifications.tsx): shown flipped at once,
// saved one at a time. What's on screen once the saves are done must match what the server has.

type Key = "enabled" | "joined";

// A save the test finishes by hand, in order, as succeeded or failed.
function harness(server: Record<Key, boolean>) {
  const shown = { ...server };
  const pending: ((ok: boolean) => void)[] = [];
  const onFailed = jest.fn();
  const onSaved = jest.fn(async (_key: Key, _value: boolean) => {});
  const saves = createServerSwitchSaves<Key>({
    save: () => new Promise<boolean>((resolve) => { pending.push(resolve); }),
    show: (key, value) => { shown[key] = value; },
    onSaved,
    onFailed,
  });
  saves.loaded(server);
  // Finish the oldest save still waiting, then let the queue move on to the next one.
  const finishNext = async (ok: boolean) => {
    await Promise.resolve();
    await new Promise((r) => setTimeout(r, 0));
    pending.shift()!(ok);
    await new Promise((r) => setTimeout(r, 0));
  };
  return { saves, shown, finishNext, onFailed, onSaved };
}

describe("server switch saves", () => {
  it("shows the flip straight away", () => {
    const h = harness({ enabled: true, joined: true });
    h.saves.flip("joined", false);
    expect(h.shown.joined).toBe(false);
  });

  it("puts the switch back to the server's value when the save fails", async () => {
    const h = harness({ enabled: true, joined: true });
    h.saves.flip("joined", false);
    await h.finishNext(false);
    expect(h.shown.joined).toBe(true);
    expect(h.onFailed).toHaveBeenCalledTimes(1);
  });

  it("off then on, both failing, ends on the server's value (on)", async () => {
    const h = harness({ enabled: true, joined: true });
    h.saves.flip("enabled", false);
    h.saves.flip("enabled", true);
    await h.finishNext(false);
    await h.finishNext(false);
    expect(h.shown.enabled).toBe(true);
  });

  it("off, on, off with only the first failing ends on off, as the server has", async () => {
    const h = harness({ enabled: true, joined: true });
    h.saves.flip("enabled", false);
    h.saves.flip("enabled", true);
    h.saves.flip("enabled", false);
    await h.finishNext(false);
    await h.finishNext(true);
    await h.finishNext(true);
    expect(h.shown.enabled).toBe(false);
  });

  it("after a save worked, a later failure goes back to that saved value", async () => {
    const h = harness({ enabled: true, joined: true });
    h.saves.flip("joined", false);
    await h.finishNext(true);
    h.saves.flip("joined", true);
    await h.finishNext(false);
    expect(h.shown.joined).toBe(false);
  });

  it("a failure on one switch doesn't move another", async () => {
    const h = harness({ enabled: true, joined: true });
    h.saves.flip("joined", false);
    h.saves.flip("enabled", false);
    await h.finishNext(false);
    expect(h.shown.joined).toBe(true);
    expect(h.shown.enabled).toBe(false); // its own save is still on its way
  });

  it("keeps saving later flips after something after a save throws", async () => {
    const h = harness({ enabled: true, joined: true });
    h.onSaved.mockImplementationOnce(async () => { throw new Error("re-plan failed"); });
    h.saves.flip("enabled", false);
    await h.finishNext(true);
    h.saves.flip("joined", false);
    await h.finishNext(false);
    expect(h.shown.joined).toBe(true); // the second save ran, failed, and put the switch back
    expect(h.onFailed).toHaveBeenCalledTimes(1);
  });

  it("tells the screen about a save that worked", async () => {
    const h = harness({ enabled: true, joined: true });
    h.saves.flip("enabled", false);
    await h.finishNext(true);
    expect(h.onSaved).toHaveBeenCalledWith("enabled", false);
    expect(h.shown.enabled).toBe(false);
  });
});
