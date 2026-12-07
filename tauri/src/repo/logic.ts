// What the repository pages work out from the state: ages, graph labels, what a commit includes, fleet and activity figures,
// model prices. Pure, so it can be tested. The Swift originals are named beside each part.

import type {
  ActivityBucket, CommitRequest, Contributor, FileChange, FileSelection, FleetRow, FleetStatus, LineKey, ModelInfo, ModelOption,
  ModelPrice, Ref, RefKind, RunningProcess,
} from "../lib/types";

export type Inclusion = "all" | "some" | "none";

// ---- time (`HistoryView.shortAge`, `Fmt.ago`)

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

/** "just now", "18h ago", "2w ago". */
export function agoWords(date: string | number | Date, now = Date.now()): string {
  const a = shortAge(date, now);
  return a === "now" ? "just now" : `${a} ago`;
}

/** "yesterday", "3 days ago": Swift's `.relative(presentation: .named)`. */
export function relativeNamed(date: string | number | Date, now = Date.now()): string {
  const s = (new Date(date).getTime() - now) / 1000;
  const units: [Intl.RelativeTimeFormatUnit, number][] = [
    ["year", 31_536_000], ["month", 2_592_000], ["week", 604_800], ["day", 86_400], ["hour", 3600], ["minute", 60],
  ];
  const format = new Intl.RelativeTimeFormat("en", { numeric: "auto" });
  for (const [unit, size] of units) if (Math.abs(s) >= size) return format.format(Math.trunc(s / size), unit);
  return format.format(Math.trunc(s), "second");
}

export const monthDay = (date: string | number | Date) => new Date(date).toLocaleDateString("en-US", { month: "short", day: "numeric" });

// ---- history (`HistoryView.swift`)

export interface Columns { gutter: number; chipMax: number; author: number | null; sha: boolean }

/** Which columns fit. The message always gets whatever is left. */
export function columns(width: number): Columns {
  if (width >= 760) return { gutter: 170, chipMax: 118, author: 120, sha: true };
  if (width >= 560) return { gutter: 126, chipMax: 84, author: 96, sha: false };
  return { gutter: 112, chipMax: 84, author: null, sha: false };
}

export const graph = { rowHeight: 36, laneWidth: 16, maxLanes: 6 };
export const laneX = (lane: number) => graph.laneWidth * Math.min(lane, graph.maxLanes - 1) + graph.laneWidth / 2 + 6;

export interface RefChip { name: string; kind: RefKind; current: boolean; remote: boolean }

/** Branch and tag labels, merged so `main` and `origin/main` are one chip. The checked out one comes first. */
export function refChips(refs: Ref[]): RefChip[] {
  const short = (r: Ref) => (r.name.includes("/") ? r.name.slice(r.name.indexOf("/") + 1) : r.name);
  const locals = refs.filter((r) => r.kind === "local");
  const out: RefChip[] = locals.map((l) => ({ name: l.name, kind: "local", current: l.isCurrent, remote: refs.some((r) => r.kind === "remote" && short(r) === l.name) }));
  for (const r of refs) if (r.kind === "remote" && !locals.some((l) => l.name === short(r))) out.push({ name: r.name, kind: "remote", current: false, remote: true });
  for (const r of refs) if (r.kind === "tag") out.push({ name: r.name, kind: "tag", current: false, remote: false });
  return out.sort((a, b) => Number(b.current) - Number(a.current));
}

// ---- what goes into a commit (`ChangesState.swift`)

/** The window's choice: everything is in, unless the file is unticked or only some of its lines are. */
export interface Chosen { excluded: string[]; selection: Record<string, FileSelection> }

const lineId = (k: LineKey) => `${k.hunk}:${k.line}`;

export function selectionOf(chosen: Chosen, path: string): FileSelection | null {
  return chosen.excluded.includes(path) ? null : (chosen.selection[path] ?? "all");
}

export function inclusion(chosen: Chosen, path: string): Inclusion {
  const s = selectionOf(chosen, path);
  if (s === null) return "none";
  return s === "all" ? "all" : "some";
}

export const includedChanges = (changes: FileChange[], chosen: Chosen) => changes.filter((c) => !chosen.excluded.includes(c.path));

export function allIncluded(changes: FileChange[], chosen: Chosen): Inclusion {
  const n = includedChanges(changes, chosen).length;
  return n === 0 ? "none" : n === changes.length ? "all" : "some";
}

function without(selection: Chosen["selection"], path: string): Chosen["selection"] {
  const { [path]: _, ...rest } = selection;
  return rest;
}

export function toggleFile(chosen: Chosen, path: string): Chosen {
  const selection = without(chosen.selection, path);
  return chosen.excluded.includes(path)
    ? { excluded: chosen.excluded.filter((p) => p !== path), selection }
    : { excluded: [...chosen.excluded, path], selection };
}

export function toggleAll(chosen: Chosen, changes: FileChange[]): Chosen {
  return allIncluded(changes, chosen) === "all" ? { excluded: changes.map((c) => c.path), selection: {} } : { excluded: [], selection: {} };
}

export function lineIncluded(chosen: Chosen, path: string, key: LineKey): boolean {
  const s = selectionOf(chosen, path);
  return s === "all" || (s !== null && s.lines.some((k) => lineId(k) === lineId(key)));
}

function chosenLines(chosen: Chosen, path: string, all: LineKey[]): LineKey[] {
  const s = selectionOf(chosen, path);
  return s === null ? [] : s === "all" ? all : s.lines;
}

/** No lines left unticks the file; every line is the whole file. */
function setLines(chosen: Chosen, path: string, lines: LineKey[], all: LineKey[]): Chosen {
  const selection = without(chosen.selection, path);
  const excluded = chosen.excluded.filter((p) => p !== path);
  if (lines.length === 0) return { excluded: [...excluded, path], selection };
  if (lines.length >= all.length) return { excluded, selection };
  return { excluded, selection: { ...selection, [path]: { lines } } };
}

export function toggleLine(chosen: Chosen, path: string, key: LineKey, all: LineKey[]): Chosen {
  const lines = chosenLines(chosen, path, all);
  const has = lines.some((k) => lineId(k) === lineId(key));
  return setLines(chosen, path, has ? lines.filter((k) => lineId(k) !== lineId(key)) : [...lines, key], all);
}

export function hunkInclusion(chosen: Chosen, path: string, hunk: number, all: LineKey[]): Inclusion {
  const mine = all.filter((k) => k.hunk === hunk);
  if (mine.length === 0) return "none";
  const on = mine.filter((k) => lineIncluded(chosen, path, k)).length;
  return on === 0 ? "none" : on === mine.length ? "all" : "some";
}

export function toggleHunk(chosen: Chosen, path: string, hunk: number, all: LineKey[]): Chosen {
  const mine = all.filter((k) => k.hunk === hunk);
  const others = chosenLines(chosen, path, all).filter((k) => k.hunk !== hunk);
  return setLines(chosen, path, hunkInclusion(chosen, path, hunk, all) === "all" ? others : [...others, ...mine], all);
}

/** Files that went away are forgotten. Returns the same object when nothing changes. */
export function prune(chosen: Chosen, changes: FileChange[]): Chosen {
  const paths = new Set(changes.map((c) => c.path));
  const excluded = chosen.excluded.filter((p) => paths.has(p));
  const kept = Object.entries(chosen.selection).filter(([p]) => paths.has(p));
  if (excluded.length === chosen.excluded.length && kept.length === Object.keys(chosen.selection).length) return chosen;
  return { excluded, selection: Object.fromEntries(kept) };
}

/** Line choices no longer line up once the diff changes, so the file is included whole again. */
export const wholeAgain = (chosen: Chosen, path: string): Chosen =>
  chosen.selection[path] ? { excluded: chosen.excluded, selection: without(chosen.selection, path) } : chosen;

export function commitRequest(changes: FileChange[], commit: Chosen & { summary: string; description: string; coAuthors: string[] }): CommitRequest {
  const selection = Object.fromEntries(includedChanges(changes, commit).map((c) => [c.path, selectionOf(commit, c.path)!]));
  return { summary: commit.summary, description: commit.description, coAuthors: commit.coAuthors, selection };
}

export const isUntracked = (f: FileChange) => f.index === "?";

const fileName = (path: string) => path.replace(/\/+$/, "").split("/").pop() ?? path;

/** What a commit with no summary typed is called: "Create x", "Update x", "Delete x". */
export function summaryPlaceholder(included: FileChange[]): string {
  const [f] = included;
  if (included.length !== 1 || !f) return included.length === 0 ? "Update files" : `Update ${included.length} files`;
  const name = fileName(f.path);
  if (isUntracked(f) || f.index === "A") return `Create ${name}`;
  if (f.index === "D" || f.worktree === "D") return `Delete ${name}`;
  if (f.index === "R") return `Rename ${name}`;
  return `Update ${name}`;
}

export const changeKinds = [
  { value: "all", title: "All files" },
  { value: "included", title: "Included in commit" },
  { value: "excluded", title: "Not included" },
  { value: "new", title: "New files" },
  { value: "modified", title: "Modified files" },
  { value: "deleted", title: "Deleted files" },
] as const;
export type ChangeKind = (typeof changeKinds)[number]["value"];

export function visibleChanges(changes: FileChange[], chosen: Chosen, kind: ChangeKind, query: string): FileChange[] {
  const q = query.toLowerCase();
  return changes.filter((f) => {
    if (q && !f.path.toLowerCase().includes(q)) return false;
    switch (kind) {
      case "all": return true;
      case "included": return !chosen.excluded.includes(f.path);
      case "excluded": return chosen.excluded.includes(f.path);
      case "new": return isUntracked(f) || f.index === "A";
      case "modified": return f.index === "M" || f.worktree === "M";
      case "deleted": return f.index === "D" || f.worktree === "D";
    }
  });
}

/** The one letter that stands for a change in the list. */
export const changeCode = (f: FileChange) => (isUntracked(f) ? "A" : f.index !== " " && f.index !== "?" ? f.index : f.worktree);

// ---- worktrees (`AgentsView.swift`)

export type FleetTab = "all" | "live" | "attention" | "review" | "cleanup";
export const fleetTabs: { value: FleetTab; title: string; statuses: FleetStatus[] | null }[] = [
  { value: "all", title: "All", statuses: null },
  { value: "live", title: "Live", statuses: ["running", "active"] },
  { value: "attention", title: "Needs attention", statuses: ["dirty", "unpushed"] },
  { value: "review", title: "In review", statuses: ["inReview", "pushed"] },
  { value: "cleanup", title: "Cleanup", statuses: ["merged"] },
];

export const inTab = (tab: FleetTab, status: FleetStatus) => fleetTabs.find((t) => t.value === tab)!.statuses?.includes(status) ?? true;

/** The most pressing first, as `FleetStatus` is ordered in Rust. */
const statusOrder: FleetStatus[] = ["running", "active", "dirty", "inReview", "merged", "unpushed", "stale", "pushed", "clean"];
export type FleetSort = "status" | "name" | "activity";

export function visibleFleet(rows: FleetRow[], tab: FleetTab, query: string, sort: FleetSort): FleetRow[] {
  const q = query.trim().toLowerCase();
  const time = (r: FleetRow) => (r.lastActivity ? new Date(r.lastActivity).getTime() : 0);
  return rows
    .filter((r) => inTab(tab, r.status))
    .filter((r) => !q || r.name.toLowerCase().includes(q) || (r.branch ?? "").toLowerCase().includes(q) || r.lastSubject.toLowerCase().includes(q))
    .sort((a, b) => {
      if (sort === "name") return a.name.localeCompare(b.name, undefined, { sensitivity: "accent" });
      if (sort === "status" && a.status !== b.status) return statusOrder.indexOf(a.status) - statusOrder.indexOf(b.status);
      return time(b) - time(a);
    });
}

/** The agent working in a worktree: its process is in that folder or below it. */
export const runningIn = (running: RunningProcess[], path: string) =>
  running.find((r) => r.cwd === path || r.cwd.startsWith(`${path}/`) || r.cwd.startsWith(`${path}\\`));

// ---- activity (`ActivityView.swift`): numbers read the same on every locale

export const grouped = (v: number) => v.toLocaleString("en-US");
export const signed = (v: number) => (v >= 0 ? "+" : "−") + grouped(Math.abs(v));
export const counted = (v: number, sign: string) => (v === 0 ? "0" : sign + grouped(v));
export function compact(v: number): string {
  if (v >= 1_000_000) return `${(v / 1_000_000).toFixed(1)}M`;
  if (v >= 10_000) return `${Math.floor(v / 1000)}k`;
  if (v >= 1000) return `${(v / 1000).toFixed(1)}k`;
  return String(v);
}
export const ratio = (a: number, b: number) => (b === 0 ? 0 : a / b);

export type LeaderKey = "score" | "commits" | "additions" | "deletions" | "net" | "active" | "perDay";
export const leaderKeys: { value: LeaderKey; title: string; of: (c: Contributor) => number }[] = [
  { value: "score", title: "Productivity", of: (c) => c.score },
  { value: "commits", title: "Commits", of: (c) => c.commits },
  { value: "additions", title: "Additions", of: (c) => c.additions },
  { value: "deletions", title: "Deletions", of: (c) => c.deletions },
  { value: "net", title: "Net lines", of: (c) => c.additions - c.deletions },
  { value: "active", title: "Active days", of: (c) => c.activeDays },
  { value: "perDay", title: "Lines per active day", of: (c) => ratio(c.additions + c.deletions, c.activeDays) },
];

export function ranked(list: Contributor[], key: LeaderKey, ascending: boolean): Contributor[] {
  const of = leaderKeys.find((k) => k.value === key)!.of;
  return [...list].sort((a, b) => (ascending ? of(a) - of(b) : of(b) - of(a)));
}

/** One person's days folded into the team's buckets, zero filled: each day goes to the last bucket that starts before it ends. */
export function contributorSeries(buckets: ActivityBucket[], c: Contributor): ActivityBucket[] {
  const out = buckets.map((b) => ({ start: b.start, commits: 0, additions: 0, deletions: 0 }));
  const starts = buckets.map((b) => new Date(b.start).getTime());
  for (const [day, stat] of Object.entries(c.daily)) {
    const at = new Date(day).getTime();
    let i = starts.length - 1;
    while (i >= 0 && starts[i]! > at) i--;
    const b = out[i];
    if (!b) continue;
    b.commits += stat.commits;
    b.additions += stat.additions;
    b.deletions += stat.deletions;
  }
  return out;
}

/** Commits per weekday, Monday first. */
export function weekdayCommits(c: Contributor): number[] {
  const out = [0, 0, 0, 0, 0, 0, 0];
  for (const [day, stat] of Object.entries(c.daily)) out[(new Date(day).getDay() + 6) % 7]! += stat.commits;
  return out;
}

/** Calendar days from the start to the end of the period, both counted. */
export function periodDays(start: string, end: string): number {
  const day = (d: string) => new Date(new Date(d).toDateString()).getTime();
  return Math.max(1, Math.round((day(end) - day(start)) / 86_400_000) + 1);
}

/** Round steps for a chart's axis, from zero to at least `max`. */
export function ticks(max: number, count = 4): number[] {
  if (max <= 0) return [0, 1];
  const raw = max / count;
  const power = 10 ** Math.floor(Math.log10(raw));
  const step = Math.max(1, [1, 2, 2.5, 5, 10].map((m) => m * power).find((s) => s >= raw)!);
  const out = [0];
  while (out.at(-1)! < max) out.push(out.at(-1)! + step);
  return out;
}

// ---- models (`ModelPicker.swift`, `SettingsView.swift`)

export const adviceLabel = { recommended: "Recommended", mostCapable: "Most capable", fast: "Fast and cheap", router: "Picks for you" } as const;
export const sourceTitle = { liquid: "Liquid Inference", claude: "Claude subscription", opencode: "OpenCode Zen" } as const;

/** `ModelPrice.format`: "$3", "$0.25", "$0.10", "free". */
export function priceText(v: number | null | undefined): string {
  if (v === null || v === undefined) return "—";
  if (v === 0) return "free";
  let s = v >= 1 ? v.toFixed(2) : v.toFixed(3);
  s = s.replace(/0+$/, "").replace(/\.$/, "");
  const dot = s.indexOf(".");
  if (v < 1 && dot >= 0 && s.length - dot < 3) s += "0";
  return `$${s}`;
}

export const contextText = (n: number) => (n >= 1_000_000 ? `${(n / 1e6).toFixed(1)}M`.replace(".0M", "M") : `${Math.floor(n / 1000)}K`);

export function optionSubtitle(o: ModelOption, title: string | null): string {
  const parts: string[] = [];
  if (title) parts.push(title);
  if (o.name !== o.model) parts.push(o.model);
  // The maker is left out when the name already says it ("Claude Sonnet" is Anthropic's).
  if (o.maker && !o.name.toLowerCase().includes(o.maker.toLowerCase()) && !(o.maker === "Anthropic" && o.name.startsWith("Claude"))) parts.push(o.maker);
  if (o.contextLength !== null) parts.push(`${contextText(o.contextLength)} context`);
  return parts.join(" · ");
}

export function priceHelp(source: ModelOption["source"], price: ModelPrice | null): string {
  if (!price) return source === "claude" ? "Billed to your Claude plan" : "This account's catalog gives no price for this model";
  if (price.basis === "included") return "Billed to your Claude plan, not per token";
  let s = `Input ${priceText(price.input)} · Output ${priceText(price.output)} · Cache hit ${priceText(price.cacheRead)} · Cache write ${priceText(price.cacheWrite)} per million tokens`;
  if (price.basis === "estimated") s += ". Output is the account's price; the rest follows the maker's list ratios.";
  if (price.basis === "outputOnly") s += ". This account publishes only the output price.";
  if (price.tiered) s += " Higher for long prompts.";
  return s;
}

export type PickerLine =
  | { type: "header"; id: string; title: string; count: number; note: string | null }
  | { type: "option"; id: string; option: ModelOption; showSource: boolean };

const optionId = (o: ModelOption) => `${o.source}|${o.model}`;

/** The picker's rows. Searching shows `hits`; otherwise the recommendations, then each account (`all` is advised first). */
export function pickerRows(p: {
  all: ModelOption[]; suggested: ModelOption[]; hits: ModelOption[] | null; filter: ModelOption["source"] | null;
  title: (s: ModelOption["source"]) => string; note: (s: ModelOption["source"]) => string | null;
}): PickerLine[] {
  const row = (o: ModelOption, showSource: boolean, lead: string): PickerLine => ({ type: "option", id: lead + optionId(o), option: o, showSource });
  if (p.hits !== null || p.filter !== null) {
    const hits = (p.hits ?? p.all).filter((o) => p.filter === null || o.source === p.filter);
    if (hits.length === 0) return [];
    return [{ type: "header", id: "results", title: "Results", count: hits.length, note: null }, ...hits.map((o) => row(o, p.filter === null, p.filter === null ? "s-" : "m-"))];
  }
  const out: PickerLine[] = [];
  if (p.suggested.length > 0) {
    out.push({ type: "header", id: "suggested", title: "Recommended", count: p.suggested.length, note: "what the jobs are written for" });
    out.push(...p.suggested.map((o) => row(o, true, "s-")));
  }
  const skip = new Set(p.suggested.map(optionId));
  for (const source of ["claude", "opencode", "liquid"] as const) {
    const mine = p.all.filter((o) => o.source === source && !skip.has(optionId(o)));
    if (mine.length === 0) continue;
    out.push({ type: "header", id: source, title: p.title(source), count: mine.length, note: p.note(source) });
    out.push(...mine.map((o) => row(o, false, "m-")));
  }
  return out;
}

/** The rows up to `limit` models, and whether more follow. */
export function paged(rows: PickerLine[], limit: number): { rows: PickerLine[]; more: boolean } {
  let n = 0;
  for (let i = 0; i < rows.length; i++) {
    if (rows[i]!.type !== "option") continue;
    if (n === limit) return { rows: rows.slice(0, i), more: true };
    n++;
  }
  return { rows, more: false };
}

export const endpointTitle = (origin: string) => (origin.includes("inference.ai.exchange") ? sourceTitle.liquid : "API endpoint");

/** Settings' list: who makes it and where it runs, when the endpoint says; the id when the title is a display name. */
export function modelSubtitle(m: ModelInfo): string | null {
  const parts: string[] = [];
  if (m.name) parts.push(m.id);
  if (m.creator) parts.push(m.creator);
  if (m.regions?.length) parts.push(m.regions.join(", "));
  return parts.length ? parts.join(" · ") : null;
}

export const tokensText = (n: number) => (n >= 1_000_000 ? `${(n / 1_000_000).toFixed(1)}M` : n >= 1000 ? `${Math.floor(n / 1000)}k` : String(n));

export const withPrefix = (model: string, prefix: string) => (!prefix || model.startsWith(prefix) ? model : prefix + model);
