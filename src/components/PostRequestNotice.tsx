import { Text } from "@/components/AppText";
import { POST_COOLDOWN_MINUTES } from "@/lib/requestTime";
import { colors } from "@/theme";
import { useEffect, useState } from "react";
import { Modal, Pressable, StyleSheet, View } from "react-native";

// How long the notice stays up before either button works, so it gets read rather than tapped away.
const WAIT_SECONDS = 3;

// Shown after picking a time and before the request is posted: a user can post at most one request
// every POST_COOLDOWN_MINUTES (#67), so cancelling this one may mean a wait before the next, and
// nobody should find that out by being refused.
// The parent renders it only while a post is pending, so every time it appears it's a fresh
// component and the countdown starts again from WAIT_SECONDS.
// warning, when given, is about the building's usual hours (src/lib/buildingHours.ts): shown
// first, in bold, since it's the part specific to this request. It never stops the post.
export default function PostRequestNotice({ busy, warning, onRequest, onBack }: {
  busy: boolean;          // a request action is already running: Request waits for it
  warning?: string | null;
  onRequest: () => void;
  onBack: () => void;
}) {
  const [secondsLeft, setSecondsLeft] = useState(WAIT_SECONDS);

  // One timer per second, each scheduling the next until it reaches 0. Cleared if the notice
  // closes in between, so nothing updates a component that's gone.
  useEffect(() => {
    if (secondsLeft === 0) return;
    const timer = setTimeout(() => setSecondsLeft(secondsLeft - 1), 1000);
    return () => clearTimeout(timer);
  }, [secondsLeft]);

  const locked = secondsLeft > 0;

  return (
    // transparent + no press handler on the backdrop: tapping outside doesn't close it.
    // onRequestClose is Android's back button; it only works once the countdown is over.
    <Modal transparent animationType="fade" visible onRequestClose={() => { if (!locked) onBack(); }}>
      <View style={styles.backdrop}>
        <View style={styles.card} accessibilityViewIsModal>
          <Text style={styles.title}>Heads up</Text>
          {warning && <Text style={[styles.body, styles.warning]}>{warning}</Text>}
          <Text style={styles.body}>
            If you cancel, you can&apos;t request again until {POST_COOLDOWN_MINUTES} minutes after this one.
          </Text>
          <View style={styles.buttons}>
            <Pressable
              style={[styles.backButton, locked && styles.locked]}
              disabled={locked}
              onPress={onBack}
              accessibilityRole="button"
              accessibilityState={{ disabled: locked }}>
              <Text style={styles.backText}>Back</Text>
            </Pressable>
            <Pressable
              style={[styles.requestButton, (locked || busy) && styles.locked]}
              disabled={locked || busy}
              onPress={onRequest}
              accessibilityRole="button"
              accessibilityLabel={locked ? `Request, available in ${secondsLeft} seconds` : "Request"}
              accessibilityState={{ disabled: locked || busy }}>
              <Text style={styles.requestText}>{locked ? `Request (${secondsLeft})` : "Request"}</Text>
            </Pressable>
          </View>
        </View>
      </View>
    </Modal>
  );
}

const styles = StyleSheet.create({
  backdrop: {
    flex: 1,
    backgroundColor: "rgba(0, 0, 0, 0.45)",
    alignItems: "center",
    justifyContent: "center",
    padding: 32,
  },
  card: {
    width: "100%",
    maxWidth: 340,
    backgroundColor: colors.paper,
    borderRadius: 24,
    padding: 24,
  },
  title: {
    fontSize: 20,
    fontWeight: "bold",
    color: colors.ink,
  },
  body: {
    fontSize: 17,
    lineHeight: 24,
    color: colors.ink,
    marginTop: 8,
  },
  warning: {
    fontWeight: "bold",
  },
  buttons: {
    flexDirection: "row",
    marginTop: 24,
    gap: 12,
  },
  backButton: {
    flex: 1,
    height: 52,
    borderRadius: 26,
    borderWidth: 1,
    borderColor: colors.line,
    alignItems: "center",
    justifyContent: "center",
  },
  backText: {
    fontSize: 16,
    fontWeight: "bold",
    color: colors.ink,
  },
  requestButton: {
    flex: 1,
    height: 52,
    borderRadius: 26,
    backgroundColor: colors.scarlet,
    alignItems: "center",
    justifyContent: "center",
  },
  requestText: {
    fontSize: 16,
    fontWeight: "bold",
    color: colors.paper,
    fontVariant: ["tabular-nums"], // the countdown digit doesn't make the label jump
  },
  locked: {
    opacity: 0.45,
  },
});
