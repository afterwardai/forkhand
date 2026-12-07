// A task on the board, and the tag that says which goal it is a step of. `TaskBoardView.swift`.

import * as api from "../lib/api";
import { prNumber } from "../lib/format";
import { useNow } from "../lib/hooks";
import { useSlice } from "../lib/store";
import type { FactoryTask } from "../lib/types";
import { run, setUi, useUi } from "../lib/ui";
import { AgentAvatar, Chip, Icon, LaneCard, useContextMenu } from "../components";
import { PrText, useAgents } from "./shared";
import { useJobTitle } from "./taskParts";
import { relative } from "./util";

export function TaskCard({ taskId }: { taskId: string }) {
  const tasks = useSlice("factory").tasks;
  const task = tasks.find((t) => t.id === taskId);
  const { find } = useAgents();
  const jobTitle = useJobTitle();
  const menu = useContextMenu();
  const now = useNow();
  if (!task) return null;
  const waiting = task.waitingOn.flatMap((id) => tasks.filter((t) => t.id === id));
  const agent = find(task.agent);
  const title = jobTitle(task.job);
  const last = task.thread.at(-1);
  const edge = task.state === "blocked" ? "var(--warning)" : task.state === "claimed" ? "var(--agent)" : task.state === "failed" ? "var(--danger)" : "var(--border)";
  return (
    <>
      <LaneCard
        edge={edge}
        style={{ cursor: "pointer" }}
        role="button"
        tabIndex={0}
        onClick={() => setUi({ openTaskId: task.id })}
        onKeyDown={(e) => e.key === "Enter" && setUi({ openTaskId: task.id })}
        onContextMenu={menu.open([
          ...(task.state === "failed" ? [{ title: "Try again", onSelect: () => void run(api.retryTask(task.id)) }] : []),
          { title: "Delete task", danger: true, onSelect: () => void run(api.deleteTask(task.id)) },
        ])}
      >
        <div className="col" style={{ gap: 7 }}>
          <div className="row" style={{ gap: 6 }}>
            {agent && <span title={agent.name} style={{ display: "inline-flex" }}><AgentAvatar id={agent.id} icon={agent.icon} size={18} /></span>}
            <StateChip task={task} title={title} />
            {task.prNumber !== undefined && <PrText pr={task.prNumber} className="mono nums faint">{prNumber(task.prNumber)}</PrText>}
            <span className="spacer" />
            {task.runIDs.length > 1 && <span className="caption faint nowrap">attempt {task.runIDs.length}</span>}
          </div>
          <span className="strong work-clamp2">{task.title}</span>
          <GoalTag task={task} />
          {task.question && task.state === "blocked" ? (
            <span className="caption warn work-clamp3">{task.question}</span>
          ) : waiting.length > 0 ? (
            <div className={`row caption ${task.stuck ? "bad" : "dim"}`} style={{ gap: 5, alignItems: "flex-start" }}>
              <Icon name={task.stuck ? "exclamationmark.triangle" : "arrow.turn.down.right"} size={12} />
              <span className="work-clamp2">
                {task.stuck ? `Needs "${waiting[0]!.title}", which failed` : `After "${waiting[0]!.title}"${waiting.length > 1 ? ` and ${waiting.length - 1} more` : ""}`}
              </span>
            </div>
          ) : task.followUp && task.state === "ready" ? (
            <div className="row caption dim" style={{ gap: 5 }}><Icon name="clock" size={12} />Runs {relative(task.followUp.due, now)}</div>
          ) : last && (last.kind === "result" || last.kind === "failed") ? (
            <span className={`caption work-clamp2 ${last.kind === "failed" ? "bad" : "dim"}`}>{last.text}</span>
          ) : null}
        </div>
      </LaneCard>
      {menu.element}
    </>
  );
}

function StateChip({ task, title }: { task: FactoryTask; title: string }) {
  switch (task.state) {
    case "claimed": return <Chip tone="agent" dot>{title}</Chip>;
    case "blocked": return <Chip tone="warn" dot>{task.hold === "awaiting_approval" ? "Needs approval" : "Question"}</Chip>;
    case "failed": return <Chip tone="bad">Failed</Chip>;
    case "done": return <Chip tone="good" icon="checkmark">{title}</Chip>;
    case "ready": return <Chip>{title}</Chip>;
    case "suspended": return <Chip icon="pause.circle">Suspended</Chip>;
  }
}

/** Which goal a task is a step of. Choosing it shows the board for that goal. */
export function GoalTag({ task }: { task: FactoryTask }) {
  const goal = useSlice("factory").goals.find((g) => g.id === task.goalID);
  const focused = useUi((s) => s.focusedGoalId);
  if (!goal || focused === goal.id) return null;
  return (
    <button type="button" className="row caption agent" style={{ gap: 5 }} title="Show only this goal on the board" onClick={(e) => { e.stopPropagation(); setUi({ focusedGoalId: goal.id }); }}>
      <Icon name="target" size={12} />
      <span className="truncate">{task.step !== undefined ? `Step ${task.step} · ` : ""}{goal.title}</span>
    </button>
  );
}
