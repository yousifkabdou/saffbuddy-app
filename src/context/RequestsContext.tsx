import { Room } from "@/data/room";
import { useRequests } from "@/hooks/useRequests";
import { useRetryWhenBack } from "@/hooks/useRetryWhenBack";
import { actionErrorMessage, ROOM_CLOSED } from "@/lib/errors";
import { isOffline } from "@/lib/network";
import { membership } from "@/lib/membership";
import { startReminderFor } from "@/lib/localReminders";
import { syncStartReminder } from "@/lib/reminderScheduler";
import { formatTime, freeAgainAt } from "@/lib/requestTime";
import { supabase } from "@/lib/supabase";
import { createContext, ReactNode, useContext, useEffect, useRef, useState } from "react";
import { Alert, AppState } from "react-native";

// How long a toast stays on screen.
const TOAST_MS = 4000;

// Everything about requests that more than one tab needs to agree on: the data, the clock,
// what the user is in, and the actions. It lives once in the tabs layout and every tab
// reads the same copy. Panel/list UI state (selected room, collapsed groups) stays in each screen.
function useSharedRequestsState() {
  const [rooms, setRooms] = useState<Room[]>([]); // empty until Supabase answers
  const [gender, setGender] = useState<"Men" | "Women" | null>(null);
  const [basicsFailed, setBasicsFailed] = useState(false); // loading rooms or gender failed

  // The toast: a short message, usually about an action that failed ("error"), or a kind word
  // after Done ("success"). It hides itself after TOAST_MS; a new message replaces the old one
  // and restarts the timer.
  const [toast, setToast] = useState<{ message: string; kind: "error" | "success" } | null>(null);
  const toastTimer = useRef<ReturnType<typeof setTimeout> | null>(null);
  const showToast = (message: string, kind: "error" | "success" = "error") => {
    if (toastTimer.current) clearTimeout(toastTimer.current);
    setToast({ message, kind });
    toastTimer.current = setTimeout(() => setToast(null), TOAST_MS);
  };
  const hideToast = () => {
    if (toastTimer.current) clearTimeout(toastTimer.current);
    setToast(null);
  };
  // Stop a pending timer if the provider unmounts (sign out), so it doesn't set state afterwards.
  useEffect(() => () => {
    if (toastTimer.current) clearTimeout(toastTimer.current);
  }, []);

  // The rooms only load at launch, so a room closed since then still looks open here (#68).
  // When the server says it's closed, reload them so the map greys it out. If this reload fails,
  // nothing changes: the toast has already said the room is closed.
  const refreshRooms = async () => {
    const { data, error } = await supabase.from("rooms").select("*");
    if (!error) setRooms(data);
  };

  // gender (loaded below from profiles) picks the live-update channel.
  // A failed post/join/leave/cancel becomes a toast with a message for that action (src/lib/errors.ts).
  const requestsState = useRequests(gender, (action, error) => {
    showToast(actionErrorMessage(action, error));
    if (error.code === ROOM_CLOSED) refreshRooms();
  });
  const { requests, leaveAction, myRequestId, myJoinedId, joinRequest, requestsFailed, joinsFailed, loadRequests, loadJoins } = requestsState;
  const [now, setNow] = useState(() => Date.now()); // the clock, refreshed every 30s so time-based UI updates on its own
  // Counts returns to the app, so the start reminder can be checked again then (the user may have
  // just turned notifications on in iOS Settings while already in a request).
  const [resumes, setResumes] = useState(0);
  // The request the user tapped Done on. Done deletes nothing: the server deletes the request
  // later and counts it in the tally (docs/adr/0001), so this only hides it on this phone.
  const [doneId, setDoneId] = useState<string | null>(null);
  // Tapping Done (panel or Requests tab): hide the request and say a kind word.
  const markDone = (requestId: string) => {
    setDoneId(requestId);
    showToast("May Allah accept your prayers!", "success");
  };
  // A room another tab wants the map to open. The map opens its panel, then sets this back to null,
  // so it acts like a one-time message instead of something that sticks to the screen.
  const [openRoomId, setOpenRoomId] = useState<string | null>(null);
  // The other direction: a room the map wants the Requests tab to scroll to. Same one-time idea.
  const [focusRoomId, setFocusRoomId] = useState<string | null>(null);

  // Re-render every 30 seconds so rows switch to "In progress" and expired ones disappear
  // without a reload. The cleanup stops the timer when the provider unmounts (sign out).
  // Timers pause while the app is in the background, so also update the clock the moment it comes
  // back: otherwise a request that started meanwhile would still show Join for up to 30 seconds.
  useEffect(() => {
    const timer = setInterval(() => setNow(Date.now()), 30 * 1000);
    const appState = AppState.addEventListener("change", (state) => {
      if (state === "active") {
        setNow(Date.now());
        setResumes((n) => n + 1);
      }
    });
    return () => {
      clearInterval(timer);
      appState.remove();
    };
  }, []);

  // Load the rooms and the viewer's gender. RLS decides which rooms come back
  // (shared rooms plus the viewer's own gender's rooms). Runs once on mount, and again on retry.
  const loadBasics = async () => {
    const roomsResult = await supabase.from("rooms").select("*");
    if (roomsResult.error) console.log(roomsResult.error.message);
    else setRooms(roomsResult.data);

    const { data: sessionData } = await supabase.auth.getSession();
    const userID = sessionData.session?.user.id;
    const genderResult = await supabase.from("profiles").select("gender").eq("id", userID).maybeSingle();
    if (genderResult.error) console.log(genderResult.error.message);
    else setGender(genderResult.data?.gender ?? null);

    setBasicsFailed(!!roomsResult.error || !!genderResult.error);
  };
  useEffect(() => {
    // eslint-disable-next-line react-hooks/set-state-in-effect -- fetch on mount; state is only set after the awaits, when data arrives
    loadBasics();
  }, []);

  // Any load failed: the screens show "Couldn't load · Tap to retry".
  const loadFailed = basicsFailed || requestsFailed || joinsFailed;
  // Retry tapped: load everything again. Each load clears its own flag when it succeeds.
  // retrying drives the banner's spinner, so the user sees the attempt even when it fails again.
  const [retrying, setRetrying] = useState(false);
  // auto: called by useRetryWhenBack rather than a tap. Then "still offline" stays quiet:
  // a toast every time the app comes back to the front would be noise.
  const retryLoads = async (auto = false) => {
    if (retrying) return; // ignore extra taps while one retry is running
    if (await isOffline()) {
      if (!auto) showToast("Still offline. Check your connection and try again.");
      return;
    }
    setRetrying(true);
    try {
      // Promise.all waits for all three loads, which run at the same time.
      await Promise.all([loadBasics(), loadRequests(), loadJoins()]);
    } finally {
      setRetrying(false); // always stop the spinner, even if a load throws
    }
  };
  // While anything has failed, retry on its own when the phone reconnects or the app reopens.
  // Without this, rooms/gender that failed at launch only came back if the user tapped the banner.
  useRetryWhenBack(loadFailed, () => retryLoads(true));

  // What the user is in right now: active, finishing, or nothing (src/lib/membership.ts, tested).
  const { myRequestRow, myJoinedRow, activeRequestRow, activeJoinedRow, finishingRow } =
    membership({ requests, myRequestId, myJoinedId, doneId, now });
  // Their rooms, for the button labels ("Thompson Library · 1:40 PM").
  const myRequestRoom = rooms.find((room) => room.id === myRequestRow?.room_id);
  const myJoinedRoom = rooms.find((room) => room.id === myJoinedRow?.room_id);

  // The start reminder follows whatever request the user is in right now, instead of being
  // scheduled inside post/join and cancelled inside leave. That one rule covers every way in and
  // out: posting, joining, leaving, cancelling, Done and expiry, plus any change seen through live
  // updates while the app is open. A handover keeps the same request, start and room, so nothing
  // here changes and the reminder stays.
  // Known gap, accepted for v1: iOS fires the reminder even when the app isn't running, and only
  // this code can cancel it. So if the user leaves on another device they're signed in on (or the
  // request is deleted outside the app), this phone's reminder still fires unless the app is opened
  // first. Harmless: tapping it shows the room with no request. Closing it would need a silent push
  // to wake the app, which needs a native build and which iOS may delay or drop anyway.
  // The effect depends on plain values (not the row objects) so it only runs when one of them
  // actually changes, not on every 30-second clock tick.
  const reminderRow = activeRequestRow ?? activeJoinedRow;
  const reminderRoom = activeRequestRow ? myRequestRoom : myJoinedRoom;
  const reminderId = reminderRow?.id;
  const reminderStart = reminderRow?.start_time;
  const reminderRoomId = reminderRoom?.id;
  const reminderRoomName = reminderRoom?.building;
  useEffect(() => {
    // Until the first load, "in no request" just means "don't know yet"; cancelling then would
    // drop a reminder that's still wanted.
    if (!requestsState.loaded) return;
    if (!reminderId || !reminderStart) {
      syncStartReminder(null);
      return;
    }
    // In a request but its room hasn't loaded (rooms failed): wait rather than cancel.
    if (!reminderRoomId || !reminderRoomName) return;
    const row = { id: reminderId, room_id: reminderRoomId, start_time: reminderStart };
    syncStartReminder(startReminderFor(row, reminderRoomName, Date.now()));
    // resumes isn't read inside; it's here so a return to the app re-runs this.
  }, [requestsState.loaded, reminderId, reminderStart, reminderRoomId, reminderRoomName, resumes]);

  // A user can be in only one request. Before a Join or a new Request, check whether they already
  // are; if so, tell them what to do first (and where) instead of sending something the database
  // would refuse anyway. Returns true if it showed an alert, meaning: stop here.
  const explainAlreadyInRequest = (action: "join" | "request") => {
    if (activeRequestRow) {
      // "Leave" once others have joined: leaving then hands it over instead of cancelling.
      const verb = leaveAction === "leave" ? "Leave" : "Cancel";
      Alert.alert("You already have a request", `${verb} your ${formatTime(activeRequestRow.start_time)} request at ${myRequestRoom?.building} first.`);
      return true;
    }
    if (activeJoinedRow) {
      Alert.alert("You already joined a request", `Leave the ${formatTime(activeJoinedRow.start_time)} request at ${myJoinedRoom?.building} first.`);
      return true;
    }
    if (finishingRow) {
      Alert.alert("Finishing up your last prayer", `You can ${action} again from ${formatTime(freeAgainAt(finishingRow.start_time))}.`);
      return true;
    }
    return false;
  };

  // Join tapped on a row.
  const handleJoin = (requestId: string) => {
    if (explainAlreadyInRequest("join")) return;
    joinRequest(requestId);
  };

  return {
    ...requestsState,
    rooms, gender, now, doneId, markDone, toast, showToast, hideToast, loadFailed, retryLoads, retrying, openRoomId, setOpenRoomId, focusRoomId, setFocusRoomId,
    myRequestRoom, myJoinedRoom, activeRequestRow, activeJoinedRow, finishingRow,
    handleJoin, explainAlreadyInRequest,
  };
}

// The context's type is whatever the function above returns, so the two can't drift apart.
type SharedRequests = ReturnType<typeof useSharedRequestsState>;

// null = no provider above. Only happens if a screen outside (tabs) calls useSharedRequests.
const RequestsContext = createContext<SharedRequests | null>(null);

// Runs the state above once and hands it to every screen inside it.
export function RequestsProvider({ children }: { children: ReactNode }) {
  const value = useSharedRequestsState();
  return <RequestsContext.Provider value={value}>{children}</RequestsContext.Provider>;
}

// What screens call. Every caller gets the same object, and re-renders when it changes.
export function useSharedRequests() {
  const value = useContext(RequestsContext);
  if (!value) throw new Error("useSharedRequests must be used inside <RequestsProvider>");
  return value;
}
