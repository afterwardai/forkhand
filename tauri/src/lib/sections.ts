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
] as const;

export type SectionId = (typeof sections)[number]["id"];

export const section = (id: SectionId) => sections.find((s) => s.id === id)!;

export const sidebarTop: SectionId[] = ["mission", "decide", "pipeline", "inbox"];
export const sidebarRepository: SectionId[] = ["history", "changes", "owners", "worktrees", "activity"];
export const sidebarInsight: SectionId[] = ["wiki", "readiness", "insights"];
