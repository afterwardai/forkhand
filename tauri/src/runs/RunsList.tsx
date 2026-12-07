// The Runs tab: the table of every run when none is open, and the narrow list beside the one that is.
// `RunsOverview.swift`, `RunListRow.swift`.

import { useEffect, useRef, useState } from "react";
import {
  AgentAvatar, Button, ChartLegend, Chip, FilterMenu, GroupRow, Icon, ModelLabel, PostChip, SegmentedTabs, SortHeader, Spinner, StackedBars, StatLine,
  useContextMenu, useIdentity,
} from "../components";
import * as api from "../lib/api";
import { ago, series } from "../lib/format";
import { useNow } from "../lib/hooks";
import { useSlice } from "../lib/store";
import type { RunSummary, TaskView } from "../lib/types";
import { run as attempt, setUi, useUi } from "../lib/ui";
import { agoWords, cost, iconOf, labelOf, PrTitle } from "./common";
import { prSummaryOf } from "./logic";

const page = 50;

/** More rows are added as you reach the end. */
function More({ total, onSeen }: { total: number; onSeen: () => void }) {
  const ref = useRef<HTMLDivElement>(null);
  useEffect(() => {
    if (!ref.current) return;
    const watch = new IntersectionObserver(([e]) => e!.isIntersecting && onSeen());
    watch.observe(ref.current);
    return () => watch.disconnect();
  }, [onSeen]);
  return (
    <div ref={ref} className="row caption faint" style={{ justifyContent: "center", padding: "10px 0", flex: "none" }}>
      <Spinner />Loading more of {total}…
    </div>
  );
}

function StatusChip({ r }: { r: RunSummary }) {
  if (r.denials.length > 0 || r.status === "awaitingApproval") return <Chip tone="warn" icon="hand.raised" capsule>Needs approval</Chip>;
  if (r.status === "running") return <Chip tone="agent" dot capsule>Running</Chip>;
  if (r.status === "done") return <Chip tone="good" icon="checkmark" capsule>Done</Chip>;
  if (r.status === "failed") return <Chip tone="bad" icon="xmark" capsule>Failed</Chip>;
  return <Chip tone="outline" icon="clock" capsule>Queued</Chip>;
}

// A failed risk scan is not something to act on: the pull request offers to scan again.
const stuck = (r: RunSummary) => r.status === "failed" && r.posts.length === 0 && !!r.error && r.kind !== "riskScan";
const isRunning = (r: RunSummary) => r.status === "running" || r.status === "queued";

type Status = "any" | "running" | "needsYou" | "failed" | "done";
type Split = "agent" | "status" | "job";
type SortKey = "started" | "title" | "cost" | "status";

const dayStart = (d: string | number) => new Date(d).setHours(0, 0, 0, 0);

function dayTitle(day: number): string {
  const today = dayStart(Date.now());
  if (day === today) return "Today";
  if (day === dayStart(today - 12 * 3_600_000)) return "Yesterday";
  return new Date(day).toLocaleDateString([], { weekday: "long", month: "short", day: "numeric" });
}

export function RunsOverview() {
  const { runs, owners } = useSlice("runs");
  const team = useSlice("team").agents;
  const prs = useSlice("prs").pullRequests;
  const tasks = useSlice("factory").tasks;
  const colorOf = useIdentity();
  const [split, setSplit] = useState<Split>("agent");
  const [status, setStatus] = useState<Status>("any");
  const [job, setJob] = useState("all");
  /** "all", an agent's id, or "none" for runs no agent of the team did. */
  const [who, setWho] = useState("all");
  const [loaded, setLoaded] = useState(page);
  const [sort, setSort] = useState<{ field: SortKey; ascending: boolean }>({ field: "started", ascending: false });

  if (runs.length === 0) {
    return <div className="runs-page"><span className="dim">Nothing run yet. Start one from Jobs, or give an agent a task.</span></div>;
  }

  const ownerOf = (r: RunSummary) => team.find((a) => a.id === owners[r.id]);
  const blocked = (r: RunSummary) => tasks.some((t: TaskView) => t.state === "blocked" && t.runIDs.includes(r.id));
  const needsYou = (r: RunSummary) => r.status === "awaitingApproval" || r.denials.length > 0 || stuck(r) || blocked(r);
  const matches = (r: RunSummary) => {
    const s = status === "any" ? true : status === "running" ? isRunning(r) : status === "needsYou" ? needsYou(r) : r.status === status;
    const owner = who === "all" ? undefined : ownerOf(r)?.id;
    return s && (job === "all" || labelOf(r) === job) && (who === "all" || (who === "none" ? !owner : owner === who));
  };
  const compare = (a: RunSummary, b: RunSummary) =>
    sort.field === "started" ? Date.parse(a.startedAt) - Date.parse(b.startedAt)
    : sort.field === "title" ? a.title.localeCompare(b.title, undefined, { sensitivity: "base" })
    : sort.field === "cost" ? (a.costUSD ?? 0) - (b.costUSD ?? 0)
    : a.status.localeCompare(b.status);
  const sorted = runs.filter(matches).sort(compare);
  const all = sort.ascending ? sorted : sorted.reverse();
  const names = [...new Set(runs.map(labelOf))].sort();

  // One column per day of the last thirty, each split by who ran it, by status or by job.
  const days = 30;
  const first = new Date(dayStart(Date.now()));
  first.setDate(first.getDate() - (days - 1));
  const recent = runs.filter((r) => Date.parse(r.startedAt) >= first.getTime());
  const nameOf = (r: RunSummary) => ownerOf(r)?.name ?? "Direct";
  const count = new Map<string, number>();
  for (const r of recent) count.set(nameOf(r), (count.get(nameOf(r)) ?? 0) + 1);
  const ranked = [...count].sort((a, b) => b[1] - a[1] || a[0].localeCompare(b[0])).map(([n]) => n);
  const agentSeries = ranked.slice(0, 7).map((n) => {
    const a = team.find((x) => x.name === n);
    return { label: n, color: n === "Direct" ? "var(--accent)" : a ? colorOf(a.id) : "var(--faint)" };
  });
  if (ranked.length > 7) agentSeries.push({ label: "Other", color: "var(--border-strong)" });
  const legend =
    split === "status" ? [{ label: "Done", color: "var(--success)" }, { label: "Failed", color: "var(--danger)" }, { label: "Running", color: "var(--agent)" }]
    : split === "agent" ? agentSeries
    : names.map((n, i) => ({ label: n, color: series(i) }));
  const partOf = (r: RunSummary) => {
    if (split === "status") return r.status === "failed" ? 1 : r.status === "done" ? 0 : 2;
    if (split === "job") return Math.max(0, names.indexOf(labelOf(r)));
    const i = agentSeries.findIndex((s) => s.label === nameOf(r));
    return i < 0 ? agentSeries.length - 1 : i;
  };
  const bars = Array.from({ length: days }, (_, d) => {
    const date = new Date(first);
    date.setDate(date.getDate() + d);
    const mine = recent.filter((r) => dayStart(r.startedAt) === date.getTime());
    const words = date.toLocaleDateString([], { month: "short", day: "numeric" });
    return {
      key: String(date.getTime()),
      label: d % 7 === 0 ? words : undefined,
      parts: legend.map((l, i) => ({ value: mine.filter((r) => partOf(r) === i).length, color: l.color, label: `${l.label}, ${words}` })),
    };
  });
  const spent = recent.reduce((a, r) => a + (r.costUSD ?? 0), 0);

  const header = (title: string, field: SortKey) => (
    <SortHeader title={title} field={field} sort={sort} onSort={(next) => setSort(next.field === sort.field ? next : { field: next.field, ascending: next.field === "title" })} />
  );
  const rows = all.slice(0, loaded);
  const groups = new Map<number, RunSummary[]>();
  if (sort.field === "started") for (const r of rows) groups.set(dayStart(r.startedAt), [...(groups.get(dayStart(r.startedAt)) ?? []), r]);

  const row = (r: RunSummary) => <TableRow key={r.id} r={r} owner={ownerOf(r)} prTitle={prSummaryOf(r, prs)} dated={sort.field !== "started"} />;

  return (
    <div className="runs-page">
      <div className="card col" style={{ padding: 15, gap: 12, flex: "none" }}>
        <div className="row wrap">
          <StatLine text={`**${recent.length}** run${recent.length === 1 ? "" : "s"} in the last ${days} days · **${cost(spent)}** spent`} />
          <span className="spacer" />
          <SegmentedTabs items={[{ value: "agent", title: "By Agent" }, { value: "status", title: "By Status" }, { value: "job", title: "By Job" }]} value={split} onChange={setSplit} />
        </div>
        <StackedBars bars={bars} height={110} />
        <ChartLegend items={legend} />
      </div>
      <div className="row wrap" style={{ gap: 10 }}>
        <FilterMenu label="Status" value={status} onChange={setStatus} options={[{ value: "any", title: "All runs" }, { value: "running", title: "Running" }, { value: "needsYou", title: "Needs you" }, { value: "failed", title: "Failed" }, { value: "done", title: "Done" }]} />
        <FilterMenu label="Job" value={job} onChange={setJob} options={[{ value: "all", title: "All jobs" }, ...names.map((n) => ({ value: n, title: n }))]} />
        <FilterMenu label="Agent" value={who} onChange={setWho} options={[{ value: "all", title: "All agents" }, ...team.map((a) => ({ value: a.id, title: a.name })), { value: "none", title: "No agent" }]} />
        <span className="spacer" />
        <span className="dim">{all.length} run{all.length === 1 ? "" : "s"}</span>
      </div>
      <div style={{ overflowX: "auto", flex: "none" }}>
        <div className="runs-table-row" style={{ height: 36 }}>
          {header("Started at", "started")}
          {header("Title", "title")}
          <span className="micro faint">Agent</span>
          <span style={{ textAlign: "right" }}>{header("Cost", "cost")}</span>
          <span className="micro faint">Model</span>
          {header("Status", "status")}
          <span className="micro faint" style={{ textAlign: "right" }}>Updated</span>
        </div>
        {rows.length === 0 ? (
          <div className="dim" style={{ padding: 20 }}>No runs match.</div>
        ) : sort.field === "started" ? (
          [...groups.keys()].sort((a, b) => (sort.ascending ? a - b : b - a)).map((day) => (
            <div key={day}>
              <GroupRow>{dayTitle(day)}</GroupRow>
              {groups.get(day)!.map(row)}
            </div>
          ))
        ) : (
          rows.map(row)
        )}
        {loaded < all.length && <More total={all.length} onSeen={() => setLoaded((n) => Math.min(n + page, all.length))} />}
      </div>
    </div>
  );
}

function TableRow({ r, owner, prTitle, dated }: { r: RunSummary; owner?: { id: string; name: string; icon: string }; prTitle?: { number: number; title: string }; dated: boolean }) {
  const now = useNow();
  const menu = useContextMenu();
  const started = new Date(r.startedAt);
  const time = started.toLocaleTimeString([], { hour: "numeric", minute: "2-digit" });
  const updated = ago(r.finishedAt ?? r.startedAt, now);
  return (
    <>
      <div
        role="button"
        tabIndex={0}
        className="runs-table-row runs-click"
        onClick={() => setUi({ selectedJobId: r.id })}
        onKeyDown={(e) => e.key === "Enter" && setUi({ selectedJobId: r.id })}
        onContextMenu={menu.open([{ title: "Delete run", danger: true, onSelect: () => void attempt(api.deleteRun(r.id)) }])}
      >
        <span className="dim nowrap">{dated ? `${started.toLocaleDateString([], { month: "short", day: "numeric" })} ${time}` : time}</span>
        <span className="row" style={{ gap: 10 }}>
          <Icon name={iconOf(r)} size={13} className="dim" />
          <span className="col" style={{ gap: 1 }}>
            <span className="truncate">{r.title}</span>
            {prTitle && <PrTitle number={prTitle.number} className="caption dim">{prTitle.title}</PrTitle>}
          </span>
        </span>
        <span className="row dim">{owner ? <><AgentAvatar id={owner.id} icon={owner.icon} size={20} /><span className="truncate">{owner.name}</span></> : "–"}</span>
        <span className="nums dim" style={{ textAlign: "right" }}>{r.costUSD != null ? cost(r.costUSD) : "–"}</span>
        <span className="dim truncate">{r.model ? <ModelLabel model={r.model} size={14} className="body" /> : "–"}</span>
        <span><StatusChip r={r} /></span>
        <span className="dim nowrap" style={{ textAlign: "right" }}>{updated === "now" ? updated : `${updated} ago`}</span>
      </div>
      {menu.element}
    </>
  );
}

type Filter = "all" | "running" | "needsYou" | "failed";

/** The list beside the run you have open. */
export function RunsColumn() {
  const runs = useSlice("runs").runs;
  const prs = useSlice("prs").pullRequests;
  const tasks = useSlice("factory").tasks;
  const selected = useUi((s) => s.selectedJobId);
  const [filter, setFilter] = useState<Filter>("all");
  const [loaded, setLoaded] = useState(page);

  const blocked = new Set(filter === "needsYou" ? tasks.filter((t) => t.state === "blocked").flatMap((t) => [t.id, ...t.runIDs]) : []);
  const shown = runs.filter((r) =>
    filter === "all" ? true
    : filter === "running" ? isRunning(r)
    : filter === "failed" ? r.status === "failed"
    : r.status === "awaitingApproval" || stuck(r) || blocked.has(r.id) || (!!r.taskID && blocked.has(r.taskID)));

  return (
    <div className="runs-list" style={{ width: 330, background: "var(--card)" }}>
      <div className="row" style={{ height: 56, padding: "0 16px", flex: "none" }}>
        <span className="title">Runs</span>
        <span className="spacer" />
        {selected && <Button icon="plus" onClick={() => setUi({ selectedJobId: null })}>New</Button>}
      </div>
      <div style={{ padding: "6px 14px", flex: "none", borderBottom: "1px solid var(--border)" }}>
        <SegmentedTabs
          items={[{ value: "all", title: "All" }, { value: "running", title: "Running" }, { value: "needsYou", title: "Needs you" }, { value: "failed", title: "Failed" }]}
          value={filter}
          onChange={(f) => {
            setFilter(f);
            setLoaded(page);
          }}
        />
      </div>
      {shown.length === 0 ? (
        <div className="dim" style={{ padding: 13 }}>{runs.length === 0 ? "Nothing run yet." : "No runs match."}</div>
      ) : (
        <div className="scroll fill">
          {shown.slice(0, loaded).map((r) => <ColumnRow key={r.id} r={r} selected={r.id === selected} prTitle={prSummaryOf(r, prs)} />)}
          {loaded < shown.length && <More total={shown.length} onSeen={() => setLoaded((n) => Math.min(n + page, shown.length))} />}
        </div>
      )}
    </div>
  );
}

function ColumnRow({ r, selected, prTitle }: { r: RunSummary; selected: boolean; prTitle?: { number: number; title: string } }) {
  const now = useNow();
  const menu = useContextMenu();
  const post = r.posts.at(-1);
  return (
    <>
      <div
        role="button"
        tabIndex={0}
        className={`runs-list-row ${selected ? "" : "runs-click"}`}
        style={{ padding: "8px 14px", gap: 10, cursor: "pointer", background: selected ? "var(--hover)" : undefined, borderBottom: "1px solid var(--border-muted)" }}
        onClick={() => setUi({ selectedJobId: r.id })}
        onKeyDown={(e) => e.key === "Enter" && setUi({ selectedJobId: r.id })}
        onContextMenu={menu.open([{ title: "Delete run", danger: true, onSelect: () => void attempt(api.deleteRun(r.id)) }])}
      >
        <span style={{ width: 22, flex: "none", display: "flex", justifyContent: "center" }}>
          {r.by ? <AgentAvatar id={r.by} icon={iconOf(r)} size={22} /> : <Icon name={iconOf(r)} size={13} className="dim" />}
        </span>
        <span className="col fill" style={{ gap: 3 }}>
          <span className="strong truncate">{r.title}</span>
          {prTitle && <PrTitle number={prTitle.number} className="caption dim">{prTitle.title}</PrTitle>}
          <span className="row wrap caption dim" style={{ gap: 6 }}>
            {r.status === "running" ? <Chip tone="agent" dot>Running</Chip>
              : r.status === "done" ? <Chip tone="good">Done</Chip>
              : r.status === "failed" ? <Chip tone="bad">Failed</Chip>
              : r.status === "queued" ? <Chip>Queued</Chip>
              : <Chip tone="warn" dot>Needs approval</Chip>}
            {post && <PostChip post={post} pr={r.prNumber} />}
            <span className="nowrap">{agoWords(ago(r.startedAt, now))}</span>
            {r.costUSD != null && <span className="nums">{cost(r.costUSD)}</span>}
          </span>
        </span>
      </div>
      {menu.element}
    </>
  );
}
