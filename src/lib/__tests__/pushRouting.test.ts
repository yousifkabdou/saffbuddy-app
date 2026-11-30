import { describe, expect, it } from "@jest/globals";
import { pushDestination } from "@/lib/pushRouting";

describe("where tapping a notification goes", () => {
  it("'joined' opens the Requests tab at the user's own request", () => {
    expect(pushDestination({ kind: "joined" })).toEqual({ pathname: "/requests", params: { show: "mine" } });
  });

  it.each(["left", "left_alone", "now_yours", "now_yours_alone"])(
    "'%s' opens the Requests tab at the user's own request",
    (kind) => {
      expect(pushDestination({ kind })).toEqual({ pathname: "/requests", params: { show: "mine" } });
    },
  );

  it("'new_request' opens the Requests tab without jumping to a request (the user isn't in one)", () => {
    expect(pushDestination({ kind: "new_request" })).toEqual({ pathname: "/requests", params: {} });
  });

  it("a server push kind this version doesn't know still opens the Requests tab (ADR 0003)", () => {
    expect(pushDestination({ kind: "something_new" })).toEqual({ pathname: "/requests", params: {} });
  });

  it("a start reminder opens its room on the map", () => {
    expect(pushDestination({ kind: "start_reminder", roomId: "room-1" })).toEqual({ pathname: "/", params: { room: "room-1" } });
  });

  it("a start reminder without a room still opens the map", () => {
    expect(pushDestination({ kind: "start_reminder" })).toEqual({ pathname: "/", params: {} });
  });

  it("a prayer reminder opens the map", () => {
    expect(pushDestination({ kind: "prayer" })).toEqual({ pathname: "/", params: {} });
  });

  it("a notification with no kind goes nowhere", () => {
    expect(pushDestination({})).toBeNull();
    expect(pushDestination(undefined)).toBeNull();
    expect(pushDestination(null)).toBeNull();
    expect(pushDestination({ kind: 42 })).toBeNull();
    expect(pushDestination({ kind: "" })).toBeNull();
  });
});
