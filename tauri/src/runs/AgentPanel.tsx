// One agent: its work, its profile and its record, with the things you do to it. `TeamView.swift` (AgentPanel).

import { useState } from "react";
import { Button, Chip, Icon, Menu, ModelLabel, Popover, Sheet, TextArea, ThinBar, Toggle, UnderlineTabs, type MenuEntry, thisComputer } from "../components";
import * as api from "../lib/api";
import { dollars } from "../lib/format";
import { jobChoices, type JobChoice } from "../lib/jobs";
import { catalog, useSlice } from "../lib/store";
import type { DeskItem, DeskSummary, FactoryAgent, PullRequest } from "../lib/types";
import { go, openRun, run as attempt, setUi } from "../lib/ui";
import { AgentGlyph } from "./common";
import { editAgent } from "./draft";
import { deskWord, mayTake, providerReady } from "./logic";
import { liveLine } from "./TeamView";

type Tab = "work" | "profile" | "record";

const tones = { working: "agent", needsYou: "warn", free: "good", paused: "neutral" } as const;

/** The jobs an agent may be asked to run. */
const jobsOf = (a: FactoryAgent): JobChoice[] => {
  const all = [...jobChoices(true), ...jobChoices(false)];
  return (a.jobs ?? []).flatMap((id) => all.find((c) => c.id === id) ?? []);
};

function GiveTask({ agent, close }: { agent: FactoryAgent; close: () => void }) {
  const [text, setText] = useState("");
  const give = async () => {
    if (await attempt(api.giveTask(text, agent.id))) close();
  };
  return (
    <div className="col" style={{ padding: 14, width: 380, gap: 10 }}>
      <span className="strong">A task for {agent.name}</span>
      <span className="caption dim">
        {agent.canEdit ? "Say what to do and how you will know it is done. It works in its own worktree and pushes nothing." : "Say what to find out or review. It reads and reports; it changes no code."}
      </span>
      <TextArea aria-label="The task" rows={4} autoFocus value={text} onChange={(e) => setText(e.target.value)} />
      <div className="row" style={{ justifyContent: "flex-end" }}>
        <Button variant="outline" size="sm" onClick={close}>Cancel</Button>
        <Button variant="default" size="sm" disabled={!text.trim()} onClick={() => void give()}>Give task</Button>
      </div>
    </div>
  );
}

/** "Run a job": the agent's jobs; a pull request job asks which one in its own menu. */
function useRunAJob(agent: FactoryAgent, give: () => void): MenuEntry[] {
  const prs = useSlice("prs").pullRequests;
  const start = async (c: JobChoice, pr: PullRequest | null) => {
    const id = await attempt(api.runAs(c.id, pr?.number ?? null, "", agent.id));
    if (id) {
      setUi({ selectedJobId: id });
      go("jobs");
    }
  };
  const recent = [...prs].sort((a, b) => Date.parse(b.updatedAt ?? "1970") - Date.parse(a.updatedAt ?? "1970")).slice(0, 30);
  return jobsOf(agent).map((c): MenuEntry => {
    if (c.isPr) {
      const choices: MenuEntry[] = recent.map((pr) => ({ title: `#${pr.number}  ${pr.title.slice(0, 56)}`, onSelect: () => void start(c, pr) }));
      return { submenu: c.title, icon: c.icon, items: choices.length ? choices : [{ heading: "No open pull requests." }] };
    }
    if (c.id === "implement") return { title: `${c.title}…`, icon: c.icon, onSelect: give };
    return { title: c.title, icon: c.icon, onSelect: () => void start(c, null) };
  });
}

function Line({ item, mark, sub, subClass = "dim", children }: { item: DeskItem; mark: string; sub?: string | null; subClass?: string; children?: React.ReactNode }) {
  return (
    <div className="row" style={{ alignItems: "baseline", padding: "6px 0", borderTop: "1px solid var(--border-muted)" }}>
      <span className="mono faint truncate" style={{ width: 26, flex: "none" }}>{mark}</span>
      <button
        type="button"
        className="col fill"
        style={{ gap: 1 }}
        title={item.runID == null ? "Open the task" : "Open the run"}
        onClick={() => (item.runID ? openRun(item.runID) : setUi({ openTaskId: item.id }))}
      >
        <span className="strong truncate">{item.title}</span>
        <span className="caption dim truncate">{item.context}</span>
        {sub && <span className={`truncate caption ${subClass}`}>{sub}</span>}
      </button>
      {children}
    </div>
  );
}

const Heading = ({ children }: { children: React.ReactNode }) => <span className="micro dim">{children}</span>;
const Hint = ({ children }: { children: React.ReactNode }) => <span className="caption dim">{children}</span>;
const Section = ({ title, children }: { title: string; children: React.ReactNode }) => (
  <div className="col" style={{ gap: 6 }}>
    <Heading>{title}</Heading>
    {children}
  </div>
);

function Work({ agent, desk }: { agent: FactoryAgent; desk: DeskSummary }) {
  const runs = useSlice("runs").runs;
  return (
    <>
      <div className="col" style={{ gap: 4 }}>
        <Heading>Now</Heading>
        {desk.now.length === 0 && <Hint>{agent.paused ? "Paused. Resume it to let it take work." : "Free. It takes the next step that becomes ready."}</Hint>}
        {desk.now.map((item) => {
          const blocked = item.state === "blocked";
          return (
            <Line key={item.id} item={item} mark="▸" sub={blocked ? `Asks you: ${item.question ?? "a decision"}` : liveLine(runs, item.runID)} subClass={blocked ? "warn" : "mono agent"}>
              {blocked ? <Button size="xs" onClick={() => setUi({ openTaskId: item.id })}>Answer</Button>
                : item.runID && <Button size="xs" onClick={() => void attempt(api.stopRun(item.runID!))}>Stop</Button>}
            </Line>
          );
        })}
      </div>
      <div className="col" style={{ gap: 4 }}>
        <Heading>Up next</Heading>
        {desk.next.length === 0 && <Hint>Nothing is queued for it.</Hint>}
        {desk.next.map((item) => (
          <Line key={item.id} item={item} mark={item.label}>
            <span className="caption dim">{item.canStart ? (mayTake(agent, desk) ? "ready" : "held") : "waiting"}</span>
          </Line>
        ))}
      </div>
      <div className="col" style={{ gap: 4 }}>
        <Heading>Finished</Heading>
        {desk.finished.length === 0 && <Hint>Nothing yet.</Hint>}
        {desk.finished.slice(0, 30).map((item) => (
          <Line key={item.id} item={item} mark={item.state === "failed" ? "✕" : "✓"} sub={item.result || null}>
            <span className={`caption ${item.state === "failed" ? "bad" : item.sentBack ? "warn" : "good"}`}>{item.state === "failed" ? "Failed" : item.sentBack ? "A fix" : "Done"}</span>
          </Line>
        ))}
      </div>
    </>
  );
}

function Tags({ items, none }: { items: { key: string; icon: string; text: string; help: string }[]; none: string }) {
  if (items.length === 0) return <Hint>{none}</Hint>;
  return (
    <div className="row wrap" style={{ gap: 5 }}>
      {items.map((t) => (
        <span key={t.key} className="row caption" style={{ gap: 4, padding: "2px 7px", background: "var(--secondary)", borderRadius: "var(--radius-sm)" }} title={t.help}>
          <Icon name={t.icon} size={9} />
          {t.text}
        </span>
      ))}
    </div>
  );
}

function Profile({ agent, desk }: { agent: FactoryAgent; desk: DeskSummary }) {
  const skills = useSlice("team").skills;
  const day = agent.perDayUSD;
  const over = day != null && desk.costToday >= day;
  const budget =
    (agent.perStepUSD != null ? `${dollars(agent.perStepUSD)} a step` : "The factory's budget a step") + (day != null ? `, ${dollars(day)} a day` : ", no daily limit");
  const fact = (label: string, children: React.ReactNode) => (
    <div className="row" style={{ alignItems: "flex-start", gap: 12 }}>
      <span className="dim" style={{ width: 64, flex: "none" }}>{label}</span>
      <div className="fill">{children}</div>
    </div>
  );
  return (
    <>
      <Section title="Brief">
        <div className="runs-pre runs-select" style={{ padding: 10, background: "var(--background)", borderRadius: "var(--radius-md)", maxHeight: 240, overflow: "auto" }}>{agent.instructions}</div>
      </Section>
      <div className="col">
        {fact("May", agent.canEdit ? "Read, edit and commit in its worktree. Never pushes." : "Read only. It reports; it changes no code.")}
        {fact("Model", agent.model ? <ModelLabel model={agent.model.model} /> : "The model in Settings")}
        {fact("Budget", (
          <div className="col" style={{ gap: 4 }}>
            <span>{budget}</span>
            {day != null && day > 0 && (
              <>
                <ThinBar share={Math.min(desk.costToday / day, 1)} color={over ? "var(--danger)" : "var(--accent)"} />
                <Hint>{`${dollars(desk.costToday)} of today's ${dollars(day)}${over ? ". It takes no more work today." : ""}`}</Hint>
              </>
            )}
          </div>
        ))}
      </div>
      <Section title="Jobs">
        <Tags items={jobsOf(agent).map((c) => ({ key: c.id, icon: c.icon, text: c.title, help: c.summary }))} none="None. It takes steps of a goal and tasks you give it." />
      </Section>
      <Section title="Skills">
        <Tags
          items={(agent.skills ?? []).map((name) => {
            const skill = skills.find((s) => s.name === name);
            return { key: name, icon: skill ? "bolt" : "exclamationmark.triangle", text: name, help: skill?.summary ?? `This skill isn't on ${thisComputer} any more, so the agent isn't told about it.` };
          })}
          none="None. It works from its brief alone."
        />
      </Section>
      <Section title="Standing work">
        {catalog().standingWork.filter((w) => agent.canEdit || !w.needsEdit).map((w) => (
          <div key={w.id} className="row" style={{ padding: "3px 0" }}>
            <Toggle label={w.title} on={!!agent.standing?.includes(w.id)} onChange={(on) => void attempt(api.setStanding(agent.id, w.id, on))} />
            <span>{w.title}</span>
          </div>
        ))}
        <Hint>Standing work is picked up without being asked: each pull request once, within its budget. Nothing is pushed.</Hint>
      </Section>
      <div className="row">
        <Button size="sm" onClick={() => editAgent(agent, false)}>Edit profile</Button>
        <Button variant="ghost" size="sm" title="Keep this role as a template, to make more agents like it" onClick={() => void attempt(api.saveTemplate(agent.id))}>Save as template</Button>
      </div>
    </>
  );
}

function Record({ desk }: { desk: DeskSummary }) {
  const done = desk.week.reduce((a, d) => a + d.done, 0);
  const back = desk.week.reduce((a, d) => a + d.back, 0);
  const rate = done === 0 ? 0 : back / done;
  const top = Math.max(1, ...desk.week.map((d) => d.done));
  const unit = 46 / top;
  const figure = (value: string, label: string) => (
    <div className="col fill" style={{ gap: 1, padding: "7px 9px", background: "var(--background)", borderRadius: "var(--radius-md)" }}>
      <span className="headline nums truncate">{value}</span>
      <span className="caption dim truncate">{label}</span>
    </div>
  );
  return (
    <>
      <Section title="Last 7 days">
        <div className="row">
          {figure(String(done), "steps done")}
          {figure(`${Math.round(rate * 100)}%`, "were fixes")}
          {figure(dollars(done === 0 ? 0 : desk.costWeek / done), "a step")}
          {figure(dollars(desk.costWeek), "in all")}
        </div>
      </Section>
      <Section title="Steps a day">
        <div className="row" style={{ alignItems: "flex-end", gap: 6, height: 70 }}>
          {desk.week.map((d, i) => {
            const date = new Date();
            date.setDate(date.getDate() + i - 6);
            return (
              <div key={i} className="col fill" style={{ justifyContent: "flex-end", gap: 2, height: "100%" }} title={`${d.done} done, ${d.back} of them fixes`}>
                {d.back > 0 && <span style={{ height: d.back * unit, background: "var(--warning)" }} />}
                <span style={{ height: Math.max((d.done - d.back) * unit, 2), borderRadius: 2, background: d.done > d.back ? "var(--success)" : "var(--border)" }} />
                <span className="mono faint" style={{ textAlign: "center" }}>{date.toLocaleDateString([], { weekday: "short" }).slice(0, 2)}</span>
              </div>
            );
          })}
        </div>
        <div className="legend">
          <span><i style={{ background: "var(--success)" }} />First time</span>
          <span><i style={{ background: "var(--warning)" }} />Fixes after a review</span>
        </div>
      </Section>
      <Hint>
        {done === 0 ? "Nothing finished this week, so there is no record to read yet."
          : rate > 0.1 ? "More than one step in ten was a fix a reviewer asked for. Read what was sent back and tighten the brief."
          : "Little of its work comes back. The brief is doing its job."}
      </Hint>
    </>
  );
}

export function AgentPanel({ agent, desk, back }: { agent: FactoryAgent; desk: DeskSummary; back?: () => void }) {
  const [tab, setTab] = useState<Tab>("work");
  const [giving, setGiving] = useState(false);
  const [confirmDelete, setConfirmDelete] = useState(false);
  const ready = providerReady(null, useSlice("settings"));
  const changed = useSlice("team").changedBuiltins.includes(agent.id);
  const jobs = useRunAJob(agent, () => setGiving(true));
  useSlice("factory");
  const open = desk.now.length + desk.next.length;

  return (
    <div className="runs-fill">
      <div className="col" style={{ padding: "16px 18px 12px", gap: 12, flex: "none" }}>
        {back && <button type="button" className="row info" style={{ gap: 5 }} onClick={back}><Icon name="chevron.left" size={12} />All agents</button>}
        <div className="row" style={{ alignItems: "flex-start", gap: 10 }}>
          <AgentGlyph icon={agent.icon} status={desk.status} identity={agent.id} size={44} />
          <div className="col fill" style={{ gap: 2 }}>
            <span className="headline truncate">{agent.name}</span>
            <span className="dim">{agent.summary}</span>
          </div>
          <Chip tone={tones[desk.status]} dot>{deskWord[desk.status]}</Chip>
        </div>
        <div className="row wrap" style={{ gap: 6 }}>
          <Button size="sm" title={agent.paused ? "Let it take work again" : "It finishes what it is doing and takes nothing new"} onClick={() => void attempt(api.setPaused(agent.id, !agent.paused))}>
            {agent.paused ? "Resume" : "Pause"}
          </Button>
          <Popover open={giving} onOpenChange={setGiving} trigger={({ toggle }) => <Button size="sm" disabled={!ready} onClick={toggle}>Give it a task</Button>}>
            {(close) => <GiveTask agent={agent} close={close} />}
          </Popover>
          {jobs.length > 0 && (
            <Menu
              items={jobs}
              trigger={({ toggle }) => (
                <Button size="sm" disabled={!ready || !!agent.paused} title={`Start one of its jobs, as ${agent.name}`} onClick={toggle}>
                  Run a job<Icon name="chevron.down" size={9} />
                </Button>
              )}
            />
          )}
          <Button variant="ghost" size="sm" onClick={() => editAgent(agent, true, { copy: true })}>Duplicate</Button>
          {agent.custom ? (
            <Button variant="ghost" size="sm" className="bad" onClick={() => setConfirmDelete(true)}>Delete</Button>
          ) : (
            changed && <Button variant="ghost" size="sm" title="Put this agent back the way the app ships it" onClick={() => void attempt(api.removeAgent(agent.id))}>Reset</Button>
          )}
        </div>
      </div>
      <div style={{ padding: "0 8px", flex: "none" }}>
        <UnderlineTabs<Tab> items={[{ value: "work", title: "Work", count: open || null }, { value: "profile", title: "Profile" }, { value: "record", title: "Record" }]} value={tab} onChange={setTab} />
      </div>
      <div className="scroll fill col" style={{ padding: "14px 18px", gap: 18, display: "block" }}>
        <div className="col" style={{ gap: 18 }}>
          {tab === "work" ? <Work agent={agent} desk={desk} /> : tab === "profile" ? <Profile agent={agent} desk={desk} /> : <Record desk={desk} />}
        </div>
      </div>
      {confirmDelete && (
        <Sheet label={`Delete ${agent.name}?`} width={420} onClose={() => setConfirmDelete(false)}>
          <div className="col" style={{ padding: 18, gap: 12 }}>
            <span className="headline">Delete {agent.name}?</span>
            <span className="dim">Work it has not started is marked failed on the board, so you can hand it to another agent. What it finished stays.</span>
            <div className="row" style={{ justifyContent: "flex-end" }}>
              <Button variant="outline" onClick={() => setConfirmDelete(false)}>Cancel</Button>
              <Button variant="destructive" onClick={() => { setConfirmDelete(false); void attempt(api.removeAgent(agent.id)); }}>Delete agent</Button>
            </div>
          </div>
        </Sheet>
      )}
    </div>
  );
}
