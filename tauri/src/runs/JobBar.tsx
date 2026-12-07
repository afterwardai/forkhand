// One button per agent job, so a pull request can be reviewed, drawn, scanned or fixed in a click. Each shows where that job stands
// on this one. `JobEditor.swift` (JobBar, JobChip).

import { Button, Icon, postKinds, Spinner } from "../components";
import * as api from "../lib/api";
import { jobChoices, startJob, type JobChoice } from "../lib/jobs";
import { useSlice } from "../lib/store";
import type { JobStatus, PostKind, PullRequest } from "../lib/types";
import { openRun, run as attempt, setUi } from "../lib/ui";
import "./common";
import { latestRun, providerReady } from "./logic";

type State = "idle" | "running" | "waiting" | "done" | "failed";

const stateOf: Record<JobStatus, State> = { running: "running", queued: "running", awaitingApproval: "waiting", failed: "failed", done: "done" };

function JobChip({ title, icon, state, edits, posted, enabled, help, onRun, onOpen }: {
  title: string; icon: string; state: State; edits?: boolean; posted?: PostKind; enabled: boolean; help: string; onRun: () => void; onOpen?: () => void;
}) {
  const open = state === "running" ? "Watch it work" : "Open the last result";
  return (
    <span className={`runs-chip ${state === "running" ? "running" : enabled ? "" : "off"}`}>
      <button type="button" disabled={!enabled} title={help} onClick={onRun}>
        {state === "running" ? <Spinner /> : <Icon name={icon} size={11} />}
        {title}
        {edits && <Icon name="pencil" size={9} className="faint" label="This job edits files in its own worktree" />}
        {state === "done" && <Icon name={posted ? postKinds[posted].icon : "checkmark"} size={9} className="good" label={posted ? postKinds[posted].label : "Done"} />}
        {state === "failed" && <span className="dot bad" role="img" aria-label="Failed" />}
        {state === "waiting" && <span className="dot warn" role="img" aria-label="Waiting" />}
      </button>
      {onOpen && (
        <>
          <span style={{ width: 1, height: 14, background: "var(--border)" }} />
          <button type="button" title={open} aria-label={open} onClick={onOpen} style={{ padding: "0 7px" }}>
            <Icon name={state === "running" ? "text.bubble" : "doc.text"} size={11} className="dim" />
          </button>
        </>
      )}
    </span>
  );
}

export function JobBar({ pr, viewId, onRun }: { pr: PullRequest; viewId: string; onRun?: (runId: string) => void }) {
  const prs = useSlice("prs");
  const runs = useSlice("runs").runs;
  const ready = providerReady(null, useSlice("settings"));
  useSlice("factory");

  const scanning = prs.agentScanning.includes(pr.number);
  // The risk carries only a verdict made for the pull request as it is now.
  const risk = prs.risks[pr.number];
  const scanned = risk ? !!risk.agent : !!prs.agentVerdicts[pr.number];

  const feedback = prs.feedbackSummaries[pr.number];
  const choices = jobChoices(true).filter((c) => {
    // Only offered when there is something to fix.
    if (c.id === "fixCI") return pr.checks === "failing";
    if (c.id === "resolveConflicts") return pr.mergeable === "conflicting";
    if (c.id === "resolveFeedback") return feedback ? feedback.unresolved > 0 || feedback.changes.length > 0 : pr.review === "changesRequested";
    return true;
  });

  const start = async (c: JobChoice) => {
    const id = await startJob(c, pr.number);
    if (!id) return;
    setUi({ selectedJobId: id });
    if (onRun) onRun(id);
    else openRun(id, { from: viewId });
  };

  return (
    <div className="runs-band col" style={{ padding: "8px 14px", background: "var(--card)" }}>
      <div className="row">
        <Icon name="sparkles" size={12} className="agent" />
        <span className="strong">Run with an agent</span>
        <span className="spacer" />
        <Button variant="ghost" size="xs" icon="slider.horizontal.3" title="Edit these jobs or add your own" onClick={() => setUi({ jobEditor: { id: null } })}>Customize</Button>
      </div>
      <div className="row wrap" style={{ gap: 6 }}>
        <JobChip
          title="Risk scan"
          icon="shield.lefthalf.filled"
          state={scanning ? "running" : scanned ? "done" : "idle"}
          enabled={ready && !scanning}
          help={scanning ? "An agent is reading this PR" : scanned ? "Scanned. Click to scan again" : "Have an agent rate how risky merging is"}
          onRun={() => void attempt(api.scanWithAgent(pr.number))}
        />
        {choices.map((c) => {
          const last = latestRun(runs, c.id, pr.number);
          const state = last ? stateOf[last.status] : "idle";
          const kind = last?.posts.at(-1)?.kind;
          const posted = kind && kind in postKinds ? (kind as PostKind) : undefined;
          return (
            <JobChip
              key={c.id}
              title={c.title}
              icon={c.icon}
              state={state}
              edits={c.writes}
              posted={posted}
              enabled={ready && state !== "running"}
              help={c.summary + (posted ? `\n${postKinds[posted].label}.` : "")}
              onRun={() => void start(c)}
              onOpen={last && (() => openRun(last.id, { from: viewId }))}
            />
          );
        })}
      </div>
      {!ready && <span className="caption warn">Add an API key in Settings to run agents.</span>}
    </div>
  );
}
