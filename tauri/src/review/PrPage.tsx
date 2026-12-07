// A pull request as a page, laid out the way GitHub lays one out: the title and state on top, tabs for the overview, commits, checks
// and files, a box that says what stands between it and a merge, the description, the conversation, and a side column.
// `PRPage.swift`, with the parts of `InboxView.swift` (PRDetailPane) the page uses.

import { useEffect, useState, type ReactNode } from "react";
import {
  Adaptive, Avatar, Box, Button, Chip, DiffStat, EmptyState, Icon, IconButton, Markdown, PostedIcons, Spinner, ThinBar,
  UnderlineTabs, useElementWidth,
} from "../components";
import * as api from "../lib/api";
import { useAsync, usePr } from "../lib/hooks";
import { useSlice } from "../lib/store";
import type { InboxItem, PRDetail, PrPage as Page, PullRequest, ReviewState } from "../lib/types";
import { closeView, openPr, openRepository, openRun, pullRequest, run } from "../lib/ui";
import { CommitsCard } from "../repo";
import { JobBar, PrChat, RunJobMenu, RunsWorkspace } from "../runs";
import { FeedbackCard } from "./FeedbackCard";
import { inboxLook } from "./inboxKinds";
import { IntentCard } from "./IntentCard";
import { LiveBadge } from "./LiveBadge";
import { mergeState, relative } from "./logic";
import { PrActionsBar } from "./PrActions";
import { PrShip } from "./PrShip";
import { RelatedBar } from "./RelatedBar";
import { ReviewSplit } from "./ReviewSplit";
import { RiskCard } from "./RiskCard";
import { copyThen, openOnGitHub, startRun, useAgentReady, usePrUrl } from "./shared";

type Tab = "overview" | "commits" | "checks" | "files" | "runs";

export function PrPage({ number, viewId, embedded }: { number: number; viewId: string; embedded?: boolean }) {
  useSlice("prs");
  const pr = pullRequest(number);
  if (!pr) return <EmptyState title={`Pull request #${number} isn't loaded. It may be closed or in another repository.`} />;
  return <Loaded key={number} pr={pr} viewId={viewId} embedded={embedded} />;
}

function Loaded({ pr, viewId, embedded }: { pr: PullRequest; viewId: string; embedded?: boolean }) {
  const page = usePr(pr.number);
  const runCount = useSlice("runs").runs.filter((r) => r.prNumber === pr.number).length;
  const [ref, width] = useElementWidth<HTMLDivElement>();
  const [tab, setTab] = useState<Tab>("overview");
  const [chosen, setChosen] = useState<string | null>(null);
  /** The same page in a narrow pane: smaller margins, the three meters stacked, short tab names, and the file list above the diff. */
  const compact = width > 0 && width < 640;
  const detail = page?.detail ?? null;

  useEffect(() => {
    void (async () => {
      await run(api.loadPrDetail(pr.number));
      await run(api.loadFeedback(pr.number, false));
      await run(api.loadPrCommits(pr.number, false));
    })();
  }, [pr.number]);

  const failing = detail?.failing.length ?? 0;
  const tabs = [
    { value: "overview" as const, title: "Overview" },
    { value: "commits" as const, title: "Commits", count: page?.commits?.length },
    { value: "checks" as const, title: "Checks", count: failing > 0 ? failing : null },
    { value: "files" as const, title: compact ? "Files" : "Files changed", count: detail?.files.length },
    { value: "runs" as const, title: compact ? "Runs" : "Agent runs", count: runCount > 0 ? runCount : null },
  ];

  return (
    <div ref={ref} className={`review-fill ${compact ? "review-compact" : ""}`} style={{ height: "100%", background: "var(--background)" }}>
      <Header pr={pr} viewId={viewId} embedded={embedded} />
      <div className="review-tabs"><UnderlineTabs items={tabs} value={tab} onChange={setTab} /></div>
      <div className="review-fill">
        {tab === "overview" ? (
          <Overview pr={pr} page={page} viewId={viewId} compact={compact} showChecks={() => setTab("checks")} />
        ) : tab === "commits" ? (
          <div className="review-scroll">
            <div className="review-column">
              <CommitsCard pr={pr} />
              {!page?.commits?.length && <p className="dim" style={{ textAlign: "center", padding: "24px 0" }}>{page?.commitsLoading ? "Reading the commits…" : "No commits were found."}</p>}
            </div>
          </div>
        ) : tab === "checks" ? (
          <ChecksTab pr={pr} detail={detail} />
        ) : tab === "files" ? (
          <ReviewSplit pr={pr} selected={chosen} onSelect={setChosen} listDefault={280} stacked={compact} />
        ) : (
          <RunsWorkspace pr={pr} viewId={viewId} stacked={compact} />
        )}
      </div>
    </div>
  );
}

function Header({ pr, viewId, embedded }: { pr: PullRequest; viewId: string; embedded?: boolean }) {
  const url = usePrUrl(pr);
  const compactIcon = embedded;
  const [text, color, icon] = pr.isDraft
    ? ["Draft", "", "circle.dashed"]
    : pr.review === "approved"
      ? ["Approved", "var(--success)", "checkmark"]
      : pr.review === "changesRequested"
        ? ["Changes requested", "var(--danger)", "plusminus"]
        : ["Open", "var(--success)", "arrow.triangle.pull"];
  return (
    <div className="review-page-header">
      <div className="row" style={{ alignItems: "flex-start", gap: 12 }}>
        <h1 className="review-pr-title">{pr.title}<span className="faint">  #{pr.number}</span></h1>
        {url && (compactIcon
          ? <IconButton icon="arrow.up.right.square" help="View on GitHub" size={11} onClick={() => openOnGitHub(url)} />
          : <Button variant="outline" size="sm" icon="arrow.up.right.square" onClick={() => openOnGitHub(url)}>View on GitHub</Button>)}
        {embedded
          ? <IconButton icon="arrow.up.left.and.arrow.down.right" help="Open this pull request as a full page" size={11} onClick={() => openPr(pr.number)} />
          : <IconButton icon="xmark" help="Close this view (Esc)" onClick={() => closeView(viewId)} />}
      </div>
      <div className="row wrap" style={{ rowGap: 8 }}>
        <span className={`review-state ${pr.isDraft ? "draft" : ""}`} style={pr.isDraft ? undefined : { background: color }}>
          <Icon name={icon} size={12} />{text}
        </span>
        <span className="row" style={{ gap: 6 }}>
          <Avatar login={pr.author} size={18} />
          <span className="strong">{pr.author}</span>
          {pr.updatedAt && <span className="dim">updated {relative(pr.updatedAt)}</span>}
        </span>
        <span className="row" style={{ gap: 6 }}>
          <span className="branch-ref truncate" style={{ maxWidth: 320 }} title={pr.base}>{pr.base}</span>
          <Icon name="arrow.left" size={10} className="faint" />
          <span className="branch-ref truncate" style={{ maxWidth: 320 }} title={pr.head}>{pr.head}</span>
        </span>
        <span className="row mono nums" style={{ gap: 6 }}>
          <span className="good">+{pr.additions}</span>
          <span className="bad">−{pr.deletions}</span>
          <DiffStat add={pr.additions} del={pr.deletions} />
        </span>
        <PostedIcons pr={pr.number} />
        <LiveBadge pr={pr.number} />
      </div>
    </div>
  );
}

const reviewerWords: Record<ReviewState, [string, string]> = {
  approved: ["Approved", "var(--success)"],
  changesRequested: ["Asked for changes", "var(--danger)"],
  requested: ["Review requested", "var(--warning)"],
  commented: ["Commented", "var(--faint)"],
  dismissed: ["Commented", "var(--faint)"],
};

function SideSection({ title, children }: { title: string; children: ReactNode }) {
  return (
    <div className="review-side-section">
      <span className="micro faint">{title}</span>
      {children}
    </div>
  );
}

function Overview({ pr, page, viewId, compact, showChecks }: { pr: PullRequest; page: Page | undefined; viewId: string; compact: boolean; showChecks: () => void }) {
  const item = useSlice("inbox").items.find((i) => i.id === `pr:${pr.number}`);
  const people: { login: string; state: ReviewState }[] = page?.feedback?.reviewers ?? pr.reviewers.map((login) => ({ login, state: "requested" }));
  const detail = page?.detail ?? null;
  const body = detail?.body.trim() ?? "";

  const side = (
    <div className="col" style={{ gap: 0 }}>
      <JobBar pr={pr} viewId={viewId} />
      <SideSection title="Reviewers">
        {people.length === 0 && <span className="dim">No reviewers yet</span>}
        {people.map((p) => (
          <div key={p.login} className="row">
            <Avatar login={p.login} size={20} />
            <span className="strong truncate">{p.login}</span>
            <span className="spacer" />
            <span className="dot" style={{ color: reviewerWords[p.state][1], width: 8, height: 8 }} title={reviewerWords[p.state][0]} aria-label={reviewerWords[p.state][0]} />
          </div>
        ))}
      </SideSection>
      <RelatedBar pr={pr} body={detail?.body ?? ""} viewId={viewId} />
      <SideSection title="Actions">
        <AgentActions pr={pr} item={item} viewId={viewId} />
      </SideSection>
      <SideSection title="Intent">
        <PrIntent pr={pr} loadedFiles={detail?.files.length ?? -1} />
      </SideSection>
    </div>
  );

  return (
    <div className="review-scroll">
      <Adaptive side={side} sideWidth={320} breakpoint={940}>
        <div className="col" style={{ gap: 16, paddingRight: compact ? 0 : 12 }}>
          <MergeBox pr={pr} detail={detail} compact={compact} showChecks={showChecks} />
          <PrShip pr={pr} style="bar" />
          <PrActionsBar pr={pr} />
          {item && <Why item={item} />}
          <Box title="Description">
            <div style={{ padding: 13 }}>
              {body ? <Markdown text={body} />
                : page?.error ? <LoadError number={pr.number} message={page.error} />
                : !detail ? <div className="row dim"><Spinner />Reading the pull request…</div>
                : <span className="dim">No description.</span>}
            </div>
          </Box>
          <RiskCard number={pr.number} />
          <FeedbackCard pr={pr} page={page} viewId={viewId} />
          <Box title="Ask an agent" icon="sparkles"><PrChat pr={pr} /></Box>
        </div>
      </Adaptive>
    </div>
  );
}

function LoadError({ number, message }: { number: number; message: string }) {
  return (
    <div className="row wrap">
      <Icon name="exclamationmark.triangle.fill" className="warn" />
      <span className="fill">{message}</span>
      <Button onClick={() => void run(api.loadPrDetail(number))}>Try again</Button>
    </div>
  );
}

/** The sessions on this computer behind the pull request. */
function PrIntent({ pr, loadedFiles }: { pr: PullRequest; loadedFiles: number }) {
  const sessions = useSlice("sessions");
  useEffect(() => {
    if (!sessions.loaded && !sessions.loading) void run(api.loadSessions());
  }, [sessions.loaded, sessions.loading]);
  const { data } = useAsync(() => api.prSessions(pr.number), [pr.number, sessions.sessions, loadedFiles]);
  return <IntentCard heading="Agent session" sessions={data?.sessions ?? []} evidence={data?.evidence ?? null} loading={sessions.loading || !sessions.loaded || !data} />;
}

/** Why it is in your inbox. */
export function Why({ item }: { item: InboxItem }) {
  const look = inboxLook(item.kind);
  return (
    <div className="row" style={{ alignItems: "flex-start", gap: 10, padding: 10, borderRadius: "var(--radius-island)", background: `color-mix(in srgb, ${look.color} 9%, transparent)` }}>
      <Icon name={look.icon} style={{ color: look.color }} />
      <div className="col" style={{ gap: 2 }}>
        <span style={{ fontWeight: 600 }}>{look.title}</span>
        <span className="dim">{item.detail}</span>
      </div>
    </div>
  );
}

function AgentActions({ pr, item, viewId }: { pr: PullRequest; item: InboxItem | undefined; viewId: string }) {
  const worktree = useSlice("fleet").entries.find((e) => e.branch === pr.head);
  const [copied, setCopied] = useState(false);
  const kind = item?.kind ?? "reviewRequested";
  const copyPrompt = async () => {
    const text = await run(api.agentPromptPr(pr.number, kind));
    if (text) copyThen(text, setCopied);
  };
  return (
    <div className="row wrap">
      <Button variant="default" icon={copied ? "checkmark" : "sparkles"} onClick={() => void copyPrompt()}
        title="Everything an agent needs to act on this: the goal, failing checks, review feedback, and the riskiest files.">
        {copied ? "Copied" : kind === "reviewRequested" ? "Copy review brief" : "Copy prompt for an agent"}
      </Button>
      <RunJobMenu pr={pr} viewId={viewId} />
      {worktree && <Button icon="rectangle.stack" onClick={() => void openRepository(worktree.path)}>Open worktree</Button>}
      {item && (
        <Button icon="eye.slash" title="Hide this until the pull request changes" onClick={() => { void run(api.dismissInbox(item.id)); closeView(viewId); }}>Dismiss</Button>
      )}
    </div>
  );
}

/** What stands between this pull request and a merge: the state in a sentence, then checks, comments and approvals, each with a bar. */
function MergeBox({ pr, detail, compact, showChecks }: { pr: PullRequest; detail: PRDetail | null; compact: boolean; showChecks: () => void }) {
  const fb = useSlice("prs").feedbackSummaries[pr.number];
  const state = mergeState(pr);
  const checks: [string, string, number] =
    pr.checks === "passing" ? ["Passing", "var(--success)", 1]
    : pr.checks === "failing" ? [`${detail?.failing.length ?? 1} failing`, "var(--danger)", 1]
    : pr.checks === "pending" ? ["Running", "var(--warning)", 0.5]
    : ["None reported", "var(--faint)", 0];
  const comments: [string, string, number] = !fb
    ? ["Not read yet", "var(--faint)", 0]
    : fb.unresolved > 0
      ? [`${fb.unresolved} open`, "var(--warning)", fb.resolved / Math.max(fb.resolved + fb.unresolved, 1)]
      : fb.resolved > 0 ? [`All ${fb.resolved} resolved`, "var(--success)", 1] : ["None", "var(--faint)", 0];
  const approvals: [string, string, number] = fb?.changes.length
    ? [`Changes requested by ${fb.changes.join(", ")}`, "var(--danger)", 1]
    : fb?.approved.length ? [`Approved by ${fb.approved.join(", ")}`, "var(--success)", 1]
    : pr.review === "approved" ? ["Approved", "var(--success)", 1]
    : fb?.requested.length ? [`Waiting on ${fb.requested.join(", ")}`, "var(--warning)", 1]
    : pr.review === "required" ? ["1 still required", "var(--warning)", 1] : ["None yet", "var(--warning)", 0];

  const meter = (label: string, [value, color, share]: [string, string, number], onClick?: () => void) => (
    <button type="button" className="review-meter" disabled={!onClick} onClick={onClick}>
      <span className="row" style={{ gap: 6 }}>
        <span className="strong">{label}</span>
        <span className="caption dim truncate" title={value}>{value}</span>
        <span className="spacer" />
        {onClick && <Icon name="chevron.right" size={9} className="faint" />}
      </span>
      <ThinBar share={share} color={color} />
    </button>
  );

  return (
    <div className="card" style={{ flex: "none" }}>
      <div className="row review-line" style={{ padding: 12, gap: 12 }}>
        <span style={{ width: 34, height: 34, flex: "none", display: "grid", placeItems: "center", borderRadius: "50%", color: state.color, background: `color-mix(in srgb, ${state.color} 14%, transparent)` }}>
          <Icon name={state.icon} size={16} />
        </span>
        <div className="col" style={{ gap: 2 }}>
          <span className="headline">{state.title}</span>
          <span className="dim">{state.sub}</span>
        </div>
      </div>
      <div className={`review-meters ${compact ? "stacked" : ""}`}>
        {meter("Checks", checks, showChecks)}
        {meter("Comments", comments)}
        {meter("Approvals", approvals)}
      </div>
    </div>
  );
}

function ChecksTab({ pr, detail }: { pr: PullRequest; detail: PRDetail | null }) {
  const ready = useAgentReady();
  const url = usePrUrl(pr);
  const n = detail?.failing.length ?? 1;
  const [text, color] =
    pr.checks === "passing" ? ["Every check passes.", "var(--success)"]
    : pr.checks === "failing" ? [`${n} check${n === 1 ? " is" : "s are"} failing.`, "var(--danger)"]
    : pr.checks === "pending" ? ["Checks are still running.", "var(--warning)"]
    : ["No checks were reported for this pull request.", "var(--muted)"];
  return (
    <div className="review-scroll">
      <div className="review-column">
        <div className="row wrap" style={{ gap: 10 }}>
          <span className="dot" style={{ color, width: 8, height: 8 }} />
          <span className="headline">{text}</span>
          <span className="spacer" />
          {pr.checks === "failing" && (
            <Button variant="agent" size="sm" icon="sparkles" disabled={!ready} onClick={() => void startRun("fixCI", pr.number).then((id) => id && openRun(id))}>Fix CI with an agent</Button>
          )}
          {url && <Button variant="outline" size="sm" icon="arrow.up.right.square" onClick={() => openOnGitHub(`${url}/checks`)}>All checks on GitHub</Button>}
        </div>
        {detail && detail.failing.length > 0 && (
          <Box title="Failing checks" count={detail.failing.length}>
            {detail.failing.map((c) => (
              <div key={c.name} className="row review-line" style={{ height: 32, padding: "0 14px", gap: 10 }}>
                <Icon name="xmark.circle.fill" className="bad" label="Failed" />
                {c.url ? <button type="button" className="hover-link truncate" onClick={() => openOnGitHub(c.url!)}>{c.name}</button> : <span className="truncate">{c.name}</span>}
              </div>
            ))}
          </Box>
        )}
        {!detail && <Chip>Reading the pull request…</Chip>}
      </div>
    </div>
  );
}
