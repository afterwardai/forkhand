// Who did what over a period: totals, charts, who wrote it, a ranked table and one person in detail. `ActivityView.swift`.

import { useEffect, useState, type ReactNode } from "react";
import {
  Avatar, Box, Button, EmptyState, IconButton, Icon, Menu, ModelIcon, Pill, Popover, SegmentedTabs, Spinner, Swatch, ThinBar, Toggle,
  useElementWidth,
} from "../components";
import * as api from "../lib/api";
import { tint } from "../lib/format";
import { useSlice } from "../lib/store";
import type { ActivityFilter, ActivitySummary, Contributor } from "../lib/types";
import { run } from "../lib/ui";
import { CommitsChart, LinesChart, Sparkline, WeekdayChart } from "./ActivityCharts";
import * as L from "./logic";
import "./repo.css";

type Request = { days: number; allBranches: boolean; ignoreGenerated: boolean; filter: ActivityFilter };

export function Activity() {
  const activity = useSlice("activity");
  const repo = useSlice("repo");
  const { days, allBranches, ignoreGenerated, filter } = activity;
  const load = (change: Partial<Request> = {}) => {
    const r = { days, allBranches, ignoreGenerated, filter, ...change };
    void run(api.loadActivity(r.days, r.allBranches, r.ignoreGenerated, r.filter));
  };
  useEffect(() => load(), [repo.repo?.path, repo.dataVersion]);
  const [ref, width] = useElementWidth<HTMLDivElement>();
  const summary = activity.summary;

  return (
    <div className="repo-fill col" style={{ gap: 0 }}>
      <div className="row wrap" style={{ padding: "10px 16px", gap: 12, flex: "none", borderBottom: "1px solid var(--border)" }}>
        <h1 className="title">Activity</h1>
        {activity.loading && <Spinner label="Loading" />}
        <span className="spacer" />
        <SegmentedTabs
          label="Period"
          items={[{ value: "7", title: "7 days" }, { value: "30", title: "30 days" }, { value: "90", title: "90 days" }, { value: "365", title: "1 year" }]}
          value={String(days)}
          onChange={(v) => load({ days: Number(v) })}
        />
        <SegmentedTabs
          label="Who"
          items={[{ value: "all", title: "Everyone" }, { value: "humans", title: "Humans" }, { value: "agents", title: "With agents" }, { value: "bots", title: "Bots" }]}
          value={filter}
          onChange={(v) => load({ filter: v as ActivityFilter })}
        />
        <Menu
          trigger={({ toggle }) => (
            <Button onClick={toggle}>
              {allBranches ? "All branches" : "Current branch"}
              <Icon name="chevron.down" size={10} className="faint" />
            </Button>
          )}
          items={[
            { title: "All branches", checked: allBranches, onSelect: () => load({ allBranches: true }) },
            { title: "Current branch", checked: !allBranches, onSelect: () => load({ allBranches: false }) },
          ]}
        />
        <span className="row">
          <Toggle on={ignoreGenerated} onChange={(v) => load({ ignoreGenerated: v })} label="Ignore lockfiles & generated files" />
          <span className="dim">Ignore lockfiles &amp; generated files</span>
        </span>
        <Popover align="end" trigger={({ toggle }) => <IconButton icon="questionmark.circle" help="How is this calculated?" onClick={toggle} />}>
          {() => <Help />}
        </Popover>
      </div>
      <div ref={ref} className="fill col" style={{ gap: 0, overflow: "auto", opacity: activity.loading && summary ? 0.55 : 1 }}>
        {activity.error ? (
          <EmptyState icon="exclamationmark.triangle" title="Couldn't read the history" detail={activity.error}>
            <Button onClick={() => load()}>Try again</Button>
          </EmptyState>
        ) : !summary ? (
          <div className="empty">
            <Spinner />
            Reading history…
          </div>
        ) : summary.totalCommits === 0 ? (
          <EmptyState icon="chart.bar" title="No commits in this period" detail="Try a longer range, or include all branches." />
        ) : (
          <Page summary={summary} width={width} />
        )}
      </div>
    </div>
  );
}

function Page({ summary: s, width }: { summary: ActivitySummary; width: number }) {
  const [selected, setSelected] = useState<string | null>(null);
  const [sort, setSort] = useState<{ key: L.LeaderKey; ascending: boolean }>({ key: "score", ascending: false });
  const sorted = L.ranked(s.contributors, sort.key, sort.ascending);
  const current = s.contributors.find((c) => c.id === selected) ?? sorted[0];
  const wide = width >= 900;
  const per = s.unit === "day" ? "day" : "week";
  return (
    <div className="col" style={{ padding: 13, gap: 16, flex: "none" }}>
      <Totals summary={s} perRow={width >= 980 ? 6 : 3} />
      <div style={{ display: "grid", gridTemplateColumns: wide ? "1fr 1fr" : "1fr", gap: 16, alignItems: "start" }}>
        <Box title={`Commits per ${per}`}>
          <div style={{ padding: 13 }}><CommitsChart buckets={s.buckets} /></div>
        </Box>
        <Box title={`Lines changed per ${per}`} trailing={<span className="legend"><span><Swatch color="var(--success)" /> Added</span><span><Swatch color="var(--danger)" /> Removed</span></span>}>
          <div style={{ padding: 13 }}><LinesChart buckets={s.buckets} /></div>
        </Box>
      </div>
      <AgentInvolvement summary={s} wide={wide} />
      <Leaderboard summary={s} sorted={sorted} width={width} sort={sort} onSort={setSort} selected={current?.id} onSelect={setSelected} />
      {current && <Detail summary={s} c={current} rank={s.contributors.findIndex((x) => x.id === current.id) + 1} wide={wide} />}
    </div>
  );
}

function Totals({ summary: s, perRow }: { summary: ActivitySummary; perRow: number }) {
  const count = (...roles: (keyof ActivitySummary["roleCounts"])[]) => roles.reduce((n, r) => n + (s.roleCounts[r] ?? 0), 0);
  const all = count("human", "assisted", "agent", "bot");
  const withAgents = count("assisted", "agent");
  const net = s.totalAdditions - s.totalDeletions;
  const cells: [string, string, string, string][] = [
    ["Contributors", L.grouped(s.contributors.length), "var(--foreground)", `${s.contributors.filter((c) => c.activeDays >= 5).length} active 5+ days`],
    ["Commits", L.grouped(s.totalCommits), "var(--foreground)", `${(s.totalCommits / L.periodDays(s.start, s.end)).toFixed(1)} per day`],
    ["With agents", `${Math.round(L.ratio(withAgents, all) * 100)}%`, "var(--agent)", `${L.grouped(withAgents)} of ${L.grouped(all)} commits`],
    ["Additions", `+${L.grouped(s.totalAdditions)}`, "var(--success)", "lines added"],
    ["Deletions", `−${L.grouped(s.totalDeletions)}`, "var(--danger)", "lines removed"],
    ["Net", L.signed(net), net >= 0 ? "var(--success)" : "var(--danger)", `${L.grouped(s.totalFiles)} file changes`],
  ];
  return (
    <Box>
      <div style={{ display: "grid", gridTemplateColumns: `repeat(${perRow}, minmax(0, 1fr))` }}>
        {cells.map(([label, value, color, detail], i) => (
          <div key={label} className="repo-cell" style={{ borderLeft: i % perRow ? "1px solid var(--border)" : undefined, borderTop: i >= perRow ? "1px solid var(--border)" : undefined }}>
            <span className="caption dim">{label}</span>
            <span className="repo-big" style={{ color }}>{value}</span>
            <span className="micro faint">{detail}</span>
          </div>
        ))}
      </div>
    </Box>
  );
}

/** Who wrote the commits: a stacked bar by author type, and which models were named as co-authors. */
function AgentInvolvement({ summary: s, wide }: { summary: ActivitySummary; wide: boolean }) {
  const total = Math.max(1, Object.values(s.roleCounts).reduce((n, v) => n + (v ?? 0), 0));
  const slices = [
    { label: "Person with an agent", color: "var(--agent)", count: s.roleCounts.assisted ?? 0 },
    { label: "Agent identity", color: tint("var(--agent)", 55), count: s.roleCounts.agent ?? 0 },
    { label: "Person alone", color: "var(--faint)", count: s.roleCounts.human ?? 0 },
    { label: "Bots", color: "var(--warning)", count: s.roleCounts.bot ?? 0 },
  ].filter((x) => x.count > 0);
  const top = s.models.slice(0, 5);
  const most = top[0]?.commits ?? 1;
  return (
    <Box title="Who wrote it">
      <div style={{ display: "grid", gridTemplateColumns: wide ? "1fr 1fr" : "1fr", gap: wide ? 32 : 20, padding: 13 }}>
        <div className="col" style={{ gap: 12 }}>
          <div style={{ display: "flex", gap: 2, height: 14 }}>
            {slices.map((x) => <span key={x.label} style={{ flex: `${x.count} 1 0`, minWidth: 3, borderRadius: 3, background: x.color }} />)}
          </div>
          <div className="col" style={{ gap: 6 }}>
            {slices.map((x) => (
              <div key={x.label} className="row">
                <Swatch color={x.color} />
                <span>{x.label}</span>
                <span className="spacer" />
                <span className="dim nums">{L.grouped(x.count)}</span>
                <span className="faint nums" style={{ width: 38, textAlign: "right" }}>{Math.round((x.count / total) * 100)}%</span>
              </div>
            ))}
          </div>
        </div>
        <div className="col">
          <span className="caption dim" style={{ fontWeight: 600 }}>Models named as co-authors</span>
          {top.length === 0 && <span className="faint">No model names in the commit messages.</span>}
          {top.map((m) => (
            <div key={m.model} className="row" style={{ gap: 10 }}>
              <span className="row" style={{ gap: 6, width: 150, flex: "none" }}>
                <ModelIcon model={m.model} size={13} />
                <span className="truncate" title={m.model}>{m.model}</span>
              </span>
              <span className="fill"><ThinBar share={m.commits / most} color="var(--agent)" /></span>
              <span className="nums dim" style={{ width: 50, textAlign: "right" }}>{L.grouped(m.commits)}</span>
            </div>
          ))}
        </div>
      </div>
    </Box>
  );
}

function Leaderboard({ summary: s, sorted, width, sort, onSort, selected, onSelect }: {
  summary: ActivitySummary; sorted: Contributor[]; width: number; sort: { key: L.LeaderKey; ascending: boolean };
  onSort: (next: { key: L.LeaderKey; ascending: boolean }) => void; selected: string | undefined; onSelect: (id: string) => void;
}) {
  // Columns join as the table has room; below 560 it drops its bars and shows numbers only.
  const table = width - 32;
  const show = { lines: table >= 760, net: table >= 860, active: table >= 940, trend: table >= 1040, compact: table < 560 };
  const commitsWidth = show.compact ? 52 : 130;
  const scoreWidth = show.compact ? 96 : 130;
  const most = Math.max(1, ...s.contributors.map((c) => c.commits));
  const cell = (w: number, right = false) => ({ width: w, flex: "none", textAlign: right ? ("right" as const) : undefined });
  const head = (title: string, key: L.LeaderKey) => (
    <button type="button" className="repo-sort" aria-pressed={sort.key === key} onClick={() => onSort({ key, ascending: sort.key === key ? !sort.ascending : false })}>
      {title}
      {sort.key === key && <Icon name={sort.ascending ? "arrow.up" : "arrow.down"} size={9} bold label={sort.ascending ? "Sorted ascending" : "Sorted descending"} />}
    </button>
  );
  return (
    <Box
      title="Contributors"
      count={s.contributors.length}
      trailing={
        <span className="row">
          <span className="dim">Ranked by</span>
          <Menu
            align="end"
            trigger={({ toggle }) => <Button size="sm" onClick={toggle}>{L.leaderKeys.find((k) => k.value === sort.key)!.title}</Button>}
            items={L.leaderKeys.map((k) => ({ title: k.title, checked: k.value === sort.key, onSelect: () => onSort({ key: k.value, ascending: false }) }))}
          />
        </span>
      }
    >
      <div className="repo-thead">
        <span style={cell(30)}>#</span>
        <span className="fill">Contributor</span>
        <span style={cell(commitsWidth)}>{head("Commits", "commits")}</span>
        {show.lines && <span style={cell(84, true)}>{head("Additions", "additions")}</span>}
        {show.lines && <span style={cell(84, true)}>{head("Deletions", "deletions")}</span>}
        {show.net && <span style={cell(84, true)}>{head("Net", "net")}</span>}
        {show.active && <span style={cell(64, true)}>{head("Active", "active")}</span>}
        <span style={cell(scoreWidth)}>{head(show.compact ? "Score" : "Productivity", "score")}</span>
        {show.trend && <span style={cell(100)}>Trend</span>}
      </div>
      {sorted.map((c, i) => {
        const net = c.additions - c.deletions;
        return (
          <div key={c.id} className="repo-tr nums" role="button" tabIndex={0} aria-pressed={c.id === selected} style={{ height: 52, cursor: "pointer", background: c.id === selected ? tint("var(--accent)", 8) : undefined }} onClick={() => onSelect(c.id)} onKeyDown={(e) => e.key === "Enter" && onSelect(c.id)}>
            <span style={cell(30)}><Rank rank={i + 1} /></span>
            <span className="row fill" style={{ gap: 10 }}>
              <Avatar login={c.name} email={c.email} size={28} />
              <span className="col fill" style={{ gap: 2 }}>
                <span className="headline truncate">{c.name}</span>
                <span className="row micro truncate" style={{ gap: 6 }}>
                  <span className="faint">last commit {L.agoWords(c.last)}</span>
                  {c.agentCommits > 0 && <span style={{ color: "var(--agent)" }}>{Math.round(L.ratio(c.agentCommits, c.commits) * 100)}% with agents</span>}
                </span>
              </span>
            </span>
            <span className="row" style={cell(commitsWidth)}>
              {!show.compact && <ThinBar share={c.commits / most} width={56} />}
              {L.grouped(c.commits)}
            </span>
            {show.lines && <span className={c.additions ? "good" : "faint"} style={cell(84, true)}>{L.counted(c.additions, "+")}</span>}
            {show.lines && <span className={c.deletions ? "bad" : "faint"} style={cell(84, true)}>{L.counted(c.deletions, "−")}</span>}
            {show.net && <span className={net >= 0 ? "good" : "bad"} style={cell(84, true)}>{L.signed(net)}</span>}
            {show.active && <span className="dim" style={cell(64, true)}>{c.activeDays}</span>}
            <span className="row" style={cell(scoreWidth)}>
              <ThinBar share={c.score / 100} color="var(--muted)" width={show.compact ? 44 : 64} />
              <span style={{ fontWeight: 600 }}>{Math.round(c.score)}</span>
            </span>
            {show.trend && <Sparkline buckets={L.contributorSeries(s.buckets, c)} />}
          </div>
        );
      })}
    </Box>
  );
}

function Rank({ rank }: { rank: number }) {
  const medal = ["var(--warning)", "var(--muted)", "var(--lane-6)"][rank - 1];
  return (
    <span className="caption nums" style={{ width: 22, height: 22, display: "grid", placeItems: "center", borderRadius: "50%", fontWeight: 700, color: medal ?? "var(--muted)", border: medal ? `1.5px solid ${medal}` : undefined }}>
      {rank}
    </span>
  );
}

function Detail({ summary: s, c, rank, wide }: { summary: ActivitySummary; c: Contributor; rank: number; wide: boolean }) {
  const series = L.contributorSeries(s.buckets, c);
  const per = s.unit === "day" ? "day" : "week";
  const stats: [string, string, string?][] = [
    ["Commits", L.grouped(c.commits)],
    ["Additions", `+${L.grouped(c.additions)}`, "var(--success)"],
    ["Deletions", `−${L.grouped(c.deletions)}`, "var(--danger)"],
    ["Files changed", L.grouped(c.files)],
    ["Active days", String(c.activeDays)],
    ["Commits per active day", L.ratio(c.commits, c.activeDays).toFixed(1)],
    ["Lines per commit", String(Math.round(L.ratio(c.additions + c.deletions, c.commits)))],
    ["Share of team commits", `${(L.ratio(c.commits, s.totalCommits) * 100).toFixed(1)}%`],
  ];
  const chart = (title: string, body: ReactNode) => (
    <div className="col" style={{ minWidth: 0 }}>
      <span className="caption dim" style={{ fontWeight: 600 }}>{title}</span>
      {body}
    </div>
  );
  return (
    <Box>
      <div className="col" style={{ padding: 13, gap: 16 }}>
        <div className="row wrap" style={{ gap: 12 }}>
          <Avatar login={c.name} email={c.email} size={40} />
          <div className="col" style={{ gap: 2 }}>
            <span style={{ fontSize: "calc(18px * var(--ts))", fontWeight: 600 }}>{c.name}</span>
            <span className="caption dim selectable">{c.email}</span>
          </div>
          <Pill>Rank {rank} of {s.contributors.length}</Pill>
          <span className="spacer" />
          <span className="caption dim">{L.monthDay(c.first)} – {L.monthDay(c.last)}</span>
        </div>
        <div style={{ display: "grid", gridTemplateColumns: `repeat(${wide ? 4 : 2}, minmax(0, 1fr))`, gap: "14px 12px" }}>
          {stats.map(([label, value, color]) => (
            <div key={label} className="col" style={{ gap: 2 }}>
              <span className="micro dim truncate">{label}</span>
              <span className="nums" style={{ fontSize: "calc(18px * var(--ts))", fontWeight: 600, color }}>{value}</span>
            </div>
          ))}
        </div>
        <div style={{ display: "grid", gridTemplateColumns: wide ? "repeat(3, minmax(0, 1fr))" : "1fr", gap: 16 }}>
          {chart(`Commits per ${per}`, <CommitsChart buckets={series} height={130} />)}
          {chart(`Lines changed per ${per}`, <LinesChart buckets={series} height={130} />)}
          {chart("By weekday", <WeekdayChart counts={L.weekdayCommits(c)} />)}
        </div>
      </div>
    </Box>
  );
}

function Help() {
  return (
    <div className="col" style={{ width: 340, padding: 13, gap: 10 }}>
      <h3 className="headline">How this is calculated</h3>
      <p><b>Productivity</b> is a 0–100 score that compares people in the period you picked. The most active person is the benchmark.</p>
      <ul style={{ margin: 0, paddingLeft: 18 }}>
        <li>40% commits</li>
        <li>40% lines changed, on a log scale so one huge change can't dominate</li>
        <li>20% days with at least one commit</li>
      </ul>
      <p className="dim">It measures activity, not impact. It can't see code review, design, mentoring or how good a change is, so use it to start conversations, not to grade people.</p>
      <div className="hline" />
      <p className="dim">Merge commits aren't counted. People who commit under several emails are combined by name. With the switch on, lockfiles, minified files, snapshots, protobuf output and vendor, dist and node_modules folders are left out of line counts.</p>
    </div>
  );
}
