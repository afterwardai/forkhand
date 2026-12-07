// Add a task: which job, on what, the brief, and what it should wait for. `TaskBoardView.swift`.

import { useState, type ReactNode } from "react";
import * as api from "../lib/api";
import { prNumber } from "../lib/format";
import { jobChoices } from "../lib/jobs";
import { useSlice } from "../lib/store";
import { run } from "../lib/ui";
import { Button, Select, Sheet, TextArea, TextField } from "../components";
import { isOpenTask } from "./util";

const Row = ({ label, children }: { label: string; children: ReactNode }) => (
  <div className="row" style={{ gap: 12, alignItems: "flex-start" }}>
    <span className="strong" style={{ width: 96, flex: "none", paddingTop: 5 }}>{label}</span>
    <div className="fill">{children}</div>
  </div>
);

export function TaskComposer({ onClose }: { onClose: () => void }) {
  const tasks = useSlice("factory").tasks;
  const prs = useSlice("prs").pullRequests;
  const [job, setJob] = useState("reviewPR");
  const [pr, setPr] = useState("");
  const [what, setWhat] = useState("");
  const [owns, setOwns] = useState("");
  const [outOfScope, setOutOfScope] = useState("");
  const [doneWhen, setDoneWhen] = useState("");
  const [after, setAfter] = useState("");

  const choices = [...jobChoices(true), ...jobChoices(false)];
  const choice = choices.find((c) => c.id === job) ?? choices[0];
  const incomplete = !choice || (choice.isPr ? pr === "" : !what.trim());
  const add = () => {
    if (!choice || incomplete) return;
    const brief = { what, owns: owns.split(",").map((s) => s.trim()).filter(Boolean), outOfScope, doneWhen };
    void run(api.createTask(choice.id, choice.isPr ? Number(pr) : null, brief, after ? [after] : [], null));
    onClose();
  };

  return (
    <Sheet label="New task" width={600} onClose={onClose}>
      <form className="col" style={{ gap: 14, padding: 22 }} onSubmit={(e) => { e.preventDefault(); add(); }}>
        <h2 className="title">New task</h2>
        <p className="caption dim">It starts when what it waits for is done and an agent is free. Write the brief for someone who has never seen this code.</p>
        <Row label="Job"><Select label="Job" width={280} value={choice?.id ?? ""} options={choices.map((c) => ({ value: c.id, title: c.title }))} onChange={setJob} /></Row>
        {choice?.isPr && (
          <Row label="Pull request">
            <Select
              label="Pull request" width={440} value={pr} onChange={setPr}
              options={[{ value: "", title: "Choose…" }, ...prs.slice(0, 60).map((p) => ({ value: String(p.number), title: `${prNumber(p.number)} ${p.title.slice(0, 60)}` }))]}
            />
          </Row>
        )}
        <Row label={choice?.isPr ? "Note" : "What to do"}>
          <TextArea rows={2} value={what} aria-label={choice?.isPr ? "Note" : "What to do"} placeholder={choice?.isPr ? "Anything the agent should know (optional)" : "What to build, in a sentence or two"} onChange={(e) => setWhat(e.target.value)} />
        </Row>
        {choice?.writes && (
          <>
            <Row label="Owns"><TextField value={owns} aria-label="Owns" placeholder="Folders or files it may change, separated by commas (optional)" onChange={(e) => setOwns(e.target.value)} /></Row>
            <Row label="Out of scope"><TextField value={outOfScope} aria-label="Out of scope" placeholder="What to leave alone (optional)" onChange={(e) => setOutOfScope(e.target.value)} /></Row>
            <Row label="Done when"><TextField value={doneWhen} aria-label="Done when" placeholder="The command or check that proves it works (optional)" onChange={(e) => setDoneWhen(e.target.value)} /></Row>
          </>
        )}
        <Row label="Start after">
          <Select
            label="Start after" width={440} value={after} onChange={setAfter}
            options={[{ value: "", title: "Right away" }, ...tasks.filter(isOpenTask).map((t) => ({ value: t.id, title: t.title.slice(0, 60) }))]}
          />
        </Row>
        <div className="row" style={{ justifyContent: "flex-end" }}>
          <Button onClick={onClose}>Cancel</Button>
          <Button variant="default" type="submit" disabled={incomplete}>Add task</Button>
        </div>
      </form>
    </Sheet>
  );
}
