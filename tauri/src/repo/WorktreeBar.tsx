// What a write job did, and what to do with it: read the changes, commit what's left, push to the pull request, resolve the
// threads it answered. `WorktreeBar.swift`.

import { useEffect, useState } from "react";
import { Button, Checkbox, Chip, Icon, PromptField, Sheet, Spinner, TextField } from "../components";
import * as api from "../lib/api";
import { plural } from "../lib/format";
import { useAsync, usePr } from "../lib/hooks";
import { useSlice } from "../lib/store";
import type { JobRun } from "../lib/types";
import { run as attempt } from "../lib/ui";
import { DiffBrowser } from "./DiffBrowser";
import { ConfirmSheet } from "./hooks";
import "./repo.css";

export function WorktreeBar({ runId }: { runId: string }) {
  const run = useSlice("runs").runs.find((r) => r.id === runId);
  return run ? <Bar key={run.id} run={run} /> : null;
}

function Bar({ run }: { run: JobRun }) {
  const runs = useSlice("runs");
  const info = runs.worktreeInfo[run.id];
  const busy = runs.worktreeBusy.includes(run.id);
  const target = run.pushTo ?? run.branch ?? "origin";
  const [open, setOpen] = useState<"changes" | "commit" | "threads" | "push" | null>(null);
  const [error, setError] = useState<string | null>(null);
  const close = () => setOpen(null);
  useEffect(() => void attempt(api.refreshWorktree(run.id)), [run.id]);

  const commits = info?.commits.length ?? 0;
  const dirty = info?.dirty.length ?? 0;
  const pushed = !!info?.pushed;
  return (
    <div className="col" style={{ gap: 10, padding: "8px 16px", background: "var(--card)", borderBottom: "1px solid var(--border)", flex: "none" }}>
      <div className="row wrap">
        <span className="row" style={{ gap: 6 }}>
          <Icon name="arrow.triangle.branch" size={13} className="dim" />
          <span className="mono truncate">{run.branch ?? ""}</span>
        </span>
        {info ? (
          <>
            <Chip tone={commits ? "accent" : "neutral"}>{plural(commits, "commit")}</Chip>
            {dirty > 0 && <Chip tone="warn" dot>{dirty} uncommitted</Chip>}
            {pushed && <Chip tone="good" icon="checkmark">Pushed</Chip>}
            {info.stat && <span className="caption dim">{info.stat}</span>}
          </>
        ) : (
          <Spinner label="Reading the worktree" />
        )}
      </div>
      <div className="row wrap">
        <Button variant={commits || dirty ? "default" : "outline"} icon="doc.text.magnifyingglass" title="Read every change the agent made, file by file" onClick={() => setOpen("changes")}>
          Review changes
        </Button>
        {dirty > 0 && (
          <Button icon="checkmark.circle" disabled={busy} title="The agent left changes uncommitted. Commit them in its worktree." onClick={() => setOpen("commit")}>Commit…</Button>
        )}
        <Button
          variant="outline"
          icon="arrow.up.circle"
          busy={busy}
          disabled={!info || commits === 0 || pushed || dirty > 0}
          title={dirty > 0 ? "Commit the uncommitted changes first" : pushed ? "Already pushed" : `Send the commits to ${target} on origin. Never forced.`}
          onClick={() => setOpen("push")}
        >
          {busy ? "Working…" : run.pushTo ? "Push to PR branch" : "Push branch"}
        </Button>
        {run.kind === "resolveFeedback" && run.prNumber !== undefined && (
          <Button icon="checkmark.bubble" title="Reply in the comment threads and mark them resolved on GitHub" onClick={() => setOpen("threads")}>Resolve threads…</Button>
        )}
        <Button variant="ghost" icon="folder" onClick={() => run.worktree && void attempt(api.revealPath(run.worktree))}>Open worktree</Button>
      </div>
      {error && <p className="caption bad">{error}</p>}
      {open === "changes" && <ChangesSheet runId={run.id} commits={info?.commits ?? []} onClose={close} />}
      {open === "commit" && <CommitMessageSheet runId={run.id} dirty={info?.dirty ?? []} onClose={close} />}
      {open === "threads" && run.prNumber !== undefined && <ResolveThreadsSheet pr={run.prNumber} onClose={close} />}
      {open === "push" && (
        <ConfirmSheet
          title={`Push to ${target}?`}
          message={
            run.pushTo
              ? "This adds the agent's commits to the pull request's branch on GitHub, so everyone watching the PR sees them. It is a plain push and is refused if the branch has moved on."
              : "This creates the branch on origin. Nothing else changes."
          }
          action="Push"
          onClose={close}
          onConfirm={() => void attempt(api.pushWorktree(run.id)).then((problem) => setError(problem ?? null))}
        />
      )}
    </div>
  );
}

function ChangesSheet({ runId, commits, onClose }: { runId: string; commits: string[]; onClose: () => void }) {
  const diff = useAsync(() => api.worktreeDiff(runId), [runId]);
  const files = diff.data ?? [];
  return (
    <Sheet label="Changes by the agent" width={1100} onClose={onClose}>
      <div className="col" style={{ gap: 0, height: 720, maxHeight: "calc(100vh - 100px)" }}>
        <div className="row" style={{ padding: 13, borderBottom: "1px solid var(--border)", flex: "none" }}>
          <div className="col" style={{ gap: 2 }}>
            <h2 className="title">Changes by the agent</h2>
            {commits.length > 0 && (
              <span className="caption dim truncate">
                {commits.slice(0, 3).map((c) => `${c.slice(0, 7)} ${c.slice(8)}`).join("  ·  ") + (commits.length > 3 ? `  ·  +${commits.length - 3} more` : "")}
              </span>
            )}
          </div>
          <span className="spacer" />
          <span className="mono dim nowrap" style={{ whiteSpace: "pre" }}>
            {`${plural(files.length, "file")}  +${files.reduce((n, f) => n + f.additions, 0)}  −${files.reduce((n, f) => n + f.deletions, 0)}`}
          </span>
          <Button onClick={onClose}>Done</Button>
        </div>
        <DiffBrowser files={files} loading={diff.loading} />
      </div>
    </Sheet>
  );
}

function CommitMessageSheet({ runId, dirty, onClose }: { runId: string; dirty: string[]; onClose: () => void }) {
  const [message, setMessage] = useState("fix: address review feedback");
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const send = async () => {
    if (!message.trim() || busy) return;
    setBusy(true);
    const problem = await attempt(api.commitWorktree(runId, message));
    setBusy(false);
    if (problem === null) onClose();
    else setError(problem ?? null);
  };
  return (
    <Sheet label="Commit the agent's leftover changes" width={520} onClose={onClose}>
      <form className="col" style={{ padding: 16, gap: 12 }} onSubmit={(e) => { e.preventDefault(); void send(); }}>
        <h2 className="title">Commit the agent's leftover changes</h2>
        <p className="caption dim">These files changed in the worktree but were not committed.</p>
        <pre className="mono inset selectable scroll" style={{ margin: 0, padding: 10, height: 120 }}>{dirty.join("\n")}</pre>
        <TextField autoFocus placeholder="Commit message" aria-label="Commit message" value={message} onChange={(e) => setMessage(e.target.value)} />
        {error && <p className="caption bad">{error}</p>}
        <div className="row">
          <span className="spacer" />
          <Button onClick={onClose}>Cancel</Button>
          <Button variant="default" type="submit" busy={busy} disabled={!message.trim()}>Commit</Button>
        </div>
      </form>
    </Sheet>
  );
}

/** Reply in the open review threads and mark them resolved on GitHub. Nothing is posted until you press the button. */
function ResolveThreadsSheet({ pr, onClose }: { pr: number; onClose: () => void }) {
  const page = usePr(pr);
  const threads = page?.feedback?.threads.filter((t) => !t.isResolved) ?? [];
  const [resolve, setResolve] = useState<string[]>([]);
  const [replies, setReplies] = useState<Record<string, string>>({});
  const [error, setError] = useState<string | null>(null);
  const [working, setWorking] = useState(false);
  useEffect(() => void attempt(api.loadFeedback(pr, false)), [pr]);

  const actions = threads
    .map((t) => ({ id: t.id, resolve: resolve.includes(t.id), reply: replies[t.id] ?? "" }))
    .filter((a) => a.resolve || a.reply.trim());
  const update = async () => {
    setWorking(true);
    const problem = await attempt(api.actOnThreads(pr, actions));
    setWorking(false);
    if (problem === null) onClose();
    else setError(problem ?? null);
  };
  return (
    <Sheet label="Resolve threads on GitHub" width={640} onClose={onClose}>
      <div className="col" style={{ padding: 16, gap: 12 }}>
        <h2 className="title">Resolve threads on GitHub</h2>
        <p className="caption dim">Tick the threads the agent's changes answer. A reply is optional and is written as you, so read it first. Push the changes before you resolve.</p>
        {page?.feedbackError && <p className="caption bad">{page.feedbackError}</p>}
        {threads.length === 0 &&
          (page?.feedbackLoading || !page ? (
            <div className="row" style={{ padding: "20px 0" }}><Spinner label="Reading the threads" /></div>
          ) : (
            <p className="dim" style={{ padding: "20px 0" }}>No open threads.</p>
          ))}
        <div className="scroll" style={{ minHeight: threads.length ? 160 : 0, maxHeight: 440 }}>
          {threads.map((t) => (
            <div key={t.id} className="col" style={{ gap: 6, padding: 10, borderBottom: "1px solid var(--border-muted)" }}>
              <div className="row" style={{ gap: 10 }}>
                <Checkbox state={resolve.includes(t.id)} label="Resolve this thread" onChange={() => setResolve((r) => (r.includes(t.id) ? r.filter((x) => x !== t.id) : [...r, t.id]))} />
                <span className="mono info truncate">{t.path}{t.line !== null ? `:${t.line}` : ""}</span>
              </div>
              <span className="repo-clamp3 selectable">{t.comments[0] ? `@${t.comments[0].author}: ${t.comments[0].body}` : ""}</span>
              <PromptField minLines={1} maxLines={4} placeholder="Reply (optional)" value={replies[t.id] ?? ""} onChange={(v) => setReplies((r) => ({ ...r, [t.id]: v }))} />
            </div>
          ))}
        </div>
        {error && <p className="caption bad">{error}</p>}
        <div className="row">
          <button type="button" className="repo-link caption" onClick={() => setResolve(threads.map((t) => t.id))}>Select all</button>
          <span className="spacer" />
          <Button onClick={onClose}>Cancel</Button>
          <Button variant="default" busy={working} disabled={actions.length === 0} onClick={() => void update()}>Update threads</Button>
        </div>
      </div>
    </Sheet>
  );
}
