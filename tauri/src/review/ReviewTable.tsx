// The Review page's list: one box, grouped by why each item needs you, with the action that settles it on the row.
// `ReviewTable.swift`.

import { useState } from "react";
import { Button, IconButton, PostedIcons, Spinner, TagChip, useContextMenu, useElementWidth, Icon, type MenuEntry } from "../components";
import * as api from "../lib/api";
import { prNumber } from "../lib/format";
import { useAsync, useNow } from "../lib/hooks";
import { jobChoices, startJob } from "../lib/jobs";
import { useSlice } from "../lib/store";
import type { InboxItem, InboxKind, JobKind, PullRequest } from "../lib/types";
import { openPr, openRun, run } from "../lib/ui";
import { FeedbackBadges } from "./FeedbackBadges";
import { inboxLook } from "./inboxKinds";
import { clock, isActive, recentRun, shortAge } from "./logic";
import { openOnGitHub, perform, previewStart, useAgentReady } from "./shared";

/** Start a job on a pull request, or see how the run it started is going. Starting one keeps you on the page you are on. */
export function RunQuickAction({ kind, pr, label }: { kind: JobKind; pr: PullRequest; label: string }) {
  const runs = useSlice("runs").runs;
  const ready = useAgentReady();
  const r = recentRun(runs, kind, pr.number);
  const now = useNow(r?.status === "running" ? 1000 : 60_000);
  const title = inboxJobTitle(kind);
  let body;
  if (!r) {
    body = (
      <Button variant="agent" size="xs" icon="sparkles" disabled={!ready} title={ready ? `${title} with an agent. You stay on this page.` : "Add an API key in Settings first"}
        onClick={() => previewStart(kind, [pr])}>{label}</Button>
    );
  } else if (r.status === "running") {
    body = (
      <>
        <button type="button" className="row caption agent-text nums" style={{ gap: 5, color: "var(--agent)" }} title={`${title} is running. Click to watch.`} onClick={() => openRun(r.id)}>
          <Spinner />{clock(r.startedAt, now)}
        </button>
        <Button variant="outline" size="xs" onClick={() => void run(api.stopRun(r.id))}>Stop</Button>
      </>
    );
  } else if (r.status === "queued") {
    body = (
      <>
        <span className="caption dim" title="Starts when an agent slot is free">Queued</span>
        <Button variant="outline" size="xs" onClick={() => void run(api.cancelQueued(r.id))}>Cancel</Button>
      </>
    );
  } else if (r.status === "failed") {
    body = <Button variant="agent" size="xs" icon="arrow.clockwise" title={r.error ?? "The run failed."} onClick={() => previewStart(kind, [pr])}>Retry</Button>;
  } else {
    body = <Button variant="outline" size="xs" icon="checkmark" title={`${title} finished. Open its result.`} onClick={() => openRun(r.id)}>Result</Button>;
  }
  return <span className="row nowrap" style={{ gap: 6 }} onClick={(e) => e.stopPropagation()}>{body}</span>;
}

const inboxJobTitle = (kind: JobKind) => jobChoices(true).find((c) => c.kind === kind)?.title ?? kind;

const groupTitle = (kind: InboxKind) => (kind === "readyToMerge" ? "Approved, not merged" : inboxLook(kind).title);

export function SizeBar({ add, del }: { add: number; del: number }) {
  const share = add + del > 0 ? (add / (add + del)) * 100 : 100;
  return (
    <span className="col micro nums" style={{ width: 92, flex: "none", alignItems: "flex-end", gap: 3 }} aria-label={`${add} added, ${del} removed`}>
      <span className="row" style={{ gap: 5 }}>
        <span className="good">+{add.toLocaleString("en-US")}</span>
        <span className="bad">−{del.toLocaleString("en-US")}</span>
      </span>
      <span style={{ width: 76, height: 3, borderRadius: 2, background: `linear-gradient(to right, var(--success) ${share}%, var(--danger) ${share}%)` }} />
    </span>
  );
}

export function ReviewTable({ items, selected, onSelect, collapsed, toggle }: {
  items: InboxItem[]; selected: string | null; onSelect: (id: string) => void; collapsed: InboxKind[]; toggle: (kind: InboxKind) => void;
}) {
  const inbox = useSlice("inbox");
  const fleetLoading = useSlice("fleet").loading;
  const runs = useSlice("runs").runs;
  const slots = useSlice("factory").config.slots;
  const ready = useAgentReady();
  const [ref, width] = useElementWidth<HTMLDivElement>();
  const [query, setQuery] = useState("");
  const { data: groups } = useAsync(() => api.inboxGroups(), [items]);
  const menu = useContextMenu();
  /** Beside an open item the list is a narrow column: the row keeps its two icons and drops the worded button. */
  const narrow = width > 0 && width < 640;

  const q = query.trim().toLowerCase();
  const matches = (i: InboxItem) =>
    !q || i.title.toLowerCase().includes(q) || i.detail.toLowerCase().includes(q) || (!!i.pr && `#${i.pr.number} ${i.pr.head}`.toLowerCase().includes(q));
  const shown = items.filter(matches);
  const free = Math.max(Math.max(slots, 1) - runs.filter((r) => r.status === "running").length, 0);
  const todo = shown.flatMap((i) => (i.kind === "conflicts" && i.pr && !runs.some((r) => r.prNumber === i.pr!.number && r.kind === "resolveConflicts" && isActive(r)) ? [i.pr] : []));
  const k = Math.min(Math.max(free, 1), todo.length, 4);

  const rowProps = { narrow, runs, selected, onSelect, menu, blockers: groups?.blockers ?? {} };

  return (
    <div ref={ref} className="review-fill" style={{ gap: 14, padding: narrow ? "18px 12px 16px" : "18px 24px 16px" }}>
      <div className="row wrap" style={{ gap: 10 }}>
        <h1 style={{ fontSize: "calc(22px * var(--ts))", letterSpacing: "-0.02em", fontWeight: 400 }}>Review</h1>
        <TagChip>{query === "" ? `${items.length} need${items.length === 1 ? "s" : ""} you` : `${shown.length} match`}</TagChip>
        {(inbox.loading || fleetLoading) && <Spinner />}
        <span className="spacer" />
        <label className="review-search" style={{ width: narrow ? 160 : 280 }}>
          <Icon name="magnifyingglass" size={12} className="faint" />
          <input placeholder="Filter by title, number or branch" aria-label="Filter by title, number or branch" value={query} onChange={(e) => setQuery(e.target.value)} />
          {query && <IconButton icon="xmark.circle.fill" help="Clear the filter" size={12} onClick={() => setQuery("")} />}
        </label>
        {todo.length > 0 && !narrow && (
          <Button variant="agent" icon="plus" disabled={!ready} title="Shows what the agents will do and cost, then starts one on each conflict"
            onClick={() => previewStart("resolveConflicts", todo.slice(0, k))}>Fix {k} now</Button>
        )}
        {inbox.dismissed > 0 && (
          <Button variant="ghost" size="sm" onClick={() => void run(api.restoreDismissed())}>Bring back {inbox.dismissed} dismissed</Button>
        )}
      </div>
      <div className="review-table">
        {shown.length === 0 && items.length > 0 ? (
          <div className="col" style={{ padding: 18, gap: 8, alignItems: "flex-start" }}>
            <span className="strong">Nothing matches “{query}”</span>
            <span className="dim">Check the number or the branch name, or clear the filter to see all {items.length}.</span>
            <Button variant="outline" size="sm" onClick={() => setQuery("")}>Clear filter</Button>
          </div>
        ) : (
          <div className="scroll fill">
            {groups?.members.map(({ kind, items: members }) => {
              // A pull request sent back, or approved and still open, is listed under that heading whatever else is wrong with it.
              const group = members.filter(matches);
              if (group.length === 0) return null;
              const open = !collapsed.includes(kind);
              const look = inboxLook(kind);
              return (
                <div key={kind}>
                  <button type="button" className="review-group" aria-expanded={open} onClick={() => toggle(kind)}>
                    <Icon name={open ? "chevron.down" : "chevron.right"} size={9} bold className="faint" />
                    <span style={{ width: 8, height: 8, borderRadius: 2, background: look.color, flex: "none" }} />
                    <span className="strong nowrap">{groupTitle(kind)}</span>
                    <span className="caption dim">{group.length}</span>
                    {!narrow && <span className="caption faint truncate">{look.hint}</span>}
                  </button>
                  {(open || query !== "") && group.map((item) =>
                    item.pr
                      ? <PrRow key={item.id} item={item} pr={item.pr} group={kind} {...rowProps} />
                      : <WorktreeRow key={item.id} item={item} {...rowProps} />)}
                </div>
              );
            })}
          </div>
        )}
      </div>
      {menu.element}
    </div>
  );
}

interface RowProps {
  narrow: boolean;
  selected: string | null;
  onSelect: (id: string) => void;
  menu: ReturnType<typeof useContextMenu>;
}

const dismiss = (id: string) => void run(api.dismissInbox(id));

function PrRow({ item, pr, group, narrow, menu, blockers, runs }: RowProps & {
  item: InboxItem; pr: PullRequest; group: InboxKind; blockers: Record<number, string>; runs: ReturnType<typeof useSlice<"runs">>["runs"];
}) {
  const prs = useSlice("prs");
  const tier = prs.risks[pr.number]?.tier;
  const kind: InboxKind = group === "readyToMerge" ? (pr.mergeable === "conflicting" ? "conflicts" : pr.checks === "failing" ? "ciFailing" : "readyToMerge") : group;
  const job: [JobKind, string] | null =
    kind === "conflicts" ? ["resolveConflicts", "Resolve"] : kind === "ciFailing" ? ["fixCI", "Fix CI"]
    : kind === "changesRequested" ? ["resolveFeedback", "Resolve"] : kind === "reviewRequested" ? ["reviewPR", "Review"] : null;
  const live = !!job && !!recentRun(runs, job[0], pr.number);

  const entries: MenuEntry[] = [
    ...(pr.url ? [{ title: "Open on GitHub", onSelect: () => openOnGitHub(pr.url!) }] : []),
    { title: "Open details", onSelect: () => openPr(pr.number) },
    { submenu: "Run job", items: jobChoices(true).map((c) => ({ title: c.title, icon: c.icon, onSelect: () => void startJob(c, pr.number) })) },
    "divider",
    { title: "Dismiss until it changes", onSelect: () => dismiss(item.id) },
  ];

  return (
    <div className="review-row" role="button" tabIndex={0} onClick={(e) => openPr(pr.number, { event: e })} onKeyDown={(e) => e.key === "Enter" && openPr(pr.number)}
      onContextMenu={menu.open(entries)}>
      <span className="dot" style={{ color: pr.isDraft && kind !== "conflicts" ? "var(--faint)" : inboxLook(group).color }} title={pr.isDraft ? "Draft" : groupTitle(group)} />
      <div className="col fill" style={{ gap: 3 }}>
        <span className="review-clamp" style={{ WebkitLineClamp: 2, fontWeight: 500 }}>{pr.title}</span>
        <div className="row" style={{ minWidth: 0 }}>
          <span className="mono faint truncate">{prNumber(pr.number)} {pr.head}</span>
          <PostedIcons pr={pr.number} />
          <FeedbackBadges pr={pr} />
          {group === "readyToMerge" && blockers[pr.number] && <span className="caption warn truncate">{blockers[pr.number]}</span>}
        </div>
      </div>
      {pr.checks === "failing" && kind !== "ciFailing" && <TagChip tone="bad">Checks failing</TagChip>}
      {tier === "high" ? <TagChip tone="bad">High risk</TagChip> : tier === "medium" && <TagChip tone="warn">Medium risk</TagChip>}
      {pr.review === "changesRequested" && kind !== "changesRequested" && <TagChip tone="bad">Changes requested</TagChip>}
      {!narrow && <SizeBar add={pr.additions} del={pr.deletions} />}
      <span className="micro nums faint" style={{ width: 30, textAlign: "right", flex: "none" }}>{item.date ? shortAge(item.date) : ""}</span>
      <div className={`row review-reveal ${live ? "shown" : ""}`} style={{ width: narrow ? 60 : 196, flex: "none", justifyContent: "flex-end", gap: 4 }} onClick={(e) => e.stopPropagation()}>
        {!narrow && (job ? (
          <RunQuickAction kind={job[0]} pr={pr} label={job[1]} />
        ) : kind === "needsRestack" ? (
          <Button variant="outline" size="xs" icon="arrow.triangle.2.circlepath" disabled={prs.actionBusy[pr.number] !== undefined} title={`Bring ${pr.base} into this branch on GitHub`}
            onClick={() => perform(pr.number, { updateBranch: { rebase: false } })}>Update</Button>
        ) : kind === "readyToMerge" && (
          <Button variant="outline" size="xs" icon="arrow.triangle.merge" title="Open it to merge" onClick={(e) => openPr(pr.number, { event: e })}>Merge…</Button>
        ))}
        <IconButton icon="eye" help="Open this pull request" onClick={(e) => openPr(pr.number, { event: e })} />
        <IconButton icon="bell.slash" help="Dismiss until it changes" onClick={() => dismiss(item.id)} />
      </div>
    </div>
  );
}

function WorktreeRow({ item, narrow, selected, onSelect }: RowProps & { item: InboxItem }) {
  const on = item.id === selected;
  return (
    <div className={`review-row ${on ? "selected" : ""}`} role="button" tabIndex={0} onClick={() => onSelect(item.id)} onKeyDown={(e) => e.key === "Enter" && onSelect(item.id)}>
      <span className="dot" style={{ color: inboxLook(item.kind).color }} />
      <div className="col fill" style={{ gap: 3 }}>
        <span className="truncate" style={{ fontWeight: 500 }}>{item.title}</span>
        <span className="caption faint truncate">{item.detail}</span>
      </div>
      <span className="micro nums faint" style={{ width: 30, textAlign: "right", flex: "none" }}>{item.date ? shortAge(item.date) : ""}</span>
      <div className={`row review-reveal ${on ? "shown" : ""}`} style={{ width: narrow ? 60 : 196, flex: "none", justifyContent: "flex-end", gap: 4 }} onClick={(e) => e.stopPropagation()}>
        {!narrow && item.worktreePath && <Button variant="outline" size="xs" icon="folder" onClick={() => void run(api.openPath(item.worktreePath!))}>Open folder</Button>}
        <IconButton icon="eye" help="See what is in it" onClick={() => onSelect(item.id)} />
        <IconButton icon="bell.slash" help="Dismiss until it changes" onClick={() => dismiss(item.id)} />
      </div>
    </div>
  );
}
