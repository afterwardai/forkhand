// What the work pages work out for themselves. Rust sends the records; the Swift computed properties are repeated here.

import type {
  BoardConfig, FactoryGoal, FactoryTask, JobEvent, JobRun, SettingsSlice, WikiSlicePage,
} from "../lib/types";
import type { WorkItem } from "../lib/api";

export const isOpenTask = (t: FactoryTask) => t.state !== "done" && t.state !== "failed";
export const isOpenGoal = (g: FactoryGoal) => g.state === "planning" || g.state === "awaitingApproval" || g.state === "running";
export const lastRunId = (t: FactoryTask | undefined): string | null => t?.runIDs.at(-1) ?? null;

/** Rust has the last word; an unread keyring (null) must not grey the buttons out. */
export const providerReady = (s: SettingsSlice) => s.scanKind === "Claude account" || s.hasScanKey !== false;

export function failureText(r: Pick<JobRun, "error">): string {
  const said = (r.error ?? "").trim();
  if (!said) return "The run failed without saying why. Try it again.";
  if (said.endsWith(":")) return `${said} the agent stopped without saying why. Try it again, and check the model and key in Settings.`;
  return said;
}

/** The last thing a run did, as one line. */
export function stepLine(step: JobEvent | null | undefined): string {
  if (!step) return "Starting…";
  return `${step.title} ${step.text}`.split("\n").find((l) => l.length > 0) ?? step.title;
}

/** A running clock: "4:07", "1:02:09". */
export function clock(from: string | number, now: number): string {
  const s = Math.max(0, Math.floor((now - new Date(from).getTime()) / 1000));
  const two = (n: number) => String(n).padStart(2, "0");
  const h = Math.floor(s / 3600), m = Math.floor((s % 3600) / 60);
  return h > 0 ? `${h}:${two(m)}:${two(s % 60)}` : `${m}:${two(s % 60)}`;
}

/** "3 hours ago", "yesterday". */
export function relative(date: string | number | Date, now = Date.now()): string {
  const s = Math.round((new Date(date).getTime() - now) / 1000);
  const f = new Intl.RelativeTimeFormat(undefined, { numeric: "auto" });
  const units: [Intl.RelativeTimeFormatUnit, number][] = [["year", 31_536_000], ["month", 2_592_000], ["week", 604_800], ["day", 86_400], ["hour", 3600], ["minute", 60]];
  for (const [unit, size] of units) if (Math.abs(s) >= size) return f.format(Math.trunc(s / size), unit);
  return f.format(s, "second");
}

export const dayMonth = (date: string | number | Date) => new Date(date).toLocaleDateString(undefined, { day: "numeric", month: "short" });

// ---- insights

export const share = (part: number, whole: number) => (whole === 0 ? 0 : part / whole);

// ---- the wiki

export const wikiMarkdown = (pages: WikiSlicePage[]) => pages.map((p) => `# ${p.title}\n\n${p.body}`).join("\n\n---\n\n");

// ---- the board

export interface Lane { id: string; title: string; items: WorkItem[]; folded: boolean }

/** `.factory/board.yml` from the setup form. */
export function boardYaml(c: BoardConfig): string {
  const out = [
    "# Mirror this repository's tasks to a Vercel Board, so teammates and agents elsewhere see them.",
    "# This sends each task's title, brief, questions and results to Vercel. Diffs and code are never sent.",
    `enabled: ${c.enabled}`, `channel: ${c.channel}`, `profile: ${c.profile}`,
  ];
  if (c.name.trim()) out.push(`name: ${c.name}`);
  if (c.scope.trim()) out.push(`scope: ${c.scope}`);
  out.push(`share_to_platforms: ${c.shareToPlatforms}`);
  return out.join("\n") + "\n";
}

// ---- lines

/** A smooth path through the points that never overshoots them (monotone cubic). x must increase. */
export function monotonePath(points: [number, number][]): string {
  const n = points.length;
  if (n === 0) return "";
  let d = `M${points[0]![0]},${points[0]![1]}`;
  if (n === 1) return d;
  const slope = points.slice(1).map((p, i) => (p[1] - points[i]![1]) / (p[0] - points[i]![0]));
  const tangent = points.map((_, i) => {
    if (i === 0) return slope[0]!;
    if (i === n - 1) return slope[n - 2]!;
    const a = slope[i - 1]!, b = slope[i]!;
    return a * b <= 0 ? 0 : 2 / (1 / a + 1 / b);
  });
  for (let i = 0; i < n - 1; i++) {
    const [x0, y0] = points[i]!, [x1, y1] = points[i + 1]!;
    const h = (x1 - x0) / 3;
    d += `C${x0 + h},${y0 + tangent[i]! * h} ${x1 - h},${y1 - tangent[i + 1]! * h} ${x1},${y1}`;
  }
  return d;
}
