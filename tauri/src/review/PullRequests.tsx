// Every open pull request, in the view that suits the question: a flat table grouped by person, the stacks they form, or a canvas of
// which ones may conflict. `PullRequestsView.swift`, with the canvas half of `PRViews.swift` (StacksContent).

import { useState } from "react";
import { EmptyState, SegmentedTabs, Spinner, Toggle } from "../components";
import { useSetting } from "../lib/settings";
import { useSlice } from "../lib/store";
import type { RiskTier } from "../lib/types";
import { ConflictView } from "./ConflictCanvas";
import { liveConflicts } from "./logic";
import { Owners, type StackFilter } from "./Owners";
import { PrError } from "./PrError";

type Mode = "Flat" | "Stacks" | "Canvas";
const choices = <T extends string>(...values: T[]) => values.map((value) => ({ value, title: value }));

export function PullRequests() {
  const prs = useSlice("prs");
  const [mode, setMode] = useSetting<Mode>("prsMode", "Flat");
  const [filter, setFilter] = useState<StackFilter>("All");
  const [minimum, setMinimum] = useState<RiskTier>("low");
  const [stackLines, setStackLines] = useState(true);
  const overlaps = liveConflicts(prs.conflicts).length;
  return (
    <div className="review-fill" style={{ height: "100%" }}>
      <div className="row review-head" style={{ gap: 14 }}>
        <SegmentedTabs items={choices<Mode>("Flat", "Stacks", "Canvas")} value={mode} onChange={setMode} />
        {mode === "Stacks" ? (
          <SegmentedTabs items={choices<StackFilter>("All", "Stacked", "Conflicting")} value={filter} onChange={setFilter} />
        ) : mode === "Canvas" && (
          <>
            <SegmentedTabs<RiskTier> items={[{ value: "low", title: "All overlaps" }, { value: "medium", title: "Medium and up" }, { value: "high", title: "High only" }]} value={minimum} onChange={setMinimum} />
            <span className="row"><Toggle on={stackLines} onChange={setStackLines} label="Stack lines" />Stack lines</span>
          </>
        )}
        <span className="spacer" />
        {prs.riskScanning && <span className="row faint nowrap" style={{ gap: 6 }}><Spinner />Reading files {prs.riskDone}/{prs.riskTotal}</span>}
        <span className="dim nowrap">{prs.pullRequests.length} open</span>
        <span className="dim nowrap">{prs.stacks.filter((s) => s.entries.length > 1).length} stacks</span>
        <span className={`nowrap ${overlaps > 0 ? "warn" : "dim"}`}>{overlaps} overlap</span>
      </div>
      {mode === "Canvas" ? (
        prs.error ? <PrError message={prs.error} />
        : prs.stacks.length === 0 && !prs.loading ? <EmptyState icon="tray" title="No open pull requests" detail="Open PRs on this repository appear here, grouped into stacks." />
        : prs.conflicts.length === 0 && prs.riskScanning ? <div className="empty fill"><Spinner /><span>Reading what each PR changes…</span></div>
        : prs.conflicts.length === 0 ? <EmptyState icon="checkmark.circle" title="No overlaps" detail="No two open PRs change the same files, so none is likely to conflict." />
        : <ConflictView minimum={minimum} showStacks={stackLines} />
      ) : (
        <Owners stacksFilter={mode === "Stacks" ? filter : null} />
      )}
    </div>
  );
}
