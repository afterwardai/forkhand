// The parts of the Runs and Agents screens that are only words and sorting, kept apart from React so they can be tested.

import type {
  AgentChoice, AgentTemplate, Catalog, DeskSummary, FactoryAgent, JobEvent, JobKind, JobRun, ListenerView, LiveReply,
  PRSummary, PullRequest, SettingsSlice, Source,
} from "../lib/types";

type Kinds = Catalog["jobKinds"];

// ---- what a run is

const kindOf = (kinds: Kinds, kind: JobKind) => kinds.find((k) => k.id === kind);

export const runLabel = (run: JobRun, kinds: Kinds) => run.custom?.name ?? kindOf(kinds, run.kind)?.title ?? run.kind;
export const runIcon = (run: JobRun, kinds: Kinds) => run.custom?.icon ?? kindOf(kinds, run.kind)?.icon ?? "sparkles";
export const runWrites = (run: JobRun, kinds: Kinds) => run.custom?.canEdit ?? kindOf(kinds, run.kind)?.writes ?? false;
export const runIsPr = (run: JobRun, kinds: Kinds) =>
  run.custom ? run.custom.scope === "pull_request" : (kindOf(kinds, run.kind)?.isPr ?? false);
export const runIsHtml = (run: JobRun, kinds: Kinds) =>
  kindOf(kinds, run.kind)?.output === "html" && (run.output == null || run.output.toLowerCase().includes("<html"));

export function failureText(run: JobRun): string {
  const said = (run.error ?? "").trim();
  if (!said) return "The run failed without saying why. Try it again.";
  if (said.endsWith(":")) return `${said} the agent stopped without saying why. Try it again, and check the model and key in Settings.`;
  return said;
}

/** What the agent was asked, as the first message of the run's thread. */
export function runBrief(run: JobRun, kinds: Kinds): string {
  const label = runLabel(run, kinds);
  const title = run.pr?.title;
  const asked = run.task || (run.prNumber != null ? `${label} on #${run.prNumber}${title ? `: ${title}` : ""}` : label);
  return run.note ? `${asked}\n\n${run.note}` : asked;
}

export const runJobKey = (run: JobRun) => (run.custom ? `custom:${run.custom.templateID}` : run.kind);

/** The newest run of one job on one pull request. */
export function latestRun<R extends JobRun>(runs: R[], job: string, pr: number): R | undefined {
  let best: R | undefined;
  for (const r of runs) {
    if (r.prNumber === pr && runJobKey(r) === job && (!best || Date.parse(r.startedAt) > Date.parse(best.startedAt))) best = r;
  }
  return best;
}

export function prSummaryOf(run: JobRun, prs: PullRequest[]): PRSummary | undefined {
  if (run.pr) return run.pr;
  const p = prs.find((x) => x.number === run.prNumber);
  return p && { number: p.number, title: p.title, author: p.author, head: p.head, base: p.base, additions: p.additions, deletions: p.deletions, url: p.url ?? undefined };
}

// ---- permissions

/** The command inside a `Bash(...:*)` rule, or the rule itself. */
export const ruleCommand = (rule: string) => (rule.startsWith("Bash(") && rule.endsWith(":*)") ? rule.slice(5, -3).trim() : rule);

// ---- accounts

export function providerReady(agent: AgentChoice | null, s: Pick<SettingsSlice, "hasScanKey" | "hasOpenCodeKey" | "scanKind">): boolean {
  const source: Source | undefined = agent?.source;
  if (source === "claude") return true;
  if (source === "liquid") return s.hasScanKey !== false;
  if (source === "opencode") return s.hasOpenCodeKey !== false;
  return s.scanKind === "Claude account" || s.hasScanKey !== false;
}

// ---- the transcript

export interface ToolPair { call: JobEvent; result: JobEvent | null }
export type Block =
  | { type: "started" | "text" | "thought"; id: string; event: JobEvent }
  | ({ type: "tool"; id: string } & ToolPair)
  | { type: "explore"; id: string; group: ToolPair[] };

const quiet = new Set(["Read", "Grep", "Glob", "LS", "NotebookRead"]);

/** A run's events as the rows of its transcript. Three or more reads and searches in a row are folded into one. */
export function buildBlocks(events: JobEvent[]): Block[] {
  const out: Block[] = [];
  let pending: ToolPair[] = [];
  const flush = () => {
    if (pending.length >= 3) out.push({ type: "explore", id: `x-${pending[0]!.call.id}`, group: pending });
    else for (const p of pending) out.push({ type: "tool", id: p.call.id, ...p });
    pending = [];
  };
  for (let i = 0; i < events.length; i++) {
    const e = events[i]!;
    if (e.kind === "tool") {
      const next = events[i + 1];
      let result: JobEvent | null = null;
      if (next && next.kind === "toolResult" && next.lane === e.lane) {
        result = next;
        i++;
      }
      if (quiet.has(e.title)) pending.push({ call: e, result });
      else {
        flush();
        out.push({ type: "tool", id: e.id, call: e, result });
      }
    } else if (e.kind === "said" || e.kind === "thought" || e.kind === "started") {
      flush();
      out.push({ type: e.kind === "said" ? "text" : e.kind, id: e.id, event: e });
    }
  }
  flush();
  return out;
}

const verbs: Record<string, string> = {
  Grep: "Search", Glob: "Find files", LS: "List", MultiEdit: "Edit", NotebookEdit: "Edit notebook", WebFetch: "Fetch", WebSearch: "Web search",
  Task: "Agent", TodoWrite: "Plan",
};

export function toolVerb(tool: string): string {
  if (verbs[tool]) return verbs[tool];
  return tool.startsWith("mcp__") ? (tool.split("_").filter(Boolean).pop() ?? tool) : tool;
}

/** The call without the folders everything lives in. */
export function toolTarget(text: string, worktree?: string, repo?: string): string {
  let t = text.split("\n", 1)[0] ?? "";
  if (worktree) t = t.replaceAll(`${worktree}/`, "");
  if (repo) t = t.replaceAll(`${repo}/`, "");
  const inTree = /\.claude\/worktrees\/[^/]+\//.exec(t);
  if (inTree) t = t.slice(inTree.index + inTree[0].length);
  return t.replace(/(\/Users|\/home)\/[^/\s]+/g, "~");
}

const lines = (text: string) => text.split("\n").filter((l) => l !== "");

/** One line for what came back, in the words of what was done. */
export function toolSummary(call: JobEvent, result: JobEvent): string {
  const all = lines(result.text);
  const first = (all[0] ?? "").slice(0, 140);
  const n = all.length;
  const more = n > 1 ? `  (+${n - 1} lines)` : "";
  if (result.isError) return first || "It failed.";
  switch (call.title) {
    case "Read":
      return result.characters > 0 ? `Read ${result.characters} characters` : `Read ${n} line${n === 1 ? "" : "s"}`;
    case "Edit": case "MultiEdit": case "Write": case "NotebookEdit": {
      const t = result.text.toLowerCase();
      return t.includes("updated") ? "Updated" : t.includes("created") ? "Created" : first;
    }
    case "Grep":
      return n === 0 ? "No matches" : `${n} match${n === 1 ? "" : "es"}`;
    case "Glob": case "LS":
      return n === 0 ? "Nothing found" : `${n} file${n === 1 ? "" : "s"}`;
    case "Bash":
      return n === 0 ? "Done, no output" : first + more;
    default:
      return first + more;
  }
}

export function exploreTitle(group: ToolPair[]): string {
  const reads = group.filter((g) => g.call.title === "Read").length;
  const searches = group.filter((g) => g.call.title === "Grep" || g.call.title === "Glob" || g.call.title === "LS").length;
  const parts: string[] = [];
  if (reads > 0) parts.push(`read ${reads} file${reads === 1 ? "" : "s"}`);
  if (searches > 0) parts.push(`searched ${searches} time${searches === 1 ? "" : "s"}`);
  const t = parts.join(", ");
  return t.charAt(0).toUpperCase() + t.slice(1);
}

/** What a run still being written is doing, in a few words. */
export function liveStatus(live: LiveReply | null | undefined): string {
  if (!live) return "Working…";
  if (live.text) return "Writing…";
  if (live.thinking) return "Thinking…";
  const last = [...live.steps].reverse().find((s) => s.kind === "tool");
  if (last && live.steps.at(-1)?.kind !== "said") {
    const t = `${last.title} ${last.text}`.slice(0, 90);
    return t.endsWith("…") ? t : `${t}…`;
  }
  return "Thinking…";
}

export const clock = (seconds: number) => {
  const s = Math.max(0, Math.floor(seconds));
  return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, "0")}`;
};

// ---- chat

/** The word being typed, when it starts with @: the start of a file's name. */
export function mention(draft: string): string | null {
  const last = draft.split(" ").pop() ?? "";
  return last.startsWith("@") ? last.slice(1).toLowerCase() : null;
}

export function mentionFiles(draft: string, files: string[]): string[] {
  const m = mention(draft);
  if (m === null) return [];
  const ends = (f: string) => (f.toLowerCase().endsWith(m) ? 0 : 1);
  return files
    .filter((f) => f.toLowerCase().includes(m))
    .sort((a, b) => ends(a) - ends(b) || a.length - b.length)
    .slice(0, 7);
}

export function insertMention(draft: string, file: string): string {
  const words = draft.split(" ");
  words.pop();
  return `${[...words, `\`${file}\``].join(" ")} `;
}

export const matchingCommands = <C extends { id: string }>(draft: string, commands: C[]) =>
  draft.startsWith("/") && !draft.includes(" ") ? commands.filter((c) => c.id.startsWith(draft.toLowerCase())) : [];

// ---- team

export const mayTake = (agent: FactoryAgent, desk: DeskSummary | undefined) =>
  !agent.paused && (agent.perDayUSD == null || (desk?.costToday ?? 0) < agent.perDayUSD);

const nonEmpty = <V,>(list: V[]) => (list.length ? list : undefined);

/** A new agent filled from a template. It has no id until it is added. */
export function agentFromTemplate(t: AgentTemplate, knownSkills: string[], needsEdit: (work: string) => boolean): FactoryAgent {
  return {
    id: "", name: t.name, icon: t.icon, summary: t.summary, instructions: t.instructions, canEdit: t.canEdit, custom: true,
    permissions: t.permissions,
    jobs: nonEmpty(t.jobs),
    skills: nonEmpty(t.skills.filter((s) => knownSkills.includes(s))),
    standing: nonEmpty(t.standing.filter((w) => t.canEdit || !needsEdit(w))),
  };
}

export const blankAgent = (): FactoryAgent => ({ id: "", name: "", icon: "person", summary: "", instructions: "", canEdit: false, custom: true });

export const standingShort: Record<string, string> = {
  reviewRequested: "reviews waiting on you", ciFailing: "red checks", conflicts: "merge conflicts", changesRequested: "review feedback",
};

export const deskWord = { working: "Working", needsYou: "Waiting for you", free: "Free", paused: "Paused" } as const;

// ---- listeners

export function listenerTitle(l: Pick<ListenerView, "trigger" | "pattern">, triggers: Catalog["triggers"]): string {
  const t = triggers.find((x) => x.id === l.trigger);
  const action = t?.actionTitle ?? "";
  if (l.trigger === "filesChange") return `Files matching “${l.pattern ?? "docs/**"}” change → ${action}`;
  return `${t?.title ?? l.trigger} → ${action}`;
}

export const listenerExpired = (l: Pick<ListenerView, "expiresAt">, now: number) => !!l.expiresAt && Date.parse(l.expiresAt) <= now;

// ---- jobs

export function uniqueId(base: string, taken: string[]): string {
  const used = new Set(taken);
  let id = base;
  for (let i = 2; used.has(id); i++) id = `${base}-${i}`;
  return id;
}
