// What the person chose, kept by Rust under the same keys the Swift app used.

import { useCallback } from "react";
import * as api from "./api";
import { getSlice, useSlice } from "./store";

function pick<V>(stored: unknown, fallback: V): V {
  return stored === undefined || stored === null || (fallback !== null && typeof stored !== typeof fallback) ? fallback : (stored as V);
}

export function getSetting<V>(key: string, fallback: V): V {
  return pick(getSlice("settings").values[key], fallback);
}

export const setSetting = (key: string, value: unknown) => void api.setSetting(key, value);

/** Like `useState`, but saved. `useSetting("diffWrap", false)`. */
export function useSetting<V>(key: string, fallback: V): [V, (value: V) => void] {
  const value = pick(useSlice("settings").values[key], fallback);
  const set = useCallback((next: V) => setSetting(key, next), [key]);
  return [value, set];
}

/** Text size as a multiple of the design size: ⌘+, ⌘−, ⌘0. */
export const textScale = { standard: 0.96, min: 0.8, max: 1.5, step: 0.06 };

export function zoom(step: -1 | 0 | 1) {
  const next = step === 0 ? textScale.standard : getSetting("textScale", textScale.standard) + step * textScale.step;
  setSetting("textScale", Math.min(Math.max(Math.round(next * 100) / 100, textScale.min), textScale.max));
}
