// One goal as a conversation. On the left, a chat: every agent's report, question and result as it happens, with a box to talk to
// the team. On the right, the goal's steps as a timeline; expanded, the same work as the board. `GoalRoom.swift`.

import { useLayoutEffect, useRef, useState, type ReactNode } from "react";
import * as api from "../lib/api";
import { tint } from "../lib/format";
import { useSlice } from "../lib/store";
import type { GoalView, TaskView } from "../lib/types";
import { copy, openRun, run, setUi } from "../lib/ui";
import { AgentAvatar, Button, Chip, Icon, IconButton, Menu, PromptField, SegmentedTabs, cx } from "../components";
import { PlanApproval, useStepState } from "./Goals";
import { useAgents } from "./shared";
import { LiveStep, QuickAnswer, WorkLog } from "./WorkLog";
import { lastRunId } from "./util";

type LineKind = "say" | "question" | "answer" | "result" | "failed" | "system" | "started";
interface Line {
  id: string; at: string; who: string; icon: string; mine: boolean; kind: LineKind; text: string;
  task?: TaskView; step?: number; agentId?: string;
}

const time = (at: string) => new Date(at).toLocaleTimeString(undefined, { hour: "numeric", minute: "2-digit" });

/** The goal's tasks, in the order of its steps. */
function useGoalTasks(goal: GoalView): TaskView[] {
  const tasks = useSlice("factory").tasks;
  return Object.values(goal.tasks).flatMap((id) => tasks.filter((t) => t.id === id)).sort((a, b) => (a.step ?? 0) - (b.step ?? 0));
}

function useThread(goal: GoalView) {
  const { find, name } = useAgents();
  const tasks = useGoalTasks(goal);
  const agentOf = (t: TaskView) => find(goal.plan?.steps.find((s) => s.n === t.step)?.agent);
  const lines: Line[] = [];
  if (goal.plan) {
    const planned = `Planned ${goal.plan.steps.length} steps.`;
    lines.push({ id: "plan", at: goal.createdAt, who: "Planner", icon: "list.bullet.clipboard", mine: false, kind: "say", text: goal.plan.summary ? `${goal.plan.summary}\n\n${planned}` : planned });
  }
  const answered = new Set<string>();
  for (const t of tasks) {
    const agent = agentOf(t);
    const as = { who: agent?.name ?? "Agent", icon: agent?.icon ?? "sparkles" };
    for (const n of t.thread) {
      if (n.kind === "brief") continue;
      if (n.kind === "answer") answered.add(n.text);
      const look: { kind: LineKind; who: string; icon: string } =
        n.kind === "started" || n.kind === "question" || n.kind === "result" ? { kind: n.kind, ...as }
        : n.kind === "answer" ? { kind: "answer", who: "You", icon: "person.fill" }
        : n.kind === "failed" ? { kind: "failed", who: agent?.name ?? "Factory", icon: agent?.icon ?? "exclamationmark.triangle" }
        : { kind: "system", who: "Factory", icon: n.kind === "suspended" ? "pause.circle" : "clock" };
      lines.push({ id: n.id, at: n.at, mine: look.kind === "answer", text: n.text, task: t, step: t.step, agentId: agent?.id, ...look });
    }
  }
  for (const m of goal.channel ?? []) {
    if (m.from === "you" && answered.has(m.text)) continue;
    const mine = m.from === "you";
    const system = m.kind === "system";
    const agent = find(m.from);
    const to = m.to === "team" || m.to === "you" ? "" : ` to ${name(m.to)}`;
    lines.push({
      id: m.id, at: m.at, who: (mine ? "You" : system ? "Factory" : (agent?.name ?? m.from)) + to, icon: mine ? "person.fill" : (agent?.icon ?? "gearshape"),
      mine, kind: system ? "system" : "say", text: m.text, step: m.step, agentId: agent?.id,
    });
  }
  lines.sort((a, b) => a.at.localeCompare(b.at));
  return { lines, running: tasks.filter((t) => t.state === "claimed"), agentOf };
}

export function GoalRoom({ goal, board }: { goal: GoalView; board: ReactNode }) {
  const [expanded, setExpanded] = useState(false);
  if (expanded) {
    return (
      <>
        <div className="row" style={{ flex: "none", padding: "0 24px 10px" }}>
          <span className="headline">Board</span>
          <span className="caption faint truncate">{goal.title}</span>
          <span className="spacer" />
          <Button variant="outline" size="sm" icon="arrow.down.right.and.arrow.up.left" onClick={() => setExpanded(false)}>Back to the chat</Button>
        </div>
        {board}
      </>
    );
  }
  return (
    <div style={{ display: "flex", gap: 12, flex: 1, minHeight: 0, padding: "0 24px 16px" }}>
      <Thread goal={goal} />
      <Timeline goal={goal} onExpand={() => setExpanded(true)} />
    </div>
  );
}

function Thread({ goal }: { goal: GoalView }) {
  const { lines, running, agentOf } = useThread(goal);
  const [everyStep, setEveryStep] = useState(false);
  const scroller = useRef<HTMLDivElement>(null);
  const rows = useRef(new Map<string, HTMLDivElement>());
  // Stays at the bottom while you are there; scrolling up to read leaves you where you are, until something new is said.
  const pinned = useRef(true);
  const last = lines.at(-1)?.id;
  useLayoutEffect(() => { pinned.current = true; }, [last]);
  useLayoutEffect(() => {
    const el = scroller.current;
    if (el && pinned.current) el.scrollTop = el.scrollHeight;
  });

  return (
    <div className="card col fill" style={{ gap: 0, overflow: "hidden" }}>
      <div className="row" style={{ height: 44, flex: "none", padding: "0 16px", gap: 10, borderBottom: "1px solid var(--border)" }}>
        <Icon name="target" className="agent" />
        <span className="strong truncate">{goal.title}</span>
        {running.map((t) => (
          <span key={t.id} className="row caption agent nowrap" style={{ gap: 5, height: 20, padding: "0 7px", borderRadius: 999, background: tint("var(--agent)", 12) }} title={`${agentOf(t)?.name ?? "An agent"} is working on step ${t.step ?? ""}`}>
            <span className="dot" />{agentOf(t)?.name ?? "Agent"}
          </span>
        ))}
        <span className="spacer" />
        {Object.keys(goal.tasks).length > 0 && <span className="mono nums dim nowrap">{goal.progress.done} of {goal.progress.total} steps</span>}
        <span title="Conversation shows what agents say. Every step adds their thinking and tool calls as they work.">
          <SegmentedTabs label="Detail" value={everyStep ? "steps" : "talk"} onChange={(v) => setEveryStep(v === "steps")} items={[{ value: "talk", title: "Conversation" }, { value: "steps", title: "Every step" }]} />
        </span>
        {goal.state === "running" && <Button variant="outline" size="xs" onClick={() => void run(api.cancelGoal(goal.id))}>Stop</Button>}
        {goal.reviewRun && goal.state !== "planning" && goal.state !== "awaitingApproval" && (
          <Button variant="outline" size="xs" icon="arrow.triangle.branch" onClick={(e) => openRun(goal.reviewRun!, { event: e })}>Review the branch</Button>
        )}
      </div>
      <div className="fill" style={{ position: "relative", display: "flex" }}>
        <div
          ref={scroller}
          className="scroll fill"
          style={{ padding: "18px 40px 18px 24px" }}
          onScroll={(e) => { const el = e.currentTarget; pinned.current = el.scrollHeight - el.scrollTop - el.clientHeight < 40; }}
        >
          <div className="col" style={{ gap: 22 }}>
            {goal.state === "awaitingApproval" && <PlanApproval goal={goal} />}
            {lines.map((l) => (
              <div key={l.id} ref={(el) => { if (el) rows.current.set(l.id, el); else rows.current.delete(l.id); }}>
                <Said line={l} />
              </div>
            ))}
            {running.map((t) => <LiveStep key={t.id} task={t} agent={agentOf(t)} detailed={everyStep} />)}
            {lines.length === 0 && goal.state === "planning" && <span className="caption faint">The planner is reading the repository…</span>}
          </div>
        </div>
        {/* A tick for each message down the edge: short for yours, long for an agent's. */}
        <div className="col" style={{ position: "absolute", top: 14, right: 14, gap: 3, alignItems: "flex-end" }}>
          {lines.slice(-40).map((l) => (
            <button key={l.id} type="button" aria-label={`Jump to ${l.who}, ${time(l.at)}`} style={{ width: 22, height: 7, display: "flex", justifyContent: "flex-end", alignItems: "center" }} onClick={() => rows.current.get(l.id)?.scrollIntoView({ behavior: "smooth", block: "start" })}>
              <span style={{ width: l.mine ? 9 : 17, height: 2, borderRadius: 1, background: l.id === last ? "var(--foreground)" : "var(--border)" }} />
            </button>
          ))}
        </div>
      </div>
      <Composer goal={goal} />
    </div>
  );
}

function Said({ line: l }: { line: Line }) {
  const runs = useSlice("runs").runs;
  const runId = runs.find((r) => r.id === lastRunId(l.task))?.id;
  const body = { fontSize: "calc(15px * var(--ts))", lineHeight: 1.6 };
  if (l.kind === "system" || l.kind === "started") {
    return (
      <div className="row caption faint" style={{ gap: 6, justifyContent: "center" }}>
        <Icon name={l.icon} size={11} />
        <span className="work-clamp2">{l.kind === "started" ? `${l.who} · ${l.text}` : l.text}</span>
        <span className="nowrap">{time(l.at)}</span>
      </div>
    );
  }
  if (l.mine) {
    return (
      <div className="col" style={{ gap: 3, alignItems: "flex-end", paddingLeft: 60 }}>
        <span className="card selectable work-pre" style={{ ...body, padding: "10px 14px", borderRadius: "var(--radius-island)" }}>{l.text}</span>
        <span className="caption faint">{time(l.at)}</span>
      </div>
    );
  }
  const finished = l.kind === "result" || l.kind === "failed";
  return (
    <div className="col" style={{ gap: 10, maxWidth: 640 }}>
      <div className="row">
        <AgentAvatar id={l.agentId} icon={l.icon} size={20} />
        <span className="strong dim">{l.who}</span>
        {l.step !== undefined && <span className="caption faint">step {l.step}</span>}
        {l.kind === "question" && <Chip tone="warn" dot>Asks you</Chip>}
        {l.kind === "failed" && <Chip tone="bad">Failed</Chip>}
      </div>
      {(finished || l.kind === "question") && runId && <WorkLog runId={runId} live={false} />}
      <div
        className={cx("selectable work-pre", l.kind === "failed" && "bad")}
        style={{ ...body, ...(l.kind === "result" ? { display: "-webkit-box", WebkitLineClamp: 14, WebkitBoxOrient: "vertical", overflow: "hidden" } : null) }}
      >
        {l.text}
      </div>
      {l.kind === "question" && l.task?.state === "blocked" && l.task.question === l.text && <QuickAnswer taskId={l.task.id} />}
      <div className="row caption">
        <span className="mono faint">{time(l.at)}</span>
        <IconButton icon="doc.on.doc" help="Copy this message" size={12} onClick={() => void copy(l.text)} />
        {finished && runId && <button type="button" className="caption dim" onClick={(e) => openRun(runId, { event: e })}>Open the run</button>}
      </div>
    </div>
  );
}

/** The text on top, a bar under it with who it is for and the send button. No model choice: each step runs with its own agent's model. */
function Composer({ goal }: { goal: GoalView }) {
  const tasks = useSlice("factory").tasks;
  const { agents: team, name } = useAgents();
  const [draft, setDraft] = useState("");
  const [to, setTo] = useState("team");
  const waiting = tasks.some((t) => t.goalID === goal.id && t.state === "blocked" && t.hold === "needs_input");
  const agents = team.filter((a) => goal.plan?.steps.some((s) => s.agent === a.id)).sort((a, b) => a.name.localeCompare(b.name));
  const send = () => {
    if (!draft.trim()) return;
    void run(api.postToTeam(goal.id, draft, to));
    setDraft("");
  };
  return (
    <div style={{ flex: "none", padding: 12, borderTop: "1px solid var(--border)" }}>
      <div className="card col" style={{ gap: 0, borderRadius: "var(--radius-island)" }}>
        <div style={{ padding: 6 }}>
          <PromptField value={draft} onChange={setDraft} onSubmit={send} minLines={1} maxLines={6} placeholder={waiting ? "Answer the agent, or tell the team something…" : "Tell the team: a decision, a constraint, what to watch for…"} />
        </div>
        <div className="row" style={{ gap: 10, padding: "5px 10px", borderTop: "1px solid var(--border-muted)" }}>
          <Menu
            items={[{ title: "The whole team", icon: "person.3", onSelect: () => setTo("team") }, "divider", ...agents.map((a) => ({ title: a.name, icon: a.icon, onSelect: () => setTo(a.id) }))]}
            trigger={({ toggle }) => (
              <button type="button" className="btn outline sm" title="Who this is for. Each agent reads it when its step starts." onClick={toggle}>
                {to === "team" ? <Icon name="person.3" size={11} /> : <AgentAvatar id={to} size={14} />}
                {to === "team" ? "Everyone" : name(to)}
                <Icon name="chevron.down" size={10} />
              </button>
            )}
          />
          <span className="caption faint truncate">{waiting ? "Answers the agent that is waiting for you" : ""}</span>
          <span className="spacer" />
          <button type="button" className="btn default icon" aria-label="Send" disabled={!draft.trim()} onClick={send}><Icon name="arrow.up" size={13} bold /></button>
        </div>
      </div>
    </div>
  );
}

function Timeline({ goal, onExpand }: { goal: GoalView; onExpand: () => void }) {
  const { find, name } = useAgents();
  const stateOf = useStepState(goal);
  const steps = goal.plan?.steps ?? [];
  return (
    <div className="card col" style={{ width: 380, flex: "none", gap: 0, overflow: "hidden" }}>
      <div className="row" style={{ height: 44, flex: "none", padding: "0 14px", borderBottom: "1px solid var(--border)" }}>
        <span className="headline">Timeline</span>
        <span className="spacer" />
        <Button variant="outline" size="xs" icon="arrow.up.left.and.arrow.down.right" title="Show every step as a kanban board" onClick={onExpand}>Board</Button>
      </div>
      <div className="scroll fill" style={{ padding: 14 }}>
        {!goal.plan && <span className="caption faint">No plan yet.</span>}
        {steps.map((s, i) => {
          const { task, word, color, icon } = stateOf(s.n);
          return (
            <button key={s.n} type="button" className="row" style={{ width: "100%", gap: 10, alignItems: "stretch" }} onClick={() => task && setUi({ openTaskId: task.id })}>
              <span className="col" style={{ width: 18, flex: "none", gap: 0, alignItems: "center" }}>
                <span style={{ color, height: 18, display: "grid", placeItems: "center" }}><Icon name={icon} /></span>
                {i < steps.length - 1 && <span style={{ flex: 1, width: 1, background: "var(--border)" }} />}
              </span>
              <span className="col fill" style={{ gap: 2, paddingBottom: 12 }}>
                <span>{s.title}</span>
                <span className="row caption wrap" style={{ gap: 6 }}>
                  <span className="faint">{s.n} · {find(s.agent)?.name ?? s.agent}</span>
                  <span style={{ color }}>{word || "Planned"}</span>
                  {s.addedBy && <span className="faint">added by {name(s.addedBy)}</span>}
                </span>
              </span>
            </button>
          );
        })}
      </div>
    </div>
  );
}
