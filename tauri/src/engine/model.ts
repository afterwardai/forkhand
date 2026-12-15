// One engine per repository: what autopilot shows. Plain data and plain functions, shaped like `crates/engine`
// so that the runner's journal can replace the sample data later.

export type By = "agent" | "command" | "person";
export interface Stage { name: string; by: By; check: string }
export type ItemState = "run" | "ask" | "fail" | "idle";

export interface Ask {
  kind: string;
  title: string;
  detail: string;
  yes: string;
  /** Approving either finishes the current stage or lets the work carry on in it. */
  then: "advance" | "continue";
}

export interface Item { id: string; title: string; from: string; stage: number; state: ItemState; note: string; cents: number; ask?: Ask }
export interface Signal { id: string; title: string; from: string }
export interface Stopped { id: string; title: string; stage: string; cents: number; why: string }

export interface Pack {
  id: string;
  noun: string;
  sources: string;
  gate: string;
  stages: Stage[];
}

export interface Engine extends Omit<Pack, "id"> {
  /** The repository root: there is one engine per repository. */
  repo: string;
  name: string;
  on: boolean;
  /** Made-up items, shown only in the browser preview. */
  sample?: boolean;
  dailyCents: number;
  spentCents: number;
  items: Item[];
  inbox: Signal[];
  stopped: Stopped[];
}

const stage = (name: string, by: By, check: string): Stage => ({ name, by, check });

export const packs: Pack[] = [
  {
    id: "product-care", noun: "Change", sources: "GitHub issues, CI, errors, mail", gate: "Billing, sign-in and check settings ask you first",
    stages: [stage("Triage", "agent", "A test file changed"), stage("Build", "agent", "Files changed"), stage("Verify", "command", "Tests exit 0"), stage("Ship", "command", "Pull request checks pass")],
  },
  {
    id: "blank", noun: "Item", sources: "Added by hand", gate: "Anything that leaves this computer asks you first",
    stages: [stage("To do", "person", "You add it"), stage("Doing", "agent", "Output exists"), stage("Done", "person", "You approve")],
  },
];

export function newEngine(packId: string, repo: string, name: string): Engine {
  const { id: _, ...pack } = packs.find((p) => p.id === packId) ?? packs[0];
  return { ...pack, stages: pack.stages.map((s) => ({ ...s })), repo, name, on: true, dailyCents: 1000, spentCents: 0, items: [], inbox: [], stopped: [] };
}

export const isDone = (engine: Engine, item: Item) => item.stage >= engine.stages.length;

/** The state worth showing for a group: what needs a person beats what failed beats what runs. */
export const stateOf = (items: Item[]): ItemState => (["ask", "fail", "run"] as const).find((s) => items.some((i) => i.state === s)) ?? "idle";

export interface Need { engine: Engine; item: Item; ask: Ask }
export const asks = (engine: Engine): Need[] => engine.items.flatMap((item) => (item.state === "ask" && item.ask ? [{ engine, item, ask: item.ask }] : []));
/** Only engines that are on ask for anything. */
export const needs = (engines: Engine[]): Need[] => engines.filter((e) => e.on).flatMap(asks);

const change = (engine: Engine, itemId: string, to: (item: Item) => Item): Engine => ({ ...engine, items: engine.items.map((i) => (i.id === itemId ? to(i) : i)) });

export function approve(engine: Engine, itemId: string): Engine {
  return change(engine, itemId, (item) => {
    if (item.state !== "ask" || !item.ask) return item;
    const { ask, ...rest } = item;
    if (ask.then === "continue") return { ...rest, state: "run", note: "Carrying on" };
    const next = item.stage + 1;
    return { ...rest, stage: next, state: next >= engine.stages.length ? "idle" : "run", note: next >= engine.stages.length ? "Done just now" : "Starting" };
  });
}

export const hold = (engine: Engine, itemId: string): Engine => change(engine, itemId, (item) => ({ ...item, state: "idle", note: "Held by you" }));

/** Turns a signal into an item. */
export function start(engine: Engine, signalId: string): Engine {
  const signal = engine.inbox.find((s) => s.id === signalId);
  if (!signal) return engine;
  const item: Item = { id: signal.id, title: signal.title, from: signal.from, stage: 0, state: "run", note: "Starting", cents: 0 };
  return { ...engine, inbox: engine.inbox.filter((s) => s !== signal), items: [item, ...engine.items] };
}

export function stop(engine: Engine, itemId: string): Engine {
  const item = engine.items.find((i) => i.id === itemId);
  if (!item || isDone(engine, item)) return engine;
  const dead: Stopped = { id: item.id, title: item.title, stage: engine.stages[item.stage].name, cents: item.cents, why: "Stopped by you." };
  return { ...engine, items: engine.items.filter((i) => i !== item), stopped: [dead, ...engine.stopped] };
}

export function addStage(engine: Engine, added: Stage): Engine {
  const name = added.name.trim();
  const check = added.check.trim();
  if (!name || !check || engine.stages.some((s) => s.name.toLowerCase() === name.toLowerCase())) return engine;
  // Finished items stay finished: the new stage is after where they ended.
  const items = engine.items.map((i) => (isDone(engine, i) ? { ...i, stage: i.stage + 1 } : i));
  return { ...engine, stages: [...engine.stages, { name, by: added.by, check }], items };
}

/** Stages can be removed only while nothing is standing on them. */
export const canRemoveStage = (engine: Engine) => engine.items.length === 0 && engine.stages.length > 1;
export const removeStage = (engine: Engine, index: number): Engine =>
  canRemoveStage(engine) ? { ...engine, stages: engine.stages.filter((_, i) => i !== index) } : engine;

export const money = (cents: number) => `$${(cents / 100).toFixed(2)}`;
