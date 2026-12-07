// What the Rust side tells the window. `store.ts` handles `state`; `ui.ts` handles `toast` and `menu`; hooks handle the rest.

import { listen, type UnlistenFn } from "@tauri-apps/api/event";
import type { JobEvent, LiveReply, SliceName, Slices, Toast } from "./types";

export interface Events {
  /** A slice of state, whole. `rev` only goes up. */
  state: { [K in SliceName]: { slice: K; rev: number; data: Slices[K] } }[SliceName];
  toast: Toast;
  /** A pull request's detail, patch or feedback changed: ask `getPr` again. */
  pr: { number: number };
  /** A chat changed: ask `getChat` again. */
  chat: { key: string };
  /** A reply being written. */
  "chat-live": { key: string; busy: string; live: LiveReply | null };
  /** A run changed: ask `getRun` again. */
  run: { id: string };
  /** New steps of a running run, and the reply being written. */
  "run-events": { runId: string; events: JobEvent[]; reply: LiveReply };
  /** A macOS menu item. */
  menu: { id: string };
}

export function on<K extends keyof Events>(name: K, handle: (payload: Events[K]) => void): () => void {
  let stop: UnlistenFn | null = null;
  let stopped = false;
  void listen<Events[K]>(name, (e) => handle(e.payload)).then((unlisten) => {
    if (stopped) unlisten();
    else stop = unlisten;
  });
  return () => {
    stopped = true;
    stop?.();
  };
}
