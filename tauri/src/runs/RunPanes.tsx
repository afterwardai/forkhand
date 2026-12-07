// What a run is made of, beside its chat: what it changed, its commits, and its session.

import { useEffect, useState } from "react";
import { Button, Icon, IconButton, ModelLabel, PostChip, isMac, thisComputer } from "../components";
import * as api from "../lib/api";
import { tint } from "../lib/format";
import { useAsync, useChat, usePr } from "../lib/hooks";
import { useSetting } from "../lib/settings";
import { catalog, useSlice } from "../lib/store";
import type { FileDiff, JobRun } from "../lib/types";
import { run as attempt } from "../lib/ui";
import { CommitsCard, DiffBrowser, WorktreeBar } from "../repo";
import { ReviewSplit } from "../review";
import { cost, isHtmlOf, useOpenPr, writesOf } from "./common";
import { clock } from "./logic";

const Quiet = ({ children }: { children: React.ReactNode }) => <div className="empty">{children}</div>;

/** The code a run changed: its own worktree, or for a job that only reads, the pull request's changes. */
export function RunChanges({ run }: { run: JobRun }) {
  const pr = useOpenPr(run.prNumber);
  const [chosen, setChosen] = useState<string | null>(null);
  const info = useSlice("runs").worktreeInfo[run.id];
  const own = writesOf(run) && !!run.worktree;
  // Reload when the run settles, and when a commit or a push changes what is in the worktree.
  const files = useAsync<FileDiff[]>(async () => (own ? api.worktreeDiff(run.id) : []), [run.id, own, run.status, info?.head, info?.dirty.length]);

  if (own) {
    return (
      <div className="runs-fill">
        {run.status === "done" && <WorktreeBar runId={run.id} />}
        {!files.loading && !files.data?.length ? (
          <Quiet>{run.status === "running" ? "Changes appear here as the agent makes them. Reload to see them." : "This run changed no files."}</Quiet>
        ) : (
          <DiffBrowser files={files.data ?? []} loading={files.data === undefined} />
        )}
      </div>
    );
  }
  if (pr) {
    return (
      <div className="runs-fill">
        <div className="runs-band caption dim" style={{ padding: "6px 14px" }}>This job only reads. These are the pull request's changes, which is what it read.</div>
        <ReviewSplit pr={pr} selected={chosen} onSelect={setChosen} listDefault={220} />
      </div>
    );
  }
  return <Quiet>This job only reads, so it changed nothing.</Quiet>;
}

const shaOf = (line: string) => line.split(" ", 1)[0]!;

function WorktreeCommits({ run }: { run: JobRun }) {
  const info = useSlice("runs").worktreeInfo[run.id];
  const [picked, setPicked] = useState<string | null>(null);
  const commits = info?.commits ?? [];
  const current = picked ?? (commits[0] ? shaOf(commits[0]) : null);
  const diff = useAsync(async () => (current ? { sha: current, files: await api.worktreeCommitDiff(run.id, current) } : null), [run.id, current]);

  useEffect(() => {
    if (commits.length === 0) void api.refreshWorktree(run.id).catch(() => {});
  }, [run.id]);

  if (commits.length === 0) return <Quiet>{info ? "The agent made no commits." : "Reading the worktree…"}</Quiet>;
  const files = diff.data?.sha === current ? diff.data.files : undefined;
  return (
    <div className="runs-split">
      <div className="scroll" style={{ width: 230, flex: "none", background: "var(--card)", borderRight: "1px solid var(--border)" }}>
        {commits.map((line) => {
          const sha = shaOf(line);
          return (
            <button
              key={sha}
              type="button"
              className="col"
              style={{ width: "100%", gap: 2, padding: "7px 12px", borderBottom: "1px solid var(--border-muted)", background: sha === current ? "var(--hover)" : undefined }}
              onClick={() => setPicked(sha)}
            >
              <span className="strong runs-clamp2">{line.slice(sha.length + 1)}</span>
              <span className="mono info">{sha.slice(0, 7)}</span>
            </button>
          );
        })}
      </div>
      <div className="runs-fill"><DiffBrowser key={current} files={files ?? []} loading={files === undefined} /></div>
    </div>
  );
}

/** The commits a run made, or for a job that only reads a pull request, the pull request's commits. */
export function RunCommits({ run }: { run: JobRun }) {
  const pr = useOpenPr(run.prNumber);
  const page = usePr(pr?.number ?? null);
  const own = writesOf(run) && !!run.worktree;
  useEffect(() => {
    if (!own && pr) void api.loadPrCommits(pr.number, false).catch(() => {});
  }, [own, pr?.number]);

  if (own) return <WorktreeCommits run={run} />;
  if (pr) {
    return (
      <div className="runs-page" style={{ padding: 13 }}>
        <CommitsCard pr={pr} />
        {!page?.commits?.length && <span className="dim">Reading the pull request's commits…</span>}
      </div>
    );
  }
  return <Quiet>This job made no commits.</Quiet>;
}

/** While a run is out with another tool: where it is, and what you can do about it from here. */
export function ExternalBar({ run }: { run: JobRun }) {
  const tool = catalog().harnesses.find((h) => h.id === run.external?.tool);
  return (
    <div className="row" style={{ flex: "none", padding: "7px 14px", gap: 10, background: tint("var(--agent)", 8), borderTop: "1px solid var(--border-muted)" }}>
      <Icon name="arrow.up.forward.square" className="agent" />
      <div className="col fill" style={{ gap: 1 }}>
        <span className="strong">Working in {tool?.name ?? "another tool"}</span>
        <span className="caption dim">{run.external?.style === "terminal" ? "This ends by itself when the tool exits." : "Mark it done when you have finished there."}</span>
      </div>
      {tool && <Button variant="outline" size="sm" onClick={() => void attempt(api.openRunIn(run.id, tool.id))}>Open again</Button>}
      <Button size="sm" onClick={() => void attempt(api.endExternal(run.id))}>Mark done</Button>
    </div>
  );
}

function Fact({ icon, label, value, mono }: { icon: string; label: string; value: React.ReactNode; mono?: boolean }) {
  return (
    <div className="row" style={{ alignItems: "baseline", gap: 10 }}>
      <Icon name={icon} size={11} className="faint" />
      <span className="dim nowrap">{label}</span>
      <span className="spacer" />
      <span className={`runs-clamp2 runs-select ${mono ? "mono" : ""}`} style={{ textAlign: "right", overflowWrap: "anywhere" }}>{value}</span>
    </div>
  );
}

const Group = ({ title, children }: { title: string; children: React.ReactNode }) => (
  <div className="col" style={{ gap: 9 }}>
    <span className="headline">{title}</span>
    {children}
  </div>
);

/** Where the run works, which model, how much it has done and spent, what it may do, and what it produced. Read only. */
export function RunSession({ run }: { run: JobRun }) {
  const settings = useSlice("settings");
  const runs = useSlice("runs");
  const repo = useSlice("repo").repo;
  const factory = useSlice("factory");
  const chat = useChat(`run:${run.id}`);
  const [origin] = useSetting("scanOrigin", "https://router.inference.ai.exchange");
  const info = runs.worktreeInfo[run.id];
  const writes = writesOf(run);
  const external = !!run.external;
  const tool = catalog().harnesses.find((h) => h.id === run.external?.tool);
  const messages = chat?.thread.messages ?? [];
  const chatCost = messages.reduce((a, m) => a + (m.costUSD ?? 0), 0);
  const tools = run.events.filter((e) => e.kind === "tool").length;
  const seconds = ((run.finishedAt ? Date.parse(run.finishedAt) : Date.now()) - Date.parse(run.startedAt)) / 1000;

  useEffect(() => {
    void api.detectHarnesses().catch(() => {});
    if (writes && !info) void api.refreshWorktree(run.id).catch(() => {});
  }, [run.id]);

  const sourceTitle = (id: string) =>
    id === "liquid" && !origin.includes("inference.ai.exchange") ? "API endpoint" : (catalog().agentSources.find((s) => s.id === id)?.title ?? id);
  const account = sourceTitle(run.agent?.source ?? (settings.scanKind === "Claude account" ? "claude" : "liquid"));
  const pushed = !!info?.pushed;

  return (
    <div className="runs-page" style={{ padding: 15 }}>
      <div className="col" style={{ maxWidth: 560, gap: 22 }}>
        <Group title="Environment">
          <Fact icon="folder" label="Repository" value={repo?.displayName ?? ""} />
          {run.worktree ? (
            <div className="row">
              <div className="fill"><Fact icon="folder" label={run.branch ? "Worktree" : "Folder"} value={run.worktree.replace(/^(\/Users|\/home)\/[^/]+/, "~")} mono /></div>
              <IconButton icon="arrow.up.forward.square" help={isMac ? "Show in Finder" : "Show in folder"} onClick={() => void attempt(api.revealPath(run.worktree!))} />
            </div>
          ) : (
            <Fact icon="folder" label="Folder" value="Your checkout, read only" />
          )}
          {(run.branch ?? run.pr?.head) && <Fact icon="arrow.triangle.branch" label="Branch" value={run.branch ?? run.pr?.head} mono />}
          {run.base && <Fact icon="circle" label="Started from" value={run.base.slice(0, 8)} mono />}
          {run.pushTo && <Fact icon="arrow.up" label="Pushes to" value={run.pushTo} mono />}
          <Fact icon="cpu" label="Runs in" value={tool ? `${tool.name}, in its own window` : "forkhand, as a headless agent"} />
        </Group>
        {!external && (
          <Group title="Model">
            <Fact icon="sparkle" label="Model" value={<ModelLabel model={run.agent?.model ?? run.model ?? settings.defaultAgent.model} />} />
            <Fact icon="person" label="Account" value={account} />
          </Group>
        )}
        <Group title="Activity">
          <Fact icon="checklist" label="Steps" value={`${run.events.length}${tools > 0 ? `, ${tools} tool call${tools === 1 ? "" : "s"}` : ""}`} />
          <Fact icon="clock" label="Time" value={clock(seconds)} />
          {external ? (
            <Fact icon="dollarsign.circle" label="Cost" value={`Billed by ${tool?.name ?? "the tool"}, not counted here`} />
          ) : (
            <>
              <Fact icon="dollarsign.circle" label="Cost" value={(run.costUSD != null ? cost(run.costUSD) : "–") + (factory.hasBudgets ? ` of ${cost(factory.config.perRunUSD)} a run` : "")} />
              {chatCost > 0 && <Fact icon="bubble.left" label="Follow-up chat" value={`${cost(chatCost)} in ${messages.length} message${messages.length === 1 ? "" : "s"}`} />}
            </>
          )}
        </Group>
        {!external && (
          <Group title="Permissions">
            <Fact icon="lock" label="Files" value={writes ? "May edit and commit in its worktree. Never pushes." : "Read only"} />
            {run.grants.yolo && <Fact icon="exclamationmark.triangle" label="Checks" value="Every permission check is skipped" />}
            {run.grants.allow.map((rule) => <Fact key={rule} icon="checkmark" label="Also allowed" value={rule} mono />)}
            {run.denials.length > 0 && <Fact icon="hand.raised" label="Refused" value={`${run.denials.length} command${run.denials.length === 1 ? "" : "s"} waiting for your decision`} />}
          </Group>
        )}
        <Group title="Outputs">
          <Fact icon="doc.text" label="Result" value={run.status === "running" ? "Not finished" : run.status === "failed" ? "Failed" : isHtmlOf(run) ? "A report page" : run.output ? "Text" : "None"} />
          {writes && (
            <>
              <Fact icon="plusminus" label="Changes" value={!info ? "Not read yet" : info.stat || (info.dirty.length === 0 ? "None" : `${info.dirty.length} uncommitted file${info.dirty.length === 1 ? "" : "s"}`)} />
              <Fact icon="point.3.connected.trianglepath.dotted" label="Commits" value={!info ? "Not read yet" : info.commits.length === 0 ? "None" : `${info.commits.length}${pushed ? ", pushed" : ", not pushed"}`} />
            </>
          )}
          {run.posts.length > 0 && <Fact icon="paperplane" label="Posted" value={<span className="row wrap">{run.posts.map((p, i) => <PostChip key={i} post={p} pr={run.prNumber} />)}</span>} />}
        </Group>
        {settings.harnesses.length > 0 && (run.status !== "running" || external) && (
          <Group title="Carry on in another tool">
            <span className="caption dim">Opens this run's folder in a tool on {thisComputer}, with the task on your clipboard. It runs there under that tool's own account.</span>
            <div className="row wrap">
              {settings.harnesses.map((h) => (
                <Button
                  key={h.id}
                  variant="outline"
                  size="sm"
                  icon={h.style === "terminal" ? "chevron.left.forwardslash.chevron.right" : "arrow.up.forward.square"}
                  onClick={() => void attempt(api.openRunIn(run.id, h.id))}
                >
                  {h.name}
                </Button>
              ))}
            </div>
          </Group>
        )}
      </div>
    </div>
  );
}
