import { describe, expect, it } from "vitest";
import type { PRConflict, PRStack, PullRequest } from "../lib/types";
import {
  clock, conflictCount, conflictGraph, mergeState, mostEntangled, prMatches, relatedGroups, shortAge, sortPrs,
  stackPlaces, tableCols, tilde,
} from "./logic";

const pr = (number: number, extra: Partial<PullRequest> = {}): PullRequest => ({
  number, title: `t${number}`, head: `h${number}`, base: "main", author: "ann", isDraft: false, review: "none", checks: "none",
  reviewers: [], url: null, additions: 1, deletions: 1, updatedAt: null, mergeable: "unknown", ...extra,
});
const conflict = (a: number, b: number, extra: Partial<PRConflict> = {}): PRConflict => ({
  a, b, files: [{ path: "x", churnA: 30, churnB: 60, generated: false }], severity: "low", verifiedClean: false, ...extra,
});

describe("conflicts", () => {
  it("ignores pairs shown clean or sharing only generated files", () => {
    const list = [conflict(1, 2), conflict(1, 3, { verifiedClean: true }), conflict(1, 4, { files: [{ path: "l", churnA: 1, churnB: 1, generated: true }] })];
    expect(conflictCount(list, 1)).toBe(1);
    expect(mostEntangled(list)).toEqual([[1, 1], [2, 1]]);
  });

  it("brings a whole stack onto the canvas and filters by severity", () => {
    const prs = [pr(1), pr(2, { base: "h1" }), pr(3), pr(4)];
    const stacks: PRStack[] = [{ entries: [{ pr: prs[0]!, depth: 0 }, { pr: prs[1]!, depth: 1 }] }];
    const g = conflictGraph(prs, stacks, [conflict(1, 3)], "low", true);
    expect(g.nodes).toEqual([1, 2, 3]);
    expect(g.edges.map((e) => e.kind)).toEqual(["conflict", "stack"]);
    expect(g.edges[0]!.strength).toBeCloseTo(0.1);
    expect(g.hidden).toBe(1);
    expect(conflictGraph(prs, stacks, [conflict(1, 3)], "medium", true).nodes).toEqual([]);
  });
});

it("groups related pull requests once each, in order of why", () => {
  const me = pr(2, { base: "h1" });
  const all = [pr(1), me, pr(3, { base: "h2" }), pr(4)];
  const groups = relatedGroups(me, all, [conflict(2, 4), conflict(1, 2)], "see #4, #1 and #9", (n) => n < 9);
  expect(groups.map((g) => [g.title, g.items.map((i) => i.number)])).toEqual([["Stacked", [1, 3]], ["May conflict", [4]]]);
});

it("says what stands between a pull request and a merge", () => {
  expect(mergeState(pr(1, { isDraft: true, mergeable: "conflicting" })).title).toBe("Draft");
  expect(mergeState(pr(1, { review: "approved", checks: "pending" })).title).toBe("Checks are running");
  expect(mergeState(pr(1, { review: "approved" })).title).toBe("Ready to merge");
  expect(mergeState(pr(1)).title).toBe("Waiting for review");
});

it("adds table columns as room grows", () => {
  expect(tableCols(300, true)).toMatchObject({ risk: false, review: false });
  expect(tableCols(440, true)).toMatchObject({ risk: true, review: false });
  expect(tableCols(2000, true)).toMatchObject({ author: true, updated: true, compact: false });
  expect(tableCols(2000, false).author).toBe(false);
});

it("sorts and filters rows", () => {
  const prs = [pr(1, { title: "b", additions: 5 }), pr(2, { title: "A" })];
  expect(sortPrs(prs, "title", true, {}, new Map()).map((p) => p.number)).toEqual([2, 1]);
  expect(sortPrs(prs, "size", false, {}, new Map()).map((p) => p.number)).toEqual([1, 2]);
  expect(stackPlaces([{ entries: [{ pr: prs[0]!, depth: 0 }] }]).size).toBe(0);
  expect(prMatches(prs[0]!, " H1 ")).toBe(true);
  expect(prMatches(prs[0]!, "zz")).toBe(false);
});

it("formats ages, clocks, paths and scan keys", () => {
  const now = Date.parse("2027-01-10T00:00:00Z");
  expect(shortAge("2027-01-01T00:00:00Z", now)).toBe("1w");
  expect(clock("2027-01-09T22:58:00Z", now)).toBe("1:02:00");
  expect(tilde("/Users/ann/code")).toBe("~/code");
});
