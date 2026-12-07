// The Review page: everything that needs you. Pull requests open on their own page; only items without one (agent worktrees) are read
// beside the list. `InboxView.swift`.

import { useEffect, useState } from "react";
import { AgentTag, BranchRef, Box, Button, EmptyState, Icon, Menu, IconButton, ResizeHandle, Spinner, StatusPill, useElementWidth, useResizable, isMac } from "../components";
import * as api from "../lib/api";
import { useAsync } from "../lib/hooks";
import { useSlice } from "../lib/store";
import type { InboxItem, InboxKind } from "../lib/types";
import { openRepository, run } from "../lib/ui";
import { IntentCard } from "./IntentCard";
import { runningIn } from "./logic";
import { Why } from "./PrPage";
import { ReviewTable } from "./ReviewTable";
import { copyThen } from "./shared";

export function Review() {
  const inbox = useSlice("inbox");
  const fleet = useSlice("fleet");
  const repo = useSlice("repo").repo;
  const [ref, width] = useElementWidth<HTMLDivElement>();
  const list = useResizable("inboxWidth", 380, 300, 560, 1);
  const [chosen, setChosen] = useState<string | null>(null);
  const [collapsed, setCollapsed] = useState<InboxKind[]>(["unpushedWork", "idleChanges"]);
  const path = repo?.path ?? "";

  useEffect(() => void run(api.loadInbox()), [path]);

  const items = inbox.items;
  // Derived, so an item that is dismissed, merged or fixed also stops being selected.
  const selected = items.find((i) => i.id === chosen && !i.pr);
  const compact = width > 0 && width < 820;
  const listWidth = Math.min(list.width, width * 0.45);
  const toggle = (kind: InboxKind) => setCollapsed((c) => (c.includes(kind) ? c.filter((k) => k !== kind) : [...c, kind]));

  return (
    <div ref={ref} className="review-split">
      {(!compact || !selected) && (
        <>
          <div className="review-fill" style={compact || !selected ? undefined : { flex: "none", width: listWidth }}>
            {items.length === 0 || inbox.githubUser === null ? (
              <>
                <div className="row review-line" style={{ padding: "11px 16px", flex: "none" }}>
                  <h1 className="title">Review</h1>
                  {items.length > 0 && <span className="counter">{items.length}</span>}
                  {(inbox.loading || fleet.loading) && <Spinner />}
                  <span className="spacer" />
                  {inbox.dismissed > 0 && (
                    <Menu align="end" items={[{ title: `Bring back ${inbox.dismissed} dismissed`, onSelect: () => void run(api.restoreDismissed()) }]}
                      trigger={({ toggle: open }) => <IconButton icon="ellipsis" help="More actions" onClick={open} />} />
                  )}
                </div>
                {inbox.githubUser === null && inbox.loading ? (
                  <div className="empty fill"><Spinner label="Loading" /></div>
                ) : inbox.githubUser === null ? (
                  <EmptyState icon="person.crop.circle.badge.exclamationmark" title="Can't tell who you are on GitHub" detail="Run `gh auth login` in Terminal, then reopen this tab." />
                ) : (
                  <EmptyState icon="checkmark.circle" title="Nothing needs you"
                    detail={fleet.loading ? "Still checking your agent worktrees…" : "No reviews waiting, nothing red, no conflicts, no unpushed agent work."} />
                )}
              </>
            ) : (
              <ReviewTable items={items} selected={chosen} onSelect={setChosen} collapsed={collapsed} toggle={toggle} />
            )}
          </div>
          {!compact && selected && <ResizeHandle {...list.handle} />}
        </>
      )}
      {selected && (
        <div className="review-fill" style={{ minWidth: 0 }}>
          {compact && (
            <div className="row review-line" style={{ height: 32, flex: "none", padding: "0 14px", background: "var(--card)" }}>
              <button type="button" className="row info" onClick={() => setChosen(null)}><Icon name="chevron.left" size={11} />Inbox</button>
            </div>
          )}
          <WorktreeDetailPane key={selected.id} item={selected} onDismiss={() => { void run(api.dismissInbox(selected.id)); setChosen(null); }} />
        </div>
      )}
    </div>
  );
}

function WorktreeDetailPane({ item, onDismiss }: { item: InboxItem; onDismiss: () => void }) {
  const entry = useSlice("fleet").entries.find((e) => e.path === item.worktreePath);
  const running = useSlice("fleet").running;
  const sessions = useSlice("sessions");
  const [copied, setCopied] = useState(false);

  useEffect(() => {
    if (!sessions.loaded && !sessions.loading) void run(api.loadSessions());
  }, [sessions.loaded, sessions.loading]);
  const { data } = useAsync(async () => (entry ? api.worktreeSessions(entry.path, entry.branch) : []), [entry?.path, entry?.branch, sessions.sessions]);

  const copyPrompt = async () => {
    if (!entry) return;
    const text = await run(api.agentPromptWorktree(entry.path));
    if (text) copyThen(text, setCopied);
  };
  const path = item.worktreePath;

  return (
    <div className="scroll fill">
      <div className="col" style={{ gap: 16, padding: 13 }}>
        <div className="col">
          <h2 className="title selectable">{item.title}</h2>
          {entry && (
            <div className="row wrap">
              {entry.branch && <BranchRef name={entry.branch} />}
              {entry.agent && <AgentTag kind={entry.agent} />}
              <StatusPill status={entry.status} running={runningIn(running, entry)?.kind} />
            </div>
          )}
          {entry?.lastSubject && <span className="caption dim">Last commit: {entry.lastSubject}</span>}
        </div>
        <Why item={item} />
        {entry && <IntentCard sessions={data ?? []} loading={sessions.loading || !sessions.loaded || !data} />}
        <div className="row wrap">
          <Button variant="default" icon={copied ? "checkmark" : "sparkles"} onClick={() => void copyPrompt()}>{copied ? "Copied" : "Copy prompt for an agent"}</Button>
          {path && (
            <>
              <Button icon="rectangle.stack" onClick={() => void openRepository(path)}>Open worktree</Button>
              <Button icon="folder" onClick={() => void run(api.revealPath(path))}>{isMac ? "Reveal in Finder" : "Show in folder"}</Button>
            </>
          )}
          <span className="spacer" />
          <Button icon="eye.slash" onClick={onDismiss}>Dismiss</Button>
        </div>
        {entry && entry.dirtyFiles.length > 0 && (
          <Box title="Uncommitted files" count={entry.dirtyFiles.length}>
            {entry.dirtyFiles.slice(0, 40).map((f) => (
              <div key={f} className="mono review-line row" style={{ minHeight: 27, padding: "0 14px" }}>
                <span className="review-head-path" title={f}><bdi>{f}</bdi></span>
              </div>
            ))}
          </Box>
        )}
      </div>
    </div>
  );
}
