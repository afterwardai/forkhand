// One run opened as a page of its own. `DrawerStack.swift` (RunDrawer).

import { Button, Chip, Icon, IconButton, PostChip } from "../components";
import { useSlice } from "../lib/store";
import { closeView, openPr, showInRuns } from "../lib/ui";
import { iconOf, labelOf } from "./common";
import { JobResult } from "./JobResult";

const states = {
  running: { text: "Running", tone: "agent", dot: true },
  done: { text: "Done", tone: "good", dot: false },
  failed: { text: "Failed", tone: "bad", dot: false },
  queued: { text: "Queued", tone: "neutral", dot: false },
  awaitingApproval: { text: "Needs approval", tone: "warn", dot: true },
} as const;

export function RunPanel({ runId, viewId }: { runId: string; viewId: string }) {
  const run = useSlice("runs").runs.find((r) => r.id === runId);
  const prs = useSlice("prs");
  if (!run) return null;
  const state = states[run.status];
  const post = run.posts.at(-1);
  const n = run.prNumber;
  const open = n != null && (prs.pullRequests.some((p) => p.number === n) || !!prs.linked[n]);
  return (
    <div className="runs-fill" style={{ background: "var(--background)" }}>
      <div className="runs-bar">
        <Icon name={iconOf(run)} size={13} className="agent" />
        <span className="strong truncate">{labelOf(run)}</span>
        <Chip tone={state.tone} dot={state.dot}>{state.text}</Chip>
        {post && <PostChip post={post} pr={n} />}
        <span className="spacer" />
        {open && <Button variant="outline" size="sm" icon="arrow.triangle.pull" title="Open the pull request" onClick={() => openPr(n!, { from: viewId })}>#{n}</Button>}
        <IconButton icon="arrow.up.forward.square" help="Open in Runs" onClick={() => showInRuns(run.id)} />
        <IconButton icon="xmark" help="Close" onClick={() => closeView(viewId)} />
      </div>
      <JobResult key={runId} runId={runId} />
    </div>
  );
}
