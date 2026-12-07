// Bars over time and by weekday. `ActivityView.swift` draws these with Swift Charts.

import { useState, type ReactNode } from "react";
import { tint } from "../lib/format";
import type { ActivityBucket } from "../lib/types";
import { compact, grouped, monthDay, ticks } from "./logic";

interface Column { key: string; up: number; down: number; tip: ReactNode; color: string }

/** Columns above a zero line, and optionally below it, with a value axis on the left. */
function Plot({ columns, height, downColor, labels }: { columns: Column[]; height: number; downColor?: string; labels: { at: number; text: string }[] }) {
  const [hover, setHover] = useState<number | null>(null);
  const top = ticks(Math.max(0, ...columns.map((c) => c.up)), downColor ? 2 : 4);
  const low = ticks(Math.max(0, ...columns.map((c) => c.down)), 2);
  const max = top.at(-1)!;
  const below = columns.some((c) => c.down > 0); // an empty lower half would put "−1" on top of the zero
  const min = below ? low.at(-1)! : 0;
  const span = max + min;
  const at = (v: number) => `${((v + min) / span) * 100}%`;
  const marks = [...top, ...(below ? low.slice(1).map((v) => -v).filter((v) => -v / span > 0.1) : [])];
  return (
    <div>
      <div className="repo-chart" style={{ height }}>
        <div className="repo-chart-axis">
          {marks.map((v) => <span key={v} style={{ bottom: at(v) }}>{v < 0 ? "−" : ""}{compact(Math.abs(v))}</span>)}
        </div>
        <div className="repo-plot">
          {marks.map((v) => <div key={v} className="repo-gridline" style={{ bottom: at(v), background: v === 0 ? "var(--border)" : undefined }} />)}
          <div className="repo-columns" onMouseLeave={() => setHover(null)}>
            {columns.map((c, i) => (
              <div key={c.key} className="repo-column" onMouseEnter={() => setHover(i)}>
                {c.up > 0 && <i style={{ bottom: at(0), height: `${(c.up / span) * 100}%`, background: c.color }} />}
                {downColor && c.down > 0 && <i style={{ top: `${(max / span) * 100}%`, height: `${(c.down / span) * 100}%`, background: downColor }} />}
              </div>
            ))}
          </div>
          {hover !== null && columns[hover] && (
            <div className="repo-tip" style={hover < columns.length / 2 ? { left: `${(hover / columns.length) * 100}%` } : { right: `${((columns.length - hover - 1) / columns.length) * 100}%` }}>
              {columns[hover].tip}
            </div>
          )}
        </div>
      </div>
      <div className="repo-xlabels repo-chart">
        {labels.map((l) => <span key={l.at} style={{ left: `${(l.at / columns.length) * 100}%` }}>{l.text}</span>)}
      </div>
    </div>
  );
}

/** About six dates along the bottom. */
const dates = (buckets: ActivityBucket[]) => {
  const every = Math.max(1, Math.ceil(buckets.length / 6));
  return buckets.flatMap((b, i) => (i % every === 0 ? [{ at: i, text: monthDay(b.start) }] : []));
};

const tip = (start: string, lines: string[]) => (
  <>
    <div className="micro dim">{monthDay(start)}</div>
    {lines.map((l) => <div key={l} className="nums" style={{ fontWeight: 600 }}>{l}</div>)}
  </>
);

export function CommitsChart({ buckets, height = 150 }: { buckets: ActivityBucket[]; height?: number }) {
  return (
    <Plot
      height={height}
      labels={dates(buckets)}
      columns={buckets.map((b) => ({ key: b.start, up: b.commits, down: 0, color: "var(--accent)", tip: tip(b.start, [`${b.commits} commit${b.commits === 1 ? "" : "s"}`]) }))}
    />
  );
}

export function LinesChart({ buckets, height = 150 }: { buckets: ActivityBucket[]; height?: number }) {
  return (
    <Plot
      height={height}
      downColor="var(--danger)"
      labels={dates(buckets)}
      columns={buckets.map((b) => ({ key: b.start, up: b.additions, down: b.deletions, color: "var(--success)", tip: tip(b.start, [`+${grouped(b.additions)}`, `−${grouped(b.deletions)}`]) }))}
    />
  );
}

const weekdays = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"];

export function WeekdayChart({ counts, height = 130 }: { counts: number[]; height?: number }) {
  return (
    <Plot
      height={height}
      labels={weekdays.map((text, at) => ({ at, text }))}
      columns={counts.map((n, i) => ({ key: weekdays[i]!, up: n, down: 0, color: i >= 5 ? "var(--faint)" : "var(--accent)", tip: <span className="nums">{weekdays[i]}: {n}</span> }))}
    />
  );
}

export function Sparkline({ buckets }: { buckets: ActivityBucket[] }) {
  const max = Math.max(1, ...buckets.map((b) => b.commits));
  return (
    <div style={{ display: "flex", alignItems: "flex-end", gap: 1, width: 100, height: 24, flex: "none" }} aria-hidden>
      {buckets.map((b) => <span key={b.start} style={{ flex: 1, minWidth: 0, height: `${(b.commits / max) * 100}%`, background: tint("var(--accent)", 85) }} />)}
    </div>
  );
}
