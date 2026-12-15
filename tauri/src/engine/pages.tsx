// Today, a repository's autopilot and its stages. Stages come from the engine,
// so nothing here knows what kind of work it is showing.

import { useState, type FormEvent } from "react";
import { Box } from "../components/Box";
import { Button, Chip, EmptyState, Select, TextField } from "../components/primitives";
import { catalog, useSlice } from "../lib/store";
import { go, openRepository } from "../lib/ui";
import { addStage, approve, asks, canRemoveStage, hold, isDone, money, needs, removeStage, start, stateOf, stop, type By, type Engine, type Item, type Need } from "./model";
import { openItem, repoKey, setAutopilot, update, useEngines } from "./store";
import "./engine.css";

const Quiet = ({ children }: { children: string }) => <p className="dim engine-quiet">{children}</p>;

/** Says what is not real yet, on every autopilot screen. */
const Honest = ({ engine }: { engine: Engine }) => (
  <div className="row">
    <Chip tone="warn">{engine.sample ? "Sample data" : "Runner not connected"}</Chip>
    <span className="caption faint">{engine.sample ? "Nothing here is real." : "Nothing runs yet, and these settings are forgotten when the app closes."}</span>
  </div>
);

function Off({ repo }: { repo: Parameters<typeof setAutopilot>[0] }) {
  return (
    <EmptyState icon="wand.and.rays" title="Autopilot is off" detail={`Turn it on to let issues and errors in ${repo.displayName} become checked changes. Pull requests, code and docs work the same either way.`}>
      <div className="row">
        <Button variant="default" onClick={() => setAutopilot(repo, true)}>Turn on autopilot</Button>
        <Button onClick={() => setAutopilot(repo, true, "blank")}>Start with blank stages</Button>
      </div>
    </EmptyState>
  );
}

function Needs({ list, withRepo }: { list: Need[]; withRepo?: boolean }) {
  const repoName = useSlice("repo").repo?.displayName;
  const waiting = useSlice("inbox").needsYou;
  const mine = withRepo ? waiting : [];
  const total = list.length + mine.length;
  return (
    <Box title="Needs you" icon="hand.raised" count={total || undefined}>
      {total === 0 && <Quiet>Nothing waits on you.</Quiet>}
      {list.map(({ engine, item, ask }) => (
        <div key={`${engine.repo}/${item.id}`} className="engine-row engine-ask">
          <div className="col fill" style={{ gap: 2 }}>
            <span className="micro faint">{ask.kind} · {engine.name}</span>
            <span className="strong">{ask.title}</span>
            <span className="dim">{ask.detail}</span>
          </div>
          <Button onClick={() => update(engine.repo, (e) => approve(e, item.id))}>{ask.yes}</Button>
          <Button variant="ghost" onClick={() => update(engine.repo, (e) => hold(e, item.id))}>Hold</Button>
        </div>
      ))}
      {mine.map((item) => (
        <div key={item.id} className="engine-row engine-ask">
          <div className="col fill" style={{ gap: 2 }}>
            <span className="micro faint">{catalog().inboxKinds.find((k) => k.id === item.kind)?.title ?? "Repository"} · {repoName}</span>
            <span className="strong">{item.title}</span>
            <span className="dim">{item.detail}</span>
          </div>
          <Button onClick={() => go("mission")}>Open in Overview</Button>
        </div>
      ))}
    </Box>
  );
}

export function Today() {
  const { engines } = useEngines();
  const open = useSlice("repo").repo;
  const list = Object.values(engines).filter((e) => e.on);
  return (
    <div className="page engine-page">
      <Needs list={needs(list)} withRepo />
      <Box title="On autopilot" icon="bolt" trailing={<span className="caption faint">{money(list.reduce((sum, e) => sum + e.spentCents, 0))} spent</span>}>
        {list.length === 0 && <Quiet>No repository is on autopilot. Open one and switch it on under Work.</Quiet>}
        {list.map((engine) => (
          <button key={engine.repo} type="button" className="engine-row engine-summary action-row" onClick={() => void (repoKey(open) === engine.repo ? Promise.resolve() : openRepository(engine.repo)).then(() => go("autopilot"))}>
            <span className="col" style={{ gap: 2 }}>
              <span className="strong truncate">{engine.name}</span>
              <span className="caption dim truncate">{engine.items.length} in progress or done</span>
            </span>
            <span className="engine-flow">
              {engine.stages.map((s, n) => {
                const here = engine.items.filter((i) => i.stage === n || (n === engine.stages.length - 1 && isDone(engine, i)));
                return (
                  <span key={s.name} className={`engine-bar ${stateOf(here)} ${here.length ? "has" : ""}`} title={`${s.name}: ${here.length}`}>
                    <span className="truncate">{here.length > 0 && <b>{here.length} </b>}{s.name}</span>
                  </span>
                );
              })}
            </span>
            <span className="mono nums engine-end">{money(engine.spentCents)}</span>
          </button>
        ))}
      </Box>
    </div>
  );
}

function Tracks({ engine }: { engine: Engine }) {
  if (engine.items.length === 0) return <EmptyState icon="tray" title={`No ${engine.noun.toLowerCase()}s yet`} detail="Signals that arrive wait below until you start them." />;
  const columns = { gridTemplateColumns: `minmax(130px, 1.6fr) repeat(${engine.stages.length}, minmax(64px, 1fr)) 60px`, minWidth: 190 + engine.stages.length * 64 };
  return (
    <div className="card engine-tracks">
      <div className="engine-track engine-head" style={columns}>
        <span>{engine.noun}</span>
        {engine.stages.map((s) => <span key={s.name} className="truncate">{s.name}</span>)}
        <span className="engine-end">Cost</span>
      </div>
      {engine.items.map((item) => (
        <button key={item.id} type="button" className="engine-track action-row" style={columns} onClick={() => openItem({ repo: engine.repo, id: item.id })}>
          <span className="col" style={{ gap: 2 }}>
            <span className="strong">{item.title}</span>
            <span className="caption dim">{item.from}</span>
          </span>
          {engine.stages.map((s, n) => {
            const current = n === item.stage || (isDone(engine, item) && n === engine.stages.length - 1);
            return (
              <span key={s.name} className={`engine-step ${n < item.stage ? "done" : current ? item.state : ""}`}>
                <i />
                {current && <small>{item.note}</small>}
              </span>
            );
          })}
          <span className="mono nums engine-end">{money(item.cents)}</span>
        </button>
      ))}
    </div>
  );
}

function Inbox({ engine }: { engine: Engine }) {
  return (
    <Box title="Waiting to start" icon="tray" trailing={<span className="caption faint">From {engine.sources.toLowerCase()}</span>}>
      {engine.inbox.length === 0 && <Quiet>Empty. New signals land here.</Quiet>}
      {engine.inbox.map((signal) => (
        <div key={signal.id} className="engine-row engine-ask">
          <div className="col fill" style={{ gap: 2 }}>
            <span className="strong">{signal.title}</span>
            <span className="dim">{signal.from}</span>
          </div>
          <Button onClick={() => update(engine.repo, (e) => start(e, signal.id))}>Start</Button>
        </div>
      ))}
    </Box>
  );
}

function Stopped({ engine }: { engine: Engine }) {
  return (
    <Box title="Stopped" icon="stop.fill">
      {engine.stopped.length === 0 && <Quiet>Nothing stopped yet. Reasons are kept here and read before new work starts.</Quiet>}
      {engine.stopped.map((d) => (
        <div key={d.id} className="engine-row engine-ask">
          <div className="col fill" style={{ gap: 2 }}>
            <span className="strong">{d.title}</span>
            <span className="dim">{d.why}</span>
          </div>
          <span className="caption dim">Reached {d.stage}</span>
          <span className="mono nums">{money(d.cents)}</span>
        </div>
      ))}
    </Box>
  );
}

const who: Record<By, string> = { agent: "Agent", command: "Command", person: "Person" };

function Rules({ engine }: { engine: Engine }) {
  const [draft, setDraft] = useState({ name: "", by: "agent" as By, check: "" });
  const submit = (e: FormEvent) => {
    e.preventDefault();
    const next = addStage(engine, draft);
    if (next === engine) return;
    update(engine.repo, () => next);
    setDraft({ name: "", by: "agent", check: "" });
  };
  return (
    <>
      <Box title="Stages" icon="list.bullet" trailing={<span className="caption faint">An item moves on only when the check passes</span>}>
        {engine.stages.map((s, n) => (
          <div key={s.name} className="engine-row engine-ask">
            <span className="col" style={{ gap: 2, width: 130, flex: "none" }}>
              <span className="strong">{s.name}</span>
              <span className="caption dim">{who[s.by]}</span>
            </span>
            <span className="fill dim">{s.check}</span>
            <Button variant="ghost" disabled={!canRemoveStage(engine)} title={canRemoveStage(engine) ? undefined : "Stages can be removed while the engine has no items"} onClick={() => update(engine.repo, (e) => removeStage(e, n))}>Remove</Button>
          </div>
        ))}
      </Box>
      <form className="row wrap" onSubmit={submit}>
        <TextField style={{ width: 160 }} placeholder="Stage name" aria-label="Stage name" maxLength={24} value={draft.name} onChange={(e) => setDraft({ ...draft, name: e.target.value })} />
        <Select label="Done by" value={draft.by} onChange={(by) => setDraft({ ...draft, by })} options={(Object.keys(who) as By[]).map((value) => ({ value, title: who[value] }))} />
        <TextField style={{ width: 220 }} placeholder="How it is checked" aria-label="How it is checked" value={draft.check} onChange={(e) => setDraft({ ...draft, check: e.target.value })} />
        <Button type="submit" disabled={!draft.name.trim() || !draft.check.trim()}>Add stage</Button>
      </form>
      <Box title="Limits" icon="shield">
        <dl className="engine-limits">
          <dt>Takes signals from</dt><dd>{engine.sources}</dd>
          <dt>Asks first</dt><dd>{engine.gate}</dd>
          <dt>Most it spends a day</dt><dd>{money(engine.dailyCents)}</dd>
        </dl>
      </Box>
    </>
  );
}

function OneItem({ engine, item }: { engine: Engine; item: Item }) {
  return (
    <>
      <div className="row"><Button variant="link" onClick={() => openItem(null)}>Back to all</Button></div>
      <div className="row wrap"><h1 className="title">{item.title}</h1><span className="dim">{item.from}</span></div>
      <Box title="Checks" icon="checkmark.seal" trailing={<span className="caption faint">Measured by the engine, not reported by an agent</span>}>
        {engine.stages.map((s, n) => (
          <div key={s.name} className="engine-row engine-ask">
            <span className={`engine-pip ${n === item.stage ? item.state : ""}`} />
            <span className="strong" style={{ width: 120, flex: "none" }}>{s.name}</span>
            <span className="fill dim">{s.check}</span>
            <span className={n === item.stage ? "" : "faint"}>{n < item.stage ? "Passed" : n === item.stage ? item.note : "Not yet"}</span>
          </div>
        ))}
      </Box>
      <div className="row wrap">
        <span className="dim">Spent {money(item.cents)}. {engine.gate}.</span>
        <span className="spacer" />
        {!isDone(engine, item) && (
          <Button variant="destructive" onClick={() => { update(engine.repo, (e) => stop(e, item.id)); openItem(null); }}>
            Stop this {engine.noun.toLowerCase()}
          </Button>
        )}
      </div>
    </>
  );
}

export function Autopilot() {
  const { engines, item: chosen } = useEngines();
  const repo = useSlice("repo").repo!;
  const engine = engines[repoKey(repo)];
  if (!engine?.on) return <Off repo={repo} />;
  const item = chosen?.repo === engine.repo ? engine.items.find((i) => i.id === chosen.id) : undefined;
  const mine = asks(engine);
  return (
    <div className="page engine-page">
      <Honest engine={engine} />
      {item ? <OneItem engine={engine} item={item} /> : (
        <>
          {mine.length > 0 && <Needs list={mine} />}
          <Tracks engine={engine} />
          <Inbox engine={engine} />
          {engine.stopped.length > 0 && <Stopped engine={engine} />}
        </>
      )}
    </div>
  );
}

export function Stages() {
  const { engines } = useEngines();
  const repo = useSlice("repo").repo!;
  const engine = engines[repoKey(repo)];
  if (!engine?.on) return <Off repo={repo} />;
  return (
    <div className="page engine-page">
      <Honest engine={engine} />
      <Rules key={engine.repo} engine={engine} />
    </div>
  );
}
