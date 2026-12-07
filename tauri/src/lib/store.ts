// The window's copy of the app state. Rust owns it; this holds the latest of each slice and tells React when one changes.

import { useSyncExternalStore } from "react";
import * as api from "./api";
import { listen } from "@tauri-apps/api/event";
import type { Events } from "./events";
import type { Catalog, SliceName, Slices } from "./types";

let slices: Slices | null = null;
let catalogValue: Catalog | null = null;
const revisions = new Map<SliceName, number>();
const listeners = new Set<() => void>();

function emit() {
  for (const l of listeners) l();
}

const subscribe = (l: () => void) => {
  listeners.add(l);
  return () => void listeners.delete(l);
};

/** Applies a slice unless a newer one has already arrived. */
export function apply<K extends SliceName>(slice: K, rev: number, data: Slices[K]) {
  if (!slices || rev < (revisions.get(slice) ?? 0)) return;
  revisions.set(slice, rev);
  slices = { ...slices, [slice]: data };
  emit();
}

/** Listens first, then asks for everything, so nothing that happens in between is lost. */
export async function startStore(): Promise<void> {
  const early: Events["state"][] = [];
  await listen<Events["state"]>("state", ({ payload }) => {
    if (slices) apply(payload.slice, payload.rev, payload.data);
    else early.push(payload);
  });
  const [all, names] = await Promise.all([api.snapshot(), api.catalog()]);
  catalogValue = names;
  slices = all.slices;
  for (const name of Object.keys(all.slices) as SliceName[]) revisions.set(name, all.rev);
  for (const e of early) apply(e.slice, e.rev, e.data);
  emit();
}

/** For tests and previews without the app. */
export function seed(next: Slices, names: Catalog) {
  slices = next;
  catalogValue = names;
  emit();
}

/** One slice. The component redraws when that slice changes. */
export function useSlice<K extends SliceName>(name: K): Slices[K] {
  return useSyncExternalStore(subscribe, () => slices![name]);
}

/** The same outside React. */
export function getSlice<K extends SliceName>(name: K): Slices[K] {
  return slices![name];
}

export const useReady = () => useSyncExternalStore(subscribe, () => slices !== null && catalogValue !== null);

/** Fixed names: job kinds, columns, themes and the like. */
export function catalog(): Catalog {
  return catalogValue!;
}
