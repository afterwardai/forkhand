// The window: top bar, sidebar, the page, and what floats over them. `RootView.swift`.

import { getCurrentWindow } from "@tauri-apps/api/window";
import { useEffect } from "react";
import { Button, EmptyState, ResizeHandle, useResizable } from "../components";
import * as api from "../lib/api";
import { on } from "../lib/events";
import type { SectionId } from "../lib/sections";
import { getSetting, setSetting, textScale, useSetting } from "../lib/settings";
import { catalog, useSlice } from "../lib/store";
import { closeView, pickRepository, resetForRepository, setUi, showToast, useUi, type View } from "../lib/ui";
import { AgentsPage, JobEditorSheet, JobResult, RunPanel, StartPreviewSheet, ListenersView } from "../runs";
import { CodeReviewOverlay, PrPage, PullRequests, Review } from "../review";
import { Autopilot, Stages, Today } from "../engine";
import { AreaBar } from "./AreaBar";
import { Activity, Changes, History, Settings, Worktrees } from "../repo";
import { Decide, Factory, Insights, Overview, Pipeline, Readiness, Wiki } from "../work";
import { startCommands } from "./commands";
import { Palette } from "./Palette";
import { FailureSheet, NewBranchSheet, ShortcutsSheet } from "./Sheets";
import { Sidebar } from "./Sidebar";
import { Toaster } from "./Toaster";
import { TopBar } from "./TopBar";
import { TrailBar } from "./TrailBar";

const pages: Record<SectionId, () => React.ReactNode> = {
  today: () => <Today />,
  listeners: () => <ListenersView />,
  autopilot: () => <Autopilot />,
  stages: () => <Stages />,
  mission: () => <Overview />, decide: () => <Decide />, pipeline: () => <Pipeline />, jobs: () => <AgentsPage />,
  inbox: () => <Review />, history: () => <History />, changes: () => <Changes />, owners: () => <PullRequests />,
  agents: () => <AgentsPage />, worktrees: () => <Worktrees />, activity: () => <Activity />, wiki: () => <Wiki />,
  readiness: () => <Readiness />, insights: () => <Insights />, factory: () => <Factory />, settings: () => <Settings />,
};

function ViewPage({ view }: { view: View }) {
  const prs = useSlice("prs");
  const runs = useSlice("runs").runs;
  const kind = view.kind;
  const missing = (text: string) => (
    <EmptyState title={text}>
      <Button onClick={() => closeView(view.id)}>Close this view</Button>
    </EmptyState>
  );
  if (kind.type === "pr") {
    const known = prs.pullRequests.some((p) => p.number === kind.number) || prs.linked[kind.number];
    return known ? <PrPage number={kind.number} viewId={view.id} /> : missing(`Pull request #${kind.number} isn't loaded. It may be closed or in another repository.`);
  }
  return runs.some((r) => r.id === kind.id) ? <RunPanel runId={kind.id} viewId={view.id} /> : missing("That run was deleted.");
}

const systemDark = "(prefers-color-scheme: dark)";

/** When asked to follow the system, swaps between forkhand Light and forkhand Dark as it does. A theme picked by hand stays until the next change. */
function useSystemAppearance(follow: boolean) {
  useEffect(() => {
    if (!follow || !window.matchMedia) return;
    const media = window.matchMedia(systemDark);
    const sync = () => {
      const current = getSetting("appTheme", catalog().standardTheme);
      const isDark = catalog().themes.find((t) => t.id === current)?.dark ?? true;
      if (media.matches !== isDark) setSetting("appTheme", media.matches ? "forkhandDark" : "forkhandLight");
    };
    // The window has to follow the system again before the system's own setting can be read.
    void getCurrentWindow().setTheme(null).catch(() => {}).then(sync);
    media.addEventListener("change", sync);
    return () => media.removeEventListener("change", sync);
  }, [follow]);
}

/** Colours and text size from the settings, for the page and the window's own frame. */
function useAppearance() {
  const [theme] = useSetting("appTheme", catalog().standardTheme);
  const [scale] = useSetting("textScale", textScale.standard);
  const [follow] = useSetting("followSystem", false);
  useSystemAppearance(follow);
  useEffect(() => {
    const known = catalog().themes.find((t) => t.id === theme) ?? catalog().themes.find((t) => t.id === catalog().standardTheme)!;
    document.documentElement.dataset.theme = known.id;
    document.documentElement.style.colorScheme = known.dark ? "dark" : "light";
    // A window held light or dark would hide the system's own changes.
    void getCurrentWindow().setTheme(follow ? null : known.dark ? "dark" : "light").catch(() => {});
  }, [theme, follow]);
  useEffect(() => document.documentElement.style.setProperty("--ts", String(scale)), [scale]);
}

/** Tells Rust what is on screen, so refreshing follows it. */
function useScreenReport() {
  const section = useUi((s) => s.section);
  const activeView = useUi((s) => s.activeView);
  const fullReview = useUi((s) => s.fullReview);
  const views = useUi((s) => s.views);
  useEffect(() => {
    const view = views.find((v) => v.id === activeView);
    const watchedPr = fullReview?.pr ?? (view?.kind.type === "pr" ? view.kind.number : null);
    const report = () => void api.uiContext({ watchedPr, section, active: document.hasFocus() }).catch(() => {});
    report();
    window.addEventListener("focus", report);
    window.addEventListener("blur", report);
    return () => {
      window.removeEventListener("focus", report);
      window.removeEventListener("blur", report);
    };
  }, [section, activeView, fullReview, views]);
}

export function App() {
  const repo = useSlice("repo").repo;
  const [sidebarVisible, setSidebarVisible] = useSetting("sidebarVisible", true);
  const sidebar = useResizable("sidebarWidth", 250, 200, 380);
  const ui = {
    section: useUi((s) => s.section),
    views: useUi((s) => s.views),
    activeView: useUi((s) => s.activeView),
    trailLength: useUi((s) => s.trail.steps.length),
    showPalette: useUi((s) => s.showPalette),
    showShortcuts: useUi((s) => s.showShortcuts),
    jobEditor: useUi((s) => s.jobEditor),
    newBranch: useUi((s) => s.newBranch),
    startPreview: useUi((s) => s.startPreview),
    fullReview: useUi((s) => s.fullReview),
    fullRun: useUi((s) => s.fullRun),
    failure: useUi((s) => s.failure),
  };
  useAppearance();
  useScreenReport();
  useEffect(() => startCommands(), []);
  useEffect(() => on("toast", showToast), []);

  // A different repository (not just another worktree of it): nothing open belongs to it.
  const root = repo?.root ?? repo?.path;
  useEffect(() => resetForRepository(), [root]);
  useEffect(() => {
    if (repo?.path) void api.loadWork();
  }, [repo?.path]);

  const view = ui.views.find((v) => v.id === ui.activeView);
  const page = view ? (
    <ViewPage key={view.id} view={view} />
  ) : ui.section !== "settings" && ui.section !== "today" && !repo ? (
    <EmptyState icon="folder.badge.plus" title="Open a repository" detail="Choose a folder that contains a git repository.">
      <Button variant="default" onClick={() => void pickRepository()}>Open Repository…</Button>
    </EmptyState>
  ) : (
    pages[ui.section]()
  );

  return (
    <div className="window">
      <TopBar onToggleSidebar={() => setSidebarVisible(!sidebarVisible)} />
      <div className="islands">
        {sidebarVisible && (
          <>
            <div className="island" style={{ width: sidebar.width, flex: "none" }}><Sidebar /></div>
            <ResizeHandle {...sidebar.handle} gap />
          </>
        )}
        <main className="island fill">
          {ui.trailLength > 1 && <TrailBar />}
          {!view && <AreaBar />}
          <div className="content" key={root}>{page}</div>
        </main>
      </div>
      {ui.jobEditor && <JobEditorSheet jobId={ui.jobEditor.id} onClose={() => setUi({ jobEditor: null })} />}
      {ui.startPreview && <StartPreviewSheet {...ui.startPreview} onClose={() => setUi({ startPreview: null })} />}
      {ui.showShortcuts && <ShortcutsSheet />}
      {ui.newBranch !== null && <NewBranchSheet />}
      {ui.fullReview && <CodeReviewOverlay {...ui.fullReview} onClose={() => setUi({ fullReview: null })} />}
      {ui.fullRun && <div className="cover"><JobResult key={ui.fullRun} runId={ui.fullRun} full /></div>}
      {ui.showPalette && <Palette />}
      {ui.failure && <FailureSheet failure={ui.failure} />}
      <Toaster />
    </div>
  );
}
