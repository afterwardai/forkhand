import { describe, expect, it } from "vitest";
import type { Contributor, FileChange, FleetRow, ModelOption, Ref } from "../lib/types";
import * as L from "./logic";

const change = (path: string, index = " ", worktree = "M"): FileChange => ({ path, index, worktree });
const none: L.Chosen = { excluded: [], selection: {} };
const keys = [{ hunk: 0, line: 1 }, { hunk: 0, line: 2 }, { hunk: 1, line: 0 }];

describe("ages", () => {
  const now = Date.parse("2027-01-15T12:00:00Z");
  const back = (s: number) => now - s * 1000;
  it("stays short", () => {
    expect([30, 900, 3 * 3600, 2 * 86_400, 15 * 86_400, 90 * 86_400, 800 * 86_400].map((s) => L.shortAge(back(s), now))).toEqual(["now", "15m", "3h", "2d", "2w", "3mo", "2y"]);
    expect(L.agoWords(back(10), now)).toBe("just now");
    expect(L.relativeNamed(back(86_400), now)).toBe("yesterday");
  });
});

describe("branch labels", () => {
  const ref = (name: string, kind: Ref["kind"], isCurrent = false): Ref => ({ name, kind, isCurrent });
  it("merges a branch with its remote and puts the current one first", () => {
    const chips = L.refChips([ref("v1", "tag"), ref("origin/main", "remote"), ref("main", "local", true), ref("origin/other", "remote")]);
    expect(chips.map((c) => [c.name, c.remote])).toEqual([["main", true], ["origin/other", true], ["v1", false]]);
  });
});

describe("what a commit includes", () => {
  it("includes everything until unticked", () => {
    const files = [change("a"), change("b")];
    expect(L.allIncluded(files, none)).toBe("all");
    const one = L.toggleFile(none, "a");
    expect(L.inclusion(one, "a")).toBe("none");
    expect(L.allIncluded(files, one)).toBe("some");
    expect(L.toggleAll(one, files)).toEqual(none);
    expect(L.toggleAll(none, files).excluded).toEqual(["a", "b"]);
    expect(L.commitRequest(files, { ...one, summary: "", description: "", coAuthors: [] }).selection).toEqual({ b: "all" });
  });

  it("keeps a partial choice, and normalises none and all", () => {
    const part = L.toggleLine(none, "a", keys[0]!, keys);
    expect(L.inclusion(part, "a")).toBe("some");
    expect(L.lineIncluded(part, "a", keys[0]!)).toBe(false);
    expect(L.hunkInclusion(part, "a", 0, keys)).toBe("some");
    expect(L.hunkInclusion(part, "a", 1, keys)).toBe("all");
    expect(L.toggleLine(part, "a", keys[0]!, keys)).toEqual(none);
    const gone = L.toggleHunk(L.toggleHunk(none, "a", 0, keys), "a", 1, keys);
    expect(gone).toEqual({ excluded: ["a"], selection: {} });
    expect(L.toggleHunk(part, "a", 0, keys)).toEqual(none);
    expect(L.wholeAgain(part, "a")).toEqual(none);
  });

  it("forgets files that went away", () => {
    const chosen: L.Chosen = { excluded: ["a"], selection: { b: { lines: [keys[0]!] } } };
    expect(L.prune(chosen, [change("a")])).toEqual({ excluded: ["a"], selection: {} });
    expect(L.prune(chosen, [change("a"), change("b")])).toBe(chosen);
  });

  it("names an unnamed commit", () => {
    expect(L.summaryPlaceholder([change("src/x.rs", "?", "?")])).toBe("Create x.rs");
    expect(L.summaryPlaceholder([change("x", "A", " ")])).toBe("Create x");
    expect(L.summaryPlaceholder([change("x", " ", "D")])).toBe("Delete x");
    expect(L.summaryPlaceholder([change("x", "R", " ")])).toBe("Rename x");
    expect(L.summaryPlaceholder([change("x")])).toBe("Update x");
    expect(L.summaryPlaceholder([])).toBe("Update files");
    expect(L.summaryPlaceholder([change("x"), change("y")])).toBe("Update 2 files");
  });

  it("filters the list", () => {
    const files = [change("new.ts", "?", "?"), change("old.ts", "D", " "), change("mid.ts")];
    expect(L.visibleChanges(files, none, "new", "").map((f) => f.path)).toEqual(["new.ts"]);
    expect(L.visibleChanges(files, none, "deleted", "").map((f) => f.path)).toEqual(["old.ts"]);
    expect(L.visibleChanges(files, none, "all", "MID").map((f) => f.path)).toEqual(["mid.ts"]);
    expect(files.map(L.changeCode)).toEqual(["A", "D", "M"]);
  });
});

describe("worktrees", () => {
  const row = (name: string, status: FleetRow["status"], lastActivity: string | null = null) => ({ name, status, lastActivity, branch: name, lastSubject: "" }) as FleetRow;
  it("sorts by what presses, then by recency", () => {
    const rows = [row("c", "clean"), row("a", "dirty", "2027-01-01T00:00:00Z"), row("b", "dirty", "2027-01-02T00:00:00Z")];
    expect(L.visibleFleet(rows, "all", "", "status").map((r) => r.name)).toEqual(["b", "a", "c"]);
    expect(L.visibleFleet(rows, "all", "", "name").map((r) => r.name)).toEqual(["a", "b", "c"]);
    expect(L.visibleFleet(rows, "attention", "a", "status").map((r) => r.name)).toEqual(["a"]);
  });
  it("finds the agent in a folder or below it", () => {
    const running = [{ kind: "Claude" as const, cwd: "/w/a/sub", pid: 1 }];
    expect(L.runningIn(running, "/w/a")?.pid).toBe(1);
    expect(L.runningIn(running, "/w/ab")).toBeUndefined();
  });
});

describe("activity", () => {
  const at = (d: string) => new Date(`${d}T00:00:00`).toISOString();
  const c = { daily: { [at("2027-01-04")]: { commits: 2, additions: 5, deletions: 1 }, [at("2027-01-12")]: { commits: 1, additions: 1, deletions: 0 } } } as unknown as Contributor;
  it("folds days into the team's buckets", () => {
    const buckets = ["2027-01-03", "2027-01-10"].map((d) => ({ start: at(d), commits: 9, additions: 9, deletions: 9 }));
    expect(L.contributorSeries(buckets, c).map((b) => b.commits)).toEqual([2, 1]);
    expect(L.weekdayCommits(c)).toEqual([2, 1, 0, 0, 0, 0, 0]);
    expect(L.periodDays(at("2027-01-01"), at("2027-01-07"))).toBe(7);
  });
  it("writes numbers one way", () => {
    expect([L.grouped(12345), L.signed(-3), L.counted(0, "+"), L.compact(1500), L.compact(25_000), L.compact(2_000_000)]).toEqual(["12,345", "−3", "0", "1.5k", "25k", "2.0M"]);
    expect(L.ticks(7)).toEqual([0, 2, 4, 6, 8]);
    expect(L.ticks(0)).toEqual([0, 1]);
  });
});

describe("models", () => {
  it("writes prices as the Rust formatter does", () => {
    expect([3, 15.5, 0.25, 0.1, 0.075, 0, null].map((v) => L.priceText(v))).toEqual(["$3", "$15.5", "$0.25", "$0.10", "$0.075", "free", "—"]);
    expect([200_000, 1_000_000, 1_500_000].map(L.contextText)).toEqual(["200K", "1M", "1.5M"]);
    expect(L.withPrefix("claude-x", "cc.anthropic/")).toBe("cc.anthropic/claude-x");
    expect(L.withPrefix("cc.anthropic/claude-x", "cc.anthropic/")).toBe("cc.anthropic/claude-x");
  });

  const option = (source: ModelOption["source"], model: string) => ({ source, model, name: model, maker: null, contextLength: null, price: null, supportsTools: null, advice: null }) as ModelOption;
  const all = [option("claude", "sonnet"), option("claude", "opus"), option("liquid", "x")];
  const p = { all, suggested: [all[0]!], hits: null, filter: null, title: (s: string) => s, note: () => null };

  it("lists recommendations once, then each account", () => {
    expect(L.pickerRows(p).map((r) => r.id)).toEqual(["suggested", "s-claude|sonnet", "claude", "m-claude|opus", "liquid", "m-liquid|x"]);
    expect(L.pickerRows({ ...p, filter: "claude" }).map((r) => r.id)).toEqual(["results", "m-claude|sonnet", "m-claude|opus"]);
    expect(L.pickerRows({ ...p, hits: [] })).toEqual([]);
  });

  it("draws a page at a time", () => {
    const page = L.paged(L.pickerRows(p), 2);
    expect(page.more).toBe(true);
    expect(page.rows.filter((r) => r.type === "option")).toHaveLength(2);
    expect(L.paged(L.pickerRows(p), 40).more).toBe(false);
  });
});
