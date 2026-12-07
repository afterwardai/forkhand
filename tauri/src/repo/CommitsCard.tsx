// The commits of a pull request, newest last. Click one to read what it changed. `WorktreeBar.swift` (CommitsCard).

import { useEffect, useState } from "react";
import { Box, Button, Icon, Sheet } from "../components";
import * as api from "../lib/api";
import { useAsync, usePr } from "../lib/hooks";
import type { PRCommit, PullRequest } from "../lib/types";
import { run } from "../lib/ui";
import { DiffBrowser } from "./DiffBrowser";
import { relativeNamed } from "./logic";
import "./repo.css";

const byline = (c: PRCommit, lead: string[] = []) => [...lead, c.authors.join(", "), c.date ? relativeNamed(c.date) : ""].filter(Boolean).join(" · ");

export function CommitsCard({ pr }: { pr: PullRequest }) {
  const commits = usePr(pr.number)?.commits ?? [];
  const [all, setAll] = useState(false);
  const [open, setOpen] = useState<PRCommit | null>(null);
  useEffect(() => void run(api.loadPrCommits(pr.number, false)), [pr.number]);
  if (commits.length === 0) return null;
  const shown = all || commits.length <= 6 ? commits : commits.slice(-6);
  return (
    <Box title="Commits" count={commits.length}>
      {shown.length < commits.length && (
        <button type="button" className="repo-link caption" style={{ padding: 10, width: "100%" }} onClick={() => setAll(true)}>Show the earlier {commits.length - shown.length}</button>
      )}
      {shown.map((c) => (
        <button
          key={c.oid}
          type="button"
          className="row action-row"
          style={{ width: "100%", gap: 10, padding: "7px 14px", borderRadius: 0, alignItems: "baseline", borderTop: "1px solid var(--border-muted)" }}
          title="Read what this commit changed"
          onClick={() => setOpen(c)}
        >
          <span className="mono info">{c.oid.slice(0, 7)}</span>
          <span className="col fill" style={{ gap: 2 }}>
            <span className="repo-clamp2">{c.headline}</span>
            <span className="caption dim truncate">{byline(c)}</span>
          </span>
          <Icon name="chevron.right" size={10} bold className="faint" />
        </button>
      ))}
      {open && <CommitDiffSheet commit={open} onClose={() => setOpen(null)} />}
    </Box>
  );
}

function CommitDiffSheet({ commit, onClose }: { commit: PRCommit; onClose: () => void }) {
  const diff = useAsync(() => api.commitDiff(commit.oid), [commit.oid]);
  return (
    <Sheet label={commit.headline} width={1100} onClose={onClose}>
      <div className="col" style={{ gap: 0, height: 720, maxHeight: "calc(100vh - 100px)" }}>
        <div className="row" style={{ alignItems: "flex-start", padding: 13, borderBottom: "1px solid var(--border)", flex: "none" }}>
          <div className="col" style={{ gap: 4 }}>
            <h2 className="title repo-clamp2">{commit.headline}</h2>
            <span className="mono dim">{byline(commit, [commit.oid.slice(0, 7)])}</span>
            {commit.body && <p className="selectable" style={{ whiteSpace: "pre-wrap", maxHeight: "8.5em", overflow: "auto" }}>{commit.body}</p>}
          </div>
          <span className="spacer" />
          <Button onClick={onClose}>Done</Button>
        </div>
        <DiffBrowser files={diff.data ?? []} loading={diff.loading} />
      </div>
    </Sheet>
  );
}
