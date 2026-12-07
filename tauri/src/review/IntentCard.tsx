// What the agent was asked, what it said it did, and whether the evidence agrees. Read from local transcripts only. `IntentView.swift`.

import { useState, type ReactNode } from "react";
import { Box, Button, Icon, ModelLabel, Spinner, isMac } from "../components";
import { fromReference } from "../lib/format";
import type { AgentSession, EvidenceItem } from "../lib/types";
import { sessionLine, sessionTitle } from "./logic";

const levels = {
  good: { icon: "checkmark.circle.fill", className: "good", label: "Good" },
  info: { icon: "info.circle", className: "dim", label: "Info" },
  warn: { icon: "exclamationmark.triangle.fill", className: "warn", label: "Warning" },
};

function Evidence({ items }: { items: EvidenceItem[] }) {
  return (
    <div className="col" style={{ gap: 6 }}>
      {items.map((e) => (
        <div key={e.title} className="row" style={{ alignItems: "flex-start" }}>
          <Icon name={levels[e.level].icon} size={13} className={levels[e.level].className} label={levels[e.level].label} />
          <div className="col" style={{ gap: 1 }}>
            <span style={{ fontWeight: 600 }}>{e.title}</span>
            <span className="caption dim">{e.detail.replaceAll("`", "")}</span>
          </div>
        </div>
      ))}
    </div>
  );
}

const Section = ({ label, children }: { label: string; children: ReactNode }) => (
  <div className="col" style={{ gap: 3 }}>
    <span className="micro faint">{label}</span>
    {children}
  </div>
);

const lines = (n: number | null) => (n === null ? undefined : { WebkitLineClamp: n });

export function IntentCard({ sessions, loading, heading = "Intent", approximate, evidence = null }: {
  sessions: AgentSession[];
  loading: boolean;
  prFiles?: string[];
  heading?: string;
  /** For commits: the match is by time, so it says "probably". */
  approximate?: boolean;
  /** What `prSessions` found about a pull request's files, when the card sits on one. */
  evidence?: EvidenceItem[] | null;
}) {
  const [expanded, setExpanded] = useState(false);
  const s = sessions[0];
  if (!s) {
    return (
      <Box title={heading}>
        <div className="review-pad">
          {loading ? <div className="row dim"><Spinner />Reading agent sessions on this {isMac ? "Mac" : "computer"}…</div>
            : evidence?.[0] ? <Evidence items={[evidence[0]]} />
            : <span className="dim">No agent session found for this.</span>}
        </div>
      </Box>
    );
  }
  const model = s.models[0]?.replaceAll("claude-", "");
  const result = s.tests.lastResult;
  return (
    <Box
      title={approximate ? "Probably written in this session" : heading}
      count={sessions.length > 1 ? sessions.length : undefined}
      trailing={<span className="micro faint" title={`Read from ~/.claude/projects on this ${isMac ? "Mac" : "computer"}. Secrets are redacted and nothing is uploaded.`}>local</span>}
    >
      <div className="review-pad selectable">
        {evidence && evidence.length > 0 && <Evidence items={evidence} />}
        <Section label="Asked"><p className="review-pre review-clamp" style={lines(expanded ? null : 5)}>{s.goal || "—"}</p></Section>
        {s.outcome && <Section label="Agent said"><p className="review-pre review-clamp" style={lines(expanded ? null : 6)}>{s.outcome}</p></Section>}
        <div className="col caption dim" style={{ gap: 4 }}>
          <div className="row wrap" style={{ gap: 6 }}>
            {model && <ModelLabel model={model} size={12} className="caption" />}
            <span>{sessionLine(s)}</span>
          </div>
          {s.tests.runs > 0 && (
            <div className="row" style={{ gap: 5 }}>
              <Icon
                name={result === "failed" ? "xmark.circle.fill" : result === "passed" ? "checkmark.circle.fill" : "questionmark.circle"}
                size={12}
                className={result === "failed" ? "bad" : result === "passed" ? "good" : "dim"}
                label={result === "failed" ? "Last run failed" : result === "passed" ? "Last run passed" : "No result yet"}
              />
              <span>Tests ran {s.tests.runs}×{s.tests.failedRuns > 0 ? `, ${s.tests.failedRuns} failed` : ""}</span>
            </div>
          )}
        </div>
        {s.filesEdited.length > 0 && (
          <Section label={`Edited ${s.filesEdited.length} file${s.filesEdited.length === 1 ? "" : "s"}`}>
            <div className="col" style={{ gap: 2 }}>
              {s.filesEdited.slice(0, expanded ? 60 : 6).map((f) => <span key={f} className="mono dim review-head-path" title={f}><bdi>{f}</bdi></span>)}
              {!expanded && s.filesEdited.length > 6 && <span className="caption faint">+{s.filesEdited.length - 6} more</span>}
            </div>
          </Section>
        )}
        {sessions.length > 1 && (
          <Section label="Also">
            <div className="col" style={{ gap: 2 }}>
              {sessions.slice(1, 5).map((o) => (
                <span key={o.id} className="caption dim truncate">
                  {sessionTitle(o)} · {fromReference(o.end).toLocaleString(undefined, { dateStyle: "medium", timeStyle: "short" })}
                </span>
              ))}
            </div>
          </Section>
        )}
        {(s.goal.length > 280 || s.outcome.length > 360) && (
          <Button variant="link" size="sm" style={{ alignSelf: "flex-start" }} onClick={() => setExpanded(!expanded)}>{expanded ? "Show less" : "Show more"}</Button>
        )}
      </div>
    </Box>
  );
}
