// Every goal as one chip in a row above the board, with a button to start another. Choosing a chip shows the board for that goal
// alone. Also the plan waiting for a yes, and what the agents of a goal said to each other. `GoalsPanel.swift`.

import { useState } from "react";
import * as api from "../lib/api";
import { ago, plural, tint } from "../lib/format";
import { useNow } from "../lib/hooks";
import { catalog, useSlice } from "../lib/store";
import type { FactoryAgent, GoalStep, GoalView, TeamMessage } from "../lib/types";
import { run, setUi, useUi } from "../lib/ui";
import { Button, Chip, Counter, Icon, Menu, Popover, PromptField, TextArea, TextField, ThinBar, cx, shortcut } from "../components";
import { useAgents } from "./shared";
import { isOpenGoal, providerReady } from "./util";

const goalColor: Record<GoalView["state"], string> = {
  planning: "var(--agent)", running: "var(--agent)", awaitingApproval: "var(--warning)", done: "var(--success)", failed: "var(--danger)", cancelled: "var(--faint)",
};

export function GoalsBar() {
  const goals = useSlice("factory").goals;
  const focused = useUi((s) => s.focusedGoalId);
  const [showDone, setShowDone] = useState(false);
  const live = goals.filter(isOpenGoal);
  const settled = goals.filter((g) => !isOpenGoal(g)).sort((a, b) => (b.settledAt ?? b.createdAt).localeCompare(a.settledAt ?? a.createdAt));
  const shown = [...live, ...(showDone ? settled : settled.slice(0, 2))];

  const chip = (g: GoalView | null) => {
    const id = g?.id ?? null;
    const on = focused === id;
    return (
      <button
        key={id ?? "all"}
        type="button"
        aria-pressed={on}
        aria-label={g ? `Show only the goal ${g.title}` : "Show the whole board"}
        className={cx("row caption nowrap", !on && "dim")}
        style={{ flex: "none", gap: 6, height: 26, padding: "0 10px", borderRadius: "var(--radius-md)", fontWeight: on ? 600 : 400, background: on ? "var(--secondary)" : undefined, border: `1px solid var(--border${on ? "-strong" : ""})` }}
        onClick={() => setUi({ focusedGoalId: on && id ? null : id })}
      >
        {g && <span className="dot" style={{ width: 7, height: 7, color: goalColor[g.state] }} />}
        <span className="truncate" style={{ maxWidth: 230 }}>{g?.title ?? "Whole board"}</span>
        {g && (g.state === "awaitingApproval" ? <span className="warn">approve</span>
          : g.state === "planning" ? <span className="agent">planning</span>
          : Object.keys(g.tasks).length > 0 && <span className="mono nums dim">{g.progress.done}/{g.progress.total}</span>)}
      </button>
    );
  };

  return (
    <div className="row" style={{ flex: "none", padding: "0 24px 12px" }}>
      <span className="headline">Goals</span>
      {goals.length > 0 && <Counter n={live.length} />}
      <Popover trigger={({ toggle }) => <Button variant="outline" size="xs" icon="plus" title="Say what should exist when it is done. An agent plans it; you approve." onClick={toggle}>New goal</Button>}>
        {(close) => <GoalComposer done={close} />}
      </Popover>
      {goals.length === 0 ? (
        <span className="caption faint truncate">Nothing planned. A goal becomes steps on this board.</span>
      ) : (
        <div className="row fill" style={{ gap: 6, overflowX: "auto" }}>
          {chip(null)}
          {shown.map(chip)}
          {settled.length > 2 && <button type="button" className="work-link nowrap" onClick={() => setShowDone(!showDone)}>{showDone ? "Fewer" : `${settled.length - 2} older`}</button>}
        </div>
      )}
    </div>
  );
}

/** Writing a new goal, in a popover from the bar. */
function GoalComposer({ done }: { done: () => void }) {
  const { agents } = useAgents();
  const ready = providerReady(useSlice("settings"));
  const [draft, setDraft] = useState("");
  const [busy, setBusy] = useState(false);
  const disabled = !draft.trim() || !ready || busy;
  const plan = async () => {
    if (disabled) return;
    setBusy(true);
    const id = await run(api.startGoal(draft));
    setBusy(false);
    if (!id) return;
    setUi({ focusedGoalId: id });
    done();
  };
  return (
    <div className="col" style={{ width: 460, padding: 14, gap: 10 }} onKeyDownCapture={(e) => { if (e.key === "Enter" && (e.metaKey || e.ctrlKey)) { e.preventDefault(); e.stopPropagation(); void plan(); } }}>
      <span className="strong">What should exist when it is done?</span>
      <div className="row wrap" style={{ gap: 6 }}>
        <span className="caption faint">Start from</span>
        {catalog().goalPresets.map((p) => <Button key={p.id} variant="outline" size="xs" title={p.help} onClick={() => setDraft(p.prompt)}>{p.title}</Button>)}
      </div>
      <PromptField value={draft} onChange={setDraft} placeholder="Describe the result, not the steps" maxLines={8} autoFocus />
      <div className="row wrap" style={{ gap: 6 }}>{agents.map((a) => <AgentBadge key={a.id} agent={a} />)}</div>
      <div className="row">
        <span className="caption faint fill">An agent plans it. You approve before anything is built. Nothing is pushed.</span>
        <Button variant="default" size="sm" icon="list.bullet.clipboard" disabled={disabled} title={ready ? shortcut("Plan it (⌘↩)") : "Add an API key in Settings first"} onClick={() => void plan()}>Plan it</Button>
      </div>
    </div>
  );
}

/** An agent of the team, as a small labelled mark. */
export function AgentBadge({ agent }: { agent: FactoryAgent }) {
  return (
    <span className="row micro dim nowrap" style={{ gap: 4, padding: "2px 6px", borderRadius: "var(--radius-sm)", background: "var(--secondary)" }} title={`${agent.summary} ${agent.canEdit ? "May edit and commit in the goal's worktree." : "Read-only."}`}>
      <Icon name={agent.icon} size={10} />
      {agent.name}
    </span>
  );
}

/** The plan, waiting for a yes, as a card in the conversation. */
export function PlanApproval({ goal }: { goal: GoalView }) {
  const [note, setNote] = useState("");
  const plan = goal.plan;
  const steps = plan?.steps.length ?? 0;
  const started = Object.keys(goal.tasks).length > 0;
  return (
    <div className="card" style={{ borderColor: tint("var(--warning)", 60) }}>
      <div className="row wrap" style={{ gap: 10, minHeight: 38, padding: "4px 12px" }}>
        <Chip tone="warn" dot>Approve the plan</Chip>
        <span className="strong truncate">{goal.title}</span>
        {plan && (started ? (
          <>
            <span className="mono nums dim">{goal.progress.done} of {goal.progress.total}</span>
            <ThinBar share={goal.progress.done / Math.max(goal.progress.total, 1)} color={goal.progress.failed > 0 ? "var(--danger)" : "var(--success)"} width={70} />
          </>
        ) : <span className="caption dim nowrap">{plural(steps, "step")}</span>)}
        <span className="spacer" />
        <Button variant="default" size="sm" icon="checkmark" title="Each step becomes a task and runs in order. You are asked again only where a step has a question." onClick={() => void run(api.approveGoal(goal.id))}>Approve and start</Button>
        <Popover trigger={({ toggle }) => <Button variant="outline" size="sm" onClick={toggle}>Change…</Button>}>
          {(close) => (
            <div className="col" style={{ gap: 10, padding: 14 }}>
              <span className="strong">What should change about this plan?</span>
              <TextArea autoFocus value={note} aria-label="What should change about this plan?" style={{ width: 380, height: 100 }} onChange={(e) => setNote(e.target.value)} />
              <div className="row" style={{ justifyContent: "flex-end" }}>
                <Button variant="outline" size="sm" onClick={close}>Cancel</Button>
                <Button variant="default" size="sm" disabled={!note.trim()} onClick={() => { void run(api.replanGoal(goal.id, note)); setNote(""); close(); }}>Plan again</Button>
              </div>
            </div>
          )}
        </Popover>
        <Button variant="ghost" size="sm" onClick={() => void run(api.cancelGoal(goal.id))}>Discard</Button>
      </div>
      {plan && (
        <>
          <div className="hline muted" />
          <div className="col scroll" style={{ gap: 12, padding: 12, maxHeight: 340 }}>
            {plan.summary && <p>{plan.summary}</p>}
            {plan.approach && <p className="caption dim">{plan.approach}</p>}
            <div className="work-table" style={{ flex: "none" }}>{plan.steps.map((s) => <PlanStep key={s.n} goal={goal} step={s} />)}</div>
            {(goal.channel?.length ?? 0) > 0 && <TeamChannel goal={goal} />}
            {plan.questions.length > 0 && <Notes title="Decided for you, unless you say otherwise" items={plan.questions} color="var(--warning)" />}
            {plan.risks.length > 0 && <Notes title="What could go wrong" items={plan.risks} color="var(--faint)" />}
          </div>
        </>
      )}
    </div>
  );
}

const Notes = ({ title, items, color }: { title: string; items: string[]; color: string }) => (
  <div className="col" style={{ gap: 4 }}>
    <span className="micro" style={{ color, fontWeight: 600 }}>{title}</span>
    {items.map((i) => <div key={i} className="row caption dim" style={{ gap: 6, alignItems: "baseline" }}><span className="faint">•</span><span>{i}</span></div>)}
  </div>
);

/** Where a step's task stands: a word and its colour. */
export function useStepState(goal: GoalView) {
  const tasks = useSlice("factory").tasks;
  return (n: number) => {
    const task = tasks.find((t) => t.id === goal.tasks[String(n)]);
    const none = Object.keys(goal.tasks).length === 0;
    const [word, color, icon] =
      !task ? [none ? "" : "Removed", "var(--faint)", "circle.dashed"]
      : task.state === "done" ? ["Done", "var(--success)", "checkmark.circle.fill"]
      : task.state === "failed" ? ["Failed", "var(--danger)", "xmark.circle.fill"]
      : task.state === "claimed" ? ["Working", "var(--agent)", "largecircle.fill.circle"]
      : task.state === "blocked" ? ["Needs you", "var(--warning)", "questionmark.circle.fill"]
      : task.state === "suspended" ? ["Suspended", "var(--faint)", "pause.circle"]
      : [task.canStart ? "Next" : "Waiting", "var(--faint)", "circle"];
    return { task, word: word!, color: color!, icon: icon! };
  };
}

function PlanStep({ goal, step: s }: { goal: GoalView; step: GoalStep }) {
  const { find, name } = useAgents();
  const { task, word, color } = useStepState(goal)(s.n);
  const agent = find(s.agent) ?? find("engineer");
  return (
    <button type="button" className="row" style={{ width: "100%", alignItems: "flex-start", gap: 10, padding: "7px 10px" }} disabled={!task} title={task ? "Open this step's task" : undefined} onClick={() => task && setUi({ openTaskId: task.id })}>
      <span className="mono nums faint" style={{ width: 18, flex: "none", textAlign: "right" }}>{s.n}</span>
      <span className="col fill" style={{ gap: 3 }}>
        <span className="row wrap">
          <span className="strong">{s.title}</span>
          {agent && <AgentBadge agent={agent} />}
          <span className="mono faint">{s.size}</span>
          {s.dependsOn.length > 0 && <span className="caption faint">after {s.dependsOn.join(", ")}</span>}
          {s.addedBy && <span className="caption agent">added by {name(s.addedBy)}</span>}
        </span>
        {(!task || task.state === "claimed" || task.state === "failed") && (
          <>
            {s.acceptance.map((a) => <span key={a} className="row caption dim" style={{ gap: 5, alignItems: "baseline" }}><Icon name="square" size={9} className="faint" />{a}</span>)}
            {s.verification && <span className="mono faint truncate" title={s.verification}>Verify: {s.verification}</span>}
          </>
        )}
      </span>
      {word && <span className="row caption nowrap" style={{ gap: 5, color, fontWeight: 500 }}><span className="dot" />{word}</span>}
    </button>
  );
}

const messageLook = (m: TeamMessage): [string, string] =>
  m.kind === "note" ? ["text.bubble", "var(--accent)"]
  : m.kind === "request" ? ["arrow.turn.down.right", "var(--agent)"]
  : m.kind === "review" ? ["checkmark.seal", m.text.startsWith("Approved") ? "var(--success)" : "var(--warning)"]
  : ["exclamationmark.triangle", "var(--warning)"];

/** What the agents on a goal said to each other and to you, and a box to say something to them. */
function TeamChannel({ goal }: { goal: GoalView }) {
  const { agents, name } = useAgents();
  const [draft, setDraft] = useState("");
  const [to, setTo] = useState("team");
  const now = useNow();
  const send = () => {
    if (!draft.trim()) return;
    void run(api.postToTeam(goal.id, draft, to));
    setDraft("");
  };
  return (
    <div className="col">
      <span className="micro dim" style={{ fontWeight: 600 }}>Team channel</span>
      {(goal.channel ?? []).slice(-14).map((m) => {
        const [icon, color] = messageLook(m);
        const since = ago(m.at, now);
        return (
          <div key={m.id} className="row" style={{ alignItems: "flex-start" }}>
            <span style={{ width: 14, flex: "none", color }}><Icon name={icon} size={11} /></span>
            <div className="col fill" style={{ gap: 1 }}>
              <div className="row caption wrap" style={{ gap: 5 }}>
                <b>{name(m.from)}</b>
                <Icon name="arrow.right" size={9} className="faint" />
                <span className={m.to === "you" ? "warn" : "dim"}>{m.to === "team" ? "everyone" : name(m.to)}</span>
                {m.step !== undefined && <span className="mono faint">step {m.step}</span>}
                <span className="faint">{since === "now" ? "just now" : `${since} ago`}</span>
              </div>
              <span className="caption selectable work-pre">{m.text}</span>
            </div>
          </div>
        );
      })}
      {isOpenGoal(goal) && (
        <div className="row">
          <Menu
            items={[{ title: "The whole team", onSelect: () => setTo("team") }, ...agents.map((a) => ({ title: a.name, onSelect: () => setTo(a.id) }))]}
            trigger={({ toggle }) => <Button variant="ghost" size="sm" onClick={toggle}>To {name(to)} <Icon name="chevron.down" size={10} /></Button>}
          />
          <TextField value={draft} aria-label="Tell the team something" placeholder="Tell the team something: a decision, a constraint, what to watch for…" onChange={(e) => setDraft(e.target.value)} onKeyDown={(e) => e.key === "Enter" && send()} />
          <Button variant="outline" size="xs" disabled={!draft.trim()} title="Every step that starts after this is told. A step already running is not." onClick={send}>Post</Button>
        </div>
      )}
    </div>
  );
}
