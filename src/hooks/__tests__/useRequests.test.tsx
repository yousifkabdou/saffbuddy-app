// useRequests after failed or slow calls (issue #71). The hook is tested through what it returns
// (state and actions); only the outside world is faked: the Supabase client and the offline check.
import { beforeEach, describe, expect, it, jest } from "@jest/globals";
import { useRequests } from "@/hooks/useRequests";
import { act } from "react";
import { createRoot } from "test-renderer";

// One queued answer per call, by name ("rpc:post_request", "from:requests"). A name with nothing
// queued answers with its default, so each test only spells out the calls it cares about.
type Answer = { data: unknown; error: { message: string; code?: string } | null };
let queued: Record<string, Answer[]> = {};
const defaults: Record<string, Answer> = {
  "from:requests": { data: [], error: null },
  "rpc:my_request_id": { data: null, error: null },
  "rpc:request_count": { data: [], error: null },
  "rpc:check_for_member_request": { data: null, error: null },
};
const answer = (name: string): Answer => queued[name]?.shift() ?? defaults[name] ?? { data: null, error: null };
const queue = (name: string, ...answers: Answer[]) => {
  queued[name] = [...(queued[name] ?? []), ...answers];
};
const failed = (message = "Network request failed"): Answer => ({ data: null, error: { message } });

// jest.mock factories may only use variables whose names start with "mock".
const mockAnswer = (name: string) => answer(name);
jest.mock("@/lib/supabase", () => ({
  supabase: {
    rpc: jest.fn(async (name: string) => mockAnswer(`rpc:${name}`)),
    from: jest.fn((table: string) => ({
      // requests: .select(...).order(...); joiners: .insert(...)
      select: () => ({ order: async () => mockAnswer(`from:${table}`) }),
      insert: async () => mockAnswer(`from:${table}`),
    })),
    auth: { getSession: jest.fn(async () => ({ data: { session: { user: { id: "me" } } } })) },
  },
}));
jest.mock("@/lib/network", () => ({
  ...(jest.requireActual("@/lib/network") as object),
  isOffline: jest.fn(async () => false),
}));

// A request starting an hour from now: open to join, cancel and leave.
const later = () => new Date(Date.now() + 60 * 60 * 1000).toISOString();
const row = (id: string) => ({ id, room_id: "room-1", start_time: later() });

// Renders the hook in a bare component and lets the mount loads finish.
// gender null: no live-update channel, which these tests don't need.
async function renderUseRequests() {
  const onActionError = jest.fn();
  const result = {} as { current: ReturnType<typeof useRequests> };
  function Probe() {
    result.current = useRequests(null, onActionError);
    return null;
  }
  const root = createRoot();
  await act(async () => root.render(<Probe />));
  return { result, onActionError, unmount: () => act(() => root.unmount()) };
}

beforeEach(() => {
  queued = {};
});

describe("postRequest", () => {
  it("shows the new request as the user's own even if the follow-up load fails", async () => {
    const { result, onActionError } = await renderUseRequests();

    queue("rpc:post_request", { data: "req-new", error: null });
    queue("from:requests", { data: [row("req-new")], error: null });
    queue("rpc:my_request_id", failed());
    await act(() => result.current.postRequest("room-1", 10));

    expect(result.current.myRequestId).toBe("req-new");
    expect(onActionError).not.toHaveBeenCalled();
  });
});

describe("joinRequest", () => {
  it("reloads the list after a failed join, so a request that's gone stops offering Join", async () => {
    queue("from:requests", { data: [row("req-other")], error: null });
    const { result, onActionError } = await renderUseRequests();
    expect(result.current.requests.map((r) => r.id)).toEqual(["req-other"]);

    // The requester cancelled just before the tap, so the insert is refused.
    queue("from:joiners", failed("violates row-level security policy"));
    queue("from:requests", { data: [], error: null });
    await act(() => result.current.joinRequest("req-other"));

    expect(onActionError).toHaveBeenCalledWith("join", expect.anything());
    expect(result.current.requests).toEqual([]);
    expect(result.current.myJoinedId).toBeNull();
  });
});

describe("leaveRequest", () => {
  it("reloads after a failed cancel, so a cancel that went through still shows the user as out", async () => {
    queue("from:requests", { data: [row("req-mine")], error: null });
    queue("rpc:my_request_id", { data: "req-mine", error: null });
    const { result, onActionError } = await renderUseRequests();
    expect(result.current.myRequestId).toBe("req-mine");

    // The cancel reached the database, but the answer timed out on the way back.
    queue("rpc:leave_request", failed("timeout"));
    queue("from:requests", { data: [], error: null });
    queue("rpc:my_request_id", { data: null, error: null });
    await act(() => result.current.leaveRequest());

    expect(onActionError).toHaveBeenCalledWith("cancel", expect.objectContaining({ message: "timeout" }));
    expect(result.current.myRequestId).toBeNull();
    expect(result.current.requests).toEqual([]);
  });
});
