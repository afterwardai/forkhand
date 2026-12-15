import { describe, expect, it } from "vitest";
import { bot, botParts } from "./bot";

describe("bot faces", () => {
  it("gives an agent the same face every time", () => {
    expect(bot("engineer")).toEqual(bot("engineer"));
  });

  it("stays inside the parts there are, and uses all of them", () => {
    const many = Array.from({ length: 400 }, (_, i) => bot(`agent-${i}`));
    for (const [part, n] of Object.entries(botParts)) {
      expect(new Set(many.map((b) => b[part as keyof typeof botParts]))).toEqual(new Set([...Array(n).keys()]));
    }
    expect(new Set(many.map((b) => JSON.stringify(b))).size).toBeGreaterThan(90);
  });
});
