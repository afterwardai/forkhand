// The sidebar's pages. The ids are stable; the titles are what the person reads.

export const sections = [
  { id: "mission", title: "Overview", icon: "scope" },
  { id: "decide", title: "Decide", icon: "questionmark.bubble" },
  { id: "pipeline", title: "Pipeline", icon: "rectangle.split.3x1" },
  { id: "jobs", title: "Runs", icon: "wand.and.stars" },
  { id: "inbox", title: "Review", icon: "tray.full" },
  { id: "history", title: "History", icon: "point.3.connected.trianglepath.dotted" },
  { id: "changes", title: "Changes", icon: "square.and.pencil" },
  { id: "owners", title: "Pull Requests", icon: "arrow.triangle.pull" },
  { id: "agents", title: "Agents", icon: "person.2" },
  { id: "worktrees", title: "Worktrees", icon: "cpu" },
  { id: "activity", title: "Activity", icon: "chart.bar.xaxis" },
  { id: "wiki", title: "Wiki", icon: "books.vertical" },
  { id: "readiness", title: "Readiness", icon: "gauge.with.needle" },
  { id: "insights", title: "Insights", icon: "chart.bar" },
  { id: "factory", title: "Factory", icon: "curlybraces" },
  { id: "settings", title: "Settings", icon: "gearshape" },
  { id: "today", title: "Today", icon: "bolt" },
  { id: "autopilot", title: "Autopilot", icon: "wand.and.rays" },
  { id: "stages", title: "Stages", icon: "checklist" },
  { id: "listeners", title: "Listeners", icon: "waveform.path.ecg" },
] as const;

export type SectionId = (typeof sections)[number]["id"];

export const section = (id: SectionId) => sections.find((s) => s.id === id)!;

/** A sidebar entry and the pages under its tabs. `repo` areas belong to the repository that is open. */
export const areas = [
  { id: "today", title: "Today", icon: "bolt", repo: false, tabs: ["today", "mission"] },
  { id: "work", title: "Work", icon: "rectangle.split.3x1", repo: true, tabs: ["autopilot", "pipeline", "decide"] },
  { id: "pulls", title: "Pull requests", icon: "arrow.triangle.pull", repo: true, tabs: ["inbox", "owners"] },
  { id: "code", title: "Code", icon: "chevron.left.forwardslash.chevron.right", repo: true, tabs: ["changes", "history", "worktrees"] },
  { id: "docs", title: "Docs", icon: "books.vertical", repo: true, tabs: ["wiki"] },
  { id: "health", title: "Health", icon: "gauge.with.needle", repo: true, tabs: ["readiness", "insights", "activity"] },
  { id: "setup", title: "Setup", icon: "slider.horizontal.3", repo: true, tabs: ["stages", "factory", "listeners"] },
] as const satisfies readonly { id: string; title: string; icon: string; repo: boolean; tabs: readonly SectionId[] }[];

export type Area = (typeof areas)[number];

export const areaOf = (id: SectionId): Area | undefined => areas.find((a) => (a.tabs as readonly SectionId[]).includes(id));
