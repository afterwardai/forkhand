// What the pull request views decide for themselves: words, columns, groups and the conflict graph.

import type {
  AgentSession, FleetRow, JobRun, PRConflict, PRStack, PullRequest, RiskTier, RunningProcess,
} from "../lib/types";

/** "15m", "3h", "2d", "5w", "8mo", "2y": short enough never to wrap. */
export function shortAge(date: string | number | Date, now = Date.now()): string {
  const s = Math.max(0, Math.floor((now - new Date(date).getTime()) / 1000));
  if (s < 60) return "now";
  if (s < 3600) return `${Math.floor(s / 60)}m`;
  if (s < 86_400) return `${Math.floor(s / 3600)}h`;
  if (s < 604_800) return `${Math.floor(s / 86_400)}d`;
  if (s < 2_592_000) return `${Math.floor(s / 604_800)}w`;
  if (s < 31_536_000) return `${Math.floor(s / 2_592_000)}mo`;
  return `${Math.floor(s / 31_536_000)}y`;
}

/** "2 days ago", "yesterday", "now". */
export function relative(date: string | number | Date, now = Date.now()): string {
  const s = Math.round((new Date(date).getTime() - now) / 1000);
  const format = new Intl.RelativeTimeFormat("en", { numeric: "auto" });
  const units: [Intl.RelativeTimeFormatUnit, number][] = [["year", 31_536_000], ["month", 2_592_000], ["week", 604_800], ["day", 86_400], ["hour", 3600], ["minute", 60]];
  for (const [unit, size] of units) if (Math.abs(s) >= size) return format.format(Math.trunc(s / size), unit);
  return format.format(s, "second");
}

export const tilde = (path: string) => path.replace(/^(\/Users\/[^/]+|\/home\/[^/]+|[A-Za-z]:\\Users\\[^\\]+)(?=$|[/\\])/, "~");

export const tierColor: Record<RiskTier, string> = { low: "var(--success)", medium: "var(--warning)", high: "var(--danger)" };
export const tierTitle: Record<RiskTier, string> = { low: "Low", medium: "Medium", high: "High" };

export function parseTier(s: string): RiskTier {
  const v = s.toLowerCase();
  return v === "high" ? "high" : v === "medium" || v === "med" ? "medium" : "low";
}

export const sameLogin = (a: string, b: string | null | undefined) => !!b && a.toLowerCase() === b.toLowerCase();

// ---- conflicts

export const realFiles = (c: PRConflict) => c.files.filter((f) => !f.generated);
export const conflictId = (a: number, b: number) => `${Math.min(a, b)}-${Math.max(a, b)}`;
export const otherOf = (c: PRConflict, n: number) => (n === c.a ? c.b : c.a);
/** Pairs worth showing: they share real files and no real merge has shown them clean. */
export const liveConflicts = (conflicts: PRConflict[]) => conflicts.filter((c) => !c.verifiedClean && realFiles(c).length > 0);
export const conflictCount = (conflicts: PRConflict[], n: number) => liveConflicts(conflicts).filter((c) => c.a === n || c.b === n).length;

export interface Edge { a: number; b: number; kind: "stack" | "conflict"; strength: number }

/** The pull requests that overlap with another (and their stack neighbours), and how they connect. */
export function conflictGraph(prs: PullRequest[], stacks: PRStack[], conflicts: PRConflict[], minimum: RiskTier, showStacks: boolean): { nodes: number[]; edges: Edge[]; hidden: number } {
  const rank: Record<RiskTier, number> = { low: 0, medium: 1, high: 2 };
  const shown = liveConflicts(conflicts).filter((c) => rank[c.severity] >= rank[minimum]);
  const ids = new Set(shown.flatMap((c) => [c.a, c.b]));
  const edges: Edge[] = shown.map((c) => {
    const weight = realFiles(c).reduce((sum, f) => sum + Math.min(f.churnA, f.churnB), 0);
    return { a: c.a, b: c.b, kind: "conflict", strength: Math.min(1, weight / 300 + (c.severity === "high" ? 0.4 : c.severity === "medium" ? 0.2 : 0)) };
  });
  // A stack that has any PR on the canvas comes whole, so its shape is readable.
  const stackEdges: Edge[] = [];
  if (showStacks) {
    for (const s of stacks) {
      if (s.entries.length < 2 || !s.entries.some((e) => ids.has(e.pr.number))) continue;
      for (const e of s.entries) {
        const parent = s.entries.find((x) => x.pr.head === e.pr.base);
        if (parent) stackEdges.push({ a: parent.pr.number, b: e.pr.number, kind: "stack", strength: 1 });
      }
    }
  }
  for (const e of stackEdges) ids.add(e.a).add(e.b);
  const nodes = [...ids].sort((a, b) => a - b);
  return { nodes, edges: [...edges, ...stackEdges], hidden: Math.max(0, prs.length - nodes.length) };
}

/** The eight pull requests in the most overlapping pairs, with how many. */
export function mostEntangled(conflicts: PRConflict[]): [number, number][] {
  const count = new Map<number, number>();
  for (const c of liveConflicts(conflicts)) for (const n of [c.a, c.b]) count.set(n, (count.get(n) ?? 0) + 1);
  return [...count].sort((a, b) => b[1] - a[1] || a[0] - b[0]).slice(0, 8);
}

// ---- related pull requests

export interface Related { number: number; files: number | null }

export function relatedGroups(pr: PullRequest, prs: PullRequest[], conflicts: PRConflict[], body: string, known: (n: number) => boolean) {
  const seen = new Set([pr.number]);
  const take = (items: Related[]) => items.filter((i) => {
    if (seen.has(i.number)) return false;
    seen.add(i.number);
    return known(i.number);
  });
  const parent = prs.find((p) => p.head === pr.base);
  const stack = take([...(parent ? [parent.number] : []), ...prs.filter((p) => p.base === pr.head).map((p) => p.number)].map((number) => ({ number, files: null })));
  const clashes = take(
    liveConflicts(conflicts)
      .filter((c) => c.a === pr.number || c.b === pr.number)
      .sort((a, b) => realFiles(b).length - realFiles(a).length)
      .map((c) => ({ number: otherOf(c, pr.number), files: realFiles(c).length })),
  );
  const mentioned = take([...body.matchAll(/#(\d+)/g)].map((m) => ({ number: Number(m[1]), files: null })));
  return [
    { title: "Stacked", icon: "square.stack.3d.up", color: "var(--muted)", items: stack },
    { title: "May conflict", icon: "arrow.triangle.merge", color: "var(--warning)", items: clashes },
    { title: "Mentioned", icon: "number", color: "var(--muted)", items: mentioned },
  ].filter((g) => g.items.length > 0);
}

// ---- the merge box

export interface MergeState { title: string; sub: string; color: string; icon: string }

export function mergeState(pr: PullRequest): MergeState {
  const is = (title: string, sub: string, color: string, icon: string) => ({ title, sub, color, icon });
  if (pr.isDraft) return is("Draft", "Mark it ready for review on GitHub when you want reviews.", "var(--muted)", "circle.dashed");
  if (pr.mergeable === "conflicting") return is(`Conflicts with ${pr.base}`, "It can't merge until the conflicts are resolved.", "var(--danger)", "arrow.triangle.merge");
  if (pr.checks === "failing") return is("Checks are failing", "Fix them, or ask an agent to with Fix CI.", "var(--danger)", "xmark.circle.fill");
  if (pr.review === "changesRequested") return is("Changes requested", "A reviewer asked for changes before this merges.", "var(--danger)", "plusminus");
  if (pr.review === "approved" && pr.checks !== "pending") return is("Ready to merge", "Approved, and nothing is failing.", "var(--success)", "checkmark.circle.fill");
  if (pr.checks === "pending") return is("Checks are running", "Waiting for CI to finish.", "var(--warning)", "clock");
  return is("Waiting for review", "No approval yet.", "var(--warning)", "eye");
}

// ---- the pull request table

export type PRSort = "title" | "review" | "size" | "updated" | "stack" | "author";
export type StackPlaces = Map<number, { pos: number; size: number }>;

export function stackPlaces(stacks: PRStack[]): StackPlaces {
  const out: StackPlaces = new Map();
  for (const s of stacks) {
    if (s.entries.length > 1) s.entries.forEach((e, i) => out.set(e.pr.number, { pos: i + 1, size: s.entries.length }));
  }
  return out;
}

const healthRank = { blocked: 0, waiting: 1, ready: 2, draft: 3, none: 4 };

export function sortPrs(prs: PullRequest[], sort: PRSort, ascending: boolean, health: Record<number, keyof typeof healthRank>, places: StackPlaces): PullRequest[] {
  const compare = (a: PullRequest, b: PullRequest): number => {
    switch (sort) {
      case "title": return a.title.localeCompare(b.title, undefined, { sensitivity: "base" });
      case "review": return healthRank[health[a.number] ?? "none"] - healthRank[health[b.number] ?? "none"] || a.number - b.number;
      case "size": return a.additions + a.deletions - (b.additions + b.deletions);
      case "updated": return (a.updatedAt ? Date.parse(a.updatedAt) : 0) - (b.updatedAt ? Date.parse(b.updatedAt) : 0);
      case "stack": return (places.get(a.number)?.size ?? 1) - (places.get(b.number)?.size ?? 1) || a.number - b.number;
      case "author": return a.author.localeCompare(b.author, undefined, { sensitivity: "base" });
    }
  };
  return [...prs].sort((a, b) => (ascending ? compare(a, b) : compare(b, a)));
}

export function prMatches(pr: PullRequest, query: string): boolean {
  const q = query.trim().toLowerCase();
  return !q || [pr.title, pr.head, String(pr.number), pr.author].some((s) => s.toLowerCase().includes(q));
}

export interface TableCols {
  stack: boolean; author: boolean; updated: boolean; compact: boolean; checks: boolean; changes: boolean; review: boolean; risk: boolean;
}

export const titleMin = 260;

/** Which columns fit. The title always keeps at least 260px; what a dropped column said moves under the title. */
export function tableCols(width: number, showAuthor: boolean): TableCols {
  const c: TableCols = { stack: false, author: false, updated: false, compact: true, checks: false, changes: false, review: false, risk: false };
  let used = titleMin + 60 + 32; // the action buttons and the table's side padding
  const fit = (w: number) => {
    if (used + w + 12 > width) return false;
    used += w + 12;
    return true;
  };
  if (fit(68)) c.risk = true;
  if (fit(128)) c.review = true;
  if (fit(92)) c.changes = true;
  if (fit(48)) c.checks = true;
  if (c.changes && used + 58 <= width) { used += 58; c.compact = false; }
  if (showAuthor && fit(140)) c.author = true;
  if (fit(56)) c.stack = true;
  if (fit(84)) c.updated = true;
  return c;
}

export function stackSummary(stack: PRStack, health: Record<number, string>, conflicts: PRConflict[]): string {
  const count = (h: string) => stack.entries.filter((e) => health[e.pr.number] === h).length;
  const clashes = stack.entries.filter((e) => conflictCount(conflicts, e.pr.number) > 0).length;
  return [
    [count("blocked"), "blocked"], [count("waiting"), "need review"], [count("ready"), "ready"], [count("draft"), "draft"], [clashes, "may conflict"],
  ].filter(([n]) => (n as number) > 0).map(([n, word]) => `${n} ${word}`).join(" · ");
}

// ---- runs and worktrees

export const isActive = (r: Pick<JobRun, "status">) => r.status === "running" || r.status === "queued";

/** The latest run of a job, while it is under way or for a day after it ends. */
export function recentRun<R extends JobRun>(runs: R[], kind: JobRun["kind"], pr: number, now = Date.now()): R | undefined {
  const r = runs.find((x) => x.prNumber === pr && x.kind === kind);
  return r && (isActive(r) || now - Date.parse(r.finishedAt ?? r.startedAt) < 86_400_000) ? r : undefined;
}

export const runningIn = (running: RunningProcess[], entry: Pick<FleetRow, "path">) =>
  running.find((p) => p.cwd === entry.path || p.cwd.startsWith(`${entry.path}/`));

/** A running clock: "0:07", "12:03", "1:02:00". */
export function clock(since: string, now = Date.now()): string {
  const s = Math.max(0, Math.floor((now - Date.parse(since)) / 1000));
  const two = (n: number) => String(n).padStart(2, "0");
  return s < 3600 ? `${Math.floor(s / 60)}:${two(s % 60)}` : `${Math.floor(s / 3600)}:${two(Math.floor(s / 60) % 60)}:${two(s % 60)}`;
}

// ---- agent sessions

export function duration(seconds: number): string {
  const m = Math.floor(seconds / 60);
  if (m < 1) return "under a minute";
  if (m < 60) return `${m} min`;
  const h = Math.floor(m / 60);
  return h < 24 ? `${h} h ${m % 60} min` : `${Math.floor(h / 24)} d`;
}

export const compactCount = (n: number) => (n >= 1_000_000 ? `${(n / 1_000_000).toFixed(1)}M` : n >= 1000 ? `${Math.floor(n / 1000)}k` : `${n}`);

export function sessionLine(s: AgentSession): string {
  const tools = Object.values(s.toolCounts).reduce((a, b) => a + b, 0);
  const tokens = s.tokens.input + s.tokens.output + s.tokens.cacheRead + s.tokens.cacheWrite;
  return [
    duration(Math.max(0, s.end - s.start)),
    `${s.userTurns} prompt${s.userTurns === 1 ? "" : "s"}`,
    `${tools} tool calls`,
    ...(tokens > 0 ? [`${compactCount(tokens)} tokens`] : []),
  ].join(" · ");
}

export function sessionTitle(s: AgentSession): string {
  if (s.title) return s.title;
  if (!s.goal) return "Untitled session";
  const chars = Array.from(s.goal);
  return chars.length > 80 ? `${chars.slice(0, 80).join("")}…` : s.goal;
}
