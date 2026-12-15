// A staffing board. Each agent is a row whose cells are now, next and today, so who is doing what reads across; the one you pick
// opens beside it. `TeamView.swift`.

import { useState } from "react";
import { Button, Chip, HatchStrip, ModelLabel, useElementWidth } from "../components";
import { dollars } from "../lib/format";
import { useSlice } from "../lib/store";
import type { DeskSummary, FactoryAgent, RunSummary } from "../lib/types";
import { setUi, useUi } from "../lib/ui";
import { AgentForm } from "./AgentForm";
import { AgentPanel } from "./AgentPanel";
import { AgentGlyph } from "./common";
import { editAgent } from "./draft";
import { blankAgent } from "./logic";

export const emptyDesk: DeskSummary = { now: [], next: [], finished: [], status: "free", doneToday: 0, backToday: 0, costToday: 0, costWeek: 0, week: [] };

/** The last thing a running step did, in a line. */
export function liveLine(runs: RunSummary[], runId: string | null): string | null {
  const r = runs.find((x) => x.id === runId);
  if (!r || r.status !== "running") return null;
  const e = r.lastEvent;
  if (!e) return "Starting…";
  if (e.kind !== "tool" && e.kind !== "said") return "Working…";
  return ((e.kind === "tool" ? `${e.title} ` : "") + (e.text.split("\n", 1)[0] ?? "")).slice(0, 90);
}

const drafts = new WeakMap<object, number>();
let draftCount = 0;
const draftKey = (d: object) => drafts.get(d) ?? (drafts.set(d, ++draftCount), draftCount);

/** Seven small bars, today last and in blue. */
function WeekBars({ week }: { week: DeskSummary["week"] }) {
  const top = Math.max(1, ...week.map((d) => d.done));
  return (
    <span className="row" style={{ alignItems: "flex-end", gap: 2, height: 16 }} title="Steps finished, last 7 days">
      {week.map((d, i) => (
        <span key={i} style={{ width: 5, height: Math.max((d.done / top) * 16, 2), borderRadius: 1, background: i === week.length - 1 ? "var(--accent)" : "var(--border)" }} />
      ))}
    </span>
  );
}

function Row({ agent, desk, selected, showNext, columns, onClick }: { agent: FactoryAgent; desk: DeskSummary; selected: boolean; showNext: boolean; columns: string; onClick: () => void }) {
  const runs = useSlice("runs").runs;
  const item = desk.now.find((i) => i.state === "blocked") ?? desk.now[0];
  const live = item && item.state !== "blocked" ? liveLine(runs, item.runID) : null;
  const idle = desk.doneToday === 0 && desk.costToday === 0 && desk.backToday === 0;
  return (
    <button
      type="button"
      className="runs-board-row"
      style={{ gridTemplateColumns: columns, padding: "12px 16px", opacity: desk.status === "paused" ? 0.6 : 1, background: selected ? "var(--hover)" : undefined, boxShadow: selected ? "inset 2px 0 0 var(--accent)" : undefined }}
      aria-pressed={selected}
      onClick={onClick}
    >
      <span className="row" style={{ alignItems: "flex-start", gap: 10 }}>
        <AgentGlyph icon={agent.icon} status={desk.status} identity={agent.id} size={40} />
        <span className="col" style={{ gap: 2 }}>
          <span className="strong truncate" style={{ fontWeight: 600 }}>{agent.name}</span>
          <span className="row caption dim" style={{ gap: 6 }}>
            {agent.model ? <ModelLabel model={agent.model.model} size={12} className="caption" /> : <span className="truncate">Default model</span>}
            {agent.custom && <Chip tone="outline" capsule>yours</Chip>}
          </span>
        </span>
      </span>
      <span className="col" style={{ gap: 0 }}>
        {item ? (
          <span className="row" style={{ alignItems: "flex-start", gap: 10 }}>
            <Chip tone={item.state === "blocked" ? "warn" : "agent"} dot>{item.state === "blocked" ? "Needs you" : "Working"}</Chip>
            <span className="col fill" style={{ gap: 2 }}>
              <span className="strong runs-clamp2">{item.title}</span>
              <span className="caption dim runs-clamp2">{item.context}</span>
              {item.state === "blocked" ? <span className="caption warn runs-clamp3">Asks you: {item.question ?? "a decision"}</span>
                : live && <span className="mono agent truncate">{live}</span>}
            </span>
          </span>
        ) : desk.status === "paused" ? (
          <span className="faint">Paused</span>
        ) : (
          // An idle agent says nothing: a hatched strip marks time with no work on it.
          <span style={{ maxWidth: 200 }} title="Free. It takes the next step that is ready." role="img" aria-label="Idle"><HatchStrip /></span>
        )}
      </span>
      {showNext && (
        <span className="col" style={{ gap: 4 }}>
          {desk.next.slice(0, 3).map((q) => (
            <span key={q.id} className="row" style={{ alignItems: "baseline", gap: 6 }}>
              {q.label && <span className="mono faint">{q.label}</span>}
              <span className="caption dim truncate">{q.title}</span>
            </span>
          ))}
          {desk.next.length > 3 && <span className="caption faint">and {desk.next.length - 3} more</span>}
        </span>
      )}
      <span className="col" style={{ gap: 3 }}>
        {!idle && (
          <>
            <span className="caption nums dim"><b style={{ color: "var(--foreground)" }}>{desk.doneToday}</b> done, {dollars(desk.costToday)}</span>
            {desk.backToday > 0 && <span className="caption warn">{desk.backToday} sent back</span>}
            <WeekBars week={desk.week} />
          </>
        )}
      </span>
    </button>
  );
}

export function TeamView() {
  const { agents, desks, templates } = useSlice("team");
  const draft = useUi((s) => s.teamDraft);
  const [selected, setSelected] = useState<string | null>(null);
  const [ref, width] = useElementWidth<HTMLDivElement>();
  const chosen = agents.find((a) => a.id === selected) ?? agents[0];
  const wide = width >= 980;
  const showNext = width - (wide ? 400 : 0) >= 720;
  const columns = `220px minmax(0, 1fr) ${showNext ? "minmax(0, 1fr) " : ""}130px`;
  const all = agents.map((a) => desks[a.id] ?? emptyDesk);
  const working = all.filter((d) => d.status === "working").length;
  const waiting = all.filter((d) => d.status === "needsYou").length;
  const spent = all.reduce((a, d) => a + d.costToday, 0);
  const showBoard = wide || (!draft && !selected);
  const showSide = wide || !!draft || !!selected;

  return (
    <div ref={ref} className="runs-fill">
      <div className="runs-band row wrap" style={{ padding: "14px 20px", gap: 10 }}>
        <span className="title">Agents</span>
        {working > 0 && <Chip tone="agent" dot>{working} working</Chip>}
        {waiting > 0 && <Chip tone="warn" dot>{waiting} needs you</Chip>}
        {spent > 0 && <Chip>{dollars(spent)} today</Chip>}
        <span className="spacer" />
        <Button
          variant="default"
          onClick={() => {
            // A new agent starts from the engineer's brief.
            const engineer = templates.find((t) => t.id === "engineer" && !t.mine) ?? agents.find((a) => a.id === "engineer");
            editAgent({ ...blankAgent(), canEdit: true, instructions: engineer?.instructions ?? "" }, true);
          }}
        >
          New agent
        </Button>
      </div>
      <div className="runs-split">
        {showBoard && (
          <div className="runs-fill">
            <div className="runs-board-head" style={{ gridTemplateColumns: columns, background: "var(--card)", flex: "none" }}>
              <span>Agent</span>
              <span>Now</span>
              {showNext && <span>Next</span>}
              <span>Today</span>
            </div>
            <div className="scroll fill">
              {agents.map((a) => (
                <Row
                  key={a.id}
                  agent={a}
                  desk={desks[a.id] ?? emptyDesk}
                  selected={wide && a.id === chosen?.id}
                  showNext={showNext}
                  columns={columns}
                  onClick={() => {
                    setUi({ teamDraft: null });
                    setSelected(a.id);
                  }}
                />
              ))}
            </div>
          </div>
        )}
        {showSide && (
          <div className="runs-side" style={wide ? undefined : { width: "auto", flex: "1 1 0", borderLeft: 0 }}>
            {draft ? (
              <AgentForm
                key={draftKey(draft)}
                draft={draft}
                cancel={() => setUi({ teamDraft: null })}
                saved={(id) => {
                  setSelected(id);
                  setUi({ teamDraft: null });
                }}
              />
            ) : (
              chosen && <AgentPanel key={chosen.id} agent={chosen} desk={desks[chosen.id] ?? emptyDesk} back={wide ? undefined : () => setSelected(null)} />
            )}
          </div>
        )}
      </div>
    </div>
  );
}
