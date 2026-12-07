// The agent work on one pull request: every run and chat in a list, and the chosen one's own page beside it. "New chat" starts a
// conversation with an agent, with or without a worktree, on the model you pick. `RunsPane.swift`.

import { useEffect, useRef, useState } from "react";
import { Button, Icon, ModelLabel, PromptField, ResizeHandle, SegmentedTabs, useContextMenu } from "../components";
import * as api from "../lib/api";
import { ago } from "../lib/format";
import { useNow } from "../lib/hooks";
import { useSetting } from "../lib/settings";
import { catalog, useSlice } from "../lib/store";
import type { AgentChoice, JobStatus, PullRequest, RunSummary } from "../lib/types";
import { openRun, run as attempt, setUi, toast } from "../lib/ui";
import { AgentPicker } from "./AgentPicker";
import { iconOf, labelOf, ShowRun, writesOf } from "./common";
import { JobBar } from "./JobBar";
import { JobResult } from "./JobResult";
import { providerReady } from "./logic";

const words: Record<JobStatus, { word: string; color: string }> = {
  running: { word: "Running", color: "var(--agent)" },
  done: { word: "Done", color: "var(--success)" },
  failed: { word: "Failed", color: "var(--danger)" },
  queued: { word: "Queued", color: "var(--faint)" },
  awaitingApproval: { word: "Needs you", color: "var(--warning)" },
};

export function RunsWorkspace({ pr, viewId, stacked }: { pr: PullRequest; viewId: string; stacked?: boolean }) {
  const runs = useSlice("runs").runs.filter((r) => r.prNumber === pr.number);
  const [selected, setSelected] = useState<string | null>(null);
  const [composing, setComposing] = useState(false);
  const [saved, save] = useSetting("runsListWidth", 248);
  const [dragged, setDragged] = useState<number | null>(null);
  const width = dragged ?? saved;
  // A run just started may not be in the list yet, so the pick stands until it is gone.
  const known = useRef(new Set<string>());
  for (const r of runs) known.current.add(r.id);
  const picked = selected && (runs.some((r) => r.id === selected) || !known.current.has(selected)) ? selected : null;
  const shown = composing ? null : (picked ?? runs[0]?.id ?? null);

  const show = (id: string) => {
    setSelected(id);
    setComposing(false);
  };

  return (
    <div className="runs-split" style={{ flexDirection: stacked ? "column" : "row" }}>
      <div
        className="runs-list"
        style={stacked ? { height: Math.min(runs.length * 46 + 52, 190), borderRight: 0, borderBottom: "1px solid var(--border)", background: "var(--card)" } : { width, background: "var(--card)" }}
      >
        <div style={{ padding: 10, borderBottom: "1px solid var(--border-muted)", flex: "none" }}>
          <button
            type="button"
            className="row"
            style={{ width: "100%", height: 29, padding: "0 10px", borderRadius: "var(--radius-md)", background: shown ? "var(--inset)" : "var(--hover)", border: `1px solid ${shown ? "var(--border)" : "var(--accent-emphasis)"}` }}
            title="Start a conversation with an agent about this pull request"
            onClick={() => setComposing(true)}
          >
            <Icon name="square.and.pencil" size={12} />
            <span className="strong">New chat</span>
          </button>
        </div>
        {runs.length === 0 ? (
          <span className="caption faint" style={{ padding: 10 }}>Nothing has run here yet. Chats and jobs you start are listed here.</span>
        ) : (
          <div className="scroll fill">
            {runs.map((r) => <Row key={r.id} r={r} on={r.id === shown} viewId={viewId} show={show} />)}
          </div>
        )}
      </div>
      {!stacked && <ResizeHandle width={width} min={180} max={420} reset={248} onChange={setDragged} onCommit={save} />}
      <div className="runs-fill">
        <ShowRun value={show}>
          {shown ? <JobResult key={shown} runId={shown} /> : <NewChat pr={pr} viewId={viewId} started={show} />}
        </ShowRun>
      </div>
    </div>
  );
}

function Row({ r, on, viewId, show }: { r: RunSummary; on: boolean; viewId: string; show: (id: string) => void }) {
  const now = useNow();
  const menu = useContextMenu();
  const chat = r.custom?.templateID === "chat" || !!r.external;
  const status = words[r.status];
  const tool = r.external && catalog().harnesses.find((h) => h.id === r.external!.tool);
  const model = r.agent?.model ?? r.model;
  return (
    <>
      <button
        type="button"
        className="runs-list-row"
        style={{ padding: "6px 12px", background: on ? "var(--hover)" : undefined, boxShadow: on ? "inset 2px 0 0 var(--agent)" : undefined, borderBottom: "1px solid var(--border-muted)" }}
        title="Show this run. Hold ⌘ to add it to Views."
        onClick={(e) => (e.metaKey || e.ctrlKey ? openRun(r.id, { event: e, from: viewId }) : show(r.id))}
        onContextMenu={menu.open([
          { title: "Open as a view", onSelect: () => openRun(r.id, { from: viewId }) },
          ...(r.status === "running" ? [{ title: "Stop", onSelect: () => void attempt(api.stopRun(r.id)) }] : []),
        ])}
      >
        <Icon name={iconOf(r)} size={11} className={on ? "agent" : "dim"} />
        <span className="col fill" style={{ gap: 3 }}>
          <span className="truncate" style={{ fontWeight: on ? 600 : 400 }}>{chat ? r.title : labelOf(r)}</span>
          <span className="row caption" style={{ gap: 6 }}>
            <span className="dot" style={{ color: status.color }} />
            <span className="dim nowrap">{r.status === "running" && tool ? `In ${tool.name}` : status.word}</span>
            {writesOf(r) && <Icon name="arrow.triangle.branch" size={9} className="faint" label="Works in its own worktree" />}
            {model && <span className="faint truncate"><ModelLabel model={model} size={11} className="caption" /></span>}
            <span className="spacer" />
            <span className="faint nowrap">{ago(r.startedAt, now)}</span>
          </span>
        </span>
      </button>
      {menu.element}
    </>
  );
}

/** The page for a chat that hasn't started: what to ask, whether the agent may edit, and which model answers. */
function NewChat({ pr, viewId, started }: { pr: PullRequest; viewId: string; started: (id: string) => void }) {
  const settings = useSlice("settings");
  const [draft, setDraft] = useState("");
  const [worktree, setWorktree] = useState(false);
  const [agent, setAgent] = useState<AgentChoice | null>(null);
  /** Where the chat runs: "" is here, with our own agent; otherwise the id of a tool on this Mac. */
  const [place, setPlace] = useState("");
  const [opening, setOpening] = useState(false);
  const choice = agent ?? settings.defaultAgent;
  const tool = settings.harnesses.find((h) => h.id === place);
  const ready = !!tool || providerReady(choice, settings);
  const empty = !draft.trim();

  useEffect(() => void api.detectHarnesses().catch(() => {}), []);

  const send = async () => {
    const message = draft.trim();
    if (!message || opening) return;
    if (!ready) {
      toast("warning", "Add an API key first", "This model's account needs one in Settings.");
      return;
    }
    setOpening(true);
    const id = await attempt(tool ? api.handOff(message, pr.number, worktree, tool.id) : api.startChat(message, pr.number, worktree, agent));
    setOpening(false);
    if (!id) return;
    if (!tool && agent) await attempt(api.setChatAgent(`run:${id}`, agent));
    setUi({ selectedJobId: id });
    setDraft("");
    started(id);
  };

  return (
    <div className="runs-page" style={{ alignItems: "center", padding: 22 }}>
      <div className="col" style={{ width: "100%", maxWidth: 720, gap: 18 }}>
        <div className="col" style={{ gap: 4 }}>
          <span className="headline">New chat on #{pr.number}</span>
          <span className="dim truncate">{pr.title}</span>
        </div>
        <div className="runs-composer" style={{ margin: 0 }}>
          <div style={{ padding: 10 }}>
            <PromptField value={draft} onChange={setDraft} onSubmit={() => void send()} placeholder={worktree ? "What should the agent change?" : "What do you want to know?"} autoFocus />
          </div>
          <div className="hline muted" />
          <div className="row wrap" style={{ padding: "6px 10px", gap: 12 }}>
            <SegmentedTabs items={[{ value: "read", title: "Read only" }, { value: "tree", title: "In a worktree" }]} value={worktree ? "tree" : "read"} onChange={(v) => setWorktree(v === "tree")} />
            {!tool && <AgentPicker selection={choice} onChange={setAgent} />}
            <span className="spacer" />
            {tool ? (
              <Button variant="default" icon="arrow.up.forward.square" disabled={empty || opening} title={`Opens ${tool.name} on this task. It runs there, under your ${tool.name} account.`} onClick={() => void send()}>
                Open in {tool.name}
              </Button>
            ) : (
              <Button
                variant={worktree ? "agent" : "default"}
                icon={worktree ? "hammer" : "arrow.up"}
                disabled={empty || !ready || opening}
                title={ready ? "Start the chat (Return)" : "This model's account needs a key first"}
                onClick={() => void send()}
              >
                {worktree ? "Start" : "Ask"}
              </Button>
            )}
          </div>
        </div>
        {settings.harnesses.length > 0 && (
          <div className="row wrap" style={{ gap: 10 }}>
            <span className="caption dim">Run in</span>
            <SegmentedTabs items={[{ value: "", title: "forkhand" }, ...settings.harnesses.map((h) => ({ value: h.id, title: h.name }))]} value={place} onChange={setPlace} />
          </div>
        )}
        <span className="caption dim">
          {tool
            ? tool.style === "terminal"
              ? `${tool.name} opens in a terminal window with this task${worktree ? ", in its own worktree" : ", in your checkout"}. It uses your ${tool.name} account and settings. You are told here when it commits and when it exits.`
              : `${tool.name} opens on ${worktree ? "a new worktree" : "your checkout"} and the task is copied to your clipboard to paste. It uses your ${tool.name} account. You are told here when it commits; mark it done when you are finished.`
            : worktree
              ? "The agent gets its own worktree on a new branch from this pull request's head. It may edit and commit there. Nothing is pushed until you push it."
              : "The agent reads the pull request and the repository and answers. It changes nothing."}
        </span>
        {!ready && choice.source !== "claude" && (
          <span className="caption warn">
            {choice.source === "opencode" ? "Add an OpenCode key from the model menu to use this model." : "Add an API key in Settings to use this model."}
          </span>
        )}
        <div className="card" style={{ overflow: "hidden" }}>
          <JobBar pr={pr} viewId={viewId} onRun={started} />
        </div>
      </div>
    </div>
  );
}
