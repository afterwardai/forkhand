// `RootView.swift` (SidebarView).

import { useState } from "react";
import { GroupLabel, Icon, Kbd, NavBadge, shortcut } from "../components";
import { section, sidebarInsight, sidebarRepository, sidebarTop, type SectionId } from "../lib/sections";
import { useSetting } from "../lib/settings";
import { catalog, useSlice } from "../lib/store";
import { go, setUi, showAgentsTab, useUi } from "../lib/ui";

export function Sidebar() {
  const current = useUi((s) => s.section);
  const [agentsTab] = useSetting("agentsTab", "team");
  const [repoOpen, setRepoOpen] = useState(true);
  const repo = useSlice("repo");
  const inbox = useSlice("inbox");
  const prs = useSlice("prs").pullRequests;
  const running = useSlice("runs").runningCount;
  const listeners = useSlice("factory").listeners.filter((l) => l.enabled).length;
  const fleet = useSlice("fleet").entries;

  const prKinds = new Set(catalog().inboxKinds.filter((k) => k.isPr).map((k) => k.id));
  const badges: Partial<Record<SectionId, number>> = {
    mission: inbox.needsYou.length,
    decide: inbox.decisions.length,
    pipeline: prs.length,
    inbox: inbox.items.filter((i) => prKinds.has(i.kind)).length,
    agents: running,
    changes: repo.changes.length,
    worktrees: fleet.filter((e) => e.status === "running").length,
  };
  const onListeners = current === "agents" && agentsTab === "listeners";

  const row = (id: SectionId, indent = 0) => {
    const s = section(id);
    const selected = (current === id || (id === "agents" && current === "jobs")) && !(id === "agents" && onListeners);
    const n = badges[id] ?? 0;
    return (
      <button key={id} type="button" className={`nav-row action-row ${selected ? "selected" : ""}`} style={{ marginLeft: 8 + indent }} aria-current={selected ? "page" : undefined} onClick={() => go(id)}>
        <Icon name={s.icon} size={14} />
        <span className="fill truncate">{s.title}</span>
        {n > 0 && <NavBadge n={n} tone={id === "mission" || id === "inbox" ? "warn" : id === "agents" ? "agent" : "neutral"} />}
      </button>
    );
  };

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
        <GroupLabel>Work</GroupLabel>
        {sidebarTop.map((id) => row(id))}
        <GroupLabel>Team</GroupLabel>
        {row("agents")}
        {/* Listeners are a tab of Agents and a place of their own: they are how events start agents. */}
        <button type="button" className={`nav-row action-row ${onListeners ? "selected" : ""}`} onClick={() => showAgentsTab("listeners")}>
          <Icon name="waveform.path.ecg" size={14} />
          <span className="fill truncate">Listeners</span>
          {listeners > 0 && <NavBadge n={listeners} />}
        </button>
        <button type="button" className="group-label row" style={{ gap: 5 }} aria-expanded={repoOpen} onClick={() => setRepoOpen(!repoOpen)}>
          Repository
          <Icon name={repoOpen ? "chevron.down" : "chevron.right"} size={10} bold />
        </button>
        {(repoOpen || sidebarRepository.includes(current)) && sidebarRepository.map((id) => row(id, 10))}
        <GroupLabel>Insight</GroupLabel>
        {sidebarInsight.map((id) => row(id))}
      </div>
      <div className="hline muted" />
      <div className="col" style={{ gap: 1, padding: "4px 0" }}>
        {/* The branch list is not a page of its own: one row, and ⌘B. */}
        <button type="button" className="nav-row action-row" disabled={!repo.repo} title={shortcut("Search branches (⌘B)")} onClick={() => setUi({ showBranches: true })}>
          <Icon name="arrow.triangle.branch" size={14} />
          <span className="fill">Branches</span>
          <span className="micro faint nums">{repo.branches.length.toLocaleString()}</span>
        </button>
        {row("factory")}
        {row("settings")}
      </div>
    </nav>
  );
}
