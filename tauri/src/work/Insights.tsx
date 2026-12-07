// What the factory costs and what it gets you, from the run ledger. `InsightsView.swift`.

import { useState } from "react";
import * as api from "../lib/api";
import { dollars } from "../lib/format";
import { useAsync } from "../lib/hooks";
import { catalog, useSlice } from "../lib/store";
import type { JobKind } from "../lib/types";
import { go } from "../lib/ui";
import { Box, Button, Chip, KpiTile, Pill, SegmentedTabs, ThinBar } from "../components";
import { dayMonth, share } from "./util";
import "./work.css";

const grid = { display: "grid", gridTemplateColumns: "repeat(auto-fit, minmax(168px, 1fr))", gap: 12 };
const title = (kind: JobKind) => catalog().jobKinds.find((k) => k.id === kind)?.title ?? kind;
const percent = (part: number, whole: number) => (whole === 0 ? "–" : `${Math.round(share(part, whole) * 100)}%`);
const tones = { save: { word: "Save", tone: "good" }, fix: { word: "Fix", tone: "warn" }, learn: { word: "Learn", tone: "accent" } } as const;

export function Insights() {
  const runs = useSlice("runs").runs;
  const [days, setDays] = useState(30);
  const s = useAsync(() => api.insights(days), [days, runs]).data;
  const busiest = s?.byKind[0];
  const top = Math.max(busiest?.cost ?? 1, 0.0001);
  const empty = (text: string) => <p className="caption faint" style={{ padding: 13 }}>{text}</p>;
  return (
    <div className="work-scroll">
      <div className="work-column" style={{ padding: 20 }}>
        <div className="row" style={{ gap: 10 }}>
          <h1 className="title">Insights</h1>
          <span className="dim truncate">What the factory costs and what it gets you</span>
          <span className="spacer" />
          <SegmentedTabs label="Period" value={String(days)} onChange={(v) => setDays(Number(v))} items={[7, 30, 90].map((n) => ({ value: String(n), title: `${n} days` }))} />
        </div>
        {s && (
          <>
            <div style={grid}>
              <KpiTile label="Spend" value={dollars(s.cost)} detail={`${s.runs} runs`} icon="dollarsign.circle" />
              <KpiTile label="Cost per run" value={s.runs === 0 ? "–" : `$${(s.cost / s.runs).toFixed(2)}`} detail="average" icon="divide.circle" />
              <KpiTile label="Posted to GitHub" value={percent(s.posted, s.finished)} detail="of finished runs" icon="paperplane" />
              <KpiTile label="Failed" value={percent(s.failed, s.runs)} detail={`${s.failed} of ${s.runs}`} color={share(s.failed, s.runs) >= 0.4 ? "var(--warning)" : undefined} icon="exclamationmark.triangle" />
              <KpiTile label="Busiest task" value={busiest ? title(busiest.kind) : "–"} detail={busiest ? `${busiest.runs} runs` : undefined} icon="chart.bar" />
            </div>
            <div style={{ display: "flex", flexWrap: "wrap", gap: 16, alignItems: "flex-start" }}>
              <Box title="Spend by task" icon="chart.bar" style={{ flex: "1 1 380px" }} trailing={<span className="caption faint">{dollars(s.cost)}</span>}>
                {s.byKind.length === 0 ? empty("No runs in this period.") : (
                  <div className="col" style={{ gap: 10, padding: 13 }}>
                    {s.byKind.map((row) => (
                      <div key={row.kind} className="row" style={{ gap: 12 }}>
                        <span className="truncate" style={{ width: 130, flex: "none" }}>{title(row.kind)}</span>
                        <div className="fill"><ThinBar share={row.cost / top} /></div>
                        <span className="mono nums dim" style={{ width: 56, textAlign: "right" }}>{dollars(row.cost)}</span>
                      </div>
                    ))}
                  </div>
                )}
              </Box>
              <Box title="Runs and failures" icon="waveform.path.ecg" style={{ flex: "1 1 380px" }} trailing={<span className="caption faint">weekly</span>}>
                <div className="col" style={{ padding: 13 }}>
                  <WeeklyChart weeks={s.weeks} />
                  <div className="row" style={{ gap: 16 }}><Pill color="var(--accent)">Runs</Pill><Pill color="var(--warning)">Failed</Pill></div>
                </div>
              </Box>
            </div>
            <Box title="What the numbers suggest" icon="lightbulb" trailing={<span className="caption faint">from the run ledger</span>}>
              {s.suggestions.length === 0 ? empty(s.runs < 5 ? "Suggestions appear once there are a few runs to learn from." : "Nothing stands out. The runs look healthy.")
                : s.suggestions.map((x) => (
                  <div key={x.title} className="row work-line" style={{ alignItems: "flex-start", gap: 14, padding: "10px 16px" }}>
                    <span style={{ width: 52, flex: "none" }}><Chip tone={tones[x.tone].tone}>{tones[x.tone].word}</Chip></span>
                    <div className="col fill" style={{ gap: 2 }}>
                      <span style={{ fontWeight: 600 }}>{x.title}</span>
                      <span className="caption dim">{x.detail}</span>
                    </div>
                    <Button onClick={() => go(x.tone === "fix" ? "jobs" : "factory")}>{x.tone === "fix" ? "Open runs" : "Open Factory"}</Button>
                  </div>
                ))}
            </Box>
          </>
        )}
      </div>
    </div>
  );
}

/** One column of squares per value, filled in proportion to the largest. */
function Dots({ values, color, rows }: { values: number[]; color: string; rows: number }) {
  const peak = Math.max(...values, 0.0001);
  return (
    <div className="work-dots">
      {values.map((v, i) => {
        const filled = v <= 0 ? 0 : Math.max(1, Math.round((v / peak) * rows));
        return (
          <span key={i} style={{ flex: "1 1 0", alignItems: "center", minWidth: 0 }}>
            {Array.from({ length: rows }, (_, r) => <i key={r} style={{ background: r < filled ? color : "var(--hover)" }} />)}
          </span>
        );
      })}
    </div>
  );
}

/** Runs per week as columns of dots, with the failed ones drawn beneath in amber. */
function WeeklyChart({ weeks }: { weeks: { start: string; runs: number; failed: number }[] }) {
  if (weeks.length === 0) return <div className="caption faint" style={{ height: 150, display: "grid", placeItems: "center" }}>No runs yet</div>;
  return (
    <div className="col" style={{ gap: 10, minHeight: 150, justifyContent: "flex-end" }} role="img" aria-label={weeks.map((w) => `${dayMonth(w.start)}: ${w.runs} runs, ${w.failed} failed`).join("; ")}>
      <Dots values={weeks.map((w) => w.runs)} color="var(--accent)" rows={9} />
      <Dots values={weeks.map((w) => w.failed)} color="var(--warning)" rows={3} />
      <div className="row mono faint"><span>{dayMonth(weeks[0]!.start)}</span><span className="spacer" /><span>{dayMonth(weeks.at(-1)!.start)}</span></div>
    </div>
  );
}
