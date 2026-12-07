// A task's thread as a list: the brief, each attempt, questions, answers and results, oldest first. `TaskBoardView.swift`.

import { useNow } from "../lib/hooks";
import { useSlice } from "../lib/store";
import type { TaskNote } from "../lib/types";
import { Icon } from "../components";
import { relative } from "./util";
import "./work.css";

const looks: Record<string, [string, string]> = {
  brief: ["doc.text", "var(--muted)"], suspended: ["pause.circle", "var(--faint)"], started: ["play.circle", "var(--agent)"],
  question: ["questionmark.circle.fill", "var(--warning)"], answer: ["arrow.left", "var(--accent)"], result: ["checkmark.circle.fill", "var(--success)"],
  failed: ["xmark.octagon.fill", "var(--danger)"], followUp: ["clock", "var(--muted)"],
};

const names: Record<string, string> = {
  started: "Agent", question: "Agent asks", answer: "You answered", result: "Result", failed: "Failed", followUp: "Follow-up", suspended: "Suspended",
};

const label = (n: TaskNote) => (n.kind === "brief" ? `${n.author} asked` : (names[n.kind] ?? n.kind));

export function TaskThreadList({ taskId }: { taskId: string }) {
  const task = useSlice("factory").tasks.find((t) => t.id === taskId);
  const now = useNow();
  return (
    <div>
      {task?.thread.map((n) => {
        const [icon, color] = looks[n.kind] ?? looks.brief!;
        return (
          <div key={n.id} className="row" style={{ alignItems: "flex-start", gap: 10, padding: "7px 18px" }}>
            <span style={{ width: 18, flex: "none", color }}><Icon name={icon} size={14} /></span>
            <div className="col fill" style={{ gap: 3 }}>
              <div className="row" style={{ gap: 6 }}>
                <span className="strong">{label(n)}</span>
                <span className="caption faint">{relative(n.at, now)}</span>
              </div>
              <span className="selectable work-pre">{n.text}</span>
            </div>
          </div>
        );
      })}
    </div>
  );
}
