// A commit laid out like a pull request's page: the title, one line of facts, then tabs. Choosing a file replaces the viewer's
// content, so the layout never jumps. `DiffViews.swift`.

import { useEffect, useState } from "react";
import { Avatar, DiffStat, DiffView, EmptyState, FileList, IconButton, Pill, UnderlineTabs } from "../components";
import * as api from "../lib/api";
import { useAsync } from "../lib/hooks";
import { useSlice } from "../lib/store";
import type { Attribution, Commit, FileDiff } from "../lib/types";
import { copy } from "../lib/ui";
import { IntentCard } from "../review";
import { relativeNamed } from "./logic";

/** `files` is undefined while they are being read. */
export function CommitDetail({ commit, files }: { commit: Commit | null; files: FileDiff[] | undefined }) {
  if (!commit) return <EmptyState icon="point.topleft.down.to.point.bottomright.curvepath" title="Select a commit" detail="Its changes appear here." />;
  return <Detail key={commit.hash} commit={commit} files={files} />;
}

function Detail({ commit, files }: { commit: Commit; files: FileDiff[] | undefined }) {
  const [path, setPath] = useState<string | null>(null);
  const [tab, setTab] = useState<"files" | "session">("files");
  const loaded = useSlice("sessions");
  const agentMade = commit.attribution.role !== "human";
  // Only agent-written commits are matched to a session, by time and branch, which is why the card says "probably".
  const found = useAsync(
    async () => (agentMade ? api.commitSessions(commit.date, commit.refs.filter((r) => r.kind === "local" || r.kind === "head").map((r) => r.name)) : []),
    [commit.hash, loaded.sessions],
  );
  const sessions = found.data ?? [];
  const current = sessions.length === 0 ? "files" : tab;
  const selected = files?.find((f) => f.path === path) ?? files?.[0];
  return (
    <div className="repo-fill col" style={{ gap: 0, background: "var(--background)" }}>
      <Header commit={commit} files={files ?? []} />
      <div style={{ padding: "0 10px", flex: "none" }}>
        <UnderlineTabs
          items={[
            { value: "files" as const, title: "Files changed", count: files?.length || null },
            ...(sessions.length ? [{ value: "session" as const, title: "Session", count: sessions.length > 1 ? sessions.length : null }] : []),
          ]}
          value={current}
          onChange={setTab}
        />
      </div>
      {current === "session" ? (
        <div className="scroll fill" style={{ padding: 20 }}>
          <IntentCard sessions={sessions.slice(0, 3)} loading={false} approximate />
        </div>
      ) : !files ? (
        <div className="fill" />
      ) : files.length === 0 ? (
        <EmptyState icon="doc" title="No file changes" detail="Merge commits and empty commits have no changes of their own." />
      ) : (
        <>
          {files.length > 1 && (
            <div style={{ height: Math.min(files.length * 27 + 10, 190), flex: "none", display: "flex", flexDirection: "column", borderBottom: "1px solid var(--border)" }}>
              <FileList files={files} selected={selected?.path} onSelect={setPath} />
            </div>
          )}
          {selected && <DiffView key={selected.path} file={selected} />}
        </>
      )}
    </div>
  );
}

function Header({ commit: c, files }: { commit: Commit; files: FileDiff[] }) {
  const slug = useSlice("repo").githubSlug;
  const [copied, setCopied] = useState(false);
  useEffect(() => {
    if (!copied) return;
    const timer = setTimeout(() => setCopied(false), 1500);
    return () => clearTimeout(timer);
  }, [copied]);
  const adds = files.reduce((n, f) => n + f.additions, 0);
  const dels = files.reduce((n, f) => n + f.deletions, 0);
  const parent = c.parents[0];
  return (
    <div className="col" style={{ padding: "16px 20px 10px", gap: 10, flex: "none" }}>
      <div className="row" style={{ alignItems: "flex-start", gap: 12 }}>
        <h2 className="selectable repo-clamp3" style={{ fontSize: "calc(18px * var(--ts))", fontWeight: 600 }}>{c.subject}</h2>
        <span className="spacer" />
        <IconButton className="repo-boxed" icon={copied ? "checkmark" : "doc.on.doc"} size={11} help={copied ? "Copied" : "Copy the full hash"} onClick={() => { void copy(c.hash); setCopied(true); }} />
        {slug && <IconButton className="repo-boxed" icon="arrow.up.right.square" size={11} help="View on GitHub" onClick={() => void api.openUrl(`https://github.com/${slug}/commit/${c.hash}`)} />}
      </div>
      <div className="row wrap">
        <span className="row" style={{ gap: 6 }}>
          <Avatar login={c.author} email={c.email} size={18} />
          <span className="strong truncate">{c.author}</span>
          <span className="dim" title={new Date(c.date).toLocaleString()}>committed {relativeNamed(c.date)}</span>
        </span>
        <span className="row" style={{ gap: 6 }}>
          <span className="branch-ref">{c.hash.slice(0, 7)}</span>
          {parent && (
            <>
              <span className="faint" aria-hidden>←</span>
              <span className="branch-ref" title={c.parents.length > 1 ? `The first of ${c.parents.length} parents` : "Its parent"}>{parent.slice(0, 7)}</span>
            </>
          )}
        </span>
        {files.length > 0 && (
          <span className="row mono nums" style={{ gap: 6 }}>
            <span className="good">+{adds}</span>
            <span className="bad">−{dels}</span>
            <DiffStat add={adds} del={dels} />
          </span>
        )}
        <AttributionLine attribution={c.attribution} />
      </div>
    </div>
  );
}

/** "Claude Opus 5.5 co-authored this", "Written by Claude" or "Automated commit". Nothing for plain human commits. */
function AttributionLine({ attribution: a }: { attribution: Attribution }) {
  if (a.role === "human") return null;
  if (a.role === "bot") return <Pill color="var(--muted)" icon="gearshape.fill">Automated commit</Pill>;
  const who = a.model ?? a.agent ?? "An agent";
  return <Pill color="var(--done)" icon="sparkle">{a.role === "agent" ? `Written by ${who}` : `${who} co-authored this`}</Pill>;
}
