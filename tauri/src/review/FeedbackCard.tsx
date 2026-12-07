// What reviewers said about a PR: who approved, who asked for changes, who has been asked, and every comment thread with whether it
// is resolved. One button hands the open ones to an agent. `FeedbackCard.swift`.

import { useState } from "react";
import { Avatar, Button, Chip, Icon, IconButton, Spinner } from "../components";
import * as api from "../lib/api";
import { useSlice } from "../lib/store";
import type { PRFeedback, PrPage, PullRequest, ReviewState, Thread } from "../lib/types";
import { openRun, run, setUi } from "../lib/ui";
import { isActive, relative } from "./logic";
import { openOnGitHub, startRun, useAgentReady } from "./shared";

const states: Record<ReviewState, { text: string; tone: "good" | "bad" | "warn" | "neutral"; icon?: string }> = {
  approved: { text: "Approved", tone: "good", icon: "checkmark" },
  changesRequested: { text: "Changes requested", tone: "bad", icon: "plusminus" },
  requested: { text: "Review requested", tone: "warn", icon: "circle.dashed" },
  commented: { text: "Commented", tone: "neutral", icon: "bubble.left" },
  dismissed: { text: "Dismissed", tone: "neutral" },
};

const GitHubIcon = ({ url }: { url: string }) => <IconButton icon="arrow.up.right.square" help="Open on GitHub" size={11} onClick={() => openOnGitHub(url)} />;

export function FeedbackCard({ pr, page, viewId }: { pr: PullRequest; page: PrPage | undefined; viewId?: string }) {
  const feedback = page?.feedback ?? null;
  const busy = page?.feedbackLoading ?? false;
  const error = page?.feedbackError ?? null;
  if (!feedback && !busy && !error) return null;
  return (
    <section className="card" style={{ flex: "none" }}>
      <Header pr={pr} fb={feedback} viewId={viewId} />
      {feedback ? (
        <>
          <People fb={feedback} />
          <Threads pr={pr} fb={feedback} />
        </>
      ) : error ? (
        <p className="caption warn" style={{ padding: 12 }}>{error}</p>
      ) : (
        <div className="row caption dim" style={{ padding: 12 }}><Spinner />Reading the reviews…</div>
      )}
    </section>
  );
}

function Header({ pr, fb, viewId }: { pr: PullRequest; fb: PRFeedback | null; viewId?: string }) {
  const runs = useSlice("runs").runs;
  const ready = useAgentReady();
  const latest = runs.find((r) => r.prNumber === pr.number && r.kind === "resolveFeedback");
  const running = !!latest && isActive(latest);
  const open = fb?.threads.filter((t) => !t.isResolved).length ?? 0;
  const changes = fb?.reviewers.some((r) => r.state === "changesRequested") ?? false;
  const approved = fb?.reviewers.some((r) => r.state === "approved") ?? false;
  const divided = fb && (open > 0 || fb.reviewers.length > 0);
  return (
    <div className={`row wrap ${divided ? "review-line" : ""}`} style={{ padding: 12, gap: 10 }}>
      <div className="row wrap">
        <h3 className="headline">Feedback</h3>
        {fb && (
          <>
            {open > 0 ? <Chip tone="warn" icon="bubble.left">{open} open</Chip> : fb.threads.length > 0 && <Chip tone="good" icon="checkmark">All resolved</Chip>}
            {changes ? <Chip tone="bad">Changes requested</Chip> : approved && <Chip tone="good" icon="checkmark">Approved</Chip>}
          </>
        )}
        <IconButton icon="arrow.clockwise" help="Read the reviews again" size={11} onClick={() => void run(api.loadFeedback(pr.number, true))} />
      </div>
      <span className="spacer" />
      {fb && (open > 0 || changes) && (
        <Button
          variant="default"
          size="sm"
          icon={running ? undefined : "sparkles"}
          busy={running}
          disabled={!ready}
          title="An agent reads the open comments, fixes each in a worktree on this PR's branch and commits. Nothing is pushed or replied."
          onClick={() => void startRun("resolveFeedback", pr.number).then((id) => id && openRun(id, { from: viewId }))}
        >
          {running ? "Resolving…" : "Ask an agent to resolve"}
        </Button>
      )}
    </div>
  );
}

function People({ fb }: { fb: PRFeedback }) {
  return (
    <>
      {fb.reviewers.map((r) => {
        const chip = states[r.state];
        return (
          <div key={r.login} className="row review-line" style={{ alignItems: "flex-start", gap: 10, padding: "8px 14px" }}>
            <Avatar login={r.login} size={22} />
            <div className="col fill" style={{ gap: 3 }}>
              <div className="row wrap" style={{ gap: 6 }}>
                <span className="strong">{r.login}</span>
                <Chip tone={chip.tone} icon={chip.icon}>{chip.text}</Chip>
                {r.submittedAt && <span className="caption faint">{relative(r.submittedAt)}</span>}
                <span className="spacer" />
                {r.url && <GitHubIcon url={r.url} />}
              </div>
              {r.body && <p className="review-pre">{r.body}</p>}
            </div>
          </div>
        );
      })}
    </>
  );
}

function Threads({ pr, fb }: { pr: PullRequest; fb: PRFeedback }) {
  const [showResolved, setShowResolved] = useState(false);
  const [expanded, setExpanded] = useState<string[]>([]);
  const open = fb.threads.filter((t) => !t.isResolved);
  const resolved = fb.threads.length - open.length;
  const toggle = (id: string) => setExpanded((list) => (list.includes(id) ? list.filter((x) => x !== id) : [...list, id]));
  return (
    <>
      {fb.threads.length > 0 && (
        <div className="row" style={{ padding: "8px 14px" }}>
          <span className="strong">{open.length === 0 ? "No open comments" : `${open.length} open comment thread${open.length === 1 ? "" : "s"}`}</span>
          <span className="spacer" />
          {resolved > 0 && (
            <Button variant="link" size="sm" onClick={() => setShowResolved(!showResolved)}>
              {showResolved ? `Hide ${resolved} resolved` : `Show ${resolved} resolved`}
            </Button>
          )}
        </div>
      )}
      {(showResolved ? fb.threads : open).map((t) => (
        <ThreadRow key={t.id} pr={pr.number} t={t} expanded={expanded.includes(t.id)} toggle={() => toggle(t.id)} />
      ))}
      {showResolved && fb.conversation.map((c, i) => (
        <div key={i} className="col review-line-top" style={{ padding: "8px 14px", gap: 3 }}>
          <span className="caption dim">@{c.author} on the conversation</span>
          <p className="review-pre">{c.body}</p>
        </div>
      ))}
    </>
  );
}

function ThreadRow({ pr, t, expanded, toggle }: { pr: number; t: Thread; expanded: boolean; toggle: () => void }) {
  const long = t.comments.length > 2 || Array.from(t.comments[0]?.body ?? "").length > 280;
  const open = expanded || !long;
  const location = t.line === null ? t.path : `${t.path}:${t.line}`;
  const url = t.comments[0]?.url;
  const cut = (body: string) => {
    const chars = Array.from(body);
    return open || chars.length <= 280 ? body : `${chars.slice(0, 280).join("")}…`;
  };
  return (
    <div className="col review-line-top" style={{ padding: "8px 14px", gap: 6, opacity: t.isResolved ? 0.65 : 1 }}>
      <div className="row">
        <Icon name={t.isResolved ? "checkmark.circle.fill" : "circle.dotted"} size={12} className={t.isResolved ? "good" : "warn"} label={t.isResolved ? "Resolved" : "Unresolved"} />
        <button type="button" className="mono info review-head-path" title="Show this file in the code" onClick={() => setUi({ fullReview: { pr, path: t.path } })}>
          <bdi>{location}</bdi>
        </button>
        {t.isOutdated && <Chip>Outdated</Chip>}
        <span className="spacer" />
        {url && <GitHubIcon url={url} />}
      </div>
      {(open ? t.comments : t.comments.slice(0, 1)).map((c, i) => (
        <div key={i} className="col" style={{ gap: 2 }}>
          <span className="caption dim">@{c.author}</span>
          <p className="review-pre">{cut(c.body)}</p>
        </div>
      ))}
      {long && (
        <Button variant="link" size="sm" style={{ alignSelf: "flex-start" }} onClick={toggle}>
          {open ? "Show less" : `Read all ${t.comments.length} comment${t.comments.length === 1 ? "" : "s"}`}
        </Button>
      )}
    </div>
  );
}
