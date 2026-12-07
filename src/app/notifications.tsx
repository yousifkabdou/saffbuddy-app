import TitlePill, { useTitleSpace } from "@/components/TitlePill";
import { Text } from "@/components/AppText";
import { LocalSwitches } from "@/lib/notificationSettings";
import {
  loadServerSwitches, readAllOnCopy, readLocalSwitches, saveLocalSwitches, saveServerSwitch, ServerSwitches,
} from "@/lib/notificationStore";
import { syncPushToken } from "@/lib/pushTokens";
import { applyNotificationSwitches } from "@/lib/reminderScheduler";
import { createServerSwitchSaves } from "@/lib/serverSwitchSaves";
import { colors } from "@/theme";
import Ionicons from "@expo/vector-icons/Ionicons";
import { GlassView } from "expo-glass-effect";
import * as Notifications from "expo-notifications";
import { useRouter } from "expo-router";
import { useCallback, useEffect, useState } from "react";
import { ActivityIndicator, Alert, AppState, Linking, Pressable, ScrollView, StyleSheet, Switch, View } from "react-native";
import { useSafeAreaInsets } from "react-native-safe-area-context";

// What iOS says about notifications for the app: allowed, never asked, or turned off.
type Permission = "granted" | "ask" | "off";

// Notifications screen (#51), opened from the side menu: "All notifications", then one switch per
// type. The first three are saved to the account (the server sends those pushes and skips users
// who turned them off); the reminders are saved on this phone and scheduled or cancelled at once.
export default function NotificationsScreen() {
  const router = useRouter();
  const insets = useSafeAreaInsets();
  const top = useTitleSpace();
  const [server, setServer] = useState<ServerSwitches | null>(null);
  const [failed, setFailed] = useState(false);
  // Read once when the screen opens: it's on the phone, so it's there straight away.
  const [local, setLocal] = useState<LocalSwitches>(readLocalSwitches);
  const [permission, setPermission] = useState<Permission | null>(null);
  // Saves the account switches one at a time and puts a switch back if its save fails
  // (src/lib/serverSwitchSaves.ts). Made once per screen (useState's first value), since it
  // remembers what the server has; everything it's given is stable across renders.
  const [saves] = useState(() => createServerSwitchSaves<keyof ServerSwitches>({
    save: saveServerSwitch,
    show: (key, value) => setServer((s) => (s ? { ...s, [key]: value } : s)),
    // The master switch also turns the phone's reminders off or back on.
    onSaved: async (key) => { if (key === "enabled") await applyNotificationSwitches(); },
    onFailed: () => Alert.alert("Couldn’t save", "Check your connection and try again."),
  }));

  const load = useCallback(async () => {
    setFailed(false);
    const switches = await loadServerSwitches();
    if (switches) {
      saves.loaded(switches);
      setServer(switches);
      // "All notifications" may have been changed on another phone: apply it to this one's reminders.
      applyNotificationSwitches();
    } else setFailed(true);
  }, [saves]);

  useEffect(() => {
    // eslint-disable-next-line react-hooks/set-state-in-effect -- fetch on open; state is only set after the await
    load();
  }, [load]);

  // Check iOS's permission on open and whenever the app comes back to the front, so returning
  // from Settings after turning notifications on updates the screen.
  const checkPermission = useCallback(async () => {
    try {
      const p = await Notifications.getPermissionsAsync();
      setPermission(p.granted ? "granted" : p.status === "undetermined" && p.canAskAgain ? "ask" : "off");
    } catch {
      setPermission("off");
    }
  }, []);

  useEffect(() => {
    // eslint-disable-next-line react-hooks/set-state-in-effect -- reads iOS's setting; state is only set after the await
    checkPermission();
    const sub = AppState.addEventListener("change", (state) => {
      if (state === "active") checkPermission();
    });
    return () => sub.remove();
  }, [checkPermission]);

  // Never asked yet (rare: the map asks first). Asks, then plans the reminders; syncPushToken
  // resolves once the user has answered, and saves the token in the background.
  const askPermission = async () => {
    await syncPushToken();
    await checkPermission();
    await applyNotificationSwitches();
  };

  // A server switch: shown flipped straight away, put back to the server's value if the save fails.
  const setServerSwitch = (key: keyof ServerSwitches, value: boolean) => {
    saves.flip(key, value);
  };

  // A phone-only switch: saved on the phone, then reminders scheduled or cancelled at once.
  const setLocalSwitch = (key: keyof LocalSwitches, value: boolean) => {
    const next = { ...local, [key]: value };
    setLocal(next);
    saveLocalSwitches(next);
    applyNotificationSwitches();
  };

  // The type switches stay visible but greyed out while "All notifications" is off: their
  // values are kept, and come back when it's turned on. Until the account's switches load (or if
  // they can't, offline), the phone's copy of it decides, so the reminders can still be changed.
  const typesOff = !(server ? server.enabled : readAllOnCopy());

  return (
    <View style={styles.screen}>
      <ScrollView contentContainerStyle={{ paddingTop: top + 24, paddingBottom: insets.bottom + 24 }}>
        {permission === "off" && (
          <View style={[styles.card, styles.banner]}>
            <Text style={styles.bannerText}>Notifications are turned off for SaffBuddy in iOS Settings.</Text>
            <Pressable style={styles.bannerButton} onPress={() => Linking.openSettings()} accessibilityRole="link">
              <Text style={styles.bannerButtonText}>Open Settings</Text>
            </Pressable>
          </View>
        )}
        {permission === "ask" && (
          <View style={[styles.card, styles.banner]}>
            <Text style={styles.bannerText}>Allow notifications to hear about requests and prayer times.</Text>
            <Pressable style={styles.bannerButton} onPress={askPermission} accessibilityRole="button">
              <Text style={styles.bannerButtonText}>Turn on notifications</Text>
            </Pressable>
          </View>
        )}

        {failed ? (
          <View>
            <Text style={styles.message}>Couldn’t load your notification settings.</Text>
            <Pressable style={styles.textButton} onPress={load} accessibilityRole="button">
              <Text style={styles.linkText}>Try again</Text>
            </Pressable>
          </View>
        ) : !server ? (
          <ActivityIndicator style={styles.spinner} color={colors.grey} />
        ) : (
          <>
            <View style={styles.card}>
              <SwitchRow label="All notifications" value={server.enabled}
                onChange={(v) => setServerSwitch("enabled", v)} />
            </View>

            <Text style={styles.section}>Requests</Text>
            <View style={styles.card}>
              <SwitchRow label="Someone posts a request" value={server.new_request} disabled={typesOff}
                onChange={(v) => setServerSwitch("new_request", v)} />
              <SwitchRow label="Someone joins your request" value={server.joined} disabled={typesOff} divider
                onChange={(v) => setServerSwitch("joined", v)} />
              <SwitchRow label="Someone leaves your request" value={server.someone_left} disabled={typesOff} divider
                onChange={(v) => setServerSwitch("someone_left", v)} />
            </View>
            <Text style={styles.note}>Even with “Someone leaves” off, you’re told when a request becomes yours</Text>
          </>
        )}

        {/* On the phone, so shown even when the account's switches couldn't load. */}
        <Text style={styles.section}>Reminders</Text>
        <View style={styles.card}>
          <SwitchRow label="Request start reminder" value={local.startReminder} disabled={typesOff}
            onChange={(v) => setLocalSwitch("startReminder", v)} />
          <SwitchRow label="At each prayer time" value={local.atPrayerTime} disabled={typesOff} divider
            onChange={(v) => setLocalSwitch("atPrayerTime", v)} />
          <SwitchRow label="30 minutes before each prayer" value={local.before30} disabled={typesOff} divider
            onChange={(v) => setLocalSwitch("before30", v)} />
        </View>
        <Text style={styles.note}>Sounds are set in iOS Settings → Notifications → SaffBuddy</Text>
      </ScrollView>

      <TitlePill title="Notifications" />
      {/* Back to the tabs (this screen is pushed on top of them). */}
      <GlassView style={[styles.backButton, { top: insets.top + 12 }]} glassEffectStyle="regular" isInteractive>
        <Pressable style={styles.backPress} onPress={() => router.back()} accessibilityRole="button" accessibilityLabel="Back">
          <Ionicons name="chevron-back" size={22} color={colors.ink} />
        </Pressable>
      </GlassView>
    </View>
  );
}

function SwitchRow({ label, value, onChange, disabled, divider }: {
  label: string; value: boolean; onChange: (v: boolean) => void; disabled?: boolean; divider?: boolean;
}) {
  return (
    <View style={[styles.row, divider && styles.rowDivider]}>
      <Text style={[styles.label, disabled && styles.labelDisabled]}>{label}</Text>
      <Switch value={value} onValueChange={onChange} disabled={disabled} accessibilityLabel={label}
        trackColor={{ true: colors.scarlet }} />
    </View>
  );
}

const styles = StyleSheet.create({
  screen: {
    flex: 1,
    backgroundColor: colors.background,
  },
  spinner: {
    marginTop: 24,
  },
  card: {
    backgroundColor: colors.paper,
    borderRadius: 20,
    marginHorizontal: 16,
    paddingHorizontal: 20,
    shadowColor: "black",
    shadowOpacity: 0.08,
    shadowRadius: 8,
    shadowOffset: { width: 0, height: 2 },
  },
  banner: {
    paddingVertical: 16,
    marginBottom: 24,
    gap: 12,
  },
  bannerText: {
    fontSize: 15,
    color: colors.ink,
  },
  bannerButton: {
    alignSelf: "flex-start",
    backgroundColor: colors.scarlet,
    borderRadius: 18,
    paddingVertical: 8,
    paddingHorizontal: 16,
    minHeight: 36,
    justifyContent: "center",
  },
  bannerButtonText: {
    color: colors.paper,
    fontSize: 15,
    fontWeight: "600",
  },
  section: {
    fontSize: 13,
    fontWeight: "600",
    color: colors.grey,
    textTransform: "uppercase",
    marginTop: 28,
    marginBottom: 8,
    marginHorizontal: 36,
  },
  row: {
    flexDirection: "row",
    alignItems: "center",
    paddingVertical: 12,
    gap: 12,
  },
  rowDivider: {
    borderTopWidth: StyleSheet.hairlineWidth,
    borderTopColor: colors.line,
  },
  label: {
    flex: 1,
    fontSize: 16,
    color: colors.ink,
  },
  labelDisabled: {
    color: colors.greyLight,
  },
  note: {
    textAlign: "center",
    color: colors.grey,
    fontSize: 12,
    marginTop: 12,
    marginHorizontal: 24,
  },
  message: {
    textAlign: "center",
    color: colors.grey,
    marginTop: 24,
    marginHorizontal: 24,
  },
  textButton: {
    alignSelf: "center",
    marginTop: 16,
    paddingVertical: 8,
    paddingHorizontal: 16,
    minHeight: 36,
    justifyContent: "center",
  },
  linkText: {
    color: colors.scarlet,
    fontSize: 16,
    fontWeight: "600",
  },
  backButton: {
    position: "absolute",
    left: 16,
    width: 44,
    height: 44,
    borderRadius: 22,
    overflow: "hidden",
  },
  backPress: {
    flex: 1,
    alignItems: "center",
    justifyContent: "center",
  },
});
