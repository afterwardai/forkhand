import { describe, expect, it } from "vitest";
import { parseInline } from "./inline";

describe("inline markdown", () => {
  it("reads code, emphasis and links", () => {
    expect(parseInline("a **b** `c*d` [e](https://x.y/f) _g_")).toEqual([
      { type: "text", text: "a " },
      { type: "strong", children: [{ type: "text", text: "b" }] },
      { type: "text", text: " " },
      { type: "code", text: "c*d" },
      { type: "text", text: " " },
      { type: "link", href: "https://x.y/f", children: [{ type: "text", text: "e" }] },
      { type: "text", text: " " },
      { type: "em", children: [{ type: "text", text: "g" }] },
    ]);
  });

  it("leaves names with underscores and lone stars alone", () => {
    expect(parseInline("run_job_now 2 * 3")).toEqual([{ type: "text", text: "run_job_now 2 * 3" }]);
  });

  it("does not take the full stop into a bare link", () => {
    expect(parseInline("see https://a.b/c.")[1]).toMatchObject({ type: "link", href: "https://a.b/c" });
  });
});
