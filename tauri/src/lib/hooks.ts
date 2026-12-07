// Data a view asks for when it needs it: one run, one pull request, one chat, a rendered diff.

import { useCallback, useEffect, useRef, useState, type DependencyList } from "react";
import * as api from "./api";
import { on } from "./events";
import type { ChatView, FileDiff, PrPage, RenderedDiff, RunPage } from "./types";

export interface Async<V> {
  data: V | undefined;
  error: unknown;
  loading: boolean;
  reload: () => void;
}

/** The result of an async call. Asks again when `deps` change; an older answer that arrives late is dropped. The previous value stays
 *  while the next one loads. */
export function useAsync<V>(load: () => Promise<V>, deps: DependencyList): Async<V> {
  const [state, setState] = useState<{ data: V | undefined; error: unknown; loading: boolean }>({ data: undefined, error: null, loading: true });
  const [tick, setTick] = useState(0);
  const latest = useRef(0);
  useEffect(() => {
    const mine = ++latest.current;
    setState((s) => ({ ...s, loading: true }));
    load().then(
      (data) => mine === latest.current && setState({ data, error: null, loading: false }),
      (error) => mine === latest.current && setState((s) => ({ data: s.data, error, loading: false })),
    );
  }, [...deps, tick]);
  return { ...state, reload: useCallback(() => setTick((t) => t + 1), []) };
}

/** One run with all its steps and output, kept current while it runs. `undefined` while loading, `null` when it is gone. */
export function useRun(id: string | null): RunPage | null | undefined {
  const [page, setPage] = useState<{ id: string; value: RunPage | null }>();
  useEffect(() => {
    if (!id) return;
    let alive = true;
    const load = () => void api.getRun(id).then((value) => alive && setPage({ id, value }));
    load();
    const stopRun = on("run", (e) => e.id === id && load());
    const stopEvents = on("run-events", (e) => {
      if (e.runId !== id) return;
      setPage((p) => {
        if (!p?.value || p.id !== id) return p;
        const seen = new Set(p.value.run.events.map((x) => x.id));
        const events = [...p.value.run.events, ...e.events.filter((x) => !seen.has(x.id))];
        return { id, value: { ...p.value, run: { ...p.value.run, events }, reply: e.reply } };
      });
    });
    return () => {
      alive = false;
      stopRun();
      stopEvents();
    };
  }, [id]);
  return id === null ? null : page?.id === id ? page.value : undefined;
}

/** What has been loaded of one pull request. Call `api.loadPrDetail`, `loadFeedback` or `loadPrCommits` to fill it. */
export function usePr(number: number | null): PrPage | undefined {
  const [page, setPage] = useState<{ number: number; value: PrPage }>();
  useEffect(() => {
    if (number === null) return;
    let alive = true;
    const load = () => void api.getPr(number).then((value) => alive && setPage({ number, value }));
    load();
    const stop = on("pr", (e) => e.number === number && load());
    return () => {
      alive = false;
      stop();
    };
  }, [number]);
  return page && page.number === number ? page.value : undefined;
}

/** One chat thread, with the reply being written. */
export function useChat(key: string): ChatView | undefined {
  const [chat, setChat] = useState<{ key: string; value: ChatView }>();
  useEffect(() => {
    let alive = true;
    const load = () => void api.getChat(key).then((value) => alive && setChat({ key, value }));
    load();
    const stop = on("chat", (e) => e.key === key && load());
    const stopLive = on("chat-live", (e) => {
      if (e.key === key) setChat((c) => (c && c.key === key ? { key, value: { ...c.value, busy: e.busy, live: e.live } } : c));
    });
    return () => {
      alive = false;
      stop();
      stopLive();
    };
  }, [key]);
  return chat?.key === key ? chat.value : undefined;
}

const rendered = new Map<string, Promise<RenderedDiff>>();

/** A file's diff as hunks with line numbers, changed words and syntax colours. */
export function useRenderedDiff(file: FileDiff | null | undefined): RenderedDiff | undefined {
  const key = file && !file.isBinary ? `${file.path}\n${file.text}` : "";
  const { data } = useAsync(async () => {
    if (!file || !key) return undefined;
    let work = rendered.get(key);
    if (!work) {
      work = api.diffRender(file);
      rendered.set(key, work);
      if (rendered.size > 200) rendered.delete(rendered.keys().next().value!);
    }
    return { key, value: await work };
  }, [key]);
  return data && data.key === key ? data.value : undefined;
}

/** The time, moving on every `every` milliseconds, for "5m ago" and running clocks. */
export function useNow(every = 30_000): number {
  const [now, setNow] = useState(Date.now);
  useEffect(() => {
    const timer = setInterval(() => setNow(Date.now()), every);
    return () => clearInterval(timer);
  }, [every]);
  return now;
}

/** Calls `handle` on Escape while mounted. The latest one registered wins, so a sheet over a page closes first. */
const escapes: (() => void)[] = [];

export function useEscape(handle: () => void, active = true) {
  const ref = useRef(handle);
  ref.current = handle;
  useEffect(() => {
    if (!active) return;
    const mine = () => ref.current();
    escapes.push(mine);
    return () => void escapes.splice(escapes.indexOf(mine), 1);
  }, [active]);
}

export function pressEscape(): boolean {
  escapes.at(-1)?.();
  return escapes.length > 0;
}
