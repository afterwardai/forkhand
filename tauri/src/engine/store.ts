// The engines, by repository. Window-only until the runner is connected: nothing runs and a restart forgets them.

import { useSyncExternalStore } from "react";
import { newEngine, type Engine } from "./model";

type Repo = { path: string; root: string | null; displayName: string };
export const repoKey = (repo: Repo | null | undefined) => repo?.root ?? repo?.path ?? "";

interface State { engines: Record<string, Engine>; item: { repo: string; id: string } | null }

let state: State = { engines: {}, item: null };
const listeners = new Set<() => void>();
const subscribe = (l: () => void) => {
  listeners.add(l);
  return () => void listeners.delete(l);
};

function set(next: Partial<State>) {
  state = { ...state, ...next };
  for (const l of listeners) l();
}

export const useEngines = () => useSyncExternalStore(subscribe, () => state);
export const openItem = (item: State["item"]) => set({ item });
export const putEngine = (engine: Engine) => set({ engines: { ...state.engines, [engine.repo]: engine } });
export function update(repo: string, to: (engine: Engine) => Engine) {
  const engine = state.engines[repo];
  if (engine) putEngine(to(engine));
}

/** Off keeps the engine and its stages, so turning it on again loses nothing. */
export function setAutopilot(repo: Repo, on: boolean, pack = "product-care") {
  const key = repoKey(repo);
  const engine = state.engines[key];
  if (engine) putEngine({ ...engine, on });
  else if (on) putEngine(newEngine(pack, key, repo.displayName));
}
