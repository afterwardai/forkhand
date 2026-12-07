// One task's thread: the brief, each attempt, the questions and answers, and the result. A held task is answered here.
// `TaskBoardView.swift`.

import { useState } from "react";
import * as api from "../lib/api";
import { prNumber } from "../lib/format";
import { useRun } from "../lib/hooks";
import { catalog, useSlice } from "../lib/store";
import { openPr, openRun, run } from "../lib/ui";
import { Button, Chip, Markdown, PromptField, Sheet } from "../components";
import { TaskThreadList } from "./TaskThreadList";
import { lastRunId, providerReady } from "./util";
import "./work.css";

export function TaskSheet({ taskId, onClose }: { taskId: string; onClose: () => void }) {
  const tasks = useSlice("factory").tasks;
  const task = tasks.find((t) => t.id === taskId);
  const summary = useSlice("runs").runs.find((r) => r.id === lastRunId(task));
  const ready = providerReady(useSlice("settings"));
  const page = useRun(summary?.id ?? null);
  const [answer, setAnswer] = useState("");
  if (!task) return null;

  const waiting = task.waitingOn.flatMap((id) => tasks.filter((t) => t.id === id));
  // The run whose plan this task is held for, if that is why it waits.
  const plan = task.state === "blocked" && task.hold === "awaiting_approval" && summary?.status === "awaitingApproval" ? summary : undefined;
  const output = page?.run.output ?? "";
  const asking = task.state === "blocked" && task.hold === "needs_input";
  const send = () => {
    const text = answer.trim();
    if (!text || !ready) return;
    void run(api.answerTask(task.id, text));
    setAnswer("");
  };

  return (
    <Sheet label={task.title} width={640} onClose={onClose}>
      <div className="col" style={{ height: 600, maxHeight: "100%", gap: 0 }}>
        <div className="row" style={{ alignItems: "flex-start", gap: 10, padding: 15, flex: "none" }}>
          <div className="col fill" style={{ gap: 4 }}>
            <h2 className="title work-clamp2">{task.title}</h2>
            <div className="row">
              <Chip tone={task.state === "blocked" ? "warn" : task.state === "failed" ? "bad" : task.state === "done" ? "good" : task.state === "claimed" ? "agent" : "neutral"}>
                {catalog().columns.find((c) => c.id === task.column)?.title ?? task.column}
              </Chip>
              {task.prNumber !== undefined && (
                <button type="button" className="mono info" onClick={(e) => { onClose(); openPr(task.prNumber!, { event: e }); }}>{prNumber(task.prNumber)}</button>
              )}
              {waiting.length > 0 && <span className="caption dim truncate">after {waiting.map((t) => `"${t.title}"`).join(", ")}</span>}
            </div>
          </div>
          <Button onClick={onClose}>Done</Button>
        </div>
        <div className="hline" />
        <div className="scroll fill" style={{ padding: "5px 0" }}>
          <TaskThreadList taskId={task.id} />
          {plan && (
            <div className="col" style={{ gap: 6, padding: "6px 18px" }}>
              <span className="strong">The plan</span>
              <div className="inset" style={{ padding: 10 }}><Markdown text={output} /></div>
            </div>
          )}
        </div>
        <div className="hline" />
        <div className="col" style={{ gap: 10, padding: 12, flex: "none" }}>
          {asking && <PromptField value={answer} onChange={setAnswer} onSubmit={send} placeholder="Your answer. The task goes back to the queue with it." minLines={1} maxLines={4} />}
          <div className="row wrap">
            <Button variant="ghost" icon="trash" onClick={() => { void run(api.deleteTask(task.id)); onClose(); }}>Delete</Button>
            <span className="spacer" />
            {summary && <Button variant="outline" icon="arrow.up.right.square" onClick={(e) => { onClose(); openRun(summary.id, { event: e }); }}>Open the run</Button>}
            {plan && (
              <>
                <Button onClick={() => void run(api.rejectPlan(plan.id))}>Decline</Button>
                <Button variant="default" icon="hammer" disabled={!ready || !output} title="The agent writes the change in its own worktree and commits. Nothing is pushed." onClick={() => void run(api.approvePlan(plan.id, output))}>
                  Approve and build
                </Button>
              </>
            )}
            {task.state === "blocked" && (
              <Button variant="outline" icon="pause.circle" title="Cancel the question for now. It moves to Suspended and can be resumed." onClick={() => void run(api.suspendTask(task.id, "Cancelled by you."))}>Suspend</Button>
            )}
            {task.state === "suspended" && <Button variant="default" icon="play.circle" onClick={() => void run(api.resumeTask(task.id))}>Resume</Button>}
            {task.state === "failed" && <Button variant="default" icon="arrow.clockwise" onClick={() => void run(api.retryTask(task.id))}>Try again</Button>}
            {asking && <Button variant="default" icon="paperplane" disabled={!answer.trim() || !ready} onClick={send}>Answer and continue</Button>}
          </div>
        </div>
      </div>
    </Sheet>
  );
}
