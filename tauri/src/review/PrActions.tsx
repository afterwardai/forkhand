// The things GitHub lets you do to a pull request, on its page: review it, merge it, mark it ready or draft, update its branch,
// close it. `PRActions.swift`.

import { useEffect, useState } from "react";
import { Button, Chip, Menu, Sheet, Spinner, TextArea, TextField } from "../components";
import * as api from "../lib/api";
import { useAsync } from "../lib/hooks";
import { useSlice } from "../lib/store";
import type { PRAction, PullRequest } from "../lib/types";
import { openRun } from "../lib/ui";
import { sameLogin } from "./logic";
import { ConfirmSheet, perform, startRun, useAgentReady, useMergeMenu } from "./shared";

type Compose = "approve" | "changes" | "comment" | "reviewers";

export function PrActionsBar({ pr }: { pr: PullRequest }) {
  const prs = useSlice("prs");
  const me = useSlice("inbox").githubUser;
  const ready = useAgentReady();
  const [compose, setCompose] = useState<Compose | null>(null);
  const [closing, setClosing] = useState(false);
  const merge = useMergeMenu(pr);
  const busy = prs.actionBusy[pr.number];
  const gone = prs.closed[pr.number];
  const mine = sameLogin(pr.author, me);
  const off = busy !== undefined;
  return (
    <div className="card col" style={{ padding: 12, gap: 10, flex: "none" }}>
      {gone ? (
        <div className="row wrap" style={{ gap: 10 }}>
          <Chip tone={gone === "Merged" ? "good" : "neutral"} dot>{gone}</Chip>
          <span className="dim">{gone === "Merged" ? "You merged this from here." : "You closed this from here."}</span>
          <span className="spacer" />
          {gone === "Closed" && <Button onClick={() => perform(pr.number, "reopen")}>Reopen</Button>}
        </div>
      ) : (
        <div className="row wrap">
          {pr.mergeable === "conflicting" && (
            <Button variant="agent" icon="arrow.triangle.merge" disabled={!ready || off}
              title={`Merges ${pr.base} into this branch in a worktree and has an agent resolve what conflicts. Nothing is pushed until you push it.`}
              onClick={() => void startRun("resolveConflicts", pr.number).then((id) => id && openRun(id))}>
              Resolve conflicts with an agent
            </Button>
          )}
          {pr.isDraft ? (
            <Button variant="default" icon="eye" disabled={off} onClick={() => perform(pr.number, "ready")}>Ready for review</Button>
          ) : (
            <Menu
              items={merge.items}
              trigger={({ toggle }) => (
                <Button icon="arrow.triangle.merge" disabled={off} onClick={toggle}
                  title={pr.mergeable === "conflicting" ? `It conflicts with ${pr.base}; GitHub will refuse until that is resolved.` : "Merge this pull request"}>
                  Merge ▾
                </Button>
              )}
            />
          )}
          <Button icon="checkmark" disabled={off || mine} title={mine ? "You can't approve your own pull request" : "Approve this pull request"} onClick={() => setCompose("approve")}>Approve</Button>
          <Button icon="plusminus" disabled={off || mine} title={mine ? "You can't request changes on your own pull request" : "Ask for changes before this merges"} onClick={() => setCompose("changes")}>Request changes</Button>
          <Button icon="text.bubble" disabled={off} onClick={() => setCompose("comment")}>Comment</Button>
          <Button icon="arrow.triangle.2.circlepath" disabled={off} title={`Bring ${pr.base} into this branch, as GitHub's Update branch does`} onClick={() => perform(pr.number, { updateBranch: { rebase: false } })}>Update branch</Button>
          <Button icon="person.badge.plus" disabled={off} onClick={() => setCompose("reviewers")}>Reviewers</Button>
          {!pr.isDraft && <Button variant="ghost" icon="circle.dashed" disabled={off} onClick={() => perform(pr.number, "draft")}>Convert to draft</Button>}
          <Button variant="ghost" icon="xmark.circle" className="bad" disabled={off} onClick={() => setClosing(true)}>Close</Button>
        </div>
      )}
      {busy !== undefined && <div className="row caption dim"><Spinner />{busy}</div>}
      {compose && <ComposeSheet pr={pr} kind={compose} onClose={() => setCompose(null)} />}
      {merge.element}
      {closing && (
        <ConfirmSheet title={`Close #${pr.number} without merging?`} message="The branch is kept. You can reopen it." confirm="Close pull request" danger
          onConfirm={() => perform(pr.number, "close")} onClose={() => setClosing(false)} />
      )}
    </div>
  );
}

const compositions: Record<Compose, { title: string; hint: string }> = {
  approve: { title: "Approve", hint: "A note is optional." },
  changes: { title: "Request changes", hint: "Say what has to change before this merges." },
  comment: { title: "Comment", hint: "Posted as a comment on the pull request, under your name." },
  reviewers: { title: "Request a review", hint: "GitHub usernames, separated by commas. A team is org/team." },
};

/** Text for a review, a comment, or the names of reviewers to ask. */
function ComposeSheet({ pr, kind, onClose }: { pr: PullRequest; kind: Compose; onClose: () => void }) {
  const [text, setText] = useState("");
  const [names, setNames] = useState<string[]>([]);
  const { data } = useAsync(async () => (kind === "reviewers" ? api.parseReviewers(text) : []), [text, kind]);
  useEffect(() => setNames(data ?? []), [data]);
  const { title, hint } = compositions[kind];
  const action: PRAction =
    kind === "approve" ? { approve: text } : kind === "changes" ? { requestChanges: text } : kind === "comment" ? { comment: text } : { requestReview: names };
  const valid = kind === "approve" || (kind === "reviewers" ? names.length > 0 : text.trim() !== "");
  const send = () => {
    if (!valid) return;
    perform(pr.number, action);
    onClose();
  };
  return (
    <Sheet label={title} onClose={onClose}>
      <div className="review-sheet">
        <h3 className="headline">{title} · #{pr.number}</h3>
        <span className="dim truncate">{pr.title}</span>
        {kind === "reviewers" ? (
          <TextField autoFocus placeholder="ann, bob" aria-label="Reviewers" value={text} onChange={(e) => setText(e.target.value)} onKeyDown={(e) => e.key === "Enter" && send()} />
        ) : (
          <TextArea autoFocus rows={7} aria-label={title} value={text} onChange={(e) => setText(e.target.value)} onKeyDown={(e) => e.key === "Enter" && (e.metaKey || e.ctrlKey) && send()} />
        )}
        <span className="caption faint">{hint}</span>
        <div className="row">
          <span className="spacer" />
          <Button variant="outline" onClick={onClose}>Cancel</Button>
          <Button variant={kind === "changes" ? "destructive" : "default"} disabled={!valid} onClick={send}>{title}</Button>
        </div>
      </div>
    </Sheet>
  );
}
