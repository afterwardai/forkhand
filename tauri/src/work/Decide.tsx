// The decision queue: one card at a time, with the rest listed on the left. Each card names who is waiting, says what they suggest,
// and settles it with a button, so nothing needs a page of its own. Return accepts, S skips, J and K move. `DecideView.swift`.

import { useEffect, useRef, useState } from "react";
import * as api from "../lib/api";
import { tint } from "../lib/format";
import { useRun } from "../lib/hooks";
import { useSlice } from "../lib/store";
import type { Decision } from "../lib/types";
import { go, openRun, run, setUi, toast, useUi } from "../lib/ui";
import { AgentAvatar, Button, Chip, Icon, Markdown, Menu, Popover, PromptField, TextArea } from "../components";
import { useAgents } from "./shared";
import { WorkLog } from "./WorkLog";
import { lastRunId, providerReady } from "./util";

const refusalId = (r: { runID: string; command: string }) => `${r.runID}\u0001${r.command}`;
const color = { question: "var(--warning)", plan: "var(--accent)", permission: "var(--faint)" } as const;
const kindName = { question: "Question", plan: "Plan", permission: "Permission" } as const;
const label = (d: Decision) => (d.kind === "question" && d.agent ? `Question · ${d.agent}` : kindName[d.kind]);
const answered = (d: Decision) => toast("success", "Answered", d.agent ? `${d.agent} picks it up again.` : null);

function approve(goalId: string) {
  void run(api.approveGoal(goalId));
  toast("success", "Plan approved", "The goal is starting.");
}

export function Decide() {
  const decisions = useSlice("inbox").decisions;
  const runs = useSlice("runs").runs;
  const ready = providerReady(useSlice("settings"));
  const focus = useUi((s) => s.decideFocus);
  const { name } = useAgents();
  const [current, setCurrent] = useState<string | null>(null);
  const [skipped, setSkipped] = useState<string[]>([]);
  const [startCount, setStartCount] = useState(0);
  const [writing, setWriting] = useState(false);
  const [draft, setDraft] = useState("");
  const [unticked, setUnticked] = useState<string[]>([]);
  const lastIndex = useRef(0);

  // What you skipped goes to the end, in the order you skipped it.
  const all = [
    ...decisions.filter((d) => !skipped.includes(d.id)),
    ...skipped.flatMap((id) => decisions.filter((d) => d.id === id)),
  ];
  const shown = all.find((d) => d.id === current) ?? all[Math.min(lastIndex.current, all.length - 1)];
  if (shown) lastIndex.current = all.indexOf(shown);

  useEffect(() => setStartCount((n) => Math.max(n, decisions.length)), [decisions.length]);
  useEffect(() => {
    if (!focus) return;
    setCurrent(focus);
    setUi({ decideFocus: null });
  }, [focus]);
  useEffect(() => {
    setWriting(false);
    setDraft("");
    setUnticked([]);
  }, [shown?.id]);

  const chosenRuns = (d: Decision) => {
    const ids = new Set(d.refusals.filter((r) => !unticked.includes(refusalId(r))).map((r) => r.runID));
    return [...ids].flatMap((id) => runs.filter((r) => r.id === id));
  };
  const answer = (d: Decision, text: string) => {
    if (!d.taskID || !ready) return;
    void run(api.answerTask(d.taskID, text));
    answered(d);
  };
  const accept = (d: Decision) => d.recommendation && answer(d, `Go with your suggestion: ${d.recommendation}.`);
  const sendOwn = (d: Decision) => draft.trim() && answer(d, draft.trim());
  const allow = (d: Decision, forEveryone: boolean) => {
    const chosen = chosenRuns(d);
    if (chosen.length === 0) return;
    if (forEveryone && d.rules.length) void run(api.allowRules(d.rules, chosen.map((r) => r.id)));
    else for (const r of chosen) void run(forEveryone ? api.alwaysAllow(r.id, false) : api.resolveDenials(r.id, false));
    toast("success", forEveryone ? "Allowed for every agent" : "Allowed once", `${chosen.length} agent${chosen.length === 1 ? "" : "s"} started again.`);
  };
  const allowFor = (d: Decision, agent: string) => {
    const mine = chosenRuns(d).filter((r) => r.by === agent);
    for (const r of mine) void run(api.alwaysAllow(r.id, true));
    toast("success", `Allowed for ${name(agent)}`, `${mine.length} run${mine.length === 1 ? "" : "s"} started again.`);
  };
  const primary = (d: Decision) => {
    if (d.kind === "plan") return void (d.goalID && approve(d.goalID));
    if (d.kind === "permission") return void (ready && allow(d, true));
    if (writing) sendOwn(d);
    else if (d.recommendation) accept(d);
    else setWriting(true);
  };
  const skip = (d: Decision) => {
    setSkipped((s) => [...s.filter((x) => x !== d.id), d.id]);
    setCurrent(null);
  };
  const move = (by: number) => {
    if (!shown) return;
    setCurrent(all[Math.min(Math.max(all.indexOf(shown) + by, 0), all.length - 1)]!.id);
  };

  const keys = useRef<(e: KeyboardEvent) => void>(() => {});
  keys.current = (e) => {
    if (e.defaultPrevented || e.metaKey || e.ctrlKey || e.altKey) return;
    const t = e.target as HTMLElement | null;
    if (t?.closest("input, textarea, select, [contenteditable]") || document.querySelector(".scrim, .cover, .popover")) return;
    if (e.key === "Enter" && shown && !t?.closest("button, a")) primary(shown);
    else if (e.key === "s" && shown && all.length > 1) skip(shown);
    else if (e.key === "j") move(1);
    else if (e.key === "k") move(-1);
    else return;
    e.preventDefault();
  };
  useEffect(() => {
    const listen = (e: KeyboardEvent) => keys.current(e);
    window.addEventListener("keydown", listen);
    return () => window.removeEventListener("keydown", listen);
  }, []);

  const groups = [...new Set(all.map((d) => d.goal ?? "Other"))];
  const total = Math.max(startCount, all.length);
  const done = total - all.length;

  return (
    <div className="work-split">
      <div className="work-rail" style={{ width: 270 }}>
        <div className="row faint caption" style={{ padding: "14px 16px 6px" }}>
          <span>Queue</span>
          <span className="spacer" />
          <span className="mono nums">{all.length} open</span>
        </div>
        <div className="scroll fill" style={{ padding: "0 6px" }}>
          {groups.map((g) => {
            const rows = all.filter((d) => (d.goal ?? "Other") === g);
            return (
              <div key={g} className="col" style={{ gap: 2 }}>
                <div className="row caption faint" style={{ padding: "10px 12px 3px" }}>
                  <span className="truncate">{g}</span>
                  <span className="spacer" />
                  <span className="mono nums">{rows.length}</span>
                </div>
                {rows.map((d) => (
                  <button key={d.id} type="button" className={`action-row work-railrow${d.id === shown?.id ? " selected" : ""}`} aria-label={d.title} onClick={() => setCurrent(d.id)}>
                    <span className="dot" style={{ width: 8, height: 8, marginTop: 6, color: color[d.kind] }} />
                    <span className="fill">
                      <span className="work-clamp2" style={{ display: "-webkit-box" }}>{d.title}</span>
                      <span className="caption faint truncate" style={{ display: "block" }}>{label(d)}</span>
                    </span>
                  </button>
                ))}
              </div>
            );
          })}
        </div>
        <div className="col" style={{ gap: 6, padding: "12px 16px", borderTop: "1px solid var(--border)" }}>
          <div className="thin-bar"><span style={{ width: `${total === 0 ? 0 : (done / total) * 100}%`, background: "var(--success)" }} /></div>
          <span className="caption faint">{done} of {total} decided</span>
        </div>
      </div>
      <div className="work-stage">
        {shown ? (
          <div className="col" style={{ gap: 14, maxWidth: 780, margin: "0 auto", padding: "22px 28px" }}>
            <div className="row">
              <Chip tone={shown.kind === "question" ? "warn" : shown.kind === "plan" ? "accent" : "neutral"}>{kindName[shown.kind]}</Chip>
              {shown.goal && shown.kind !== "permission" && <span className="caption faint truncate">{shown.goal}</span>}
              <span className="spacer" />
              <span className="mono nums faint">{all.indexOf(shown) + 1} of {all.length}</span>
            </div>
            <Card decision={shown}>
              {shown.kind === "question" && (
                <QuestionBody
                  d={shown} ready={ready} writing={writing} draft={draft} setDraft={setDraft} setWriting={setWriting}
                  accept={() => accept(shown)} send={() => sendOwn(shown)} skip={all.length > 1 ? () => skip(shown) : undefined}
                />
              )}
              {shown.kind === "plan" && shown.goalID && <PlanBody key={shown.id} goalId={shown.goalID} />}
              {shown.kind === "permission" && (
                <PermissionBody
                  d={shown} ready={ready} unticked={unticked} setUnticked={setUnticked}
                  who={[...new Set(chosenRuns(shown).flatMap((r) => (r.by ? [r.by] : [])))].sort().map((id) => ({ id, name: name(id) }))}
                  allow={(everyone) => allow(shown, everyone)} allowFor={(a) => allowFor(shown, a)}
                  dismiss={() => { for (const r of chosenRuns(shown)) void run(api.dismissDenials(r.id)); }}
                />
              )}
            </Card>
            <div className="row caption faint" style={{ justifyContent: "center", gap: 14 }}><span>⏎ accept</span><span>S skip</span><span>J K move</span></div>
          </div>
        ) : (
          <AllClear />
        )}
      </div>
    </div>
  );
}

function Card({ decision: d, children }: { decision: Decision; children: React.ReactNode }) {
  const task = useSlice("factory").tasks.find((t) => t.id === d.taskID);
  const { find } = useAgents();
  const agent = find(task?.agent);
  const runId = lastRunId(task);
  const rest = d.body !== d.title && !d.body.startsWith(d.title) ? d.body : d.body.length > d.title.length + 4 ? d.body.slice(d.title.length).trim() : "";
  const next =
    d.kind === "question" ? (d.agent ? `${d.agent} picks this up again with your answer.` : null)
    : d.kind === "plan" ? "Each step becomes a task on its own branch. Nothing is pushed."
    : "Each agent carries on where it stopped, as a new run.";
  return (
    <div className="card col" style={{ padding: 20, gap: 14 }}>
      {d.agent && (
        <div className="row" style={{ gap: 10 }}>
          <AgentAvatar id={agent?.id} icon={agent?.icon ?? (d.kind === "plan" ? "list.bullet.clipboard" : "sparkles")} size={28} />
          <span className="strong">{d.agent}</span>
          {d.step !== null && <span className="mono faint">step {d.step}</span>}
          {d.kind === "question" && <Chip tone="agent" dot>Paused, waiting for you</Chip>}
        </div>
      )}
      <h2 className="selectable" style={{ fontSize: "calc(21px * var(--ts))", fontWeight: 400, letterSpacing: -0.3 }}>{d.title}</h2>
      {rest && <p className="dim selectable work-pre">{rest}</p>}
      {d.kind === "question" && runId && <WorkSoFar key={runId} runId={runId} />}
      {children}
      {next && (
        <div className="row caption faint" style={{ gap: 6 }}>
          <Icon name="arrow.turn.down.right" size={11} />
          {next}
        </div>
      )}
      {d.kind === "question" && runId && <WorkLog key={d.id} runId={runId} live={false} divider />}
    </div>
  );
}

/** What the agent had produced when it stopped, in a box that scrolls, so the question can be judged without leaving the card. */
function WorkSoFar({ runId }: { runId: string }) {
  const page = useRun(runId);
  if (!page?.answer) return null;
  const text = page.answer.trim();
  if (text.length <= 40) return null;
  return (
    <div className="inset" style={{ overflow: "hidden" }}>
      <div className="row" style={{ height: 30, padding: "0 12px", background: "var(--card)", borderBottom: "1px solid var(--border)" }}>
        <span className="caption dim" style={{ fontWeight: 500 }}>What it has so far</span>
        <span className="caption faint">{text.length} characters</span>
        <span className="spacer" />
        {page.run.worktree && <span className="caption faint truncate">Edits are in its worktree</span>}
        <button type="button" className="work-link nowrap" onClick={(e) => openRun(runId, { event: e })}>Open run</button>
      </div>
      <div className="scroll" style={{ maxHeight: 240, padding: 12 }}><Markdown text={text} /></div>
    </div>
  );
}

function QuestionBody({ d, ready, writing, draft, setDraft, setWriting, accept, send, skip }: {
  d: Decision; ready: boolean; writing: boolean; draft: string; setDraft: (v: string) => void; setWriting: (v: boolean) => void;
  accept: () => void; send: () => void; skip?: () => void;
}) {
  const task = useSlice("factory").tasks.find((t) => t.id === d.taskID);
  const runId = useSlice("runs").runs.find((r) => r.id === lastRunId(task))?.id;
  const rec = d.recommendation;
  return (
    <>
      {rec && (
        <div className="col" style={{ gap: 4, padding: 12, borderRadius: "var(--radius-md)", background: tint("var(--accent)", 10), borderLeft: "3px solid var(--accent)" }}>
          <span className="caption info" style={{ fontWeight: 600 }}>Suggested</span>
          <span className="selectable">{rec.charAt(0).toUpperCase() + rec.slice(1)}</span>
        </div>
      )}
      {writing && <PromptField value={draft} onChange={setDraft} onSubmit={send} placeholder="Tell the agent what to do. It reads this when it picks the task up again." minLines={2} maxLines={8} autoFocus />}
      <div className="row wrap">
        {writing ? (
          <>
            <Button variant="default" icon="paperplane" disabled={!draft.trim() || !ready} onClick={send}>Send my answer</Button>
            <Button variant="outline" onClick={() => { setWriting(false); setDraft(""); }}>{rec ? "Back" : "Cancel"}</Button>
          </>
        ) : (
          <>
            {rec && (
              <Button variant="default" disabled={!ready} onClick={accept}>
                Accept suggestion <span className="mono" style={{ opacity: 0.7 }}>⏎</span>
              </Button>
            )}
            <Button variant={rec ? "outline" : "default"} onClick={() => setWriting(true)}>{rec ? "Write my own" : "Write an answer"}</Button>
            {runId && <Button variant="ghost" onClick={(e) => openRun(runId, { event: e })}>Open the run</Button>}
          </>
        )}
        <span className="spacer" />
        {skip && !writing && <Button variant="ghost" onClick={skip}>Skip</Button>}
      </div>
      {!ready && <span className="caption warn">Add an API key in Settings first: answering starts the agent again.</span>}
    </>
  );
}

function PlanBody({ goalId }: { goalId: string }) {
  const goal = useSlice("factory").goals.find((g) => g.id === goalId);
  const { name } = useAgents();
  const [note, setNote] = useState("");
  if (!goal?.plan) return null;
  return (
    <>
      <div className="work-table">
        {goal.plan.steps.map((s) => (
          <div key={s.n} className="row" style={{ alignItems: "baseline", gap: 10, padding: "7px 12px" }}>
            <span className="mono nums faint" style={{ width: 22, textAlign: "right", flex: "none" }}>{s.n}</span>
            <span className="fill">{s.title}</span>
            <span className="caption faint nowrap">{name(s.agent)} · {s.size}</span>
          </div>
        ))}
      </div>
      <div className="row">
        <Button variant="default" onClick={() => approve(goal.id)}>
          Approve and start <span className="mono" style={{ opacity: 0.7 }}>⏎</span>
        </Button>
        <Popover trigger={({ toggle }) => <Button variant="outline" onClick={toggle}>Change…</Button>}>
          {(close) => (
            <div className="col" style={{ gap: 10, padding: 14 }}>
              <span className="strong">What should change about this plan?</span>
              <TextArea autoFocus value={note} aria-label="What should change about this plan?" style={{ width: 360, height: 90 }} onChange={(e) => setNote(e.target.value)} />
              <div className="row" style={{ justifyContent: "flex-end" }}>
                <Button variant="default" size="sm" disabled={!note.trim()} onClick={() => { void run(api.replanGoal(goal.id, note)); setNote(""); close(); }}>Plan again</Button>
              </div>
            </div>
          )}
        </Popover>
        <span className="spacer" />
        <Button variant="ghost" onClick={() => void run(api.cancelGoal(goal.id))}>Discard</Button>
      </div>
    </>
  );
}

function PermissionBody({ d, ready, unticked, setUnticked, who, allow, allowFor, dismiss }: {
  d: Decision; ready: boolean; unticked: string[]; setUnticked: (v: string[]) => void; who: { id: string; name: string }[];
  allow: (forEveryone: boolean) => void; allowFor: (agent: string) => void; dismiss: () => void;
}) {
  const none = d.refusals.every((r) => unticked.includes(refusalId(r)));
  return (
    <>
      <div className="work-table">
        {d.refusals.map((r) => {
          const id = refusalId(r);
          const on = !unticked.includes(id);
          return (
            <button key={id} type="button" role="checkbox" aria-checked={on} aria-label={`${r.label}: ${r.command}`} className="row" style={{ width: "100%", gap: 10, padding: "8px 12px" }} onClick={() => setUnticked(on ? [...unticked, id] : unticked.filter((x) => x !== id))}>
              <Icon name={on ? "checkmark.square.fill" : "square"} className={on ? "info" : "faint"} />
              <span className="truncate">{r.label}</span>
              <span className="spacer" />
              <span className="mono dim truncate" title={r.command}>{r.command}</span>
            </button>
          );
        })}
      </div>
      <div className="row wrap">
        <Button variant="default" disabled={none || !ready} title="Adds the rule to the app's allowed list, so no agent is refused it again, and runs each agent again" onClick={() => allow(true)}>
          {d.rules.length === 0 ? `Always allow ${d.rule ?? ""}` : `Always allow these ${d.rules.length}`} <span className="mono" style={{ opacity: 0.7 }}>⏎</span>
        </Button>
        {who.length > 0 && d.rules.length === 0 && (
          <Menu
            items={who.map((a) => ({ title: a.name, onSelect: () => allowFor(a.id) }))}
            trigger={({ toggle }) => <Button variant="outline" disabled={!ready} title="Adds the rule to one agent's own list, so only that agent may use it" onClick={toggle}>Just for… <Icon name="chevron.down" size={10} /></Button>}
          />
        )}
        <Button variant="outline" disabled={none || !ready} title="Runs each agent again with this command allowed for that run only" onClick={() => allow(false)}>Allow once</Button>
        <span className="spacer" />
        <Button variant="ghost" title="I will do these steps myself" onClick={dismiss}>Dismiss</Button>
      </div>
      <span className="caption faint">Pushing is never offered here. Add a rule for it yourself in Settings if you want one.</span>
    </>
  );
}

function AllClear() {
  const working = useSlice("runs").runs.filter((r) => r.status === "running" && !r.external).length;
  return (
    <div className="col" style={{ height: "100%", alignItems: "center", justifyContent: "center", gap: 12, padding: 40, textAlign: "center" }}>
      <span style={{ width: 54, height: 54, borderRadius: "50%", display: "grid", placeItems: "center", color: "var(--success)", background: tint("var(--success)", 14) }}>
        <Icon name="checkmark" size={24} bold />
      </span>
      <h2 style={{ fontSize: "calc(20px * var(--ts))" }}>Nothing needs you</h2>
      <p className="dim">{working === 0 ? "No agent is waiting, and none is working." : `${working} agent${working === 1 ? " is" : "s are"} working. Questions will show up here.`}</p>
      {working > 0 && <Button variant="outline" onClick={() => go("agents")}>See what they are doing</Button>}
    </div>
  );
}
