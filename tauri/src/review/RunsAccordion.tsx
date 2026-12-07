// The agent runs under a pull request's row. `PRRunsAccordion.swift`.

import { useState } from "react";
import { Button, Icon, ModelLabel, PostChip } from "../components";
import { catalog, useSlice } from "../lib/store";
import type { JobStatus, PullRequest, RunSummary } from "../lib/types";
import { showInRuns } from "../lib/ui";
import { RunJobMenu } from "../runs";
import { shortAge } from "./logic";

const maxShown = 8;

const words: Record<JobStatus, [string, string]> = {
  running: ["Running", "var(--agent)"],
  done: ["Done", "var(--success)"],
  failed: ["Failed", "var(--danger)"],
  queued: ["Queued", "var(--faint)"],
  awaitingApproval: ["Needs you", "var(--warning)"],
};

/** The chevron that opens a row. */
export function RunsToggle({ count, open, toggle }: { count: number; open: boolean; toggle: () => void }) {
  const label = open ? "Hide agent runs" : count === 0 ? "Show agent runs" : `Show ${count} agent run${count === 1 ? "" : "s"}`;
  return (
    <button type="button" className="icon-button" style={{ width: 22, height: 22 }} aria-expanded={open} aria-label={label} title={open ? "Hide agent runs" : "Show agent runs"}
      onClick={(e) => { e.stopPropagation(); toggle(); }}>
      <Icon name={open ? "chevron.down" : "chevron.right"} size={11} />
    </button>
  );
}

export function RunsChip({ count, open, toggle }: { count: number; open: boolean; toggle: () => void }) {
  return (
    <button type="button" className="chip outline" aria-expanded={open} aria-label={open ? "Hide agent runs" : `Show ${count} agent run${count === 1 ? "" : "s"}`}
      onClick={(e) => { e.stopPropagation(); toggle(); }}>
      {count} run{count === 1 ? "" : "s"}
    </button>
  );
}

/** The runs under an expanded row, newest first. Built only for rows that are open. */
export function RunsList({ pr, runs, indent }: { pr: PullRequest; runs: RunSummary[]; indent: number }) {
  const owners = useSlice("runs").owners;
  const agents = useSlice("team").agents;
  const [showAll, setShowAll] = useState(false);
  const sorted = [...runs].sort((a, b) => Date.parse(b.startedAt) - Date.parse(a.startedAt));
  const shown = showAll ? sorted : sorted.slice(0, maxShown);
  return (
    <div className="col review-line" style={{ gap: 0, padding: `0 16px 0 ${indent}px`, background: "var(--card)", flex: "none" }}>
      {sorted.length === 0 ? (
        <div className="row" style={{ padding: "8px 0", gap: 10 }}>
          <span className="dim">No agent has run on this pull request yet.</span>
          <RunJobMenu pr={pr} />
        </div>
      ) : (
        <>
          {shown.map((r) => {
            const [word, color] = words[r.status];
            const chat = r.custom?.templateID === "chat" || r.external !== undefined;
            const name = chat ? r.title : (r.custom?.name ?? catalog().jobKinds.find((k) => k.id === r.kind)?.title ?? r.title);
            const owner = agents.find((a) => a.id === owners[r.id]);
            const model = r.agent?.model ?? r.model;
            const post = r.posts.at(-1);
            return (
              <div key={r.id} className="row action-row caption" role="button" tabIndex={0} title="Open this run" style={{ gap: 10, padding: "5px 0", minHeight: 26 }}
                onClick={() => showInRuns(r.id)} onKeyDown={(e) => e.key === "Enter" && showInRuns(r.id)}>
                <span className="row dim" style={{ gap: 6, width: 84, flex: "none" }}><span className="dot" style={{ color }} />{word}</span>
                <span className="body truncate">{name}</span>
                {model && <span className="faint nowrap"><ModelLabel model={model} size={11} className="caption" /></span>}
                {owner && <span className="row faint nowrap" style={{ gap: 4 }}><Icon name={owner.icon} size={11} />{owner.name}</span>}
                {post && <PostChip post={post} pr={pr.number} />}
                <span className="spacer" />
                {r.costUSD != null && <span className="faint nums">${r.costUSD.toFixed(2)}</span>}
                <span className="faint nums" style={{ width: 34, textAlign: "right", flex: "none" }}>{shortAge(r.startedAt)}</span>
              </div>
            );
          })}
          {sorted.length > shown.length && (
            <Button variant="ghost" size="xs" style={{ alignSelf: "flex-start", margin: "6px 0" }} onClick={() => setShowAll(true)}>Show all {sorted.length} runs</Button>
          )}
        </>
      )}
    </div>
  );
}
