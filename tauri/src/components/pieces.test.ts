import { describe, expect, it } from "vitest";
import { pieces } from "./pieces";

describe("pieces", () => {
  it("cuts where colours and changed words overlap", () => {
    expect(pieces("let x = 1", [{ range: { start: 0, end: 3 }, kind: "keyword" }], [{ start: 2, end: 5 }])).toEqual([
      { text: "le", syntax: "keyword" },
      { text: "t", syntax: "keyword", changed: true },
      { text: " x", changed: true },
      { text: " = 1" },
    ]);
  });

  it("counts an emoji as one", () => {
    expect(pieces("😀ab", [], [{ start: 1, end: 2 }])).toEqual([{ text: "😀" }, { text: "a", changed: true }, { text: "b" }]);
  });
});
