// Why a pull request got its label: what the agent found, then every file-level point. `RiskViews.swift` (RiskCard,
// PostReviewSheet).

import { useEffect, useState } from "react";
import { Box, Button, Icon, ModelLabel, SegmentedTabs, Sheet, Spinner, TextArea, Toggle } from "../components";
import * as api from "../lib/api";
import { useSetting } from "../lib/settings";
import { useSlice } from "../lib/store";
import type { PRRisk, ReviewEvent } from "../lib/types";
import { go, run } from "../lib/ui";
import { parseTier, relative, tierColor, tierTitle } from "./logic";

export function RiskCard({ number }: { number: number }) {
  const prs = useSlice("prs");
  const risk = prs.risks[number];
  if (!risk) {
    return prs.riskScanning ? (
      <Box title="Risk">
        <div className="row dim" style={{ padding: 12 }}><Spinner />Reading the changed files…</div>
      </Box>
    ) : null;
  }
  const lowered = risk.agent && rank(parseTier(risk.agent.tier)) < rank(risk.heuristicTier);
  return (
    <Box
      title="Risk"
      trailing={
        <span className="row" style={{ gap: 6 }}>
          <span className="dot" style={{ color: tierColor[risk.tier] }} />
          <span style={{ fontWeight: 600 }}>{tierTitle[risk.tier]}</span>
        </span>
      }
    >
      <div className="review-pad">
        <AgentSection number={number} risk={risk} />
        {risk.floors.map((f) => (
          <div key={f} className="row" style={{ alignItems: "flex-start" }}>
            <Icon name="hand.raised.fill" size={12} className="warn" />
            <div className="col" style={{ gap: 1 }}>
              <span style={{ fontWeight: 600 }}>Needs a person</span>
              <span className="caption dim">{f}</span>
            </div>
          </div>
        ))}
        {lowered && <p className="caption dim">File signals said {tierTitle[risk.heuristicTier].toLowerCase()}; the agent read the code and lowered it one step.</p>}
        <div className="col">
          <span className="micro faint">File signals · {risk.score}</span>
          {risk.signals.map((s) => (
            <div key={s.title} className="row" style={{ alignItems: "flex-start" }}>
              <span className={`mono nums ${s.points > 0 ? "warn" : "good"}`} style={{ width: 32, textAlign: "right", flex: "none" }}>
                {s.points > 0 ? "+" : s.points < 0 ? "−" : ""}{Math.abs(s.points)}
              </span>
              <div className="col" style={{ gap: 1 }}>
                <span style={{ fontWeight: 600 }}>{s.title}</span>
                <span className="caption dim">{s.detail}</span>
              </div>
            </div>
          ))}
        </div>
        {risk.unknown.length > 0 && <p className="caption faint">Not checked, so not counted as safe: {risk.unknown.join(", ")}.</p>}
        <Footer />
      </div>
    </Box>
  );
}

const rank = (t: PRRisk["tier"]) => (t === "high" ? 2 : t === "medium" ? 1 : 0);

function AgentSection({ number, risk }: { number: number; risk: PRRisk }) {
  const prs = useSlice("prs");
  const [enabled] = useSetting("agentScanEnabled", true);
  const [posting, setPosting] = useState(false);
  const running = prs.agentScanning.includes(number);
  const draft = prs.pullRequests.find((p) => p.number === number)?.isDraft === true;
  const a = risk.agent;
  const scan = (title: string, busy = false) => (
    <Button size="sm" busy={busy} onClick={() => void run(api.scanWithAgent(number, true))}>{title}</Button>
  );

  if (!a) {
    const failure = prs.agentFailures[number] ?? null;
    return (
      <>
        <div className="row wrap">
          {running ? (
            <><Spinner /><span className="dim">An agent is reading the diff and searching the repository…</span></>
          ) : failure ? (
            <><p className="warn fill">{failure}</p>{scan("Retry")}</>
          ) : prs.agentScanError ? (
            <>
              <p className="warn fill">{prs.agentScanError}</p>
              <Button variant="default" size="sm" onClick={() => go("settings")}>Settings</Button>
              {scan("Retry")}
            </>
          ) : (
            <>
              <span className="dim fill">{enabled && !draft ? "Waiting for an agent scan. Showing file signals only." : "Not read by an agent yet. Showing file signals only."}</span>
              {scan("Scan with agent")}
            </>
          )}
        </div>
        <div className="hline muted" />
      </>
    );
  }
  return (
    <>
      <div className="col" style={{ gap: 10 }}>
        <div className="row wrap" style={{ gap: 6 }}>
          <Icon name="sparkle" size={11} className="dim" />
          <span style={{ fontWeight: 600 }}>Read by an agent</span>
          <span className="spacer" />
          {a.postedAt && <span className="caption faint">Posted {relative(a.postedAt)}</span>}
          <Button size="sm" variant={a.postedAt ? "secondary" : "default"} icon="text.bubble" title="Write these findings on the pull request as a review" onClick={() => setPosting(true)}>
            {a.postedAt ? "Post again…" : "Post review…"}
          </Button>
          {scan("Rescan", running)}
        </div>
        {posting && <PostRiskReviewSheet number={number} onClose={() => setPosting(false)} />}
        <p className="review-pre">{a.summary}</p>
        {a.behaviour_change && <p className="caption warn">Changes behaviour for existing callers or users.</p>}
        {a.findings.map((f, i) => (
          <div key={i} className="row" style={{ alignItems: "flex-start" }}>
            <span className="dot" style={{ color: tierColor[parseTier(f.severity)], margin: "6px 5px 0" }} />
            <div className="col" style={{ gap: 1 }}>
              <span style={{ fontWeight: 600 }}>{f.title}</span>
              <span className="caption dim">{f.detail}</span>
              {f.file && <span className="mono faint review-head-path"><bdi>{f.file}</bdi></span>}
            </div>
          </div>
        ))}
        {a.affected.length > 0 && (
          <div className="col" style={{ gap: 2 }}>
            <span className="micro faint">Affected</span>
            {a.affected.map((x) => <span key={x} className="mono dim review-head-path"><bdi>{x}</bdi></span>)}
          </div>
        )}
        <div className="row wrap micro faint" style={{ gap: 6 }}>
          {a.model && <ModelLabel model={a.model} size={12} className="micro" />}
          <span>{[a.costUSD != null ? `$${a.costUSD.toFixed(2)}` : null, relative(a.scannedAt), a.truncated ? "diff truncated" : null].filter(Boolean).join(" · ")}</span>
        </div>
      </div>
      <div className="hline muted" />
    </>
  );
}

function Footer() {
  const [enabled, setEnabled] = useSetting("agentScanEnabled", true);
  const kind = useSlice("settings").scanKind;
  const spend = useSlice("runs").agentSpend;
  return (
    <div className="row wrap micro faint" style={{ gap: 10 }} title="Each scan runs Claude Code read-only (Read, Grep, Glob) on the diff, with secrets removed. The newest 12 open PRs are scanned automatically.">
      <Toggle on={enabled} onChange={setEnabled} label="Scan new PRs with an agent" />
      <span>Scan new PRs with an agent</span>
      <span className="spacer" />
      <Button variant="link" size="sm" onClick={() => go("settings")}>{kind === "API endpoint" ? "Agent settings ›" : "Claude account ›"}</Button>
      {spend > 0 && <span className="nums">${spend.toFixed(2)} this session</span>}
    </div>
  );
}

export const reviewEvents: { value: ReviewEvent; title: string }[] = [
  { value: "comment", title: "Comment" },
  { value: "requestChanges", title: "Request changes" },
];

/** A preview of the review before it goes to GitHub. The text is editable; nothing is posted until the button is pressed. */
function PostRiskReviewSheet({ number, onClose }: { number: number; onClose: () => void }) {
  const busy = useSlice("prs").reviewPosting.includes(number);
  const [text, setText] = useState("");
  const [event, setEvent] = useState<ReviewEvent>("comment");
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    void run(api.reviewBody(number, true)).then((body) => body && setText((t) => t || body));
  }, [number]);

  const post = async () => {
    const problem = await run(api.postReview(number, text, event));
    if (problem === null) onClose();
    else setError(problem ?? null);
  };
  return (
    <Sheet label={`Post a review on #${number}`} onClose={onClose} width={640}>
      <div className="review-sheet">
        <h3 className="headline">Post a review on #{number}</h3>
        <p className="dim">This is written on the pull request as a review from your GitHub account, and everyone who follows it will see it. Edit it first if you like.</p>
        <TextArea className="mono" rows={14} value={text} aria-label="Review text" onChange={(e) => setText(e.target.value)} />
        <div><SegmentedTabs items={reviewEvents} value={event} onChange={setEvent} label="Post as" /></div>
        {event === "requestChanges" && <p className="caption warn">Request changes blocks merging until you or the reviewer dismiss it. You can't request changes on your own PR.</p>}
        {error && <p className="bad">{error}</p>}
        <div className="row">
          <span className="spacer" />
          <Button onClick={onClose}>Cancel</Button>
          <Button variant="default" busy={busy} disabled={!text.trim()} onClick={() => void post()}>Post to #{number}</Button>
        </div>
      </div>
    </Sheet>
  );
}
