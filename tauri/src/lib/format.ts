// Words and colours made from values, the same way everywhere. `Theme.swift` and `Patterns.swift`.

/** How long ago, in the shortest honest form: "now", "5m", "3h", "2d". */
export function ago(date: string | number | Date, now: number = Date.now()): string {
  const s = Math.floor((now - new Date(date).getTime()) / 1000);
  if (s < 45) return "now";
  if (s < 3600) return `${Math.max(1, Math.floor(s / 60))}m`;
  if (s < 86_400) return `${Math.floor(s / 3600)}h`;
  return `${Math.floor(s / 86_400)}d`;
}

export const money = (v: number) => (v > 0 && v < 0.1 ? `$${v.toFixed(3)}` : `$${v.toFixed(2)}`);

/** Pull request numbers are never grouped by locale. */
export const prNumber = (n: number) => `#${n}`;

/** Dates sent as seconds since 2001 (sessions, notes, readiness history). */
export const fromReference = (seconds: number) => new Date((seconds + 978_307_200) * 1000);

export const baseName = (path: string) => path.replace(/[/\\]+$/, "").split(/[/\\]/).pop() ?? path;
export const dirName = (path: string) => path.slice(0, Math.max(0, path.lastIndexOf("/")));
export const plural = (n: number, one: string, many = `${one}s`) => `${n} ${n === 1 ? one : many}`;
export const firstLine = (text: string) => text.split("\n", 1)[0] ?? "";

/** A hue from 0 to 1 that is the same on every launch. */
export function hue(text: string): number {
  const wrap = (1n << 64n) - 1n;
  let h = 5381n;
  for (const c of text) h = (h * 33n + BigInt(c.codePointAt(0)!)) & wrap;
  return Number(h % 360n) / 360;
}

function hsb(h: number, s: number, b: number): string {
  const f = (n: number) => {
    const k = (n + h * 6) % 6;
    return Math.round(255 * b * (1 - s * Math.max(0, Math.min(k, 4 - k, 1))));
  };
  return `rgb(${f(5)} ${f(3)} ${f(1)})`;
}

export const personColor = (name: string) => hsb(hue(name), 0.5, 0.66);

export function personGradient(name: string): string {
  const h = hue(name);
  return `linear-gradient(135deg, ${hsb(h, 0.55, 0.78)}, ${hsb((h + 0.09) % 1, 0.65, 0.52)})`;
}

export function initials(name: string): string {
  const clean = name.replace(/^app\//, "").replace(/\[bot\]$/, "");
  return clean
    .split(/[ \-_.]+/)
    .filter(Boolean)
    .slice(0, 2)
    .map((p) => [...p][0]!.toUpperCase())
    .join("");
}

/** One hue per stream of work: the same key (a stack's root, a worktree, a lane) always gets the same one. */
export function lane(key: string | number): string {
  const read = typeof document === "undefined" ? "" : getComputedStyle(document.documentElement).getPropertyValue("--lane-count");
  const count = Number(read) || 8;
  const i = typeof key === "number" ? Math.abs(key) % count : Math.floor(hue(key) * 360) % count;
  return `var(--lane-${i})`;
}

/** Categorical colours for charts that split a total by who or what did it. */
export const series = (i: number) => `var(--series-${((i % 11) + 11) % 11})`;

/** A colour at part strength, for tints. */
export const tint = (color: string, percent: number) => `color-mix(in srgb, ${color} ${percent}%, transparent)`;

/** Totals on the dashboard and the spend meter: cents only while they matter. */
export const dollars = (v: number) => (v < 10 ? `$${v.toFixed(2)}` : `$${v.toFixed(0)}`);
