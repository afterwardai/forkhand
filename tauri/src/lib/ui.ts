// What the window alone knows: where you are, what is open over the page, toasts. Nothing here is saved or sent to Rust except
// `uiContext`, which the shell reports so refreshing can follow what is on screen.

import { useSyncExternalStore } from "react";
import * as api from "./api";
import type { SectionId } from "./sections";
import { setSetting } from "./settings";
import { getSlice } from "./store";
import * as T from "./trail";
import type { Failure, FactoryAgent, FileSelection, JobKind, Open, Toast, ToastKind } from "./types";
import { prNumber } from "./format";

export type ViewKind = { type: "pr"; number: number } | { type: "run"; id: string };
export interface View { id: string; kind: ViewKind }
export type TrailStep = { type: "section"; id: SectionId } | ViewKind;

export interface ShownToast {
  id: number;
  kind: ToastKind;
  title: string;
  detail: string | null;
  open?: () => void;
  undo?: () => void;
}
/** A toast kept after it goes away, so the bell can list what you missed. */
export interface Notice extends ShownToast { date: number; read: boolean }

export type CommitSheet = { kind: "amend" | "reset" | "branch" | "tag"; sha: string };

export interface Ui {
  section: SectionId;
  /** Pull requests and runs opened as pages. `activeView` is the one on screen, or null for the sidebar's page. */
  views: View[];
  activeView: string | null;
  lastView: string | null;
  lastOpenedPr: number | null;
  trail: T.Trail<TrailStep>;

  // overlays and sheets
  showPalette: boolean;
  showBranches: boolean;
  showShortcuts: boolean;
  showStashes: boolean;
  /** The job editor sheet: null closed; `id` null for a new job. */
  jobEditor: { id: string | null } | null;
  /** The branch name being typed in the New branch box, or null when closed. */
  newBranch: string | null;
  /** What an agent will do and cost before it starts. */
  startPreview: { kind: JobKind; prs: number[] } | null;
  commitSheet: CommitSheet | null;
  /** A pull request's code over the whole window. */
  fullReview: { pr: number; path: string | null } | null;
  /** A run's result over the whole window. */
  fullRun: string | null;
  failure: Failure | null;
  toasts: ShownToast[];
  notices: Notice[];

  // selections that must outlive their page
  selectedCommit: string | null;
  selectedJobId: string | null;
  decideFocus: string | null;
  focusedGoalId: string | null;
  openTaskId: string | null;
  /** The agent that jobs started from the Jobs tab run as. */
  runAs: string | null;
  /** The agent being written on the Team tab: a new one or an edit. */
  teamDraft: { agent: FactoryAgent; isNew: boolean } | null;
  /** The commit being written. `excluded` are unticked files; `selection` holds files with only some lines ticked. */
  commit: { summary: string; description: string; coAuthors: string[]; excluded: string[]; selection: Record<string, FileSelection> };
}

export const emptyCommit = (): Ui["commit"] => ({ summary: "", description: "", coAuthors: [], excluded: [], selection: {} });

const initial = (): Ui => ({
  section: "today", views: [], activeView: null, lastView: null, lastOpenedPr: null,
  trail: T.newTrail<TrailStep>({ type: "section", id: "today" }),
  showPalette: false, showBranches: false, showShortcuts: false, showStashes: false, jobEditor: null, newBranch: null,
  startPreview: null, commitSheet: null, fullReview: null, fullRun: null, failure: null, toasts: [], notices: [],
  selectedCommit: null, selectedJobId: null, decideFocus: null, focusedGoalId: null, openTaskId: null, runAs: null,
  teamDraft: null, commit: emptyCommit(),
});

let state = initial();
const listeners = new Set<() => void>();
const subscribe = (l: () => void) => {
  listeners.add(l);
  return () => void listeners.delete(l);
};

export const getUi = () => state;

export function setUi(patch: Partial<Ui> | ((s: Ui) => Partial<Ui>)) {
  state = { ...state, ...(typeof patch === "function" ? patch(state) : patch) };
  for (const l of listeners) l();
}

/** Redraws when the picked value changes. Pick a field, not a new object. */
export function useUi<V>(pick: (s: Ui) => V): V {
  return useSyncExternalStore(subscribe, () => pick(state));
}

/** A different repository: nothing open belongs to it. */
export function resetForRepository() {
  const { section, toasts, notices } = state;
  setUi({ ...initial(), section, toasts, notices, trail: T.newTrail<TrailStep>({ type: "section", id: section }) });
}

// ---- where you are

const viewId = (kind: ViewKind) => (kind.type === "pr" ? `pr:${kind.number}` : `run:${kind.id}`);

/** Keeps the path in step with the page on screen. */
function moved(next: Pick<Ui, "section" | "views" | "activeView" | "trail">): T.Trail<TrailStep> {
  const here: TrailStep = { type: "section", id: next.section };
  const view = next.views.find((v) => v.id === next.activeView);
  if (!view) return T.restart(next.trail, here);
  // The path starts at the sidebar page you were on when you opened the first thing.
  const first = next.trail.steps[0];
  const start = next.trail.steps.length <= 1 && !(first?.type === "section" && first.id === next.section) ? T.newTrail(here) : next.trail;
  return T.visit<TrailStep>(start, view.kind);
}

function navigate(patch: Partial<Pick<Ui, "section" | "views" | "activeView" | "trail">>) {
  const next = { section: state.section, views: state.views, activeView: state.activeView, trail: state.trail, ...patch };
  setUi({ ...patch, trail: moved(next) });
}

/** Goes to a sidebar page. Leaves whatever view was open. */
export function go(section: SectionId) {
  navigate({ section, activeView: null });
}

export interface OpenOptions {
  /** The click that asked: with ⌘ or Ctrl held the page is only added to Views, so you stay where you are. */
  event?: { metaKey: boolean; ctrlKey: boolean };
  /** The view it was opened from: the new one goes beside it. */
  from?: string;
}

function openView(kind: ViewKind, { event, from }: OpenOptions) {
  const id = viewId(kind);
  const keepHere = !!event && (event.metaKey || event.ctrlKey);
  if (kind.type === "pr") setUi({ lastOpenedPr: kind.number });
  let views = state.views;
  if (!views.some((v) => v.id === id)) {
    const at = from ? views.findIndex((v) => v.id === from) : -1;
    views = at < 0 ? [...views, { id, kind }] : [...views.slice(0, at + 1), { id, kind }, ...views.slice(at + 1)];
    if (keepHere) toast("info", "Added to Views", viewTitle(kind));
  }
  if (keepHere) setUi({ views });
  else navigate({ views, activeView: id });
}

export const openPr = (number: number, options: OpenOptions = {}) => openView({ type: "pr", number }, options);
export const openRun = (id: string, options: OpenOptions = {}) => openView({ type: "run", id }, options);

export function pullRequest(number: number) {
  const prs = getSlice("prs");
  return prs.pullRequests.find((p) => p.number === number) ?? prs.linked[number];
}

export function viewTitle(kind: ViewKind): string {
  if (kind.type === "pr") return `${prNumber(kind.number)} ${pullRequest(kind.number)?.title ?? "Pull request"}`;
  return getSlice("runs").runs.find((r) => r.id === kind.id)?.title ?? "Run";
}

export function goToStep(step: TrailStep) {
  if (step.type !== "section") return openView(step, {});
  if (step.id !== state.section) go(step.id);
  else navigate({ activeView: null });
}

export function trailBack() {
  const step = T.neighbour(state.trail, -1);
  if (step) goToStep(step);
}

export function trailForward() {
  const step = T.neighbour(state.trail, 1);
  if (step) goToStep(step);
}

/** Closing the page you are on takes you back the way you came, not to whatever sits next to it in the list. */
export function closeView(id: string) {
  const view = state.views.find((v) => v.id === id);
  if (!view) return;
  const wasActive = state.activeView === id;
  const { trail, go: back } = T.remove<TrailStep>(state.trail, view.kind);
  setUi({ views: state.views.filter((v) => v.id !== id), trail });
  if (wasActive) goToStep(back ?? { type: "section", id: state.section });
}

export function closeAllViews() {
  setUi({ views: [], activeView: null, trail: T.newTrail<TrailStep>({ type: "section", id: state.section }) });
}

export function cycleView(step: 1 | -1) {
  const { views, activeView } = state;
  if (views.length === 0) return;
  const found = views.findIndex((v) => v.id === activeView);
  const from = found >= 0 ? found : step > 0 ? -1 : 0;
  navigate({ activeView: views[(from + step + views.length) % views.length]!.id });
}

/** ⌘\: from a view back to the page underneath, or back to the view you were last on. */
export function toggleView() {
  const { activeView, views, lastView, lastOpenedPr } = state;
  if (activeView) {
    setUi({ lastView: activeView });
    return navigate({ activeView: null });
  }
  const view = views.find((v) => v.id === lastView) ?? views.at(-1);
  if (view) return navigate({ activeView: view.id });
  const prs = getSlice("prs");
  const last = lastOpenedPr !== null && pullRequest(lastOpenedPr) ? lastOpenedPr : null;
  const number = last ?? prs.currentPr ?? prs.pullRequests[0]?.number;
  if (number !== undefined) openPr(number);
}

/** What a toast or a notice is about. */
export function follow(open: Open) {
  if (open.kind === "decide") {
    setUi({ decideFocus: open.focus });
    go("decide");
  } else if (open.kind === "run") openRun(open.id);
  else openPr(open.number);
}

// ---- toasts

let nextToast = 1;

export function dismissToast(id: number) {
  setUi((s) => ({ toasts: s.toasts.filter((t) => t.id !== id) }));
}

/** Confirms something that finished. Success and info go away after a few seconds; warnings and errors stay until dismissed. */
export function toast(kind: ToastKind, title: string, detail: string | null = null, extra: { open?: () => void; undo?: () => void } = {}) {
  const t: ShownToast = { id: nextToast++, kind, title, detail, ...extra };
  setUi((s) => ({
    toasts: [...s.toasts, t].slice(-3),
    notices: kind === "loading" ? s.notices : [{ ...t, undo: undefined, date: Date.now(), read: false }, ...s.notices].slice(0, 50),
  }));
  if (kind === "success" || kind === "info") setTimeout(() => dismissToast(t.id), extra.undo ? 6000 : 4000);
}

/** A toast Rust asked for. */
export function showToast(t: Toast) {
  const open = t.open ? () => follow(t.open!) : undefined;
  const undo = t.undo.length > 0 ? () => run(api.undoStart(t.undo)) : undefined;
  toast(t.kind, t.title, t.detail, { open, undo });
}

// ---- commands that can fail

export const isFailure = (e: unknown): e is Failure => typeof e === "object" && e !== null && "title" in e && "message" in e;

export function fail(error: unknown, title = "Something went wrong") {
  setUi({ failure: isFailure(error) ? error : { title, message: String(error), advice: null } });
}

/** Runs a command and shows what went wrong. Resolves to undefined when it failed. */
export async function run<R>(work: Promise<R>): Promise<R | undefined> {
  try {
    return await work;
  } catch (e) {
    fail(e);
    return undefined;
  }
}

/** For commands that answer with what went wrong instead of rejecting (posting, committing a worktree). */
export async function posted(work: Promise<string | null>, success?: string): Promise<boolean> {
  const problem = await run(work);
  if (problem) toast("error", problem);
  else if (problem === null && success) toast("success", success);
  return problem === null;
}

// ---- things the shell, the menu and the views all do

export async function openRepository(path: string) {
  await run(api.openRepository(path));
}

export async function pickRepository() {
  const path = await run(api.pickFolder());
  if (path) await openRepository(path);
}

export const copy = (text: string) => run(api.copyText(text));

/** A pasted pull request link or number. */
export async function openPrLink(number: number, slug: string | null) {
  const found = await run(api.openPrLink(number, slug));
  setUi((s) => ({ toasts: s.toasts.filter((t) => t.kind !== "loading") }));
  if (typeof found === "number") openPr(found);
}

export type AgentsTab = "team" | "runs" | "jobs" | "templates" | "listeners" | "access";

/** A tab of the Agents page. Runs is the `jobs` section, so everything that opens a run lands there. */
export function showAgentsTab(tab: AgentsTab) {
  if (tab === "runs") return go("jobs");
  if (tab === "listeners") return go("listeners");
  setSetting("agentsTab", tab);
  go("agents");
}

/** Shows one run in the Runs tab of Agents. */
export function showInRuns(id: string) {
  setUi({ selectedJobId: id });
  go("jobs");
}
