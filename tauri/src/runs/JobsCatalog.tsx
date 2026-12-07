// "Run a job": pick what to run it on at the left, then every job with what it does, what it makes, how the last run went, and a Run
// button. `JobsCatalog.swift`.

import { useState } from "react";
import { Button, Icon, IconButton, Menu, TextArea, TextField, type MenuEntry } from "../components";
import * as api from "../lib/api";
import { ago } from "../lib/format";
import { useNow } from "../lib/hooks";
import { jobChoices, type JobChoice } from "../lib/jobs";
import { catalog, useSlice } from "../lib/store";
import type { JobStatus, PullRequest, RunSummary } from "../lib/types";
import { go, run as attempt, setUi, useUi } from "../lib/ui";
import { agoWords } from "./common";
import { latestRun, providerReady, runJobKey } from "./logic";

const grid = "250px minmax(0, 1fr) 138px 170px 92px";

const statusWords: Record<JobStatus, [string, string]> = {
  running: ["Running", "var(--agent)"], done: ["Done", "var(--success)"], failed: ["Failed", "var(--danger)"],
  queued: ["Queued", "var(--faint)"], awaitingApproval: ["Needs approval", "var(--warning)"],
};

const risks = { low: ["Low", "var(--success)"], medium: ["Medium", "var(--warning)"], high: ["High", "var(--danger)"] } as const;

/** What the Run button does for a job given the selection. */
type Fit = { kind: "task" } | { kind: "repo"; note?: string } | { kind: "pr"; pr: PullRequest } | { kind: "needsPr" };

function fitOf(c: JobChoice, pr: PullRequest | undefined): Fit {
  if (c.kind === "implement") return { kind: "task" };
  if (!c.isPr) return { kind: "repo", note: pr && `Runs on the whole repository, not on #${pr.number}` };
  return pr ? { kind: "pr", pr } : { kind: "needsPr" };
}

function JobRow({ c, pr, ready, repoName, runs }: { c: JobChoice; pr?: PullRequest; ready: boolean; repoName: string; runs: RunSummary[] }) {
  const now = useNow();
  const runAs = useUi((s) => s.runAs);
  const [planning, setPlanning] = useState(false);
  const [task, setTask] = useState("");
  const fit = fitOf(c, pr);
  const dimmed = fit.kind === "needsPr";
  const target = fit.kind === "pr" ? fit.pr.number : undefined;
  const last = target != null ? latestRun(runs, c.id, target) : runs.find((r) => r.prNumber == null && runJobKey(r) === c.id);
  const html = catalog().jobKinds.find((k) => k.id === c.kind)?.output === "html";
  const note = fit.kind === "repo" ? fit.note : fit.kind === "needsPr" ? "Pick a pull request on the left to run this." : undefined;

  const start = async (number: number | null, text = "") => {
    const id = await attempt(api.runAs(c.id, number, text, runAs));
    if (id) {
      setUi({ selectedJobId: id });
      go("jobs");
    }
  };

  return (
    <div style={{ borderTop: "1px solid var(--border-muted)" }}>
      <div style={{ display: "grid", gridTemplateColumns: grid, gap: 14, alignItems: "center", padding: "0 16px", height: 52, opacity: dimmed ? 0.55 : 1 }}>
        <span className="row" style={{ gap: 10 }}>
          <Icon name={c.icon} size={15} className="dim" />
          <span className="col" style={{ gap: 2 }}>
            <span className="strong truncate">{c.title}</span>
            <span className="caption faint">{html ? "visual report" : c.writes ? "edits in a worktree" : "markdown"}</span>
          </span>
        </span>
        <span className="col" style={{ gap: 1 }} title={c.summary}>
          <span className={`caption dim ${note ? "truncate" : "runs-clamp2"}`}>{c.summary}</span>
          {note && <span className="caption faint truncate">{note}</span>}
        </span>
        <span className="caption dim truncate">{html ? "Report page" : c.writes ? "Commits on a branch" : "Written answer"}</span>
        {last && !dimmed ? (
          <button type="button" className="row caption dim" style={{ gap: 6 }} title="Open that run" onClick={() => { setUi({ selectedJobId: last.id }); go("jobs"); }}>
            <span className="dot" style={{ color: statusWords[last.status][1] }} />
            <span className="truncate">{statusWords[last.status][0]} · {agoWords(ago(last.startedAt, now))}</span>
          </button>
        ) : (
          <span className="caption faint">{dimmed ? "–" : "never"}</span>
        )}
        <span className="row" style={{ justifyContent: "flex-end" }}>
          {fit.kind === "task" ? (
            <Button variant="outline" size="sm" icon="play.fill" disabled={!ready} aria-label={`Plan ${c.title}`} title="Describe what to build, then plan it" onClick={() => setPlanning(!planning)}>Plan</Button>
          ) : (
            <Button
              variant="outline"
              size="sm"
              icon="play.fill"
              disabled={!ready || fit.kind === "needsPr"}
              aria-label={fit.kind === "needsPr" ? `Run ${c.title}, pick a pull request first` : `Run ${c.title} on ${fit.kind === "pr" ? `#${fit.pr.number}` : repoName}`}
              title={fit.kind === "pr" ? `Run on #${fit.pr.number}` : fit.kind === "repo" ? `Run on ${repoName}` : undefined}
              onClick={() => void start(target ?? null)}
            >
              Run
            </Button>
          )}
        </span>
      </div>
      {fit.kind === "task" && planning && (
        <div className="row" style={{ gap: 10, padding: "0 16px 12px 48px" }}>
          <TextArea className="fill" rows={2} autoFocus aria-label="What should it build or change?" placeholder="What should it build or change?" value={task} onChange={(e) => setTask(e.target.value)} />
          <Button variant="default" icon="play.fill" disabled={!ready || !task.trim()} onClick={() => { void start(null, task); setTask(""); setPlanning(false); }}>Plan it</Button>
        </div>
      )}
    </div>
  );
}

const GroupHead = ({ title, children }: { title: string; children?: React.ReactNode }) => (
  <div className="row" style={{ height: 44, padding: "0 16px", borderTop: "1px solid var(--border-muted)" }}>
    <span className="strong dim">{title}</span>
    <span className="spacer" />
    {children}
  </div>
);

function PickRow({ on, onClick, children }: { on: boolean; onClick: () => void; children: React.ReactNode }) {
  return (
    <button
      type="button"
      className={`row ${on ? "" : "runs-click"}`}
      aria-pressed={on}
      style={{ width: "100%", height: 48, padding: "0 14px", gap: 10, background: on ? "var(--hover)" : undefined, borderBottom: "1px solid var(--border-muted)", flex: "none" }}
      onClick={onClick}
    >
      {children}
    </button>
  );
}

export function JobsCatalog() {
  const prs = useSlice("prs");
  const runs = useSlice("runs").runs;
  const repo = useSlice("repo").repo;
  const factory = useSlice("factory");
  const team = useSlice("team").agents;
  const ready = providerReady(null, useSlice("settings"));
  const runAs = useUi((s) => s.runAs);
  // Opens on the pull request for the branch you are on, until you choose.
  const [picked, setPicked] = useState<number | null | undefined>(undefined);
  const [query, setQuery] = useState("");
  const number = picked === undefined ? prs.currentPr : picked;
  const selected = prs.pullRequests.find((p) => p.number === number);
  const repoName = repo?.displayName ?? "";

  const q = query.trim().toLowerCase().replaceAll("#", "");
  const visible = [...prs.pullRequests]
    .sort((a, b) => Date.parse(b.updatedAt ?? "1970") - Date.parse(a.updatedAt ?? "1970"))
    .filter((p) => !q || String(p.number).includes(q) || [p.title, p.head, p.author].some((s) => s.toLowerCase().includes(q)));

  const choices = [...jobChoices(true), ...jobChoices(false)];
  const listed = catalog().jobKinds.filter((k) => k.listed);
  const builtin = listed.flatMap((k) => choices.find((c) => c.id === k.id) ?? []);
  const custom = factory.customJobs.flatMap((t) => choices.find((c) => c.id === `custom:${t.id}`) ?? []);

  const chosen = team.find((a) => a.id === runAs);
  const skills = chosen?.skills?.length ?? 0;
  const asItems: MenuEntry[] = [
    { title: "No one in particular", onSelect: () => setUi({ runAs: null }) },
    "divider",
    ...team.map((a) => ({ title: a.name + (a.paused ? " (paused)" : ""), icon: a.icon, onSelect: () => setUi({ runAs: a.id }) })),
  ];
  const row = (c: JobChoice) => <JobRow key={c.id} c={c} pr={selected} ready={ready} repoName={repoName} runs={runs} />;

  return (
    <div className="runs-fill">
      <div className="col" style={{ gap: 4, padding: "16px 20px 12px", flex: "none" }}>
        <span className="title">Run a job</span>
        <span className="dim">An agent reads the repository and does one defined piece of work. Nothing reaches GitHub until you post it.</span>
      </div>
      <div className="runs-split" style={{ gap: "var(--island-gap)", padding: "0 12px 12px" }}>
        <div className="island" style={{ width: 300, flex: "none", background: "var(--card)" }}>
          <div className="micro faint" style={{ padding: "10px 14px" }}>Pull request</div>
          <div className="row" style={{ padding: "0 12px 10px", borderBottom: "1px solid var(--border-muted)" }}>
            <TextField aria-label="Find a pull request" placeholder="Number, title, branch or author" value={query} onChange={(e) => setQuery(e.target.value)} />
            {query && <IconButton icon="xmark.circle.fill" help="Clear search" onClick={() => setQuery("")} />}
          </div>
          <div className="scroll fill">
            {!query && (
              <PickRow on={!selected} onClick={() => setPicked(null)}>
                <Icon name="folder" size={13} className="dim" />
                <span className="col" style={{ gap: 2 }}>
                  <span className="strong">Whole repository</span>
                  <span className="caption dim truncate">{repoName}</span>
                </span>
              </PickRow>
            )}
            {visible.map((pr) => {
              const risk = prs.risks[pr.number];
              return (
                <PickRow key={pr.number} on={number === pr.number} onClick={() => setPicked(pr.number)}>
                  <span className="col fill" style={{ gap: 2 }}>
                    <span className="strong truncate">{pr.title}</span>
                    <span className="caption dim truncate"><span className="nums">#{pr.number}</span> · {pr.author}</span>
                  </span>
                  {risk && <span className="dot" role="img" aria-label={`Risk: ${risks[risk.tier][0]}`} style={{ color: risks[risk.tier][1], width: 7, height: 7 }} />}
                </PickRow>
              );
            })}
            {visible.length === 0 && <div className="dim" style={{ padding: 14 }}>{prs.pullRequests.length === 0 ? "No open pull requests." : "No pull request matches."}</div>}
          </div>
        </div>
        <div className="island fill" style={{ background: "var(--card)" }}>
          {/* Who the jobs below run as. An agent brings its brief, skills, model and budget. */}
          <div className="row" style={{ minHeight: 52, padding: "0 16px", gap: 10, borderBottom: "1px solid var(--border-muted)", flex: "none" }}>
            <span className="strong nowrap">Run as</span>
            <Menu items={asItems} trigger={({ toggle }) => <Button icon={chosen?.icon ?? "person"} onClick={toggle}>{chosen?.name ?? "No one in particular"}<Icon name="chevron.down" size={9} /></Button>} />
            <span className="caption dim runs-clamp2">
              {chosen
                ? `It brings its brief${skills ? `, ${skills} skill${skills === 1 ? "" : "s"}` : ""}, its model and its budget. The run is listed as its work.`
                : "The job runs with the model and budget in Settings."}
            </span>
          </div>
          <div className="scroll fill" style={{ overflowX: "auto" }}>
            <div style={{ minWidth: 780 }}>
              <div className="micro faint" style={{ display: "grid", gridTemplateColumns: grid, gap: 14, alignItems: "center", height: 34, padding: "0 16px", borderBottom: "1px solid var(--border)" }}>
                <span>Job</span>
                <span>What it does</span>
                <span>Output</span>
                <span>{selected ? `Last run on #${selected.number}` : "Last run"}</span>
                <span />
              </div>
              <GroupHead title="Built in" />
              {builtin.map(row)}
              <GroupHead title="Your jobs">
                <Button variant="outline" size="sm" icon="slider.horizontal.3" onClick={() => setUi({ jobEditor: { id: null } })}>Create or edit jobs</Button>
              </GroupHead>
              {custom.length === 0 && (
                <div className="caption dim" style={{ padding: "12px 16px" }}>
                  Start from a template (security audit, release notes, write tests…) or write your own. They are saved in .factory/tasks/ so the team shares them.
                </div>
              )}
              {custom.map(row)}
            </div>
          </div>
          {!ready && (
            <div className="row warn" style={{ height: 40, padding: "0 16px", borderTop: "1px solid var(--border-muted)", flex: "none" }}>
              <Icon name="exclamationmark.triangle.fill" />Add an API key in Settings to run jobs.
            </div>
          )}
        </div>
      </div>
    </div>
  );
}
