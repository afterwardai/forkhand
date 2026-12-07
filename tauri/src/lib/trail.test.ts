import { describe, expect, it } from "vitest";
import { canGoBack, canGoForward, current, neighbour, newTrail, remove, restart, shown, visit, type Trail } from "./trail";

const walk = (...steps: string[]) => steps.slice(1).reduce((t, s) => visit(t, s), newTrail(steps[0]!));

describe("trail", () => {
  it("opening one thing from another grows the path", () => {
    const t = walk("pipeline", "pr1", "run1", "run1");
    expect(t.steps).toEqual(["pipeline", "pr1", "run1"]);
    expect(current(t)).toBe("run1");
    expect(canGoBack(t)).toBe(true);
    expect(canGoForward(t)).toBe(false);
  });

  it("going back keeps what was ahead until you branch", () => {
    let t = walk("pipeline", "pr1", "run1", "pr1");
    expect(t.steps).toEqual(["pipeline", "pr1", "run1"]);
    expect(t.index).toBe(1);
    expect(neighbour(t, 1)).toBe("run1");
    t = visit(t, "pr2");
    expect(t.steps).toEqual(["pipeline", "pr1", "pr2"]);
    expect(current(t)).toBe("pr2");
  });

  it("a sidebar page starts over unless it is the start", () => {
    let t = restart(walk("pipeline", "pr1"), "pipeline");
    expect(t.steps).toEqual(["pipeline", "pr1"]);
    expect(t.index).toBe(0);
    t = restart(t, "runs");
    expect(t.steps).toEqual(["runs"]);
    expect(visit<string>({ steps: [], index: 0 }, "a").steps).toEqual(["a"]);
  });

  it("closing a page steps back along the path", () => {
    let r = remove(walk("pipeline", "pr1", "run1"), "run1");
    expect(r.go).toBe("pr1");
    expect(r.trail.steps).toEqual(["pipeline", "pr1"]);
    r = remove(visit(visit(r.trail, "run2"), "pr1"), "run2");
    expect(r.go).toBeUndefined();
    expect(current(r.trail)).toBe("pr1");
    expect(remove(r.trail, "nothing").go).toBeUndefined();
    expect(remove(r.trail, "pr1").go).toBe("pipeline");
  });

  it("a long path shows its start and where you are", () => {
    let t: Trail<number> = newTrail(0);
    for (let i = 1; i <= 9; i++) t = visit(t, i);
    expect(shown(t)).toEqual([0, null, 5, 6, 7, 8, 9]);
    t = visit(t, 4);
    expect(shown(t)).toEqual([0, null, 2, 3, 4, 5, 6, null]);
    t = visit(t, 0);
    expect(shown(t)).toEqual([0, 1, 2, 3, 4, 5, null]);
    expect(shown(newTrail(1))).toEqual([0]);
  });
});
