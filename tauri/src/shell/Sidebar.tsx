// Today, then each repository with its own pages, then what is yours everywhere.

import { Icon, Kbd, NavBadge, GroupLabel, shortcut } from "../components";
import { asks, needs, repoKey, stateOf, useEngines } from "../engine";
import { areaOf, areas, type Area, type SectionId } from "../lib/sections";
import { catalog, useSlice } from "../lib/store";
import { go, openRepository, pickRepository, setUi, useUi } from "../lib/ui";

const baseName = (path: string) => path.split(/[\\/]/).filter(Boolean).pop() ?? path;

export function Sidebar() {
  const current = useUi((s) => s.section);
  const repo = useSlice("repo");
  const recents = useSlice("settings").recents;
  const inbox = useSlice("inbox");
  const running = useSlice("runs").runningCount;
  const { engines } = useEngines();

  const open = repo.repo;
  const here = areaOf(current);
  const engine = engines[repoKey(open)];
  // Sorted by name, so opening one does not move the rest.
  const paths = [...new Set([...recents.slice(0, 8), ...(open ? [open.path] : [])])].sort((a, b) => baseName(a).localeCompare(baseName(b)));
  const prKinds = new Set(catalog().inboxKinds.filter((k) => k.isPr).map((k) => k.id));
  const badges: Partial<Record<Area["id"], number>> = {
    work: inbox.decisions.length + (engine ? asks(engine).length : 0),
    pulls: inbox.items.filter((i) => prKinds.has(i.kind)).length,
    code: repo.changes.length,
  };
  const waiting = needs(Object.values(engines)).length + inbox.needsYou.length;

  const row = (key: string, icon: string, title: string, selected: boolean, onClick: () => void, badge?: React.ReactNode, sub?: boolean) => (
    <button key={key} type="button" className={`nav-row action-row ${selected ? "selected" : ""}`} style={sub ? { marginLeft: 18 } : undefined} aria-current={selected ? "page" : undefined} onClick={onClick}>
      <Icon name={icon} size={14} />
      <span className="fill truncate">{title}</span>
      {badge}
    </button>
  );
  // With autopilot off there is nothing to watch, so Work opens on the pipeline as it always did.
  const first = (area: Area): SectionId => (area.id === "work" && !engine?.on ? "pipeline" : area.tabs[0]);

  return (
    <nav className="col fill" style={{ gap: 0 }} aria-label="Pages">
      <div style={{ padding: 10 }}>
        <button type="button" className="search-button" style={{ width: "100%" }} title={shortcut("Go to a page or run a job (⌘K)")} onClick={() => setUi({ showPalette: true })}>
          <Icon name="command" size={12} />
          <span className="fill dim">Jump to…</span>
          <Kbd keys="⌘K" />
        </button>
      </div>
      <div className="col fill scroll" style={{ gap: 1 }}>
        {row("today", "bolt", "Today", here?.id === "today", () => go("today"), waiting > 0 && <NavBadge n={waiting} tone="warn" />)}
        <GroupLabel>Repositories</GroupLabel>
        {paths.map((path) => {
          const isOpen = open?.path === path;
          const own = isOpen ? engine : engines[path];
          const count = own ? asks(own).length : 0;
          return (
            <div key={path} className="col" style={{ gap: 1, flex: "none" }}>
              <button type="button" className={`nav-row action-row ${isOpen ? "repo-open" : ""}`} title={path} aria-expanded={isOpen} onClick={() => { if (!isOpen) void openRepository(path).then(() => go(engines[path]?.on ? "autopilot" : "pipeline")); }}>
                <span className={`engine-pip ${own?.on ? stateOf(own.items) : ""}`} />
                <span className="fill truncate">{isOpen ? open.displayName : baseName(path)}</span>
                {!isOpen && count > 0 && <NavBadge n={count} tone="warn" />}
              </button>
              {isOpen && areas.filter((a) => a.repo).map((area) => {
                const n = badges[area.id] ?? 0;
                return row(area.id, area.icon, area.title, here?.id === area.id, () => go(first(area)), n > 0 && <NavBadge n={n} tone={area.id === "work" ? "warn" : "neutral"} />, true);
              })}
            </div>
          );
        })}
        {row("add", "plus", "Add repository", false, () => void pickRepository())}
      </div>
      <div className="hline muted" />
      <div className="col" style={{ gap: 1, padding: "4px 0" }}>
        {row("agents", "person.2", "Agents", current === "agents" || current === "jobs", () => go("agents"), running > 0 && <NavBadge n={running} tone="agent" />)}
        {row("settings", "gearshape", "Settings", current === "settings", () => go("settings"))}
      </div>
    </nav>
  );
}
