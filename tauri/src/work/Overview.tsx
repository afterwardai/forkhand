// The home page. One sentence says where things stand; then what needs you, the runs by agent, the agent slots with what each is
// doing, and what was cleared this week. `MissionControlView.swift`.

import { useEffect, useState } from "react";
import * as api from "../lib/api";
import { ago, dollars, prNumber, tint } from "../lib/format";
import { useAsync, useRun } from "../lib/hooks";
import { catalog, useSlice } from "../lib/store";
import type { InboxItem, JobKind, PRRisk, RunSummary, TaskView } from "../lib/types";
import { go, openPr, openRun, pullRequest, run, setUi, showInRuns } from "../lib/ui";
import { AgentAvatar, Button, Icon, LaunchHoldBanner, ModelLabel, Spinner, TagChip } from "../components";
import { ClearedCard, MiniSpark, RecentActionsPanel, RecentRunsPanel, RunsByAgentChart, StatTile, TickGauge } from "./OverviewParts";
import { Clock, PrText, useAgents } from "./shared";
import { failureText, providerReady, stepLine } from "./util";

type NextJob = { kind: JobKind; pr: number; title: string; why: string };

/** The latest run of a job on a pull request, if it is under way or finished in the last day. */
function recentRun(runs: RunSummary[], kind: JobKind, pr: number): RunSummary | undefined {
  const r = runs.find((x) => x.kind === kind && x.prNumber === pr);
  if (!r) return undefined;
  const live = r.status === "running" || r.status === "queued";
  return live || Date.now() - Date.parse(r.finishedAt ?? r.startedAt) < 86_400_000 ? r : undefined;
}

const isGroupedConflict = (i: InboxItem) => i.kind === "conflicts" && i.pr !== null;

/** Conflicts no agent is on yet. */
const unclaimed = (runs: RunSummary[], items: InboxItem[]) =>
  items.filter((i) => {
    if (!i.pr) return false;
    const status = recentRun(runs, "resolveConflicts", i.pr.number)?.status;
    return status !== "running" && status !== "queued";
  });

const previewStart = (kind: JobKind, items: InboxItem[]) => setUi({ startPreview: { kind, prs: items.flatMap((i) => (i.pr ? [i.pr.number] : [])) } });

export function Overview() {
  const runsSlice = useSlice("runs");
  const inbox = useSlice("inbox");
  const factory = useSlice("factory");
  const repo = useSlice("repo").repo;
  useEffect(() => {
    if (repo) void run(api.loadInbox());
  }, [repo?.path]);

  const runs = runsSlice.runs;
  const running = runs.filter((r) => r.status === "running" && !r.external).sort((a, b) => a.startedAt.localeCompare(b.startedAt));
  const plans = runs.filter((r) => r.status === "awaitingApproval");
  const needs = inbox.needsYou;
  const questions = factory.tasks.filter((t) => t.state === "blocked" && t.hold === "needs_input");
  const total = needs.length + plans.length + questions.length;
  const slots = Math.max(factory.config.slots, 1);

  return (
    <div className="work-scroll">
      <div className="work-column">
        <LaunchHoldBanner />
        <Headline total={total} running={running.length} slots={slots} />
        <Tiles total={total} asks={questions.length + plans.length} />
        <div className="work-pair sided">
          <RunsByAgentChart />
          <WaitingPanel questions={questions} plans={plans} items={needs} free={Math.max(slots - running.length, 0)} />
        </div>
        <div className="work-pair">
          <SlotsPanel running={running} slots={slots} />
          <ClearedCard />
        </div>
        <div className="work-pair">
          <RecentRunsPanel />
          <RecentActionsPanel />
        </div>
      </div>
    </div>
  );
}

function Headline({ total, running, slots }: { total: number; running: number; slots: number }) {
  const runs = useSlice("runs");
  const cap = useSlice("factory").config.dailyUSD;
  const queued = runs.queued.length;
  const second =
    running === 0
      ? total === 0 ? (slots === 1 ? "The slot is free." : `All ${slots} slots are free.`) : "No agent is working."
      : (running === 1 ? "1 agent is working." : `${running} agents are working.`) + (queued > 0 ? ` ${queued} waiting for a slot.` : "");
  const last = runs.runs.reduce<string | null>((m, r) => (r.finishedAt && (!m || r.finishedAt > m) ? r.finishedAt : m), null);
  const since = last ? ago(last) : null;
  const sub =
    `${dollars(runs.spentToday)} spent today of ${dollars(cap)}.` +
    (running === 0 ? (since ? ` The last run finished ${since === "now" ? "just now" : `${since} ago`}.` : " Nothing has run yet.") : "");
  return (
    <div className="col">
      <h1 className="work-big" style={{ maxWidth: 640 }}>
        {total === 0 ? "Nothing needs you." : (
          <><span className="agent">{total === 1 ? "1 thing" : `${total} things`}</span>{total === 1 ? " needs you." : " need you."}</>
        )}
        <br />
        {second}
      </h1>
      <span className={runs.spentToday >= cap ? "bad" : "dim"}>{sub}</span>
    </div>
  );
}

function Tiles({ total, asks }: { total: number; asks: number }) {
  const runs = useSlice("runs");
  const cap = useSlice("factory").config.dailyUSD;
  const prs = useSlice("prs").pullRequests;
  const trends = useAsync(api.runTrends, [runs.runs]).data;
  const runs90 = useAsync(() => api.runTally(90, "agent"), [runs.runs]).data?.total ?? 0;
  const spent = runs.spentToday;
  const filled = cap > 0 ? Math.min(40, Math.floor(spent / (cap / 40))) : 0;
  const conflicting = prs.filter((p) => p.mergeable === "conflicting");
  const rest = prs.filter((p) => p.mergeable !== "conflicting");
  const failing = prs.filter((p) => p.checks === "failing").length;
  const drafts = prs.filter((p) => p.isDraft).length;
  const ticks = [
    ...conflicting.map(() => "var(--danger)"),
    ...rest.filter((p) => p.checks === "failing").map(() => "var(--warning)"),
    ...rest.filter((p) => p.checks !== "failing" && p.isDraft).map(() => tint("var(--faint)", 70)),
    ...rest.filter((p) => p.checks !== "failing" && !p.isDraft).map(() => "var(--success)"),
  ].slice(0, 48);
  const review = total - asks;
  const percent = trends?.percent ?? null;
  const prCaption = [conflicting.length > 0 && `${conflicting.length} conflict`, failing > 0 && `${failing} failing`, drafts > 0 && `${drafts} draft`].filter(Boolean).join(", ");
  return (
    <div className="work-tiles">
      <StatTile
        title="Needs you" value={String(total)} footer="Open Decide" onClick={() => go("decide")}
        caption={total === 0 ? "Nothing is waiting" : asks === 0 ? `${review} to review` : review === 0 ? `${asks} to answer` : `${asks} to answer, ${review} to review`}
      >
        <TickGauge colors={[...Array<string>(asks).fill("var(--agent)"), ...Array<string>(Math.max(review, 0)).fill("var(--danger)")]} />
      </StatTile>
      <StatTile title="Spent today" value={dollars(spent)} tag={<TagChip>of {dollars(cap)}</TagChip>} caption={`One tick is ${dollars(cap / 40)}`} footer="See today's runs" onClick={() => go("jobs")}>
        <TickGauge
          colors={Array.from({ length: 40 }, (_, i) => (i < filled ? (spent >= cap ? "var(--danger)" : "var(--agent)") : tint("var(--faint)", 38)))}
          maxTick={8}
          pointer={{ at: cap > 0 ? spent / cap : 0, label: dollars(spent) }}
          axis={["$0", dollars(cap)]}
        />
      </StatTile>
      <StatTile
        title="Runs, 90 days" value={runs90.toLocaleString()}
        tag={percent === null ? undefined : <TagChip tone={percent >= 0 ? "good" : "warn"}>{percent >= 0 ? "↑" : "↓"} {Math.abs(percent)}%</TagChip>}
        caption={percent === null ? "by week, all agents" : "against the 30 days before"} footer="See all runs" onClick={() => go("jobs")}
      >
        <MiniSpark values={trends?.weekly ?? []} />
      </StatTile>
      <StatTile
        title="Open pull requests" value={prs.length.toLocaleString()} tag={conflicting.length > 0 ? <TagChip tone="warn">↑ {conflicting.length}</TagChip> : undefined}
        caption={prCaption || "all clear"} footer="Open Pipeline" onClick={() => go("pipeline")}
      >
        <TickGauge colors={ticks} maxTick={5} />
      </StatTile>
    </div>
  );
}

// ---- waiting on you

function WaitingPanel({ questions, plans, items, free }: { questions: TaskView[]; plans: RunSummary[]; items: InboxItem[]; free: number }) {
  const { find } = useAgents();
  const total = questions.length + plans.length + items.length;
  const conflicts = items.filter(isGroupedConflict);
  const rest = conflicts.length >= 3 ? items.filter((i) => !isGroupedConflict(i)) : items;
  return (
    <div className="work-box" style={{ gap: 10 }}>
      <div className="work-head">
        <span style={{ fontSize: "calc(14px * var(--ts))" }}>Waiting on you</span>
        <span className="caption faint nums">{total}</span>
      </div>
      {total === 0 && <p className="faint" style={{ padding: "10px 0" }}>Nothing is waiting for you. Agents carry on by themselves.</p>}
      <div>
        {questions.map((t) => (
          <WaitRow key={t.id} agent={t.assignee} icon={find(t.agent)?.icon} title={t.title} sub={`An agent asks, ${find(t.agent)?.name ?? "an agent"}`}>
            <Button variant="outline" size="sm" onClick={() => { setUi({ decideFocus: `task:${t.id}` }); go("decide"); }}>Answer</Button>
          </WaitRow>
        ))}
        {plans.map((r) => (
          <WaitRow key={r.id} icon="list.bullet.clipboard" title={r.title.replace("Implement · ", "")} sub="Approve the plan">
            <Button variant="outline" size="sm" onClick={() => showInRuns(r.id)}>Read</Button>
          </WaitRow>
        ))}
        {conflicts.length >= 3 && <ConflictGroup all={conflicts} free={free} />}
        {rest.slice(0, 5).map((i) => <ItemRow key={i.id} item={i} />)}
      </div>
      {rest.length > 5 && <button type="button" className="work-link" onClick={() => go("inbox")}>{rest.length - 5} more in Review</button>}
      <span className="spacer" />
      <div><Button variant="outline" size="sm" onClick={() => go("decide")}>Open Decide</Button></div>
    </div>
  );
}

/** One compact row: who, what, and the one thing to do about it. */
function WaitRow({ agent, icon, title, sub, pr, indent, children }: {
  agent?: string | null; icon?: string; title: string; sub: string; pr?: number; indent?: boolean; children: React.ReactNode;
}) {
  return (
    <div className="work-waitrow" style={{ paddingLeft: indent ? 36 : 0 }}>
      {!indent && <AgentAvatar id={agent} icon={icon} size={26} />}
      <div className="fill">
        <PrText pr={pr} className="work-clamp2 strong">{title}</PrText>
        <div className="caption faint truncate">{sub}</div>
      </div>
      {children}
    </div>
  );
}

/** Merge conflicts, when there are several: one row with one button, not the same row repeated. */
function ConflictGroup({ all, free }: { all: InboxItem[]; free: number }) {
  const runs = useSlice("runs").runs;
  const ready = providerReady(useSlice("settings"));
  const [open, setOpen] = useState(true);
  const todo = unclaimed(runs, all);
  const k = Math.min(Math.max(free, 1), todo.length, 4);
  return (
    <>
      <div className="work-waitrow">
        <AgentAvatar id="ci-fixer" icon="wrench.and.screwdriver" size={26} />
        <div className="fill">
          <div className="strong">{all.length} merge conflicts</div>
          <div className="caption faint work-clamp2">{todo.length === 0 ? "An agent is on each of them." : `CI Fixer can take ${k} now, one in each free slot`}</div>
        </div>
        {todo.length > 0 && (
          <Button variant="agent" size="sm" disabled={!ready} title={ready ? "Shows what the agents will do and cost, then starts them" : "Add an API key in Settings first"} onClick={() => previewStart("resolveConflicts", todo.slice(0, k))}>
            Fix {k} now
          </Button>
        )}
        <button type="button" className="icon-button" aria-label={open ? "Hide the conflicts" : "Show the conflicts"} aria-expanded={open} onClick={() => setOpen(!open)}>
          <Icon name="chevron.right" size={12} bold style={{ rotate: open ? "90deg" : undefined }} />
        </button>
      </div>
      {open && all.slice(0, 6).map((i) => <ItemRow key={i.id} item={i} indent />)}
      {open && all.length > 6 && (
        <button type="button" className="work-link" style={{ display: "block", padding: "6px 0 6px 36px" }} onClick={() => go("inbox")}>{all.length - 6} more in Review</button>
      )}
    </>
  );
}

function tag(item: InboxItem, risk: PRRisk | undefined): string {
  if (item.kind === "ciFailing") return "CI failed";
  if (item.kind === "conflicts") return "Conflicts";
  if (risk?.tier === "high") return "High risk";
  return item.kind === "changesRequested" ? "Sent back" : "Review";
}

function ItemRow({ item, indent }: { item: InboxItem; indent?: boolean }) {
  const runs = useSlice("runs").runs;
  const risks = useSlice("prs").risks;
  const ready = providerReady(useSlice("settings"));
  const pr = item.pr?.number;
  // What an agent can fix is started from here, and the row then shows how that run is going. You stay on this page.
  const fix: JobKind | null = pr === undefined ? null : item.kind === "ciFailing" ? "fixCI" : item.kind === "conflicts" ? "resolveConflicts" : null;
  const started = fix && pr !== undefined ? recentRun(runs, fix, pr) : undefined;
  const perform = (e?: React.MouseEvent) => {
    if (fix) previewStart(fix, [item]);
    else if (pr !== undefined) openPr(pr, { event: e });
    else go("inbox");
  };
  return (
    <WaitRow
      agent={fix ? "ci-fixer" : null}
      icon={fix ? "wrench.and.screwdriver" : "arrow.triangle.pull"}
      title={item.title}
      sub={tag(item, pr === undefined ? undefined : risks[pr]) + (pr === undefined ? "" : ` · ${prNumber(pr)}`)}
      pr={pr}
      indent={indent}
    >
      {started ? <RunStatus run={started} again={perform} /> : (
        <Button
          variant={fix ? "agent" : "outline"}
          size="sm"
          disabled={!!fix && !ready}
          title={fix ? (ready ? "Starts an agent on it. You stay on this page." : "Add an API key in Settings first") : undefined}
          onClick={perform}
        >
          {fix ? "Fix" : "Open"}
        </Button>
      )}
    </WaitRow>
  );
}

/** How the run started from a row is going, in the place where its button was. */
function RunStatus({ run: r, again }: { run: RunSummary; again: () => void }) {
  const word = "row caption nowrap";
  switch (r.status) {
    case "running":
      return (
        <>
          <button type="button" className={`${word} agent`} style={{ gap: 6, fontWeight: 500 }} title="An agent is on it. Click to watch." onClick={(e) => openRun(r.id, { event: e })}>
            <Spinner /> Working <Clock from={r.startedAt} />
          </button>
          <Button variant="outline" size="xs" onClick={() => void run(api.stopRun(r.id))}>Stop</Button>
        </>
      );
    case "queued":
      return (
        <>
          <span className={`${word} dim`} title="Starts when an agent slot is free">Queued</span>
          <Button variant="outline" size="xs" onClick={() => void run(api.cancelQueued(r.id))}>Cancel</Button>
        </>
      );
    case "done":
    case "awaitingApproval":
      return (
        <>
          <span className={`${word} good`} style={{ gap: 4 }}><Icon name="checkmark" size={12} /> Done</span>
          <Button variant="outline" size="sm" onClick={(e) => openRun(r.id, { event: e })}>View result</Button>
        </>
      );
    case "failed":
      return (
        <>
          <span className={`${word} bad`} style={{ gap: 4 }} title={failureText(r)}><Icon name="xmark" size={12} /> Failed</span>
          <Button variant="agent" size="sm" onClick={again}>Try again</Button>
        </>
      );
  }
}

// ---- slots

function SlotsPanel({ running, slots }: { running: RunSummary[]; slots: number }) {
  const runsSlice = useSlice("runs");
  const inbox = useSlice("inbox");
  const prs = useSlice("prs");
  const ready = providerReady(useSlice("settings"));
  const shown = running.slice(0, slots);
  const free = slots - shown.length;
  const ideas = useAsync(async () => (free > 0 ? api.nextJobs(free, 24) : []), [free, runsSlice.runs, prs.pullRequests, prs.feedbackSummaries, inbox.githubUser]).data?.slice(0, free) ?? [];
  const todo = unclaimed(runsSlice.runs, inbox.items.filter(isGroupedConflict));
  const k = Math.min(free, todo.length);
  const queued = runsSlice.queued.length;
  return (
    <div className="work-box">
      <div className="work-head">
        <span style={{ fontSize: "calc(14px * var(--ts))" }}>Agent slots</span>
        <span className="caption faint">{shown.length} of {slots} in use</span>
        <span className="spacer" />
        {k > 0 && (
          <Button variant="agent" size="sm" disabled={!ready} title="Shows what the agents will do and cost, then starts one on each conflict" onClick={() => previewStart("resolveConflicts", todo.slice(0, k))}>
            Start all {k}
          </Button>
        )}
      </div>
      <div className="work-bays">
        {Array.from({ length: slots }, (_, i) =>
          i < shown.length
            ? <BusyBay key={shown[i]!.id} n={i + 1} run={shown[i]!} />
            : <FreeBay key={`free-${i}`} n={i + 1} idea={ideas[i - shown.length]} explain={i - shown.length === ideas.length} />,
        )}
      </div>
      {queued > 0 && <span className="caption faint">{queued} waiting for a slot</span>}
    </div>
  );
}

function BusyBay({ n, run: r }: { n: number; run: RunSummary }) {
  const page = useRun(r.id);
  const settings = useSlice("settings");
  const repo = useSlice("repo").repo;
  const step = page?.run.events.findLast((e) => e.kind !== "toolResult") ?? r.lastEvent;
  const pr = r.pr ?? (r.prNumber === undefined ? undefined : pullRequest(r.prNumber));
  const label = r.custom?.templateID === "chat" ? "Chat" : (r.custom?.name ?? catalog().jobKinds.find((k) => k.id === r.kind)?.title ?? r.title);
  return (
    <div className="work-bay busy" role="button" tabIndex={0} title="Open this run" onClick={() => showInRuns(r.id)} onKeyDown={(e) => e.key === "Enter" && showInRuns(r.id)}>
      <div className="row mono"><span className="faint">Slot {n}</span><span className="spacer" /><Clock from={r.startedAt} className="agent" /></div>
      <span className="truncate" style={{ fontWeight: 600 }}>{label}</span>
      <PrText pr={pr?.number} className="caption dim truncate">{pr ? `${prNumber(pr.number)} ${pr.title}` : (r.task ?? repo?.displayName ?? "")}</PrText>
      <span className="mono agent truncate">{stepLine(step)}</span>
      <span className="spacer" />
      <div className="row">
        <span className="dim fill truncate"><ModelLabel model={r.agent?.model ?? r.model ?? settings.defaultAgent.model} /></span>
        <Button variant="outline" size="xs" onClick={(e) => { e.stopPropagation(); void run(api.stopRun(r.id)); }}>Stop</Button>
      </div>
    </div>
  );
}

/** `explain` is set on the first slot with no suggestion, so the reason is said once and not in every empty slot. */
function FreeBay({ n, idea, explain }: { n: number; idea: NextJob | undefined; explain: boolean }) {
  const ready = providerReady(useSlice("settings"));
  const title = idea && catalog().jobKinds.find((k) => k.id === idea.kind)?.title;
  return (
    <div className="work-bay free dot-grid">
      <div className="row mono faint"><span>Slot {n}</span><span className="spacer" /><span>free</span></div>
      {idea ? (
        <>
          <span className="strong dim truncate">{idea.title}</span>
          <PrText pr={idea.pr} className="caption faint truncate">{pullRequest(idea.pr)?.title ?? ""}</PrText>
          <span className="caption dim truncate">{idea.why}</span>
          <span className="spacer" />
          <div className="row" style={{ justifyContent: "flex-end" }}>
            <Button variant="outline" size="xs" disabled={!ready} title={ready ? `Start ${title} in this slot` : "Add an API key in Settings first"} onClick={() => void run(api.runJob({ kind: idea.kind, prNumber: idea.pr }))}>
              Start
            </Button>
          </div>
        </>
      ) : explain && (
        <>
          <span className="strong faint">Nothing to suggest</span>
          <span className="caption faint">Your pull requests have no red checks, open comments or reviews waiting.</span>
        </>
      )}
    </div>
  );
}
