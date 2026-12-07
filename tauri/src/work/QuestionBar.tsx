// Shown on a run whose task is held for an answer: the question, and a place to answer it. `TaskBoardView.swift`.

import { useState } from "react";
import * as api from "../lib/api";
import { tint } from "../lib/format";
import { useSlice } from "../lib/store";
import { run } from "../lib/ui";
import { Button, Icon, PromptField } from "../components";
import { providerReady } from "./util";
import "./work.css";

export function QuestionBar({ taskId }: { taskId: string }) {
  const task = useSlice("factory").tasks.find((t) => t.id === taskId);
  const ready = providerReady(useSlice("settings"));
  const [answer, setAnswer] = useState("");
  if (!task) return null;
  const send = () => {
    const text = answer.trim();
    if (!text || !ready) return;
    void run(api.answerTask(taskId, text));
    setAnswer("");
  };
  return (
    <div className="col" style={{ flex: "none", padding: "10px 16px", background: tint("var(--warning)", 8), borderBottom: "1px solid var(--border)" }}>
      <div className="row strong warn" style={{ gap: 6 }}><Icon name="questionmark.circle.fill" />The agent stopped to ask you</div>
      <span className="selectable work-pre">{task.question}</span>
      <div className="row" style={{ alignItems: "flex-end" }}>
        <div className="fill"><PromptField value={answer} onChange={setAnswer} onSubmit={send} placeholder="Your answer" minLines={1} maxLines={3} /></div>
        <Button variant="default" icon="paperplane" disabled={!answer.trim() || !ready} onClick={send}>Answer and continue</Button>
      </div>
      <span className="caption dim">The task goes back to the queue with your answer. A job that edits carries on in the same worktree, so its work so far is kept.</span>
    </div>
  );
}
