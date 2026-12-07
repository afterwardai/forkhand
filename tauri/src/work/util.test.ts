import { describe, expect, it } from "vitest";
import { boardYaml, clock, failureText, monotonePath } from "./util";

describe("the board", () => {
  it("writes board.yml without empty names", () => {
    const text = boardYaml({ enabled: true, channel: "factory", name: " ", scope: "acme", profile: "forkhand", shareToPlatforms: false });
    expect(text).toContain("enabled: true\nchannel: factory\nprofile: forkhand\nscope: acme\nshare_to_platforms: false\n");
    expect(text).not.toContain("name:");
  });
});

describe("words", () => {
  it("says why a run failed", () => {
    expect(failureText({})).toMatch(/without saying why/);
    expect(failureText({ error: "The scan failed:" })).toMatch(/^The scan failed: the agent stopped/);
  });
  it("runs a clock", () => {
    expect(clock(0, 247_000)).toBe("4:07");
    expect(clock(0, 3_729_000)).toBe("1:02:09");
  });
});

describe("monotonePath", () => {
  it("is flat where the values are flat and passes through the ends", () => {
    expect(monotonePath([])).toBe("");
    expect(monotonePath([[0, 5], [3, 5]])).toBe("M0,5C1,5 2,5 3,5");
  });
});
