import { describe, expect, it } from "@jest/globals";
import { pushStepFor } from "@/lib/pushPermission";

describe("pushStepFor", () => {
  it("asks when the user has never answered (first map visit, or an existing user's next launch)", () => {
    expect(pushStepFor({ status: "undetermined", granted: false, canAskAgain: true })).toBe("ask");
  });

  it("registers this phone's token when allowed", () => {
    expect(pushStepFor({ status: "granted", granted: true, canAskAgain: true })).toBe("register");
  });

  it("never asks again after a refusal, and removes this phone's token", () => {
    expect(pushStepFor({ status: "denied", granted: false, canAskAgain: false })).toBe("remove");
  });

  it("doesn't ask when iOS says it can't, even if undecided", () => {
    expect(pushStepFor({ status: "undetermined", granted: false, canAskAgain: false })).toBe("remove");
  });
});
