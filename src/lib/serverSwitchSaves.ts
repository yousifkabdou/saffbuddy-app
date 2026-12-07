// The account's notification switches on the Notifications screen (src/app/notifications.tsx):
// a flip shows at once and is saved in the background. If a save fails, the switch goes back to
// the last value the server confirmed, so the screen never shows something the server doesn't have.
// Kept out of the screen so it can be tested without React.

type Deps<K extends string> = {
  save: (key: K, value: boolean) => Promise<boolean>; // true if the server saved it
  show: (key: K, value: boolean) => void;             // put the switch on screen at this value
  onSaved: (key: K, value: boolean) => Promise<void>; // after a save worked
  onFailed: () => void;                               // tell the user
};

export function createServerSwitchSaves<K extends string>({ save, show, onSaved, onFailed }: Deps<K>) {
  // What the server has for each switch, as far as this screen knows: loaded, then each save that worked.
  // Reverting to this (not to "the opposite of the flip") matters after two failed saves in a row:
  // off then on, both failing, must end on the server's on, not on off.
  const confirmed = {} as Record<K, boolean>;
  // Flips of each switch still waiting to be saved.
  const waiting = {} as Record<K, number>;
  // Saves go to the server one at a time, in the order the switches were flipped. Without this,
  // flipping one off and on quickly could send two updates that arrive in the wrong order.
  let queue: Promise<void> = Promise.resolve();

  return {
    // The switches as loaded from the server.
    loaded(switches: Record<K, boolean>) {
      Object.assign(confirmed, switches);
    },

    flip(key: K, value: boolean): Promise<void> {
      show(key, value);
      waiting[key] = (waiting[key] ?? 0) + 1;
      queue = queue.then(async () => {
        const ok = await save(key, value).catch(() => false);
        waiting[key] -= 1;
        if (ok) confirmed[key] = value;
        // Only the last flip of a switch decides what it shows. An earlier failure mustn't put it
        // back while a later flip is still on its way: that one would then save, and the screen
        // would be left showing the reverted value instead of what the server has.
        if (waiting[key] === 0) show(key, confirmed[key]);
        if (ok) await onSaved(key, value);
        else onFailed();
      }).catch((e) => {
        // Without this, one error would leave the queue rejected and every later flip unsaved.
        console.log("switch save step failed:", e instanceof Error ? e.message : String(e));
      });
      return queue;
    },
  };
}
