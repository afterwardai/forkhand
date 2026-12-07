// An agent at work, as the conversation shows it: what it did, a step it has now, and the box that answers its question.
// `GoalRoom.swift`.

import { useState } from "react";
import * as api from "../lib/api";
import { firstLine, tint } from "../lib/format";
import { useRun } from "../lib/hooks";
import { useSlice } from "../lib/store";
import type { FactoryAgent, TaskView } from "../lib/types";
import { run } from "../lib/ui";
import { AgentAvatar, Button, Chip, Icon, PromptField } from "../components";
import { Clock } from "./shared";
import { lastRunId, providerReady } from "./util";

/** What an agent did on the way: its thinking and each tool it used. Open while the step runs; folded to one line afterwards.
 *  A finished run with neither draws nothing, not even its divider. */
export function WorkLog({ runId, live, divider }: { runId: string; live: boolean; divider?: boolean }) {
  const page = useRun(runId);
  const [open, setOpen] = useState(live);
  const steps = (page?.run.events ?? []).filter((e) => e.kind === "tool" || e.kind === "thought");
  if (!live && steps.length === 0) return null;
  const tools = steps.filter((e) => e.kind === "tool").length;
  const count = `${tools} tool call${tools === 1 ? "" : "s"}`;
  return (
    <>
      {divider && <div className="hline muted" />}
      <div className="col" style={{ gap: 4 }}>
        <button type="button" className="row caption dim" style={{ gap: 5 }} aria-expanded={open} onClick={() => setOpen(!open)}>
          <Icon name="chevron.right" size={9} bold style={{ rotate: open ? "90deg" : undefined }} />
          {live ? (steps.length === 0 ? "Starting…" : `Working: ${count}`) : `Worked: ${count}${steps.some((e) => e.kind === "thought") ? ", with thinking" : ""}`}
        </button>
        {open && (
          <div className="col selectable" style={{ gap: 3, paddingLeft: 4 }}>
            {steps.slice(live ? -10 : -60).map((e) => (
              <div key={e.id} className="row" style={{ gap: 6, alignItems: "baseline" }}>
                <Icon name={e.kind === "thought" ? "brain" : "wrench.and.screwdriver"} size={10} className={e.isError ? "bad" : "faint"} />
                {e.kind === "thought" ? (
                  <em className="caption dim work-clamp3">{e.text.slice(0, 400)}</em>
                ) : (
                  <span className="mono truncate">
                    <span className="dim">{e.title} </span>
                    <span className={e.isError ? "bad" : "faint"}>{firstLine(e.text).slice(0, 120)}</span>
                  </span>
                )}
              </div>
            ))}
          </div>
        )}
      </div>
    </>
  );
}

/** An answer box under a question in the thread. */
export function QuickAnswer({ taskId }: { taskId: string }) {
  const ready = providerReady(useSlice("settings"));
  const [text, setText] = useState("");
  const send = () => {
    const answer = text.trim();
    if (!answer || !ready) return;
    void run(api.answerTask(taskId, answer));
    setText("");
  };
  return (
    <div className="row">
      <div className="fill"><PromptField value={text} onChange={setText} onSubmit={send} placeholder="Your answer" minLines={1} maxLines={4} /></div>
      <Button variant="default" size="sm" disabled={!text.trim() || !ready} onClick={send}>Answer</Button>
    </div>
  );
}

/** A step an agent has right now: who, how long, and what it is doing, with its thinking and tool calls as they come. */
export function LiveStep({ task, agent, detailed }: { task: TaskView; agent: FactoryAgent | undefined; detailed: boolean }) {
  const runId = lastRunId(task);
  const page = useRun(runId);
  const summary = useSlice("runs").runs.find((r) => r.id === runId);
  const doing = page?.run.events.findLast((e) => e.kind === "tool" || e.kind === "said");
  const reply = page?.reply;
  return (
    <div className="row" style={{ alignItems: "flex-start", gap: 10, padding: 10, borderRadius: "var(--radius-lg)", background: tint("var(--card)", 60), border: `1px solid ${tint("var(--agent)", 30)}` }}>
      <AgentAvatar id={agent?.id} icon={agent?.icon ?? "sparkles"} size={26} />
      <div className="col fill" style={{ gap: 5 }}>
        <div className="row" style={{ gap: 6 }}>
          <span className="strong">{agent?.name ?? "Agent"}</span>
          {task.step !== undefined && <span className="mono faint">step {task.step}</span>}
          <Chip tone="agent" dot>{summary?.status === "queued" ? "Waiting for a slot" : "Working"}</Chip>
          {summary && <Clock from={summary.startedAt} className="mono faint" />}
        </div>
        <span className="caption dim work-clamp2">{task.title}</span>
        {runId && !detailed && <span className="caption dim truncate">{doing ? `${doing.title} ${firstLine(doing.text)}`.slice(0, 90) : "Starting…"}</span>}
        {runId && detailed && (
          <>
            <WorkLog runId={runId} live />
            {reply && (reply.text || reply.thinking) && (
              <em className="caption dim work-clamp3">{reply.text ? reply.text.slice(-240) : `Thinking: ${reply.thinking.slice(-240)}`}</em>
            )}
          </>
        )}
      </div>
    </div>
  );
}
