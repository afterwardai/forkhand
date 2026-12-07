// Everything the agent says and does, in order, live while it runs. Then its answer, and your follow-ups in the same thread.

import { useEffect, useRef, useState } from "react";
import { Button, Icon, Markdown, ModelLabel, Spinner, TextArea } from "../components";
import * as api from "../lib/api";
import { useAsync, useChat, useNow } from "../lib/hooks";
import { useSlice } from "../lib/store";
import type { JobEvent, JobRun, LiveReply } from "../lib/types";
import { copy, run as attempt, setUi } from "../lib/ui";
import { ChatMessages } from "./Chat";
import { cost, isHtmlOf, timeOf } from "./common";
import { buildBlocks, clock, exploreTitle, failureText, liveStatus, toolSummary, toolTarget, toolVerb, type Block, type ToolPair } from "./logic";
import { fullTab } from "./fullTab";

// ---- rows

interface RowContext {
  open: Set<string>;
  toggle: (id: string) => void;
  lanes: number;
  worktree?: string;
  repo?: string;
}

function Mark({ color, glyph = "●", faded }: { color: string; glyph?: string; faded?: boolean }) {
  return <span className="runs-mark" style={{ color, opacity: faded ? 0.5 : 1, fontSize: glyph === "●" ? 8 : 11 }} aria-hidden>{glyph}</span>;
}

function SaidText({ event, ctx }: { event: JobEvent; ctx: RowContext }) {
  const { data } = useAsync(async () => (event.text.includes("{") ? api.readableText(event.text) : event.text), [event.text]);
  const shown = ctx.open.has(event.id);
  if (data !== undefined && data !== event.text && !shown) {
    return (
      <div className="col" style={{ gap: 4, alignItems: "flex-start" }}>
        <div className="dim runs-pre">{data}</div>
        <button type="button" className="runs-link" onClick={() => ctx.toggle(event.id)}>Show the data</button>
      </div>
    );
  }
  const long = event.text.length > 1800;
  return (
    <div className="col" style={{ gap: 4, alignItems: "flex-start" }}>
      <div className="runs-select" style={{ width: "100%" }}><Markdown text={long && !shown ? `${event.text.slice(0, 1800)}…` : event.text} /></div>
      {long && <button type="button" className="runs-link" onClick={() => ctx.toggle(event.id)}>{shown ? "Show less" : `Show all ${event.text.length} characters`}</button>}
    </div>
  );
}

function ToolLine({ call, result, running, ctx }: ToolPair & { running: boolean; ctx: RowContext }) {
  const open = ctx.open.has(call.id);
  const color = result?.isError ? "var(--danger)" : running ? "var(--agent)" : "var(--success)";
  const more = !!result && (result.text.includes("\n") || result.characters > 0);
  return (
    <div className="col" style={{ gap: 2 }}>
      <button type="button" className="row" style={{ alignItems: "baseline", width: "100%" }} aria-expanded={open} onClick={() => result && ctx.toggle(call.id)}>
        <Mark color={color} faded={running} />
        <span className={`fill ${open ? "runs-pre" : "truncate"}`}>
          <b>{toolVerb(call.title)}</b>
          <span className="mono dim">  {toolTarget(call.text, ctx.worktree, ctx.repo)}</span>
        </span>
        {call.lane && ctx.lanes > 1 && <span className="micro info">{call.lane}</span>}
        <span className="micro nums faint">{timeOf(call.at)}</span>
      </button>
      {result && (
        <button type="button" className="row" style={{ alignItems: "baseline", gap: 6, paddingLeft: 18 }} onClick={() => ctx.toggle(call.id)}>
          <span className="faint" aria-hidden>⎿</span>
          <span className={`mono truncate ${result.isError ? "bad" : "faint"}`}>{toolSummary(call, result)}</span>
          {more && <span className="micro info">{open ? "less" : "more"}</span>}
        </button>
      )}
      {result && open && <div className={`runs-output ${result.isError ? "bad" : "dim"}`}>{result.text}</div>}
    </div>
  );
}

function Row({ block, last, working, ctx }: { block: Block; last: boolean; working: boolean; ctx: RowContext }) {
  if (block.type === "started") return <div className="runs-line caption faint">{block.event.text}</div>;
  if (block.type === "text") {
    return (
      <div className="runs-line row" style={{ alignItems: "baseline" }}>
        <Mark color="var(--foreground)" />
        <div className="fill"><SaidText event={block.event} ctx={ctx} /></div>
      </div>
    );
  }
  if (block.type === "thought") {
    const e = block.event;
    const shown = ctx.open.has(e.id);
    return (
      <button type="button" className="runs-line row" style={{ alignItems: "baseline" }} aria-expanded={shown} onClick={() => ctx.toggle(e.id)}>
        <Mark color="var(--faint)" glyph="✻" />
        {shown ? (
          <span className="fill dim runs-pre" style={{ fontStyle: "italic" }}>{e.text}</span>
        ) : (
          <span className="fill truncate">
            <span className="faint">Thinking  </span>
            <i className="dim">{(e.text.split("\n").find(Boolean) ?? "").slice(0, 140)}{e.text.length > 140 ? "…" : ""}</i>
          </span>
        )}
      </button>
    );
  }
  if (block.type === "tool") {
    return <div className="runs-line"><ToolLine call={block.call} result={block.result} running={working && last && !block.result} ctx={ctx} /></div>;
  }
  if (block.type !== "explore") return null;
  const running = working && last;
  const open = ctx.open.has(block.id) || running;
  return (
    <div className="runs-line col" style={{ gap: 6 }}>
      <button type="button" className="row" aria-expanded={open} onClick={() => ctx.toggle(block.id)}>
        <Mark color={running ? "var(--agent)" : "var(--success)"} />
        <b>{exploreTitle(block.group)}</b>
        <Icon name={open ? "chevron.down" : "chevron.right"} size={8} className="faint" />
      </button>
      {open && (
        <div className="col" style={{ gap: 4, paddingLeft: 18 }}>
          {block.group.map((g) => <ToolLine key={g.call.id} call={g.call} result={g.result} running={false} ctx={ctx} />)}
        </div>
      )}
    </div>
  );
}

const glyphs = ["✻", "✺", "✹", "✸", "✷", "✶"];

/** The end of a running transcript: the words as they arrive, then what it is doing and how long it has been. */
function Tail({ run, live }: { run: JobRun; live: LiveReply | null }) {
  const now = useNow(200);
  const tools = run.events.filter((e) => e.kind === "tool").length;
  return (
    <div className="runs-line col">
      {live?.thinking && (
        <div className="row" style={{ alignItems: "baseline" }}>
          <Mark color="var(--agent)" glyph="✻" />
          <div className="fill dim runs-pre" style={{ fontStyle: "italic" }}>{live.thinking.length > 500 ? `…${live.thinking.slice(-500)}` : live.thinking}</div>
        </div>
      )}
      {live?.text && (
        <div className="row" style={{ alignItems: "baseline" }}>
          <Mark color="var(--agent)" />
          <div className="fill runs-pre">{live.text}<span className="agent"> ▍</span></div>
        </div>
      )}
      <div className="row">
        <Mark color="var(--agent)" glyph={glyphs[Math.floor(now / 200) % glyphs.length]!} />
        <span className="agent truncate" style={{ fontWeight: 500 }}>{liveStatus(live)}</span>
        <span className="caption nums faint nowrap">({clock((now - Date.parse(run.startedAt)) / 1000)} · {tools} tool calls · Esc to stop)</span>
      </div>
    </div>
  );
}

function LiveBar({ run }: { run: JobRun }) {
  const now = useNow(1000);
  const tools = run.events.filter((e) => e.kind === "tool").length;
  return (
    <div className="runs-band row" style={{ height: 32, padding: "0 16px", background: "var(--card)", gap: 10 }}>
      <span className="agent"><Spinner /></span>
      <span className="strong">Working</span>
      <span className="nums dim">{clock((now - Date.parse(run.startedAt)) / 1000)}</span>
      <span className="dim nowrap">{tools} tool call{tools === 1 ? "" : "s"}</span>
      <span className="spacer" />
      <span className="caption faint truncate">The page or report is written at the end, so the last step can take a few minutes.</span>
    </div>
  );
}

// ---- the thread

export function Conversation({ run, reply, opening, chatKey, upTo }: {
  run: JobRun;
  reply?: LiveReply | null;
  /** What the run was asked, shown as the first message. */
  opening?: string;
  chatKey?: string;
  /** For replay: show only what had happened this many seconds into the run. */
  upTo?: number;
}) {
  const [open, setOpen] = useState<Set<string>>(new Set());
  const repo = useSlice("repo").repo?.path;
  const pr = useSlice("prs").pullRequests.find((p) => p.number === run.prNumber);
  const chat = useChat(chatKey ?? `run:${run.id}`);
  const scroller = useRef<HTMLDivElement>(null);
  const near = useRef(true);

  const events = upTo === undefined ? run.events : run.events.filter((e) => (Date.parse(e.at) - Date.parse(run.startedAt)) / 1000 <= upTo);
  const answer = upTo === undefined && run.status === "done" && run.output?.trim() ? run.output : null;

  // The agent's last words are the answer itself, so that step isn't shown a second time above it.
  const lastSaid = events.at(-1)?.kind === "said" ? events.at(-1)!.text : "";
  const { data: readable } = useAsync(async () => (lastSaid.includes("{") ? api.readableText(lastSaid) : lastSaid), [lastSaid]);
  const repeats = !!answer && !isHtmlOf(run) && !!lastSaid && (answer.includes(lastSaid.slice(0, 120)) || (readable !== undefined && readable !== lastSaid));
  const blocks = buildBlocks(repeats ? events.slice(0, -1) : events);

  const working = run.status === "running" && upTo === undefined;
  const messages = chat?.thread.messages.length ?? 0;
  const busy = !!chat?.busy;
  const followUps = !!chatKey && upTo === undefined && (messages > 0 || busy);

  const toEnd = () => {
    const el = scroller.current;
    if (el) el.scrollTop = el.scrollHeight;
  };
  // Following a run keeps its newest line in view, unless you scrolled up to read.
  useEffect(() => {
    if ((working || upTo !== undefined) && near.current) toEnd();
  }, [events.length, reply?.text.length, upTo]);
  // A new message, or the agent starting or finishing a reply, brings the end of the thread into view.
  useEffect(() => {
    if (messages > 0) toEnd();
  }, [messages, busy]);

  const ctx: RowContext = {
    open,
    toggle: (id) => setOpen((o) => {
      const next = new Set(o);
      if (!next.delete(id)) next.add(id);
      return next;
    }),
    lanes: new Set(run.events.map((e) => e.lane).filter(Boolean)).size,
    worktree: run.worktree,
    repo,
  };

  return (
    <div className="runs-fill">
      {run.status === "running" && !run.external && upTo === undefined && <LiveBar run={run} />}
      {events.length === 0 && run.status === "running" ? (
        <div className="empty">
          <Spinner />
          <span>Starting the agent…</span>
          <span className="caption faint">The first steps appear here as soon as it begins.</span>
        </div>
      ) : (
        <div
          ref={scroller}
          className="scroll fill"
          style={{ paddingTop: 6, paddingBottom: 6 }}
          onScroll={(e) => {
            const el = e.currentTarget;
            near.current = el.scrollHeight - el.scrollTop - el.clientHeight < 60;
          }}
        >
          {opening && upTo === undefined && (
            <div className="col" style={{ padding: "4px 14px 8px" }}>
              <div className="runs-bubble runs-pre">{opening}</div>
            </div>
          )}
          {blocks.map((b, i) => <Row key={b.id} block={b} last={i === blocks.length - 1} working={working} ctx={ctx} />)}
          {working && <Tail run={run} live={reply ?? null} />}
          {answer ? (
            <div className="col" style={{ padding: "8px 14px", gap: 6, alignItems: "flex-start" }}>
              <div className="row wrap" style={{ gap: 6 }}>
                <span className="dot agent" />
                <span className="micro dim">Agent</span>
                {run.model && <span className="faint"><ModelLabel model={run.model} size={12} /></span>}
                {run.costUSD != null && <span className="mono nums faint">{cost(run.costUSD)}</span>}
                {run.finishedAt && <span className="mono faint">{timeOf(run.finishedAt)}</span>}
              </div>
              {isHtmlOf(run) ? (
                <>
                  <span>The report is ready. It is shown beside this thread.</span>
                  <Button variant="outline" size="sm" icon="arrow.up.left.and.arrow.down.right" onClick={() => { fullTab.set("result"); setUi({ fullRun: run.id }); }}>View it in full</Button>
                </>
              ) : (
                <>
                  <div className="runs-select" style={{ width: "100%" }}><Markdown text={answer} /></div>
                  <button type="button" className="row caption dim" style={{ gap: 5 }} onClick={() => void copy(answer)}><Icon name="doc.on.doc" size={11} />Copy</button>
                </>
              )}
            </div>
          ) : upTo === undefined && run.status === "failed" ? (
            <div className="row" style={{ padding: "8px 14px", alignItems: "flex-start" }}>
              <Icon name="exclamationmark.triangle.fill" size={12} className="warn" />
              <div className="runs-pre">{failureText(run)}</div>
            </div>
          ) : null}
          {followUps && (
            <>
              <div className="row" style={{ padding: "8px 14px" }}>
                <div className="hline muted fill" />
                <span className="caption faint">Follow-up</span>
                <div className="hline muted fill" />
              </div>
              <div style={{ padding: "0 14px 10px" }}><ChatMessages chatKey={chatKey!} pr={pr} run={run} /></div>
            </>
          )}
        </div>
      )}
    </div>
  );
}

/** Scrubs through a finished run: drag the slider and the conversation shows what had happened by then. */
export function Replay({ run }: { run: JobRun }) {
  const last = run.events.at(-1)?.at ?? run.finishedAt;
  const length = Math.max(1, ((last ? Date.parse(last) : Date.now()) - Date.parse(run.startedAt)) / 1000);
  const [t, setT] = useState<number | null>(null);
  const at = t ?? length;
  return (
    <div className="runs-fill">
      <div className="runs-band row" style={{ height: 36, padding: "0 16px", gap: 12, background: "var(--card)" }}>
        <span className="caption nums dim" style={{ width: 40, textAlign: "right" }}>{clock(at)}</span>
        <input type="range" className="fill" aria-label="Time into the run" min={0} max={length} step="any" value={at} onChange={(e) => setT(Number(e.target.value))} />
        <span className="caption nums faint" style={{ width: 40 }}>{clock(length)}</span>
      </div>
      <Conversation run={run} upTo={at} />
    </div>
  );
}

/** The agent's plan, ready for a decision. Nothing is written until it is approved. */
export function PlanApproval({ run }: { run: JobRun }) {
  const [plan, setPlan] = useState(run.output ?? "");
  return (
    <div className="runs-fill">
      <div className="runs-band row wrap" style={{ padding: "8px 16px", gap: 10, background: "var(--card)" }}>
        <Icon name="hand.raised.fill" className="warn" />
        <div className="col fill" style={{ gap: 2, minWidth: 220 }}>
          <span className="headline">Approve the plan</span>
          <span className="caption dim">No code is written until you approve. Edit the plan if it needs changing; the agent will follow your version.</span>
        </div>
        <Button onClick={() => void attempt(api.rejectPlan(run.id))}>Decline</Button>
        <Button variant="default" icon="checkmark" onClick={() => void attempt(api.approvePlan(run.id, plan))}>Approve and run</Button>
      </div>
      <TextArea className="fill mono" aria-label="The plan" style={{ resize: "none", border: 0, borderRadius: 0, padding: 12 }} value={plan} onChange={(e) => setPlan(e.target.value)} />
    </div>
  );
}
