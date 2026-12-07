// The Requests tab's Join button (issue #71). The screen is rendered with the shared request state
// faked, so the test controls exactly what it knows: here, whether the first load is in yet.
// This file lives outside src/app on purpose: Expo Router turns every file in src/app into a route.
import { beforeEach, describe, expect, it, jest } from "@jest/globals";
import Requests from "@/app/(tabs)/requests";
import { act } from "react";
import { createRoot, type TestInstance } from "test-renderer";

const mockHandleJoin = jest.fn();
let mockShared: Record<string, unknown> = {};
jest.mock("@/context/RequestsContext", () => ({ useSharedRequests: () => mockShared }));
jest.mock("expo-router", () => ({
  useFocusEffect: () => {},
  useLocalSearchParams: () => ({}),
  useRouter: () => ({ navigate: () => {}, setParams: () => {} }),
}));
jest.mock("expo-router/js-tabs", () => ({ useBottomTabBarHeight: () => 0 }));
jest.mock("@/components/TitlePill", () => ({ __esModule: true, default: () => null, useTitleSpace: () => 0 }));
jest.mock("@expo/vector-icons/Ionicons", () => () => null);

const NOW = Date.UTC(2026, 11, 7, 12, 0);
const room = { id: "room-1", building: "Thompson Library", floor: "Floor 2", room_num: "201" };
// Someone else's request, an hour away: the row offers Join.
const request = { id: "req-1", room_id: "room-1", start_time: new Date(NOW + 60 * 60 * 1000).toISOString() };

function sharedState(overrides: Record<string, unknown>) {
  return {
    rooms: [room], requests: [request], now: NOW, loaded: true, gender: "Men",
    counts: {}, myRequestId: null, myJoinedId: null, doneId: null, busy: false, leaveAction: "cancel",
    markDone: () => {}, handleJoin: mockHandleJoin, leaveRequest: () => {},
    setOpenRoomId: () => {}, focusRoomId: null, setFocusRoomId: () => {},
    activeRequestRow: undefined, activeJoinedRow: undefined,
    ...overrides,
  };
}

// The pressable whose text is "Join". Pressable renders an accessible host view.
function joinButton(container: TestInstance) {
  const hasText = (node: TestInstance, text: string): boolean =>
    node.children.some((child) => (typeof child === "string" ? child === text : hasText(child, text)));
  const [button] = container.queryAll((node) => node.props.accessible === true && hasText(node, "Join"),
    { matchDeepestOnly: true });
  if (!button) throw new Error("no Join button on screen");
  return button;
}

// A tap as a screen reader sends it: Pressable runs onPress unless it's disabled.
function press(button: TestInstance) {
  act(() => button.props.onClick({ nativeEvent: {}, target: button, currentTarget: button }));
}

async function render() {
  const root = createRoot();
  await act(async () => root.render(<Requests />));
  return root.container;
}

beforeEach(() => {
  mockHandleJoin.mockClear();
});

describe("Requests tab Join button", () => {
  it("joins when tapped once requests and joins have loaded", async () => {
    mockShared = sharedState({ loaded: true });
    const button = joinButton(await render());

    expect(button.props.accessibilityState.disabled).toBeFalsy();
    press(button);
    expect(mockHandleJoin).toHaveBeenCalledWith("req-1");
  });

  // Until joins load, the app can't tell whether the user is already in this request (or another),
  // so a tap could get "You're already in a request" for the request they're in.
  it("can't be tapped before the first load is in", async () => {
    mockShared = sharedState({ loaded: false });
    const button = joinButton(await render());

    expect(button.props.accessibilityState.disabled).toBe(true);
    press(button);
    expect(mockHandleJoin).not.toHaveBeenCalled();
  });
});
