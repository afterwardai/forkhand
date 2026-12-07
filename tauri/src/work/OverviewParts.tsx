// The parts of the Overview page: a tile with one number and one small chart, the runs-by-agent chart you can read by hovering,
// the card that says what was cleared this week, and the last runs and actions. `OverviewParts.swift`.

import { useState, type ReactNode } from "react";
import * as api from "../lib/api";
import { ago, dollars, lane, prNumber, tint } from "../lib/format";
import { useAsync, useNow } from "../lib/hooks";
import { useSetting } from "../lib/settings";
import { catalog, useSlice } from "../lib/store";
import type { ActivityEvent, JobStatus } from "../lib/types";
import { go, openPr, openRun, pullRequest, setUi } from "../lib/ui";
import { AgentAvatar, Icon, Menu, TagChip, useIdentity } from "../components";
import { runIcon, runLabel } from "../runs/logic";
import { dayMonth, monotonePath } from "./util";

export function StatTile({ title, value, tag, caption, footer, onClick, children }: {
  title: string; value: string; tag?: ReactNode; caption: string; footer: string; onClick: () => void; children: ReactNode;
}) {
  return (
    <div className="work-tile">
      <div className="col" style={{ padding: "14px 16px 12px", gap: 8 }}>
        <span className="truncate" style={{ fontSize: "calc(14px * var(--ts))" }}>{title}</span>
        <div className="row" style={{ alignItems: "baseline", gap: 10 }}>
          <span className="nums nowrap" style={{ fontSize: "calc(28px * var(--ts))", letterSpacing: -0.7, lineHeight: 1.15 }}>{value}</span>
          {tag}
        </div>
        <span className="caption faint work-clamp2">{caption}</span>
        <div style={{ height: 50, marginTop: 2 }}>{children}</div>
      </div>
      <span className="spacer" />
      <button type="button" className="work-tile-foot" onClick={onClick}>
        <span>{footer}</span>
        <Icon name="chevron.right" size={11} bold className="faint" />
      </button>
    </div>
  );
}

/** One thin bar per thing, in the colour of what it is. `pointer` marks a place along the bars with a small label. */
export function TickGauge({ colors, maxTick = 6, pointer, axis }: { colors: string[]; maxTick?: number; pointer?: { at: number; label: string }; axis?: [string, string] }) {
  const at = pointer ? Math.max(0, Math.min(1, pointer.at)) * 100 : 0;
  return (
    <div className="col" style={{ gap: 3, paddingTop: pointer ? 12 : 0 }} aria-hidden>
      <div style={{ position: "relative" }}>
        <div style={{ display: "flex", gap: 2, height: axis ? 24 : 44 }}>
          {colors.map((c, i) => <span key={i} style={{ flex: "1 1 0", minWidth: 1, maxWidth: maxTick, background: c }} />)}
        </div>
        {pointer && (
          <>
            <span style={{ position: "absolute", left: `calc(${at}% - 0.75px)`, top: 0, bottom: -4, width: 1.5, background: "var(--agent)" }} />
            <span style={{ position: "absolute", left: `calc(${at}% - 3.5px)`, top: 2, width: 7, height: 7, borderRadius: "50%", background: "var(--agent)" }} />
            <span className="work-pointlabel nums" style={{ top: -15, left: `clamp(0px, calc(${at}% - 20px), calc(100% - 52px))` }}>{pointer.label}</span>
          </>
        )}
      </div>
      {axis && <div className="row nums faint" style={{ justifyContent: "space-between", fontSize: "calc(10px * var(--ts))" }}><span>{axis[0]}</span><span>{axis[1]}</span></div>}
    </div>
  );
}

/** A filled line stretched over its box; `top` is the value at the top edge. */
function Area({ values, top, fill, color, height }: { values: number[]; top: number; fill: number; color: string; height: number }) {
  const points = values.map((v, i): [number, number] => [(i / Math.max(values.length - 1, 1)) * 100, height - (v / top) * height]);
  const line = monotonePath(points);
  const id = `work-fade-${height}`;
  return (
    <svg width="100%" height={height} viewBox={`0 0 100 ${height}`} preserveAspectRatio="none" style={{ display: "block", overflow: "visible" }} aria-hidden>
      <defs>
        <linearGradient id={id} x1="0" y1="0" x2="0" y2="1">
          <stop offset="0" stopColor="var(--agent)" stopOpacity={fill} />
          <stop offset="1" stopColor="var(--agent)" stopOpacity={0} />
        </linearGradient>
      </defs>
      {values.length > 1 && <path d={`${line}L100,${height}L0,${height}Z`} fill={`url(#${id})`} />}
      <path d={line} fill="none" stroke={color} strokeWidth={1.6} vectorEffect="non-scaling-stroke" />
    </svg>
  );
}

const dot = (left: string, top: number, size: number) => ({
  position: "absolute" as const, left: `calc(${left} - ${size / 2}px)`, top: top - size / 2, width: size, height: size, borderRadius: "50%",
});

export function MiniSpark({ values }: { values: number[] }) {
  const top = Math.max(1, ...values) * 1.15;
  const last = values.at(-1);
  return (
    <div style={{ position: "relative", height: 50 }}>
      <Area values={values} top={top} fill={0.35} color="var(--agent)" height={50} />
      {last !== undefined && <span style={{ ...dot("100%", 50 - (last / top) * 50, 6), background: "var(--agent)" }} />}
    </div>
  );
}

// ---- runs by agent

/** Runs started each day, stacked by agent. Hover to read a day; the legend turns an agent off. */
export function RunsByAgentChart() {
  const [range, setRange] = useSetting("activityRange", 90);
  const [by, setBy] = useSetting("activityBy", "agent");
  const runs = useSlice("runs").runs;
  const agents = useSlice("team").agents;
  const identity = useIdentity();
  const [hidden, setHidden] = useState<string[]>([]);
  const [hovered, setHovered] = useState<number | null>(null);
  const group = by === "job" ? "job" : "agent";
  const { data } = useAsync(() => api.runTally(range, group), [range, group, runs]);

  const color = (i: number, s: string) => {
    if (s === "Other") return tint("var(--faint)", 55);
    if (group === "agent") {
      if (s === "Direct") return "var(--accent)";
      const agent = agents.find((a) => a.name === s);
      if (agent) return identity(agent.id);
    }
    return lane(i);
  };
  const series = data?.series ?? [];
  const colors = series.map((s, i) => color(i, s));
  const days = data?.days ?? [];
  const counts = new Map<string, Record<string, number>>();
  for (const b of data?.buckets ?? []) if (!hidden.includes(b.series)) counts.set(b.day, { ...counts.get(b.day), [b.series]: b.count });
  const totals = days.map((d) => Object.values(counts.get(d) ?? {}).reduce((a, b) => a + b, 0));
  const top = Math.max(1, ...totals);
  const yMax = Math.ceil(top / 4) * 4;
  const peak = totals.indexOf(Math.max(0, ...totals));
  const day = hovered ?? peak;
  const every = range > 30 ? 15 : 5;
  const noun = group;
  const total = totals.reduce((a, b) => a + b, 0);
  const height = 208;

  return (
    <div className="work-box">
      <div className="work-head">
        <span style={{ fontSize: "calc(14px * var(--ts))" }}>Runs by {noun}</span>
        <span className="caption faint truncate">{total.toLocaleString()} in {range} days</span>
        <span className="spacer" />
        <Menu
          align="end"
          items={[
            { title: "Last 30 days", onSelect: () => setRange(30) },
            { title: "Last 90 days", onSelect: () => setRange(90) },
            "divider",
            { title: group === "agent" ? "Group by job" : "Group by agent", onSelect: () => { setBy(group === "agent" ? "job" : "agent"); setHidden([]); } },
          ]}
          trigger={({ toggle }) => (
            <button type="button" className="btn outline sm" onClick={toggle}>
              Last {range} days <Icon name="chevron.down" size={10} bold className="dim" />
            </button>
          )}
        />
      </div>
      {!data || data.total === 0 ? (
        <div className="caption faint" style={{ minHeight: 190, display: "grid", placeItems: "center" }}>{data ? "Runs show up here as agents work." : ""}</div>
      ) : (
        <>
          <div style={{ display: "flex", gap: 6 }} role="img" aria-label={`Runs per day for ${range} days, by ${noun}`}>
            <div style={{ position: "relative", width: 24, height }} className="faint nums">
              {[0, 1, 2, 3, 4].map((i) => (
                <span key={i} style={{ position: "absolute", right: 0, top: height - (i / 4) * height - 7, fontSize: "calc(10.5px * var(--ts))" }}>{(yMax / 4) * i}</span>
              ))}
            </div>
            <div className="fill">
              <div style={{ position: "relative", height }} onMouseLeave={() => setHovered(null)}>
                {[0, 1, 2, 3, 4].map((i) => (
                  <span key={i} style={{ position: "absolute", left: 0, right: 0, bottom: (i / 4) * height, borderTop: i === 0 ? "1px solid var(--border)" : "1px dotted var(--border-muted)" }} />
                ))}
                <div style={{ position: "absolute", inset: 0, display: "flex" }}>
                  {days.map((d, i) => (
                    <div key={d} onMouseEnter={() => setHovered(i)} style={{ flex: "1 1 0", minWidth: 0, position: "relative", display: "flex", flexDirection: "column-reverse", alignItems: "center", background: i === day ? tint("var(--agent)", 10) : undefined }}>
                      {series.map((s, k) => {
                        const n = counts.get(d)?.[s] ?? 0;
                        return n > 0 && <span key={s} style={{ width: "62%", height: (n / yMax) * height, background: colors[k], borderRadius: 1, flex: "none" }} />;
                      })}
                      {i === day && totals[i]! > 0 && (
                        <span style={{ ...dot("50%", height - (totals[i]! / yMax) * height, 7), background: "var(--card)", border: "2px solid var(--agent)" }} />
                      )}
                    </div>
                  ))}
                </div>
                {days[day] !== undefined && (
                  <div className="work-chart-tip" style={{ left: `clamp(0px, calc(${((day + 0.5) / days.length) * 100}% + 8px), calc(100% - 190px))` }}>
                    <span className="caption" style={{ fontWeight: 500 }}>{dayMonth(days[day]!)}</span>
                    {series.map((s, k) => {
                      const n = counts.get(days[day]!)?.[s] ?? 0;
                      return n > 0 && (
                        <div key={s} className="row caption" style={{ gap: 7 }}>
                          <span style={{ width: 8, height: 8, borderRadius: 2, background: colors[k], flex: "none" }} />
                          <span className="dim truncate">{s}</span>
                          <span className="spacer" />
                          <span className="nums">{n}</span>
                        </div>
                      );
                    })}
                    <div className="hline" />
                    <div className="row caption"><span className="dim">Total</span><span className="spacer" /><span className="nums">{totals[day]}</span></div>
                  </div>
                )}
              </div>
              <div className="faint" style={{ position: "relative", height: 16, marginTop: 4, fontSize: "calc(10.5px * var(--ts))" }}>
                {days.map((d, i) => i % every === 0 && <span key={d} className="nowrap" style={{ position: "absolute", left: `${(i / days.length) * 100}%` }}>{dayMonth(d)}</span>)}
              </div>
            </div>
          </div>
          <div className="row wrap" style={{ gap: 14 }}>
            {series.map((s, i) => (
              <button
                key={s}
                type="button"
                className="row"
                style={{ gap: 6, opacity: hidden.includes(s) ? 0.4 : 1 }}
                title={hidden.includes(s) ? `Show ${s}` : `Hide ${s}`}
                onClick={() => setHidden((h) => (h.includes(s) ? h.filter((x) => x !== s) : [...h, s]))}
              >
                <span style={{ width: 8, height: 8, borderRadius: 2, background: colors[i], flex: "none" }} />
                <span className="caption dim truncate">{s}</span>
                <span className="caption faint nums">{data.buckets.reduce((n, b) => n + (b.series === s ? b.count : 0), 0)}</span>
              </button>
            ))}
          </div>
        </>
      )}
    </div>
  );
}

// ---- cleared this week

/** What agents cleared this week, said as a sentence over a rising line. The line runs to the card's edges. */
export function ClearedCard() {
  const runs = useSlice("runs").runs;
  const { data } = useAsync(api.runTrends, [runs]);
  const week = data?.cleared.resolveConflicts;
  const n = week?.total ?? 0;
  const pct = week?.percent;
  const tail = n > 0 && pct ? (pct > 0 ? `, up ${pct}%` : `, down ${Math.abs(pct)}%`) : "";
  const perDay = week?.week.perDay ?? [];
  const cumulative = week?.cumulative ?? [];
  const most = Math.max(0, ...perDay);
  const peak = perDay.lastIndexOf(most);
  const top = Math.max((cumulative.at(-1) ?? 0) + 4, 4);
  const height = 184;
  const x = (peak / 6) * 100;
  const y = height - ((cumulative[peak] ?? 0) / top) * height;
  const dayName = new Date(Date.now() - (6 - peak) * 86_400_000).toLocaleDateString(undefined, { weekday: "short" });
  return (
    <div className="work-box" style={{ padding: 0, minHeight: 300, overflow: "hidden", gap: 16 }}>
      <h2 className="work-big" style={{ maxWidth: 440, padding: "18px 18px 0", ...(n === 0 && { fontSize: "calc(15px * var(--ts))", fontWeight: 500, letterSpacing: 0 }) }}>
        {n === 0 ? "No conflicts cleared this week" : `Agents cleared ${n} conflict${n === 1 ? "" : "s"} this week${tail}`}
      </h2>
      <span className="spacer" />
      {n === 0 ? (
        <div className="col">
          <span className="caption faint" style={{ padding: "0 18px" }}>When an agent resolves a conflict, it is counted here.</span>
          <div className="dot-grid" style={{ height: 96 }} />
        </div>
      ) : (
        <div style={{ position: "relative", paddingTop: 6 }} role="img" aria-label={`Conflicts cleared, running total by day, ${n} this week`}>
          <Area values={cumulative} top={top} fill={0.5} color="var(--agent)" height={height} />
          {most > 0 && (
            <>
              <span style={{ position: "absolute", left: `${x}%`, top: 6, height, borderLeft: `1px dashed ${tint("var(--faint)", 60)}` }} />
              <span style={{ ...dot(`${x}%`, y + 6, 9), background: "var(--card)", border: "2.5px solid var(--agent)" }} />
              <span className="work-pointlabel nums" style={{ top: y - 22, left: `clamp(4px, calc(${x}% - 30px), calc(100% - 66px))`, padding: "2px 8px" }}>
                <span className="faint">{dayName}</span> +{most}
              </span>
            </>
          )}
        </div>
      )}
    </div>
  );
}

// ---- recent runs and actions

const runStatus: Record<JobStatus, { text: string; tone?: "good" | "warn" | "bad" }> = {
  running: { text: "Running", tone: "warn" },
  queued: { text: "Waiting" },
  failed: { text: "Failed", tone: "bad" },
  awaitingApproval: { text: "Needs a yes", tone: "warn" },
  done: { text: "Done", tone: "good" },
};

/** The last runs, newest first, one line each: who ran it, on what, how it went and what it cost. Click one to open it. */
export function RecentRunsPanel() {
  const slice = useSlice("runs");
  const agents = useSlice("team").agents;
  const repo = useSlice("repo").repo;
  const now = useNow();
  const runs = [...slice.runs].sort((a, b) => b.startedAt.localeCompare(a.startedAt)).slice(0, 7);
  const kinds = catalog().jobKinds;
  return (
    <div className="work-box" style={{ gap: 10 }}>
      <div className="work-head">
        <span style={{ fontSize: "calc(14px * var(--ts))" }}>Recent agent runs</span>
        <span className="spacer" />
        <button type="button" className="caption dim" onClick={() => go("jobs")}>See all runs</button>
      </div>
      {runs.length === 0 && <p className="faint" style={{ padding: "10px 0" }}>Runs show up here as agents work.</p>}
      <div>
        {runs.map((r) => {
          const owner = agents.find((a) => a.id === slice.owners[r.id]);
          const pr = r.prNumber === undefined ? undefined : pullRequest(r.prNumber);
          return (
            <button key={r.id} type="button" className="work-feedrow" title="Open this run" onClick={(e) => openRun(r.id, { event: e })}>
              <AgentAvatar id={owner?.id} icon={runIcon(r, kinds)} size={26} />
              <span className="fill col" style={{ gap: 1 }}>
                <span className="strong truncate">{runLabel(r, kinds) + (r.prNumber === undefined ? "" : ` · ${prNumber(r.prNumber)}`)}</span>
                <span className="caption faint truncate">{pr?.title ?? r.task ?? owner?.name ?? repo?.displayName ?? ""}</span>
              </span>
              <TagChip tone={runStatus[r.status].tone}>{runStatus[r.status].text}</TagChip>
              {!!r.costUSD && <span className="micro faint nums" style={{ width: 40, textAlign: "right" }}>{dollars(r.costUSD)}</span>}
              <span className="micro faint nums" style={{ width: 30, textAlign: "right" }}>{ago(r.finishedAt ?? r.startedAt, now)}</span>
            </button>
          );
        })}
      </div>
    </div>
  );
}

const eventMark: Record<ActivityEvent["kind"], [icon: string, color: string]> = {
  finished: ["checkmark", "var(--success)"],
  failed: ["xmark", "var(--danger)"],
  posted: ["arrow.up.right", "var(--agent)"],
  asked: ["questionmark", "var(--warning)"],
  answered: ["person.fill", "var(--accent)"],
};

/** What the team did lately: runs that finished or failed, what they posted, questions asked and your answers. */
export function RecentActionsPanel() {
  const runs = useSlice("runs").runs;
  const tasks = useSlice("factory").tasks;
  const now = useNow();
  const events = useAsync(() => api.recentActivity(7), [runs, tasks]).data ?? [];
  const open = (e: ActivityEvent, click: React.MouseEvent) => {
    if (e.runID) openRun(e.runID, { event: click });
    else if (e.taskID) { setUi({ decideFocus: `task:${e.taskID}` }); go("decide"); }
    else if (e.pr !== undefined) openPr(e.pr, { event: click });
  };
  return (
    <div className="work-box" style={{ gap: 10 }}>
      <div className="work-head">
        <span style={{ fontSize: "calc(14px * var(--ts))" }}>Recent actions</span>
        <span className="caption faint">last 7 days</span>
      </div>
      {events.length === 0 && <p className="faint" style={{ padding: "10px 0" }}>What agents do, and what you decide, is listed here.</p>}
      <div>
        {events.map((e) => {
          const [icon, color] = eventMark[e.kind];
          return (
            <button key={e.id} type="button" className="work-feedrow" style={{ alignItems: "flex-start" }} onClick={(click) => open(e, click)}>
              <span aria-hidden style={{ width: 26, height: 26, flex: "none", borderRadius: "50%", display: "grid", placeItems: "center", color, background: tint(color, 14) }}>
                <Icon name={icon} size={11} bold />
              </span>
              <span className="fill col" style={{ gap: 1 }}>
                <span className="strong work-clamp2">{e.title}</span>
                {e.detail && <span className="caption faint truncate">{e.detail}</span>}
              </span>
              <span className="micro faint nums">{ago(e.at, now)}</span>
            </button>
          );
        })}
      </div>
    </div>
  );
}
