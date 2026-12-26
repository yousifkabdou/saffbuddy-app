import CampusIcon from "@/components/CampusIcon";
import MarkerPin, { MarkerDot } from "@/components/MarkerPin";
import { colors } from "@/theme";
import PrayerCountdown from "@/components/PrayerCountdown";
import PostRequestNotice from "@/components/PostRequestNotice";
import { useSharedRequests } from "@/context/RequestsContext";
import Ionicons from "@expo/vector-icons/Ionicons";
import { PrayerRequest } from "@/data/request";
import { Room } from "@/data/room";
import { isOpenNow, startWarning, todayHoursLabel } from "@/lib/buildingHours";
import { openDirections } from "@/lib/directions";
import { formatTime, freeAgainAt, isExpired, isInProgress, START_OFFSETS } from "@/lib/requestTime";
import { joinableInRoom } from "@/lib/membership";
import { otherPerson } from "@/lib/wording";
import { useLocalSearchParams, useRouter } from "expo-router";
import { useBottomTabBarHeight } from "expo-router/js-tabs";
import { useEffect, useMemo, useRef, useState } from "react";
import { syncPushToken } from "@/lib/pushTokens";
import type { MapParams } from "@/lib/pushRouting";
import { applyNotificationSwitches } from "@/lib/reminderScheduler";
import { refreshAllOnCopy } from "@/lib/notificationStore";
import { ActivityIndicator, AppState, Pressable, StyleSheet, View } from "react-native";
import { Text } from "@/components/AppText";
import MapView, { MapMarker, Marker } from "react-native-maps";
import * as Location from "expo-location";
import { GlassView } from "expo-glass-effect";

// Where the map starts, and where the campus button takes you back to.
const CAMPUS_REGION = { latitude: 40.000632, longitude: -83.013325, latitudeDelta: 0.013, longitudeDelta: 0.013 };

// Zoomed out past this (latitudeDelta, degrees of latitude visible), markers shrink to dots
// so nearby rooms stop overlapping. The starting view is 0.013.
const DOT_ZOOM_DELTA = 0.03;

// After a marker tap, how long a selection of a *different* marker is treated as Apple Maps noise.
const TAP_WINS_MS = 1000;

// The open room's marker draws above every other marker, even one Apple Maps has selected.
// On iOS, react-native-maps adds 999 to a selected marker's zIndex (AIR_CALLOUT_OPEN_ZINDEX_BASELINE
// in AIRMapMarker.m). About 500ms after a tap, Apple Maps can select a neighbouring marker the user
// didn't tap; we deselect it, but until then it sat at its zIndex + 999 and flashed on top of the
// open room. This must stay above 999 + the highest resting zIndex (the number of rooms).
const OPEN_ROOM_Z_INDEX = 10_000;

export default function Index() {
  const [selectedRoom, setSelectedRoom] = useState<null | Room>(null);
  const tabBarHeight = useBottomTabBarHeight(); // the tab bar floats over the screen, so the panel needs room for it
  const markerRefs = useRef<Record<string, MapMarker | null>>({}); // each room's marker, by room id
  const mapRef = useRef<MapView | null>(null); // the map itself, so code can move it
  // The last marker the user actually tapped, and when. A ref: it only guides onSelect, nothing renders from it.
  const lastPress = useRef<{ roomId: string; at: number } | null>(null);
  // Request data, the clock and Done live in RequestsProvider (tabs layout) so every tab shares one copy.
  const {
    rooms, gender, now, requests, markDone,
    myRequestRoom, myJoinedRoom, activeRequestRow, activeJoinedRow, finishingRow,
    postRequest, leaveAction, leaveRequest, loadRequests, loadJoins, busy, loaded,
    openRoomId, setOpenRoomId, setFocusRoomId, showToast, explainAlreadyInRequest,
    handleJoin, counts, myRequestId, myJoinedId,
  } = useSharedRequests();
  const router = useRouter();
  const [panelMode, setPanelMode] = useState<"buttons" | "picker" | "leave">("buttons");
  // A time picked but not posted yet: the "can't cancel for 2 minutes" notice is showing (#67).
  // Holds the room too, so the post goes to the room the time was picked for.
  // warning: the building-hours warning for that start time (null if none), worked out when the
  // time is picked so the notice shows it while the user decides.
  const [pendingPost, setPendingPost] = useState<{ roomId: string; minutes: number; warning: string | null } | null>(null);
  // Location (docs/adr/0002): the map draws the blue dot. The latest position is kept in a ref,
  // in memory only, so the recenter button can move the map. Never put it in state/context,
  // log it, or send it anywhere.
  const [locationAllowed, setLocationAllowed] = useState(false);
  const userLocation = useRef<{ latitude: number; longitude: number } | null>(null);
  // Whether markers are drawn as small dots. Only flips when crossing DOT_ZOOM_DELTA;
  // setting the same boolean again doesn't re-render.
  const [zoomedOut, setZoomedOut] = useState(false);

  // Fly the map to the user. A camera move (vs. a region move) is MapKit's smoother "fly" animation,
  // closer to Apple Maps' own locate button. iOS ignores the duration; MapKit picks the speed.
  // It replaces any move already in progress, so it also works while the map is still gliding.
  const recenter = () => {
    if (!userLocation.current) {
      // No fix yet: just opened, GPS warming up indoors, or Location Services off.
      showToast("Can't find your location right now.");
      return;
    }
    // altitude (metres above the map) sets the zoom on Apple Maps; ~1000m shows a few blocks.
    mapRef.current?.animateCamera({ center: userLocation.current, altitude: 1000, heading: 0, pitch: 0 });
    setZoomedOut(false); // our own camera moves don't fire onRegionChangeComplete on iOS, so set it here
  };

  // Ask once for "while using the app" permission. Denied = no dot and no recenter button.
  useEffect(() => {
    // Asks only the first time (when the user hasn't decided yet). After that it just reads the
    // current setting, on mount and whenever the app comes back to the front, so turning location
    // on or off in Settings takes effect without restarting the app.
    const check = async () => {
      try {
        let { granted, canAskAgain, status } = await Location.getForegroundPermissionsAsync();
        if (status === "undetermined" && canAskAgain) {
          ({ granted } = await Location.requestForegroundPermissionsAsync());
        }
        setLocationAllowed(granted);
        if (!granted) userLocation.current = null; // don't fly to a position from before it was turned off
      } catch (e) {
        console.log("location permission check failed", e);
        setLocationAllowed(false);
        userLocation.current = null;
      }
      // Notifications next, only after the location prompt is answered, so two iOS prompts never
      // stack. Asks only the first time; otherwise it keeps this phone's push token up to date.
      // Waits only for the permission: the token is saved in the background, so a slow save on
      // bad Wi-Fi doesn't stop the reminders below being moved forward.
      await syncPushToken();
      // Then roll the prayer reminders forward. After the prompt, so a first-time user who just
      // said yes gets them now rather than on their next open. First fetch the account's "All
      // notifications" switch, in case it was changed on another phone or before a reinstall;
      // applying it covers the start reminder as well as the prayer reminders.
      await refreshAllOnCopy();
      await applyNotificationSwitches();
    };
    check();
    const appState = AppState.addEventListener("change", (state) => {
      if (state === "active") check();
    });
    return () => appState.remove();
  }, []);

  // Each marker's zIndex when it isn't open: rooms further south draw in front (a pin lower on the
  // screen looks nearer). Every marker gets its own number so Apple Maps never breaks a tie. With
  // ties (all 0), it used its own order, which a stray selection had changed, so closing the panel
  // flashed the neighbour on top of the room you just closed until Apple re-sorted.
  // Known and accepted (2026-11-24): when closing a room that overlaps a neighbour, its pin can still
  // blink for a frame before settling. Likely MapKit and react-native-maps both setting the layer's
  // zPosition during the deselect; not worth a native patch.
  const restingZIndex = useMemo(() => {
    const northToSouth = [...rooms].sort((a, b) => b.latitude - a.latitude || a.id.localeCompare(b.id));
    return Object.fromEntries(northToSouth.map((r, i) => [r.id, i + 1]));
  }, [rooms]);

  // The panel only offers Leave/Cancel/Done/Finishing for the user's request in the room it's at.
  // Every other room shows Request, which explains what to do first, the same way Join does.
  // Otherwise any room's panel would let the user leave a request somewhere else.
  const inThisRoom = (row: PrayerRequest | undefined) =>
    row !== undefined && row.room_id === selectedRoom?.id ? row : undefined;
  const hereRequestRow = inThisRoom(activeRequestRow);
  const hereJoinedRow = inThisRoom(activeJoinedRow);
  const hereFinishingRow = inThisRoom(finishingRow);

  // The Leave confirm only makes sense while the user's request can still be left. If it starts
  // (or disappears) while the confirm is open, show the buttons again, which now offer Done.
  // Worked out on every render from the clock, so no effect is needed.
  const leavingRow = hereRequestRow ?? hereJoinedRow;
  const canLeave = leavingRow !== undefined && !isInProgress(leavingRow.start_time, now);
  const mode = panelMode === "leave" && !canLeave ? "buttons" : panelMode;

  // Whether the selected room takes new requests (#68). Read from the latest rooms list, not the
  // copy saved when the panel opened: after a "room is closed" refusal the list is reloaded, and
  // the open panel should switch to "Closed right now" without being reopened.
  const selectedOpen = selectedRoom !== null && (rooms.find((r) => r.id === selectedRoom.id) ?? selectedRoom).is_open;

  // A pin is grey when the room is closed (#68) or its building is usually shut right now (its
  // hours, src/data/buildingHours.ts). Hours only grey it: posting there still works, with a warning.
  // `now` ticks every 30 s, so pins change colour at opening and closing time on their own.
  const looksShut = (room: Room) => !room.is_open || isOpenNow(room.building, new Date(now)) === false;
  // "Hours today: 7:00 AM – 5:00 PM" under the room name. Shown for a closed room too (#102), so
  // students still see the building's hours. null for a building with no hours listed.
  const hoursLabel = selectedRoom !== null ? todayHoursLabel(selectedRoom.building, new Date(now)) : null;

  // Whether the selected room has any requests that haven't expired, for the "Check current requests" link.
  // Checked against the clock (not just the list) so the link disappears once the last one expires.
  const roomHasRequests = selectedRoom !== null &&
    requests.some((r) => r.room_id === selectedRoom.id && !isExpired(r.start_time, now));

  // Someone else's request here that can still be joined: the panel offers Join on it, with
  // "Start another request" underneath for a different time.
  const joinableHere = selectedRoom === null ? undefined
    : joinableInRoom(requests, selectedRoom.id, now, [myRequestId, myJoinedId]);

  // Open a room's panel with the picker and confirm closed, so they don't carry over from the last room.
  const openPanel = (room: Room) => {
    setPanelMode("buttons");
    setPendingPost(null); // e.g. a notification tap opened another room while the notice was up
    setSelectedRoom(room);
  };

  // Close the panel and deselect the marker right away. Otherwise Apple Maps keeps
  // it selected for ~1s and ignores taps on it, so it can't be reopened.
  const closePanel = () => {
    setPendingPost(null);
    if (selectedRoom) {
      markerRefs.current[selectedRoom.id]?.hideCallout();
    }
    setSelectedRoom(null);
  };

  // Another tab asked to open a room (Requests tab → tap an empty room). Runs when openRoomId
  // changes, and again when rooms load, in case the request came before the rooms were loaded.
  useEffect(() => {
    if (!openRoomId) return;
    const room = rooms.find((r) => r.id === openRoomId);
    if (!room) return; // rooms not loaded yet; this effect runs again when they are
    // The tap happened on another tab, but the panel state lives here, so an effect is how this
    // screen hears about it. Costs one extra render per tap; the alternative is moving the panel
    // state into the shared context, which couples the screens for no visible gain.
    // eslint-disable-next-line react-hooks/set-state-in-effect
    openPanel(room);
    // Move the map to the room. The centre sits a bit south of it, so the pin
    // shows above the panel instead of behind it.
    setZoomedOut(false); // zooming in to the room (see recenter for why it's set by hand)
    mapRef.current?.animateToRegion(
      { latitude: room.latitude - 0.0015, longitude: room.longitude, latitudeDelta: 0.006, longitudeDelta: 0.006 },
      400,
    );
    setOpenRoomId(null); // handled: clear it so it doesn't reopen next time the map renders
  }, [openRoomId, rooms, setOpenRoomId]);

  // Opened by tapping a start reminder (room=<id>, src/lib/pushRouting.ts): hand the room to the
  // effect above, which waits for the rooms to load. The param is cleared after, so it acts only
  // once per tap and doesn't reopen the panel when the user comes back to the map later.
  const { room: roomParam } = useLocalSearchParams<MapParams>();
  useEffect(() => {
    if (!roomParam) return;
    setOpenRoomId(roomParam);
    router.setParams({ room: undefined });
  }, [roomParam, setOpenRoomId, router]);

  return (

    <View style={styles.container}>
      <MapView style={styles.map}
      ref={mapRef}
      // Toned-down Apple map: muted colours, no shops/restaurants, flat buildings, so the pins stand out.
      mapType="mutedStandard"
      showsPointsOfInterests={false}
      showsBuildings={false}
      showsCompass={false}
      showsUserLocation={locationAllowed}
      showsMyLocationButton={false} // Android's built-in button; we draw our own
      // The map reports each new position; keep only the latest, in the ref.
      onUserLocationChange={(event) => {
        const c = event.nativeEvent.coordinate;
        if (c) userLocation.current = { latitude: c.latitude, longitude: c.longitude };
      }}
      initialRegion={CAMPUS_REGION}
      // Fires when the user finishes a drag or pinch: switch between pins and dots.
      onRegionChangeComplete={(region) => setZoomedOut(region.latitudeDelta > DOT_ZOOM_DELTA)}
      onPress={(event) => {
        // Tapping a marker can also reach the map; only close for taps on empty map.
        if (event.nativeEvent.action !== "marker-press") {
          closePanel();
        }
      }}>
      {rooms.map((room) => (
      <Marker key = {room.id}
      ref={(marker) => { markerRefs.current[room.id] = marker; }}
      coordinate =
      {{latitude: room.latitude, longitude: room.longitude }}
      onPress={ () => {
        lastPress.current = { roomId: room.id, at: Date.now() };
        openPanel(room);
      }}
      // After a map tap closes the panel, Apple Maps selects the next marker
      // without firing onPress, so open the panel on select too.
      onSelect={ () => {
        const press = lastPress.current;
        const recentPress = press !== null && Date.now() - press.at < TAP_WINS_MS;
        // Zoomed out, Apple Maps sometimes selects a nearby marker right after the tapped one,
        // with no tap behind it. A tap wins for a moment: ignore a different room selected just after.
        if (recentPress && press.roomId !== room.id) {
          // Deselect it too, or Apple Maps keeps it selected and ignores the next real tap on it.
          markerRefs.current[room.id]?.hideCallout();
          return;
        }
        // The tap that just happened already opened this room (and a re-open would reset the picker).
        // Compared with the tap, not selectedRoom: this select arrives ~2ms after the tap, before
        // React has re-rendered, so selectedRoom here is still the value from before the tap.
        if (recentPress && press.roomId === room.id) return;
        openPanel(room);
      }}
      // A custom view as the child replaces Apple's default balloon, which has a grow-on-select
      // animation (it visibly flashed when the TAP_WINS_MS guard deselected a stray marker).
      // The open room's marker swaps colours and draws on top of its neighbours.
      // A pin's point is its bottom centre; a dot's is its middle.
      anchor={zoomedOut ? { x: 0.5, y: 0.5 } : { x: 0.5, y: 1 }}
      zIndex={selectedRoom?.id === room.id ? OPEN_ROOM_Z_INDEX : restingZIndex[room.id]}>
        {zoomedOut
          ? <MarkerDot selected={selectedRoom?.id === room.id} closed={looksShut(room)} />
          : <MarkerPin selected={selectedRoom?.id === room.id} closed={looksShut(room)} />}
      </Marker>
    ))}
      </MapView>
      <PrayerCountdown />
      {!selectedRoom &&
      <View style={[styles.mapButtons, { bottom: tabBarHeight + 12 }]}>
        {/* Back to campus: the same view the map starts with. Always shown, even without location. */}
        <GlassView style={styles.mapButton} glassEffectStyle="regular" isInteractive>
          <Pressable style={styles.mapButtonPress} accessibilityRole="button" accessibilityLabel="Back to campus" onPress={() => {
            // Same "fly" camera move as the location button. ~2200m altitude matches the starting zoom.
            mapRef.current?.animateCamera({
              center: { latitude: CAMPUS_REGION.latitude, longitude: CAMPUS_REGION.longitude },
              altitude: 2200, heading: 0, pitch: 0,
            });
            setZoomedOut(false); // the starting zoom shows pins, not dots
          }}>
            <CampusIcon size={24} />
          </Pressable>
        </GlassView>
        {locationAllowed &&
        <GlassView style={styles.mapButton} glassEffectStyle="regular" isInteractive>
          <Pressable style={styles.mapButtonPress} onPress={recenter}
            accessibilityRole="button" accessibilityLabel="Show my location">
            <Ionicons name="navigate-outline" size={22} color={colors.grey} />
          </Pressable>
        </GlassView>}
      </View>}
      {selectedRoom &&
      <View style={[styles.panel, { paddingBottom: tabBarHeight + 16 }]}>
        {/* Icon-only buttons need a label, or VoiceOver reads the ✕ as "multiplication x" (#69). */}
        <Pressable style={styles.closeButton} onPress={closePanel}
          accessibilityRole="button" accessibilityLabel="Close">
          <Text style={styles.closeText}>✕</Text>
        </Pressable>

        <View style={styles.header}>
          <View style={styles.logo}>
            <MarkerPin selected={false} closed={!selectedOpen} height={60} />
          </View>
          <Text style={styles.name}>{selectedRoom.building}</Text>
        </View>

        <View style={styles.descriptionRow}>
          <Text style={styles.description}>
            { `${selectedRoom.floor}, Room ${selectedRoom.room_num}`}
          </Text>
          {/* Joining happens in the Requests tab: this jumps there and scrolls to this room. */}
          {roomHasRequests &&
          <Pressable onPress={() => { setFocusRoomId(selectedRoom.id); router.navigate("/requests"); }}>
            <Text style={styles.requestsLink}>Check current requests</Text>
          </Pressable>}
        </View>
        {/* #102: "Closed" above the hours. Needed most when a closed room still has a request:
            the button below then offers Join, and nothing else would say the room is closed. */}
        {!selectedOpen && <Text style={styles.closedText}>(Closed)</Text>}
        {hoursLabel !== null && <Text style={styles.hoursText}>{hoursLabel}</Text>}

        {/* Confirm before leaving others behind: a joiner leaving, or a requester handing over.
            A requester alone cancels without asking (nobody else is affected). */}
        {mode === "leave" ?
        <View style={styles.actions}>
          <View style={styles.confirmTextBox}>
            <Text style={styles.confirmText}>Leave this request?</Text>
            <Text style={styles.warningText}>
              Remember, {otherPerson(gender)} is expecting you.
            </Text>
          </View>
          <Pressable style={styles.confirmYes} disabled={busy} onPress={() => { setPanelMode("buttons"); leaveRequest(); }}>
            <Text style={styles.timeText}>Yes</Text>
          </Pressable>
          <Pressable style={styles.confirmNo} onPress={() => setPanelMode("buttons")}>
            <Text style={styles.confirmNoText}>No</Text>
          </Pressable>
        </View>
        : mode === "picker" ?
        <View style={styles.actions}>
          <Text style={styles.whenText}>When?</Text>
          {START_OFFSETS.map((minutes) => (
            <Pressable key={minutes} style={styles.timeButton} disabled={busy} onPress={() => setPendingPost({
              roomId: selectedRoom.id, minutes,
              // The server sets the real start from its own clock; the phone's is close enough to warn with.
              warning: startWarning(selectedRoom.building, new Date(Date.now() + minutes * 60_000), new Date()),
            })}>
              <Text style={styles.timeText}>{minutes}</Text>
              <Text style={styles.timeUnit} numberOfLines={1} adjustsFontSizeToFit>min</Text>
            </Pressable>
          ))}
          <Pressable style={styles.pickerClose} onPress={() => setPanelMode("buttons")}
            accessibilityRole="button" accessibilityLabel="Close">
            <Text style={styles.closeText}>✕</Text>
          </Pressable>
        </View>
        :
        <View style={styles.actions}>
          <Pressable style={styles.directionsButton} onPress={() => openDirections(selectedRoom)}
            accessibilityRole="button" accessibilityLabel="Directions">
            <Ionicons name="location" size={24} color={colors.scarlet} />
          </Pressable>
          {/* Once a request is in progress, the prayer is happening: "Done" ends it with no warning.
              Done only hides it here; deleting would lose it from the tally. */}
          {hereRequestRow && isInProgress(hereRequestRow.start_time, now) ?
          <Pressable style={[styles.requestButton, styles.doneButton]} onPress={() => markDone(hereRequestRow.id)}>
            <Text style={styles.cancelTitle} numberOfLines={1}>Done</Text>
            <Text style={styles.cancelDetail} numberOfLines={1}>
              {myRequestRoom?.building} · {formatTime(hereRequestRow.start_time)}
            </Text>
          </Pressable>
          : hereRequestRow ?
          <Pressable
            style={[styles.requestButton, styles.cancelButton, busy && styles.busyButton]}
            disabled={busy}
            onPress={() => (leaveAction === "leave" ? setPanelMode("leave") : leaveRequest())}>
            <Text style={styles.cancelTitle} numberOfLines={1}>
              {/* With joiners, leaving hands it over to the earliest one */}
              {leaveAction === "leave" ? "Leave request" : "Cancel to start a new request"}
            </Text>
            <Text style={styles.cancelDetail} numberOfLines={1}>
              {myRequestRoom?.building} · {formatTime(hereRequestRow.start_time)}
            </Text>
          </Pressable>
          : hereJoinedRow && isInProgress(hereJoinedRow.start_time, now) ?
          <Pressable style={[styles.requestButton, styles.doneButton]} onPress={() => markDone(hereJoinedRow.id)}>
            <Text style={styles.cancelTitle} numberOfLines={1}>Done</Text>
            <Text style={styles.cancelDetail} numberOfLines={1}>
              {myJoinedRoom?.building} · {formatTime(hereJoinedRow.start_time)}
            </Text>
          </Pressable>
          : hereJoinedRow ?
          <Pressable style={[styles.requestButton, styles.cancelButton, busy && styles.busyButton]} disabled={busy} onPress={() => setPanelMode("leave")}>
            <Text style={styles.cancelTitle} numberOfLines={1}>Leave request</Text>
            <Text style={styles.cancelDetail} numberOfLines={1}>
              {myJoinedRoom?.building} · {formatTime(hereJoinedRow.start_time)}
            </Text>
          </Pressable>
          : hereFinishingRow ?
          // Waiting for the server to delete it. Tapping re-fetches; once it's gone,
          // myRequestId/myJoinedId come back null and the normal Request button returns.
          <Pressable style={[styles.requestButton, styles.finishingButton]} onPress={() => { loadRequests(); loadJoins(); }}>
            <Text style={styles.cancelTitle} numberOfLines={1}>Finishing up · tap to refresh</Text>
            <Text style={styles.cancelDetail} numberOfLines={1}>
              You can request again from {formatTime(freeAgainAt(hereFinishingRow.start_time))}
            </Text>
          </Pressable>
          : joinableHere && loaded && !busy ?
          // handleJoin explains instead if the user is already in a request elsewhere.
          // counts holds joiners only, so + 1 for the requester (as in the Requests tab).
          <Pressable style={styles.requestButton} onPress={() => handleJoin(joinableHere.id)}
            accessibilityRole="button">
            <Text style={styles.cancelTitle} numberOfLines={1}>Join</Text>
            <Text style={styles.cancelDetail} numberOfLines={1}>
              {formatTime(joinableHere.start_time)} · {(counts[joinableHere.id] ?? 0) + 1} going
            </Text>
          </Pressable>
          : !selectedOpen ?
          // #68: a closed room takes no new requests (the database refuses them too). A request
          // already here when it closed still shows Join, Leave or Done above: it runs its course.
          <View style={[styles.requestButton, styles.closedButton]} accessible accessibilityLabel="Closed right now">
            <Text style={styles.requestText}>Closed right now</Text>
          </View>
          :
          // Not offered until the first load is in (the user may already have a request that hasn't
          // arrived yet), nor while an action is on its way (a post shows the spinner here).
          <Pressable style={[styles.requestButton, (busy || !loaded) && styles.busyButton]}
            disabled={busy || !loaded} onPress={() => { if (!explainAlreadyInRequest("request")) setPanelMode("picker"); }}>
            {busy || !loaded
              ? <ActivityIndicator color={colors.paper} />
              : <Text style={styles.requestText}>Request</Text>}
          </Pressable>}
        </View>}
        {/* Only alongside the Join button above: a different start time is a separate group. */}
        {mode === "buttons" && selectedOpen && joinableHere && loaded && !busy && !hereRequestRow && !hereJoinedRow && !hereFinishingRow &&
        <Pressable style={styles.startAnother} onPress={() => { if (!explainAlreadyInRequest("request")) setPanelMode("picker"); }}
          accessibilityRole="button">
          <Text style={styles.requestsLink}>Start another request</Text>
        </Pressable>}
      </View>}
      {/* Request posts and closes the picker; Back returns to the picker to choose another time. */}
      {pendingPost &&
      <PostRequestNotice
        busy={busy}
        warning={pendingPost.warning}
        onRequest={() => {
          setPendingPost(null);
          setPanelMode("buttons");
          postRequest(pendingPost.roomId, pendingPost.minutes);
        }}
        onBack={() => setPendingPost(null)} />}
    </View>
  );
}

const styles = StyleSheet.create({
  container: {
    flex: 1,
    alignItems: "center",
    justifyContent: "center",
  },
    map: {
    width: '100%',
    height: '100%',
  },
  panel: {
    position: "absolute",   // float on top, out of the normal layout
    bottom: 0,              // glued to the bottom edge
    left: 0,                // stretch from the left edge...
    right: 0,               // ...to the right edge
                            // no top: the panel is as tall as its content

    backgroundColor: colors.paper,
    borderTopLeftRadius: 24,
    borderTopRightRadius: 24,
    padding: 20,

    // shadow (iOS)
    shadowColor: "black",
    shadowOpacity: 0.15,
    shadowRadius: 10,
    shadowOffset: { width: 0, height: -2 },   // negative height = shadow goes upward

    // shadow (Android)
    elevation: 10,
  },
  closeButton: {
    position: "absolute",   // pinned to the panel's top-right corner
    top: 12,
    right: 12,
    padding: 8,
    zIndex: 1,              // stay tappable above the header row
  },
  closeText: {
    fontSize: 18,
    color: colors.grey,
  },
  mapButtons: {
    position: "absolute",
    right: 16,
    gap: 10,                // campus button stacked above the location button
  },
  mapButton: {
    width: 48,
    height: 48,
    borderRadius: 24,
    overflow: "hidden",
  },
  mapButtonPress: {
    flex: 1,
    alignItems: "center",
    justifyContent: "center",
  },
  header: {
    flexDirection: "row",   // logo and name side by side
    alignItems: "center",
    marginTop: 8,
  },
  logo: {
    marginRight: 12,
  },
  name: {
    flex: 1,                // take the rest of the row; long names wrap
    fontSize: 22,
    fontWeight: "bold",
  },
  descriptionRow: {
    flexDirection: "row",   // room text on the left, link on the right
    justifyContent: "space-between",
    alignItems: "center",
    marginTop: 16,
  },
  description: {
    color: colors.grey,
  },
  hoursText: {
    color: colors.grey,
    marginTop: 4,
  },
  closedText: {
    color: colors.ink,
    fontWeight: "bold",
    marginTop: 4,
  },
  startAnother: {
    alignSelf: "center",
    paddingVertical: 4,     // a bigger tap target than the text alone
    marginBottom: 8,
  },
  requestsLink: {
    color: colors.scarlet,
    fontWeight: "bold",
  },
  actions: {
    flexDirection: "row",
    alignItems: "center",
    marginTop: 20,
    marginBottom: 12,
  },
  directionsButton: {
    width: 52,
    height: 52,
    borderRadius: 26,
    borderWidth: 1,
    borderColor: colors.line,
    alignItems: "center",
    justifyContent: "center",
    marginRight: 12,
  },
  requestButton: {
    flex: 1,                // stretch across the rest of the row
    height: 52,
    borderRadius: 26,
    backgroundColor: colors.ink,
    alignItems: "center",
    justifyContent: "center",
  },
  busyButton: {
    opacity: 0.6,           // dimmed while an action is on its way or data is still loading
  },
  requestText: {
    color: colors.paper,
    fontSize: 18,
    fontWeight: "bold",
  },
  whenText: {
    fontSize: 16,
    fontWeight: "bold",
    marginRight: 8,
  },
  timeButton: {
    flex: 1,                // the five buttons share the row equally
    height: 52,
    borderRadius: 26,
    backgroundColor: colors.ink,
    alignItems: "center",
    justifyContent: "center",
    marginRight: 6,
  },
  timeText: {
    color: colors.paper,
    fontSize: 16,
    fontWeight: "bold",
  },
  timeUnit: {
    color: colors.paper,
    fontSize: 10,
    paddingHorizontal: 4,   // keeps the word off the rounded edges
  },
  pickerClose: {
    padding: 8,
  },
  cancelButton: {
    backgroundColor: colors.scarlet, // scarlet: you're in a request
    paddingHorizontal: 16,
  },
  doneButton: {
    backgroundColor: colors.success,   // green: the prayer is happening, nothing to warn about
    paddingHorizontal: 16,
  },
  closedButton: {
    backgroundColor: colors.greyLight, // greyed out: nothing to tap (still 4.5:1 with white text)
  },
  finishingButton: {
    backgroundColor: colors.grey,   // grey: nothing to do but wait (dark enough for white text)
    paddingHorizontal: 16,
  },
  cancelTitle: {
    color: colors.paper,
    fontSize: 16,
    fontWeight: "bold",
  },
  cancelDetail: {
    color: colors.paper,
    fontSize: 12,
    opacity: 0.85,
  },
  confirmTextBox: {
    flex: 1,
    marginRight: 8,
  },
  confirmText: {
    fontSize: 16,
    fontWeight: "bold",
  },
  warningText: {
    fontSize: 13,
    color: colors.grey,
    marginTop: 2,
  },
  confirmYes: {
    height: 52,
    paddingHorizontal: 24,
    borderRadius: 26,
    backgroundColor: colors.scarlet,
    alignItems: "center",
    justifyContent: "center",
    marginRight: 8,
  },
  confirmNo: {
    height: 52,
    paddingHorizontal: 24,
    borderRadius: 26,
    borderWidth: 1,
    borderColor: colors.line,
    alignItems: "center",
    justifyContent: "center",
  },
  confirmNoText: {
    fontSize: 16,
    fontWeight: "bold",
  },
});
