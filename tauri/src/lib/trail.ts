// The path you took to where you are: a page, something opened from it, something opened from that. Going back keeps what was
// ahead until you open something new from there. A port of the core's `Trail`, with its tests.

export interface Trail<S> {
  steps: S[];
  index: number;
}

const same = <S>(a: S, b: S) => JSON.stringify(a) === JSON.stringify(b);

export const newTrail = <S>(start: S): Trail<S> => ({ steps: [start], index: 0 });
export const current = <S>(t: Trail<S>): S | undefined => t.steps[t.index];
export const canGoBack = <S>(t: Trail<S>) => t.index > 0;
export const canGoForward = <S>(t: Trail<S>) => t.index + 1 < t.steps.length;
export const neighbour = <S>(t: Trail<S>, offset: number): S | undefined => t.steps[t.index + offset];

/** A step already on the path moves you there; a new one goes after where you are, dropping what was ahead. */
export function visit<S>(t: Trail<S>, step: S): Trail<S> {
  const here = current(t);
  if (here !== undefined && same(here, step)) return t;
  const found = t.steps.findIndex((s) => same(s, step));
  if (found >= 0) return { steps: t.steps, index: found };
  const steps = [...t.steps.slice(0, t.index + 1), step];
  return { steps, index: steps.length - 1 };
}

/** Starts a new path at `step`, unless this one already starts there. */
export function restart<S>(t: Trail<S>, step: S): Trail<S> {
  const first = t.steps[0];
  return { steps: first !== undefined && same(first, step) ? t.steps : [step], index: 0 };
}

/** Takes a closed page off the path. `go` is where to move if it was the current one. */
export function remove<S>(t: Trail<S>, step: S): { trail: Trail<S>; go: S | undefined } {
  const i = t.steps.findIndex((s) => same(s, step));
  if (i < 0) return { trail: t, go: undefined };
  const wasCurrent = i === t.index;
  const steps = t.steps.filter((_, j) => j !== i);
  let index = i < t.index || (wasCurrent && i > 0) ? t.index - 1 : t.index;
  index = Math.min(index, Math.max(0, steps.length - 1));
  const trail = { steps, index };
  return { trail, go: wasCurrent ? current(trail) : undefined };
}

/** Which steps to show when there are too many: the first, then those around where you are. `null` is a gap. */
export function shown<S>(t: Trail<S>, limit = 6): (number | null)[] {
  const count = t.steps.length;
  if (count <= limit || limit < 3) return t.steps.map((_, i) => i);
  const tail = limit - 1;
  let lo = Math.max(1, Math.min(Math.max(0, t.index - Math.floor(tail / 2)), count - tail));
  let hi = lo + tail - 1;
  if (hi >= count) {
    hi = count - 1;
    lo = hi - tail + 1;
  }
  const out: (number | null)[] = [0];
  if (lo > 1) out.push(null);
  for (let i = lo; i <= hi; i++) out.push(i);
  if (hi < count - 1) out.push(null);
  return out;
}
