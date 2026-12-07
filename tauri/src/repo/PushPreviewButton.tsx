// The top bar's Push button: a preview of the outgoing commits instead of pushing blind. `PushPreviewView.swift`.

import { useEffect } from "react";
import { Button, Counter, Icon, Popover, Spinner } from "../components";
import * as api from "../lib/api";
import { plural } from "../lib/format";
import { useSlice } from "../lib/store";
import { run } from "../lib/ui";
import { CommitStatList, Notice, PreviewHeader, RangeSummary } from "./CommitStatRow";

export function PushPreviewButton() {
  const { repo, pushing, ahead } = useSlice("repo");
  const label = pushing ? "Pushing…" : "Preview and push";
  return (
    <Popover
      align="end"
      trigger={({ open, toggle }) => (
        <button
          type="button"
          className="chrome-button"
          style={{ borderLeft: "1px solid var(--border)", minWidth: 40, justifyContent: "center", gap: 4 }}
          aria-expanded={open}
          disabled={!repo || pushing}
          title={pushing ? "Pushing…" : ahead > 0 ? `Preview and push ${plural(ahead, "commit")}` : "See what a push would send"}
          aria-label={ahead > 0 && !pushing ? `${label}, ${ahead} ahead` : label}
          onClick={toggle}
        >
          {pushing ? <Spinner label="Pushing" /> : <Icon name="arrow.up" size={15} />}
          {ahead > 0 && !pushing && <Counter n={ahead} />}
        </button>
      )}
    >
      {(close) => <PushPreview close={close} />}
    </Popover>
  );
}

function PushPreview({ close }: { close: () => void }) {
  const state = useSlice("repo");
  const p = state.pushPreview;
  useEffect(() => void run(api.loadPushPreview()).then(() => run(api.loadBranchRules())), []);
  const n = p?.totalCommits ?? 0;
  const first = !!p && !p.upstream;
  const target = p ? (p.upstream ?? `${p.remote}/${p.branch}`) : undefined;
  const rules = p ? (state.branchRules[p.branch] ?? 0) : 0;
  const canPush = n > 0 && (p?.behind ?? 0) === 0 && !state.pushPreviewChecking;
  return (
    <div className="col" style={{ width: 440, gap: 0 }}>
      <PreviewHeader title={first ? "Publish to" : "Push to"} target={target} checking={state.pushPreviewChecking} />
      {p ? (
        <>
          <div className="col" style={{ padding: 12, gap: 10 }}>
            {p.behind > 0 && <Notice tone="danger">{target} has {plural(p.behind, "commit")} you don't have, so GitHub would refuse this push. Pull first.</Notice>}
            {first && n > 0 && (
              <Notice tone="accent" icon="info.circle">
                {p.branch} has never been pushed. This publishes it as {target} and links the two, so later pushes and pulls know where to go.
              </Notice>
            )}
            {rules > 0 && n > 0 && <Notice tone="warning">{rules} rule{rules === 1 ? " applies" : "s apply"} to {p.branch}. The push may be blocked unless you can bypass them.</Notice>}
            {n === 0 ? (
              <div className="row" style={{ gap: 10, padding: "5px 0" }}>
                <Icon name="checkmark.circle.fill" size={20} className="good" />
                <div className="col" style={{ gap: 2 }}>
                  <span style={{ fontWeight: 600 }}>Nothing to push</span>
                  <span className="caption dim">{target} already has every commit on {p.branch}.</span>
                </div>
              </div>
            ) : (
              <RangeSummary commits={n} files={p.files} additions={p.additions} deletions={p.deletions} />
            )}
          </div>
          {n > 0 && <CommitStatList commits={p.commits} total={n} />}
        </>
      ) : state.pushPreviewLoaded ? (
        <div className="col" style={{ alignItems: "center", textAlign: "center", padding: 20 }}>
          <Icon name="arrow.triangle.branch" size={22} className="dim" />
          <span style={{ fontWeight: 600 }}>You aren't on a branch</span>
          <span className="caption dim">Check out a branch, or make one from this commit, to push it.</span>
        </div>
      ) : (
        <div className="row dim" style={{ justifyContent: "center", padding: 22 }}>
          <Spinner />
          Looking at what would be sent…
        </div>
      )}
      <div className="row" style={{ padding: 10, borderTop: "1px solid var(--border)" }}>
        <span className="spacer" />
        <Button onClick={close}>Cancel</Button>
        <Button variant="default" disabled={!canPush} onClick={() => { close(); void run(api.pushPreviewed()); }}>
          {n > 0 ? `${first ? "Publish" : "Push"} ${plural(n, "commit")}` : "Push"}
        </Button>
      </div>
    </div>
  );
}
