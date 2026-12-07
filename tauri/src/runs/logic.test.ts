import { describe, expect, it } from "vitest";
import type { JobEvent, JobRun } from "../lib/types";
import {
  buildBlocks, clock, exploreTitle, failureText, insertMention, latestRun, listenerTitle, matchingCommands, mentionFiles,
  ruleCommand, toolSummary, toolTarget, uniqueId,
} from "./logic";

const ev = (id: string, kind: JobEvent["kind"], title = "", text = "", extra: Partial<JobEvent> = {}): JobEvent =>
  ({ id, kind, title, text, at: "2026-01-01T00:00:00Z", isError: false, characters: 0, ...extra });
const run = (extra: Partial<JobRun>): JobRun =>
  ({ id: "r", kind: "reviewPR", title: "t", startedAt: "2026-01-01T00:00:00Z", status: "done", posts: [], events: [], denials: [], grants: { allow: [], yolo: false }, ...extra });

describe("transcript", () => {
  it("folds three quiet calls and pairs each call with its result", () => {
    const blocks = buildBlocks([
      ev("1", "tool", "Read"), ev("2", "toolResult"), ev("3", "tool", "Grep"), ev("4", "tool", "Read"),
      ev("5", "said", "", "ok"), ev("6", "tool", "Bash"), ev("7", "toolResult"),
    ]);
    expect(blocks.map((b) => b.type)).toEqual(["explore", "text", "tool"]);
    expect(blocks[0]!.type === "explore" && exploreTitle(blocks[0]!.group)).toBe("Read 2 files, searched 1 time");
    expect(blocks[2]!.type === "tool" && blocks[2]!.result?.id).toBe("7");
  });

  it("leaves two quiet calls as lines", () => {
    expect(buildBlocks([ev("1", "tool", "Read"), ev("2", "tool", "Glob")]).map((b) => b.type)).toEqual(["tool", "tool"]);
  });

  it("summarises results in the words of the tool", () => {
    expect(toolSummary(ev("c", "tool", "Grep"), ev("r", "toolResult", "", "a\nb"))).toBe("2 matches");
    expect(toolSummary(ev("c", "tool", "Bash"), ev("r", "toolResult", "", ""))).toBe("Done, no output");
    expect(toolSummary(ev("c", "tool", "Bash"), ev("r", "toolResult", "", "", { isError: true }))).toBe("It failed.");
  });

  it("drops the folders a path lives in", () => {
    expect(toolTarget("/w/tree/src/a.ts", "/w/tree")).toBe("src/a.ts");
    expect(toolTarget("/x/.claude/worktrees/one/src/a.ts")).toBe("src/a.ts");
  });
});

describe("permissions", () => {
  it("shows the command of a rule", () => {
    expect(ruleCommand("Bash(git log:*)")).toBe("git log");
    expect(ruleCommand("Read")).toBe("Read");
  });
});

describe("runs", () => {
  it("never shows an empty or cut-off failure", () => {
    expect(failureText(run({ error: " " }))).toMatch(/without saying why/);
    expect(failureText(run({ error: "API error:" }))).toMatch(/^API error: the agent stopped/);
  });

  it("finds the newest run of a job on a pull request", () => {
    const runs = [run({ id: "a", prNumber: 1 }), run({ id: "b", prNumber: 1, startedAt: "2026-02-01T00:00:00Z" }), run({ id: "c", prNumber: 2 })];
    expect(latestRun(runs, "reviewPR", 1)?.id).toBe("b");
    expect(latestRun(runs, "fixCI", 1)).toBeUndefined();
  });
});

describe("chat box", () => {
  it("offers files for the word after @ and puts the pick in its place", () => {
    expect(mentionFiles("look at @a.ts", ["src/long/a.ts", "a.ts", "b.ts"])).toEqual(["a.ts", "src/long/a.ts"]);
    expect(mentionFiles("no mention", ["a.ts"])).toEqual([]);
    expect(insertMention("look at @a", "src/a.ts")).toBe("look at `src/a.ts` ");
  });

  it("offers commands only for one word after a slash", () => {
    const c = [{ id: "/act" }, { id: "/ask" }, { id: "/copy" }];
    expect(matchingCommands("/a", c)).toHaveLength(2);
    expect(matchingCommands("/a b", c)).toHaveLength(0);
  });
});

describe("names", () => {
  it("formats clocks, listeners and job ids", () => {
    expect(clock(65.4)).toBe("1:05");
    expect(listenerTitle({ trigger: "filesChange" }, [{ id: "filesChange", title: "Files change", job: "wiki", actionTitle: "Update docs" }]))
      .toBe("Files matching “docs/**” change → Update docs");
    expect(uniqueId("audit", ["audit", "audit-2"])).toBe("audit-3");
  });
});
