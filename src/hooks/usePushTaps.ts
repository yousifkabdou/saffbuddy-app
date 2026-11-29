import * as Notifications from "expo-notifications";
import { router } from "expo-router";
import { useEffect } from "react";
import { pushDestination } from "@/lib/pushRouting";

// While the app is open, show pushes as a banner too (iOS hides them by default), so a tap
// works the same whether the app was closed, in the background or open.
Notifications.setNotificationHandler({
  handleNotification: async () => ({
    shouldShowBanner: true,
    shouldShowList: true,
    shouldPlaySound: true,
    shouldSetBadge: false,
  }),
});

// The last tap handled, by notification id. The tap that opened the app can reach us twice (the
// "last response" and the listener), and it must only navigate once.
let handledId: string | null = null;

function handleTap(response: Notifications.NotificationResponse) {
  // Only a plain tap on the notification (not a dismiss or other action).
  if (response.actionIdentifier !== Notifications.DEFAULT_ACTION_IDENTIFIER) return;
  const id = response.notification.request.identifier;
  if (id === handledId) return;
  handledId = id;
  // So the next launch doesn't act on this tap again.
  Notifications.clearLastNotificationResponse();

  const destination = pushDestination(response.notification.request.content.data);
  // The tabs layout checks the session first: signed out, this lands on the sign-in screen.
  if (destination) router.navigate(destination);
}

// Opens the right screen when the user taps a notification (src/lib/pushRouting.ts decides which).
// Used once, in the root layout, after the navigator is on screen.
export function usePushTaps() {
  useEffect(() => {
    // A tap that launched the app from closed happened before this listener existed. This effect
    // runs after the Stack has mounted, so navigating from here is safe.
    const launchTap = Notifications.getLastNotificationResponse();
    if (launchTap) handleTap(launchTap);
    // Taps while the app is running (in the background or open).
    const subscription = Notifications.addNotificationResponseReceivedListener(handleTap);
    return () => subscription.remove();
  }, []);
}
