// The Commits tab of the Changes sidebar: the commits on the branch you are on, newest first, the ones not pushed yet marked.
// `ChangesCommits.swift`.

import { useEffect, useState } from "react";
import { Avatar, EmptyState, Icon, IconButton } from "../components";
import * as api from "../lib/api";
import { useNow } from "../lib/hooks";
import { useSlice } from "../lib/store";
import type { Commit, FileDiff } from "../lib/types";
import { run } from "../lib/ui";
import { CommitDetail } from "./CommitDetail";
import { agoWords } from "./logic";

export function ChangesCommits({ selected, onSelect }: { selected: Commit | null; onSelect: (c: Commit | null) => void }) {
  const repo = useSlice("repo");
  const history = useSlice("history");
  const [log, setLog] = useState<Commit[] | null>(null);
  const [query, setQuery] = useState("");
  const now = useNow();
  // Read again whenever the branch or its tip changes: a commit, a pull, a checkout.
  useEffect(() => {
    let alive = true;
    void run(api.headLog()).then((list) => alive && setLog(list ?? []));
    return () => void (alive = false);
  }, [repo.repo?.path, repo.currentBranch, history.rows[0]?.commit.hash, history.headSha, repo.ahead]);
  const commits = log ?? [];
  const q = query.trim().toLowerCase();
  const list = q ? commits.filter((c) => c.subject.toLowerCase().includes(q) || c.author.toLowerCase().includes(q) || c.hash.startsWith(q)) : commits;
  const loaded = log !== null;

  useEffect(() => {
    if (loaded && selected && !commits.some((c) => c.hash === selected.hash)) onSelect(null);
  }, [commits, loaded]);

  return (
    <>
      <div style={{ padding: "8px 12px", flex: "none" }}>
        <div className="repo-search">
          <Icon name="magnifyingglass" size={11} className="dim" />
          <input placeholder="Filter commits" aria-label="Filter commits" spellCheck={false} value={query} onChange={(e) => setQuery(e.target.value)} />
          {query && <IconButton icon="xmark.circle.fill" help="Clear filter" size={12} onClick={() => setQuery("")} />}
        </div>
      </div>
      <div className="row" style={{ padding: "0 14px", height: 32, flex: "none", borderBottom: "1px solid var(--border)" }}>
        <span className="strong truncate">
          {commits.length}{commits.length >= 300 ? "+" : ""} commit{commits.length === 1 ? "" : "s"} on {repo.currentBranch ?? "this commit"}
        </span>
        <span className="spacer" />
        {repo.ahead > 0 && (
          <span className="row caption info nowrap" style={{ gap: 4 }}>
            <Icon name="arrow.up" size={11} />
            {repo.ahead} not pushed
          </span>
        )}
      </div>
      <div className="scroll fill col" style={{ gap: 0 }}>
        {loaded && commits.length === 0 ? (
          <EmptyState icon="clock" title="No commits yet" detail="Your first commit will show up here." />
        ) : loaded && list.length === 0 ? (
          <div className="caption dim" style={{ textAlign: "center", padding: 24 }}>No commits match.</div>
        ) : (
          list.map((c, i) => (
            <button key={c.hash} type="button" className="repo-list-commit" style={{ flex: "none" }} aria-selected={selected?.hash === c.hash} onClick={() => onSelect(c)}>
              <Avatar login={c.author} email={c.email} size={22} />
              <span className="col fill" style={{ gap: 2 }}>
                <span className="strong truncate">{c.subject || "(no message)"}</span>
                <span className="row caption dim" style={{ gap: 6 }}>
                  <span className="truncate">{c.author}</span>
                  <span className="nowrap">{agoWords(c.date, now)}</span>
                  <span className="mono faint">{c.hash.slice(0, 7)}</span>
                  {c.attribution.role !== "human" && <Icon name="sparkle" size={9} bold style={{ color: "var(--done)" }} label="Made with an agent" />}
                </span>
              </span>
              {!q && i < repo.ahead && <span className="info" title="Not pushed yet"><Icon name="arrow.up" size={10} bold label="Not pushed yet" /></span>}
            </button>
          ))
        )}
      </div>
    </>
  );
}

/** The commit chosen in the Commits tab, with its own files. */
export function ChangesCommitDetail({ commit }: { commit: Commit | null }) {
  const [files, setFiles] = useState<{ hash: string; list: FileDiff[] }>();
  const hash = commit?.hash;
  useEffect(() => {
    if (!hash) return;
    let alive = true;
    void run(api.selectCommit(hash)).then((list) => alive && list && setFiles({ hash, list }));
    return () => void (alive = false);
  }, [hash]);
  return <CommitDetail commit={commit} files={files && files.hash === hash ? files.list : undefined} />;
}
