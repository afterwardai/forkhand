// All open work on one board. A card is a pull request, with the agent tasks on it shown on the card, or a task that has no pull
// request yet. What waits for you is listed first; below it, each card sits in the lane that says what the work waits for.
// `PipelineView.swift`.

import { useEffect, useState } from "react";
import * as api from "../lib/api";
import type { WorkItem } from "../lib/api";
import { lane as laneColor, plural, prNumber } from "../lib/format";
import { useAsync } from "../lib/hooks";
import { useSetting } from "../lib/settings";
import { catalog, useSlice } from "../lib/store";
import type { PullRequest, TaskView, WorkLane, WorkScope } from "../lib/types";
import { go, openPr, run, setUi, useUi } from "../lib/ui";
import { Button, Chip, Counter, Icon, LaneCard, Lines, Menu, PostedIcons, SegmentedTabs, type Tone } from "../components";
import { FeedbackBadges } from "../review";
import { BoardShareButton } from "./Board";
import { GoalRoom } from "./GoalRoom";
import { GoalsBar } from "./Goals";
import { PrText } from "./shared";
import { GoalTag, TaskCard } from "./TaskCard";
import { TaskComposer } from "./TaskComposer";
import { useJobTitle } from "./taskParts";
import { TaskSheet } from "./TaskSheet";
import { isOpenTask, type Lane } from "./util";
import "./work.css";

const lanes: { id: WorkLane; title: string; hint: string; icon: string; empty: string }[] = [
  { id: "building", title: "In progress", hint: "Being written", icon: "hammer", empty: "Nothing is being written. Add a task and an agent takes it." },
  { id: "checks", title: "Checks", hint: "Waiting on CI or a conflict", icon: "checkmark.shield", empty: "No pull request is waiting on CI." },
  { id: "review", title: "In review", hint: "Waiting on a reviewer", icon: "eye", empty: "Nothing is waiting for a review." },
  { id: "ready", title: "Ready to merge", hint: "Approved and green", icon: "shippingbox", empty: "Nothing is approved and green yet." },
];

export function Pipeline() {
  const factory = useSlice("factory");
  const prs = useSlice("prs");
  const fleet = useSlice("fleet");
  const me = useSlice("inbox").githubUser;
  const repo = useSlice("repo").repo;
  const [saved, setScope] = useSetting("pipelineScope", "mine");
  const scope: WorkScope = me === null || saved === "team" ? "team" : "mine";
  const focusedId = useUi((s) => s.focusedGoalId);
  const openTask = useUi((s) => s.openTaskId);
  const [composing, setComposing] = useState(false);
  const [unfolded, setUnfolded] = useState<string[]>([]);

  useEffect(() => {
    if (repo) void run(api.loadFleet());
  }, [repo?.path]);
  const focus = factory.goals.find((g) => g.id === focusedId);
  const board = useAsync(() => api.workBoard(scope, focus?.id ?? null), [scope, repo?.path, prs.pullRequests, prs.risks, factory.tasks, me, focus]).data;
  const working = focus ? [] : fleet.entries.filter((e) => e.status === "running" && !e.isMain);

  const columns = (
    <div className="work-board">
      {lanes.map((l) => {
        const groups: Lane[] = board?.lanes[l.id] ?? [];
        const extra = l.id === "building" ? working : [];
        const count = groups.reduce((n, g) => n + g.items.length, 0) + extra.length;
        return (
          <section key={l.id} className="work-lane" style={{ minWidth: 300, padding: 8, borderLeft: "1px solid var(--border-muted)" }} aria-label={l.title}>
            <div className="row" style={{ gap: 7, padding: "0 6px", height: 25, flex: "none" }}>
              <Icon name={l.icon} size={13} className="dim" />
              <span className="headline nowrap">{l.title}</span>
              <Counter n={count} />
              <span className="spacer" />
              <span className="caption faint truncate">{l.hint}</span>
            </div>
            <div className="work-lane-list">
              {extra.map((w) => (
                <LaneCard key={w.path} edge="var(--agent)">
                  <div className="col" style={{ gap: 6 }}>
                    <div><Chip tone="agent" dot>Agent working</Chip></div>
                    <span className="strong truncate">{w.name}</span>
                    <span className="caption dim work-clamp2">{w.lastSubject || "Working"}</span>
                  </div>
                </LaneCard>
              ))}
              {groups.map((g) => {
                const key = `${l.id}:${g.id}`;
                const folded = g.folded && !unfolded.includes(key);
                return (
                  <div key={g.id} className="col">
                    {g.title && (
                      <button type="button" className="row caption" style={{ gap: 6, padding: "4px 6px 0" }} disabled={!g.folded} aria-expanded={!folded} onClick={() => setUnfolded((u) => (u.includes(key) ? u.filter((x) => x !== key) : [...u, key]))}>
                        {g.folded && <Icon name={folded ? "chevron.right" : "chevron.down"} size={10} bold className="faint" />}
                        <span className="dim" style={{ fontWeight: 600 }}>{g.title}</span>
                        <span className="faint nums">{g.items.length}</span>
                      </button>
                    )}
                    {!folded && g.items.map((item) =>
                      item.pr ? <PrCard key={item.id} item={item} pr={item.pr} lane={l.id} />
                      : item.tasks[0] && <TaskCard key={item.id} taskId={item.tasks[0].id} />,
                    )}
                  </div>
                );
              })}
              {board && groups.length === 0 && extra.length === 0 && <span className="caption faint" style={{ padding: "2px 6px 0" }}>{l.empty}</span>}
            </div>
          </section>
        );
      })}
    </div>
  );

  return (
    <div className="col" style={{ height: "100%", gap: 0, minHeight: 0 }}>
      <header className="row" style={{ flex: "none", gap: 12, padding: "20px 24px 14px" }}>
        <h1 className="title">Pipeline</h1>
        {me !== null && (
          <SegmentedTabs
            label="Whose work"
            value={scope}
            onChange={setScope}
            items={[{ value: "mine", title: `Mine · ${board?.mineCount ?? 0}` }, { value: "team", title: `Everyone · ${board?.teamCount ?? 0}` }]}
          />
        )}
        <span className="dim fill truncate">{scope === "mine" ? "Your pull requests, the ones you review, and everything you asked agents to do." : "Every open pull request and task in this repository."}</span>
        <BoardShareButton />
        <TasksMenu tasks={factory.tasks} />
        <Button variant="default" size="sm" icon="plus" onClick={() => setComposing(true)}>New task</Button>
      </header>
      <GoalsBar />
      {!focus && board && board.needsYou.length > 0 && <NeedsYou items={board.needsYou} />}
      {focus ? <GoalRoom key={focus.id} goal={focus} board={columns} /> : columns}
      {composing && <TaskComposer onClose={() => setComposing(false)} />}
      {openTask && <TaskSheet key={openTask} taskId={openTask} onClose={() => setUi({ openTaskId: null })} />}
    </div>
  );
}

/** Every task, open first, to reach one that is no longer on a card. */
function TasksMenu({ tasks }: { tasks: TaskView[] }) {
  const list = tasks
    .filter((t) => t.job !== "follow-up")
    .sort((a, b) => Number(!isOpenTask(a)) - Number(!isOpenTask(b)) || b.createdAt.localeCompare(a.createdAt));
  const column = (t: TaskView) => catalog().columns.find((c) => c.id === t.column)?.title ?? t.column;
  return (
    <Menu
      align="end"
      items={list.length === 0 ? [{ heading: "No tasks yet" }] : list.slice(0, 25).map((t) => ({ title: `${column(t)}: ${t.title}`, onSelect: () => setUi({ openTaskId: t.id }) }))}
      trigger={({ toggle }) => (
        <Button variant="ghost" size="sm" icon="checklist" title="Every task, newest first" onClick={toggle}>
          Tasks {list.filter(isOpenTask).length} <Icon name="chevron.down" size={10} />
        </Button>
      )}
    />
  );
}

const tone = (kind: NonNullable<WorkItem["attention"]>["kind"]): Tone =>
  kind === "question" || kind === "approval" ? "warn" : kind === "reviewRequested" ? "accent" : "bad";

function openItem(item: WorkItem, event: React.MouseEvent) {
  const a = item.attention;
  if (a?.kind === "question") {
    setUi({ decideFocus: `task:${a.task}` });
    go("decide");
  } else if (a?.kind === "approval") setUi({ openTaskId: a.task });
  else if (item.pr) openPr(item.pr.number, { event });
  else if (item.tasks[0]) setUi({ openTaskId: item.tasks[0].id });
}

function NeedsYou({ items }: { items: WorkItem[] }) {
  const [all, setAll] = useState(false);
  return (
    <div style={{ flex: "none", margin: "0 24px 14px", background: "var(--card)", borderRadius: "var(--radius-lg)", borderLeft: "2px solid var(--warning)", maxHeight: "45%", overflow: "auto" }}>
      <div className="row" style={{ padding: "7px 14px" }}>
        <Icon name="hand.raised.fill" size={13} className="warn" />
        <span className="headline">Needs you</span>
        <Counter n={items.length} />
        <span className="spacer" />
        {items.length > 4 && <button type="button" className="work-link" onClick={() => setAll(!all)}>{all ? "Show fewer" : `Show all ${items.length}`}</button>}
      </div>
      {(all ? items : items.slice(0, 4)).map((item) => {
        const a = item.attention;
        return (
          <button key={item.id} type="button" className="row action-row" style={{ width: "100%", gap: 10, height: 32, padding: "0 14px", borderTop: "1px solid var(--border-muted)", borderRadius: 0 }} onClick={(e) => openItem(item, e)}>
            {a && <Chip tone={tone(a.kind)} dot>{a.label}</Chip>}
            {item.pr && <span className="mono nums faint">{prNumber(item.pr.number)}</span>}
            <PrText pr={item.pr?.number} className="strong truncate">{item.pr?.title ?? item.tasks[0]?.title ?? ""}</PrText>
            <span className="caption dim truncate">{a?.detail ?? ""}</span>
            <span className="spacer" />
            <span className="caption info nowrap">{a?.kind === "question" ? "Answer" : a?.kind === "approval" ? "Review the plan" : a?.kind === "reviewRequested" ? "Review" : "Open"}</span>
            <Icon name="chevron.right" size={10} bold className="faint" />
          </button>
        );
      })}
    </div>
  );
}

function PrCard({ item, pr, lane }: { item: WorkItem; pr: PullRequest; lane: WorkLane }) {
  const prs = useSlice("prs");
  const me = useSlice("inbox").githubUser;
  const tasks = useSlice("factory").tasks;
  const jobTitle = useJobTitle();
  const tier = prs.risks[pr.number]?.tier;
  const clashes = prs.conflicts.filter((c) => (c.a === pr.number || c.b === pr.number) && c.files.some((f) => !f.generated) && !c.verifiedClean).length;
  const stack = prs.stacks.filter((s) => s.entries.length > 1).findIndex((s) => s.entries.some((e) => e.pr.number === pr.number));
  const goalTask = item.tasks.find((t) => t.goalID);
  const reviewing = me !== null && pr.reviewers.some((r) => r.toLowerCase() === me.toLowerCase());
  return (
    <LaneCard
      edge={item.attention ? "var(--warning)" : stack >= 0 ? laneColor(stack) : "var(--border)"}
      style={{ cursor: "pointer" }}
      role="button"
      tabIndex={0}
      onClick={(e) => openPr(pr.number, { event: e })}
      onKeyDown={(e) => e.key === "Enter" && openPr(pr.number)}
    >
      <div className="col">
        <div className="row" style={{ gap: 6 }}>
          {tier && <Chip tone={tier === "high" ? "bad" : tier === "medium" ? "warn" : "good"}>{tier.charAt(0).toUpperCase() + tier.slice(1)}</Chip>}
          <span className="mono nums faint">{prNumber(pr.number)}</span>
          <span className="spacer" />
          {/* The one thing about the pull request that explains its lane. */}
          {lane === "building" && <Chip>Draft</Chip>}
          {lane === "checks" && (
            <Chip tone={pr.checks === "pending" && pr.mergeable !== "conflicting" ? "neutral" : "bad"} dot>
              {pr.mergeable === "conflicting" ? "Conflicts" : pr.checks === "failing" ? "Checks failing" : "Checks running"}
            </Chip>
          )}
          {lane === "review" && (pr.review === "changesRequested" ? <Chip tone="bad">Changes requested</Chip> : reviewing && <Chip tone="accent" dot>Your review</Chip>)}
          {lane === "ready" && <Chip tone="good" icon="checkmark">Approved</Chip>}
        </div>
        <span className="work-clamp2">{pr.title}</span>
        {goalTask && <GoalTag task={goalTask} />}
        {item.tasks.length > 0 && (
          <div className="row wrap" style={{ gap: 5 }}>
            {item.tasks.slice(0, 4).map((t) => {
              const label = jobTitle(t.job);
              const canStart = tasks.find((x) => x.id === t.id)?.canStart;
              const [text, tone, dot]: [string, Tone, boolean] =
                t.state === "claimed" ? [label, "agent", true]
                : t.state === "blocked" ? [label + (t.hold === "awaiting_approval" ? ": approve" : ": question"), "warn", true]
                : t.state === "ready" ? [label + (canStart ? ": queued" : ": waiting"), "neutral", false]
                : t.state === "suspended" ? [`${label}: suspended`, "neutral", false]
                : t.state === "done" ? [`${label} ✓`, "good", false]
                : [`${label} failed`, "bad", false];
              return (
                <button key={t.id} type="button" title={t.question ?? t.thread.at(-1)?.text ?? t.title} onClick={(e) => { e.stopPropagation(); setUi({ openTaskId: t.id }); }}>
                  <Chip tone={tone} dot={dot}>{text}</Chip>
                </button>
              );
            })}
          </div>
        )}
        <div className="hline muted" />
        <div className="row">
          <span className="caption dim truncate">{pr.author}</span>
          <span className="spacer" />
          <PostedIcons pr={pr.number} />
          <FeedbackBadges pr={pr} />
          {clashes > 0 && (
            <span className="row caption warn nums" style={{ gap: 3 }} title={`May conflict with ${plural(clashes, "other open pull request")}`}>
              <Icon name="arrow.triangle.merge" size={12} />{clashes}
            </span>
          )}
          <Lines add={pr.additions} del={pr.deletions} />
        </div>
      </div>
    </LaneCard>
  );
}
