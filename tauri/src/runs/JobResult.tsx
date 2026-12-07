// One run as a workspace: the conversation with the agent on the left, and on the right what it produced. In a narrow window the
// conversation becomes the first tab. `JobsView.swift` (JobResultView).

import { useContext, useState } from "react";
import {
  Avatar, BranchRef, Button, IconButton, Lines, Markdown, ModelLabel, PostedLink, postKinds, ReportFrame, ResizeHandle, SegmentedTabs, Spinner, Icon, useElementWidth,
} from "../components";
import * as api from "../lib/api";
import { ago } from "../lib/format";
import { useEscape, useNow, useRun } from "../lib/hooks";
import { useSetting } from "../lib/settings";
import { catalog, useSlice } from "../lib/store";
import type { JobRun, LiveReply, PostKind, PRSummary } from "../lib/types";
import { closeView, copy, getUi, go, openRun, run as attempt, setUi } from "../lib/ui";
import { ReviewPostSheet } from "../review";
import { QuestionBar, TaskThreadList } from "../work";
import { ApprovalBar } from "./ApprovalBar";
import { RunChat } from "./Chat";
import { agoWords, cost, isHtmlOf, isPrOf, PrTitle, ShowRun, useOpenPr, writesOf } from "./common";
import { fullTab } from "./fullTab";
import { clock, failureText, providerReady, prSummaryOf, runBrief } from "./logic";
import { PostPreviewSheet, PostTextSheet } from "./PostSheets";
import { ExternalBar, RunChanges, RunCommits, RunSession } from "./RunPanes";
import { Conversation, PlanApproval, Replay } from "./Transcript";

type Tab = "chat" | "result" | "changes" | "commits" | "replay" | "thread" | "session";

export function JobResult({ runId, full }: { runId: string; full?: boolean }) {
  const page = useRun(runId);
  const [ref, width] = useElementWidth<HTMLDivElement>();
  return (
    <div ref={ref} className="runs-fill" style={{ background: "var(--background)" }}>
      {page === undefined ? (
        <div className="empty"><Spinner label="Reading the run" /></div>
      ) : page === null ? (
        <div className="empty">This run is gone.</div>
      ) : (
        <Loaded key={runId} run={page.run} reply={page.reply} width={width} full={!!full} />
      )}
    </div>
  );
}

/** Starts a fresh run of the same job. A finished result is kept beside the new one; a failed run is replaced. */
function useRerun(run: JobRun) {
  const show = useContext(ShowRun);
  return async () => {
    const id = await attempt(api.rerun(run.id));
    if (!id) return;
    if (run.taskID || run.status === "failed") setUi({ selectedJobId: id });
    if (run.status !== "failed") return;
    if (show) show(id);
    else if (getUi().activeView === `run:${run.id}`) {
      openRun(id);
      closeView(`run:${run.id}`);
    }
    await attempt(api.deleteRun(run.id));
  };
}

function Loaded({ run, reply, width, full }: { run: JobRun; reply: LiveReply | null; width: number; full: boolean }) {
  const runs = useSlice("runs");
  const task = useSlice("factory").tasks.find((t) => t.runIDs.includes(run.id));
  const writes = writesOf(run);
  const html = isHtmlOf(run);
  const info = runs.worktreeInfo[run.id];
  const [chatWidth, saveWidth] = useSetting("runChatWidth", 0);
  const [dragged, setDragged] = useState<number | null>(null);
  const [format, setFormat] = useState<"report" | "text">("report");
  // A job that changes code opens on what it changed; the others on what they said.
  const [tab, setTab] = useState<Tab>(() => {
    const last = full ? (fullTab.get() as Tab | null) : null;
    return last ?? (writes && run.worktree && run.status === "done" ? "changes" : "result");
  });
  useEscape(() => setUi({ fullRun: null }), full);

  const wide = full || width >= 880;
  const items: { value: Tab; title: string }[] = wide ? [] : [{ value: "chat", title: "Chat" }];
  // A written answer is in the thread. The tab is for what isn't a message: a report, a plan to approve, an error, or no answer yet.
  if (html || run.status !== "done") {
    items.push({ value: "result", title: run.status === "failed" ? "Error" : run.status === "awaitingApproval" ? "Plan" : html ? "Report" : "Result" });
  }
  if (writes || run.prNumber != null) {
    items.push({ value: "changes", title: "Changes" + ((info?.commits.length ?? 0) + (info?.dirty.length ?? 0) > 0 ? " ·" : "") });
    items.push({ value: "commits", title: "Commits" + (info?.commits.length ? ` ${info.commits.length}` : "") });
  }
  if (run.events.length > 0 && run.status !== "running") items.push({ value: "replay", title: "Replay" });
  // The task's thread gets a tab once there is more to it than one attempt.
  if (task && (task.runIDs.length > 1 || task.thread.some((n) => n.kind === "question" || n.kind === "answer"))) {
    items.push({ value: "thread", title: `Task · ${task.thread.length}` });
  }
  items.push({ value: "session", title: "Session" });
  const current = items.some((i) => i.value === tab) ? tab : (items[0]?.value ?? "result");

  const pick = (next: Tab) => {
    setTab(next);
    if (!full) fullTab.set(next);
  };

  const chat = (
    <div className="runs-fill" style={{ background: "var(--background)" }}>
      {run.status === "queued" ? (
        <div className="empty">
          <Icon name="clock" size={22} />
          <span>Every agent slot is busy. This starts when one is free.</span>
          <Button onClick={() => void attempt(api.cancelQueued(run.id))}>Cancel</Button>
        </div>
      ) : (
        <Conversation run={run} reply={reply} opening={runBrief(run, catalog().jobKinds)} chatKey={`run:${run.id}`} />
      )}
      {run.external && run.status === "running" && <ExternalBar run={run} />}
      {task && task.state === "blocked" && task.hold === "needs_input" && task.runIDs.at(-1) === run.id && <QuestionBar taskId={task.id} />}
      {run.status === "done" && run.denials.length > 0 && <ApprovalBar run={run} />}
      {/* The box is there while the agent works too, so it can be stopped from it. */}
      {run.status !== "queued" && <RunChat run={run} />}
    </div>
  );

  const side = (
    <div className="runs-fill" style={{ background: "var(--card)" }}>
      <div className="row wrap" style={{ flex: "none", gap: 12, padding: "6px 12px", paddingLeft: full ? 84 : 12, borderBottom: "1px solid var(--border-muted)" }} data-tauri-drag-region={full || undefined}>
        <SegmentedTabs items={items} value={current} onChange={pick} />
        {/* A result that is a page can also be read as text, to copy or post. */}
        {run.status === "done" && run.text && current === "result" && (
          <SegmentedTabs items={[{ value: "report", title: "Report" }, { value: "text", title: "Text" }]} value={format} onChange={setFormat} />
        )}
        <span className="spacer" />
        {full ? (
          <>
            <span className="strong dim truncate">{run.title}</span>
            <Button variant="outline" size="sm" icon="arrow.down.right.and.arrow.up.left" title="Back to the run (Esc)" onClick={() => setUi({ fullRun: null })}>Exit full view</Button>
          </>
        ) : (
          <IconButton icon="arrow.up.left.and.arrow.down.right" help="View this in full" onClick={() => setUi({ fullRun: run.id })} />
        )}
      </div>
      <div className="runs-fill">
        {current === "chat" ? chat
          : current === "result" ? <Result run={run} format={format} />
          : current === "changes" ? <RunChanges run={run} />
          : current === "commits" ? <RunCommits run={run} />
          : current === "replay" ? <Replay run={run} />
          : current === "session" ? <RunSession run={run} />
          : task ? <Attempts run={run} taskId={task.id} runIds={task.runIDs} /> : null}
      </div>
    </div>
  );

  // Dragged widths stay inside what leaves the other side usable.
  const reset = Math.max(400, width * 0.42);
  const w = Math.min(Math.max(340, dragged ?? (chatWidth > 0 ? chatWidth : reset)), Math.max(360, width - 380));
  return (
    <>
      {!full && (
        <>
          <Header run={run} />
          <Meta run={run} />
        </>
      )}
      <div className="runs-split">
        {!full && wide ? (
          <>
            <div className="runs-fill" style={{ flex: "none", width: w }}>{chat}</div>
            <ResizeHandle width={w} min={340} max={Math.max(360, width - 380)} reset={reset} onChange={setDragged} onCommit={saveWidth} />
            {side}
          </>
        ) : (
          side
        )}
      </div>
    </>
  );
}

function Attempts({ run, taskId, runIds }: { run: JobRun; taskId: string; runIds: string[] }) {
  const all = useSlice("runs").runs;
  const show = useContext(ShowRun);
  const others = all.filter((r) => r.id !== run.id && runIds.includes(r.id));
  return (
    <div className="runs-page" style={{ padding: "6px 0", gap: 0, alignItems: "center" }}>
      <div className="runs-measure" style={{ maxWidth: 800 }}>
        <TaskThreadList taskId={taskId} />
        {others.length > 0 && (
          <div className="row wrap" style={{ padding: "8px 18px" }}>
            <span className="caption dim">Other attempts</span>
            {others.map((r) => (
              <Button key={r.id} variant="outline" size="xs" onClick={() => { setUi({ selectedJobId: r.id }); show?.(r.id); }}>{agoWords(ago(r.startedAt))}</Button>
            ))}
          </div>
        )}
      </div>
    </div>
  );
}

/** What the run produced: its report or text, the plan waiting for approval, or why it failed. */
function Result({ run, format }: { run: JobRun; format: "report" | "text" }) {
  const rerun = useRerun(run);
  if (run.status === "running" || run.status === "queued") {
    return (
      <div className="empty">
        {run.status === "running" && <Spinner />}
        <span>{run.status === "running" ? "The result appears here when the agent finishes." : "Waiting for a free agent."}</span>
      </div>
    );
  }
  if (run.status === "awaitingApproval") return <PlanApproval key={run.id} run={run} />;
  if (run.status === "failed") {
    return (
      <div className="empty">
        <Icon name="exclamationmark.triangle.fill" size={24} className="warn" />
        <span className="runs-pre" style={{ maxWidth: 480, color: "var(--foreground)" }}>{failureText(run)}</span>
        <div className="row">
          <Button onClick={() => go("settings")}>Settings</Button>
          <Button variant="default" icon="arrow.clockwise" onClick={() => void rerun()}>Run again</Button>
        </div>
      </div>
    );
  }
  const html = isHtmlOf(run);
  if (html && format === "text" && run.text) {
    return (
      <div className="runs-page" style={{ alignItems: "center" }}>
        <div className="runs-measure runs-pre mono">{run.text}</div>
      </div>
    );
  }
  if (html && run.output) return <ReportFrame html={run.output} title={run.title} className="runs-report" />;
  return (
    <div className="runs-page" style={{ alignItems: "center" }}>
      <div className="runs-measure runs-select" style={{ maxWidth: 800 }}><Markdown text={run.output ?? ""} /></div>
    </div>
  );
}

function Fact({ label, children }: { label: string; children: React.ReactNode }) {
  return (
    <div className="col" style={{ gap: 1 }}>
      <span className="micro faint">{label}</span>
      <span className="caption dim truncate">{children}</span>
    </div>
  );
}

/** What this run was given and what it has used. */
function Meta({ run }: { run: JobRun }) {
  const factory = useSlice("factory");
  const now = useNow(run.finishedAt ? 60_000 : 1000);
  const lanes = [...new Set(run.events.map((e) => e.lane).filter(Boolean))].sort();
  const seconds = ((run.finishedAt ? Date.parse(run.finishedAt) : now) - Date.parse(run.startedAt)) / 1000;
  return (
    <div className="runs-meta" style={{ background: "var(--inset)" }}>
      <Fact label="Agents">{lanes.length === 0 ? "One agent" : `${lanes.join(" and ")}, in parallel`}</Fact>
      {run.model && <Fact label="Model"><ModelLabel model={run.model} size={13} /></Fact>}
      <Fact label="Cost">{(run.costUSD != null ? cost(run.costUSD) : "–") + (factory.hasBudgets ? ` of ${cost(factory.config.perRunUSD)} budget` : "")}</Fact>
      <Fact label="Time">{clock(seconds)}</Fact>
      <Fact label="Tools">{writesOf(run) ? "Read, search, edit, run checks" : "Read and search only"}</Fact>
      {run.branch && <Fact label="Branch">{run.branch}</Fact>}
    </div>
  );
}

function Header({ run }: { run: JobRun }) {
  const prs = useSlice("prs").pullRequests;
  const summary = prSummaryOf(run, prs);
  return (
    <div style={{ flex: "none" }}>
      <div className="row wrap" style={{ padding: "10px 16px", gap: 10 }}>
        <div className="col fill" style={{ gap: 4, minWidth: 260 }}>
          <span className="headline runs-clamp2">{run.title}</span>
          <div className="row wrap caption dim" style={{ gap: 10 }}>
            {run.model && <ModelLabel model={run.model} size={13} />}
            {run.costUSD != null && <span className="nums">{cost(run.costUSD)}</span>}
            {run.posts.map((p, i) => {
              const kind = postKinds[p.kind as PostKind];
              const url = p.url ?? summary?.url;
              return (
                <PostedLink key={i} url={url} label={`Posted ${p.kind}`}>
                  <span className="row good" style={{ gap: 5 }}>
                    <Icon name={kind?.icon ?? "paperplane.fill"} size={11} />
                    {kind?.label ?? `Posted ${p.kind}`} {agoWords(ago(p.at))} ↗
                  </span>
                </PostedLink>
              );
            })}
          </div>
        </div>
        {/* A failed run has its own Run again button below. */}
        {run.status === "done" && <Actions run={run} />}
      </div>
      {summary && <PrLine pr={summary} />}
    </div>
  );
}

/** Which pull request this is: its title, who wrote it, the branches, and how big it is. */
function PrLine({ pr }: { pr: PRSummary }) {
  return (
    <div className="row wrap" style={{ padding: "0 16px 10px", gap: 10 }} onClick={() => setUi({ fullRun: null })}>
      <PrTitle number={pr.number} className="strong">{pr.title}</PrTitle>
      <span className="spacer" />
      <div className="row wrap caption">
        <Avatar login={pr.author} size={16} />
        <span className="dim">{pr.author}</span>
        <BranchRef name={pr.head} />
        <span className="faint">into</span>
        <BranchRef name={pr.base} />
        <Lines add={pr.additions} del={pr.deletions} />
      </div>
    </div>
  );
}

function Actions({ run }: { run: JobRun }) {
  const pr = useOpenPr(run.prNumber);
  const settings = useSlice("settings");
  const rerun = useRerun(run);
  const [sheet, setSheet] = useState<"preview" | "text" | "review" | null>(null);
  const [copied, setCopied] = useState(false);
  const missing = isPrOf(run) && !pr;
  const ready = providerReady(null, settings);
  const onPr = run.prNumber != null;

  const copyIt = (text: string) => {
    void copy(text);
    setCopied(true);
    setTimeout(() => setCopied(false), 2000);
  };

  return (
    <div className="row wrap">
      <Button
        icon="arrow.clockwise"
        disabled={missing || !ready}
        title={missing ? "This pull request isn't open any more" : !ready ? "Add an API key in Settings first" : "Run it again as a new run. This result is kept."}
        onClick={() => void rerun()}
      >
        Run again
      </Button>
      {isHtmlOf(run) ? (
        <>
          {run.text && (
            <>
              <Button icon={copied ? "checkmark" : "doc.on.doc"} onClick={() => copyIt(run.text!)}>{copied ? "Copied" : "Copy as text"}</Button>
              {onPr && (run.review ? (
                <Button variant="default" icon="text.bubble" onClick={() => setSheet("review")}>Post review…</Button>
              ) : (
                <Button variant="default" icon="paperplane" onClick={() => setSheet("text")}>Post to PR…</Button>
              ))}
            </>
          )}
          <Button icon="safari" onClick={() => void attempt(api.openReport(run.id))}>Open in browser</Button>
          <Button icon="square.and.arrow.down" onClick={() => void attempt(api.saveReportImage(run.id))}>Save image…</Button>
          {onPr && <Button variant={run.text ? "secondary" : "default"} icon="photo" onClick={() => setSheet("preview")}>Post preview…</Button>}
        </>
      ) : (
        <>
          <Button icon={copied ? "checkmark" : "doc.on.doc"} onClick={() => copyIt(run.output ?? "")}>{copied ? "Copied" : "Copy"}</Button>
          {onPr && (
            <Button variant="default" icon="paperplane" onClick={() => setSheet("text")}>
              {run.kind === "writeDescription" ? "Use as description…" : "Post to PR…"}
            </Button>
          )}
        </>
      )}
      {sheet === "preview" && <PostPreviewSheet run={run} onClose={() => setSheet(null)} />}
      {sheet === "text" && <PostTextSheet run={run} onClose={() => setSheet(null)} />}
      {sheet === "review" && <ReviewPostSheet runId={run.id} onClose={() => setSheet(null)} />}
    </div>
  );
}
