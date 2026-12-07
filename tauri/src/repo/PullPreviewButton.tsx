// The top bar's Pull button: a preview of the incoming commits instead of pulling blind, and progress the moment a pull
// starts. `PullPreviewView.swift`.

import { useEffect } from "react";
import { Button, Counter, Icon, Popover, Spinner } from "../components";
import * as api from "../lib/api";
import { plural } from "../lib/format";
import { useSlice } from "../lib/store";
import { run } from "../lib/ui";
import { CommitStatList, Notice, PreviewHeader, RangeSummary } from "./CommitStatRow";

export function PullPreviewButton() {
  const { repo, pulling, behind } = useSlice("repo");
  const label = pulling ? "Pulling…" : "Preview and pull";
  return (
    <Popover
      align="end"
      trigger={({ open, toggle }) => (
        <button
          type="button"
          className="chrome-button"
          style={{ borderLeft: "1px solid var(--border)", minWidth: 40, justifyContent: "center", gap: 4 }}
          aria-expanded={open}
          disabled={!repo || pulling}
          title={pulling ? "Pulling…" : behind > 0 ? `Preview and pull ${plural(behind, "commit")}` : "Check for new commits"}
          aria-label={behind > 0 && !pulling ? `${label}, ${behind} behind` : label}
          onClick={toggle}
        >
          {pulling ? <Spinner label="Pulling" /> : <Icon name="arrow.down" size={15} />}
          {behind > 0 && !pulling && <Counter n={behind} />}
        </button>
      )}
    >
      {(close) => <PullPreview close={close} />}
    </Popover>
  );
}

function PullPreview({ close }: { close: () => void }) {
  const state = useSlice("repo");
  const p = state.pullPreview;
  useEffect(() => void run(api.loadPullPreview()), []);
  const n = p?.totalCommits ?? 0;
  const ahead = p?.ahead ?? 0;
  const clashes = p?.conflictingFiles ?? [];
  const canPull = n > 0 && ahead === 0 && clashes.length === 0 && !state.pullPreviewChecking;
  return (
    <div className="col" style={{ width: 440, gap: 0 }}>
      <PreviewHeader title="Pull from" target={p?.upstream} checking={state.pullPreviewChecking} />
      {p ? (
        <>
          <div className="col" style={{ padding: 12, gap: 10 }}>
            {state.pullPreviewError && <Notice tone="warning">Couldn't check {p.upstream} just now, so this list may be out of date. {state.pullPreviewError}</Notice>}
            {ahead > 0 && (
              <Notice tone="danger">
                Your branch has {plural(ahead, "commit")} that {p.upstream} doesn't have. Pull can only fast-forward, so combine them in a terminal with <code className="mono">git pull --rebase</code>.
              </Notice>
            )}
            {clashes.length > 0 && (
              <Notice tone="warning">
                You have uncommitted changes to {clashes.length === 1 ? "a file" : `${clashes.length} files`} this pull also changes: {clashes.slice(0, 3).join(", ")}
                {clashes.length > 3 ? ` and ${clashes.length - 3} more` : ""}. Commit or stash them first.
              </Notice>
            )}
            {n === 0 ? (
              <div className="row" style={{ gap: 10, padding: "5px 0" }}>
                <Icon name="checkmark.circle.fill" size={20} className="good" />
                <div className="col" style={{ gap: 2 }}>
                  <span style={{ fontWeight: 600 }}>You're up to date</span>
                  <span className="caption dim">Nothing new on {p.upstream}.</span>
                </div>
              </div>
            ) : (
              <RangeSummary commits={n} files={p.files} additions={p.additions} deletions={p.deletions} />
            )}
          </div>
          {n > 0 && <CommitStatList commits={p.commits} total={n} />}
        </>
      ) : state.pullPreviewLoaded && !state.pullPreviewChecking ? (
        <div className="col" style={{ alignItems: "center", textAlign: "center", padding: 20 }}>
          <Icon name="link.badge.plus" size={22} className="dim" />
          <span style={{ fontWeight: 600 }}>This branch isn't linked to a remote branch</span>
          <span className="caption dim">Push it first to publish it. After that you can pull its new commits here.</span>
        </div>
      ) : (
        <div className="row dim" style={{ justifyContent: "center", padding: 22 }}>
          <Spinner />
          Looking for new commits…
        </div>
      )}
      <div className="row" style={{ padding: 10, borderTop: "1px solid var(--border)" }}>
        <span className="spacer" />
        <Button onClick={close}>Cancel</Button>
        <Button variant="default" disabled={!canPull} onClick={() => { close(); void run(api.git({ op: "pull" })); }}>
          {n > 0 ? `Pull ${plural(n, "commit")}` : "Pull"}
        </Button>
      </div>
    </div>
  );
}
