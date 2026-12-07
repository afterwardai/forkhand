// `Chrome.swift` (TopBar) and `Toolbar.swift`.

import { useLayoutEffect, useRef, type RefObject } from "react";
import * as api from "../lib/api";
import { baseName, dollars, initials, personColor, plural, tint } from "../lib/format";
import { useNow } from "../lib/hooks";
import { useSlice } from "../lib/store";
import { go, openRepository, pickRepository, run, setUi, showAgentsTab, useUi } from "../lib/ui";
import { FilterList, GroupLabel, Icon, isMac, Kbd, PickerRow, Popover, prColor, Spinner, ThinBar, Wordmark, shortcut } from "../components";
import { PullPreviewButton, PushPreviewButton } from "../repo";
import { NotificationsButton } from "./Notifications";
import { ViewsButton } from "./ViewsButton";

export function TopBar({ onToggleSidebar }: { onToggleSidebar: () => void }) {
  const repo = useSlice("repo");
  const prs = useSlice("prs");
  const settings = useSlice("settings");
  const user = useSlice("inbox").githubUser ?? "You";
  const color = personColor(user);
  const bar = useRef<HTMLElement>(null);
  useFitLevel(bar);
  return (
    <header ref={bar} className="top-bar" data-level="0" data-tauri-drag-region>
      {/* room for the macOS window buttons, at the left edge */}
      {isMac && <div style={{ width: 74, flex: "none", alignSelf: "stretch" }} data-tauri-drag-region />}
      <div style={{ flex: "none", paddingLeft: isMac ? 0 : 12, marginRight: 14 }} data-tauri-drag-region>
        <Wordmark />
      </div>
      <button type="button" className="chrome-button" title="Show or hide the sidebar" aria-label="Show or hide the sidebar" onClick={onToggleSidebar}>
        <Icon name="sidebar.left" size={15} />
      </button>
      <CrumbButton />
      <div className="fill row" style={{ padding: "0 10px", alignSelf: "stretch", justifyContent: "flex-end", minWidth: "auto" }} data-tauri-drag-region>
        <button type="button" className="search-button fill word-2" onClick={() => setUi({ showPalette: true })}>
          <Icon name="magnifyingglass" size={13} />
          <span className="truncate fill">Search runs, goals and pull requests</span>
          <Kbd keys="⌘K" />
        </button>
        <button type="button" className="chrome-button only-2" title={shortcut("Search runs, goals and pull requests (⌘K)")} aria-label="Search" onClick={() => setUi({ showPalette: true })}>
          <Icon name="magnifyingglass" size={14} />
        </button>
      </div>
      {settings.globalPermissions.yolo && (
        <button type="button" className="chip tone-bad outline" style={{ margin: "0 6px" }} title="Every agent skips permission checks. Open Settings to turn it off." aria-label="YOLO mode is on for every agent" onClick={() => go("settings")}>
          <Icon name="bolt.fill" size={11} />
          YOLO
        </button>
      )}
      {(repo.loading || prs.loading) && <span style={{ padding: "0 10px" }}><Spinner label="Loading" /></span>}
      <FetchButton />
      {repo.repo && <SpendMeter />}
      <button type="button" className="btn agent run-job" style={{ margin: "0 6px", border: "1px solid var(--agent)", background: "none" }} disabled={!repo.repo} title="Run a job: start an agent on a job" aria-label="Run a job" onClick={() => showAgentsTab("jobs")}>
        <Icon name="plus" size={12} />
        <span className="word-2">Run a job</span>
      </button>
      <NotificationsButton />
      <ViewsButton />
      <PullPreviewButton />
      <PushPreviewButton />
      <span title={user} aria-label={`Signed in as ${user}`} className="micro" style={{ margin: "0 10px", width: 26, height: 26, flex: "none", borderRadius: "50%", display: "grid", placeItems: "center", color, background: tint(color, 16), fontWeight: 600 }}>
        {initials(user)}
      </span>
    </header>
  );
}

/**
 * The right side of the bar gives way in steps as the window narrows, so nothing is cut off: at level 1 the words leave
 * Fetch, Spend and Views, at level 2 search and Run a job are icons. The first level whose last item fits is kept.
 */
function useFitLevel(ref: RefObject<HTMLElement | null>) {
  useLayoutEffect(() => {
    const bar = ref.current;
    if (!bar || typeof ResizeObserver === "undefined") return;
    const fit = () => {
      for (let level = 0; level <= 2; level++) {
        bar.dataset.level = String(level);
        if (bar.lastElementChild!.getBoundingClientRect().right <= bar.getBoundingClientRect().right) break;
      }
    };
    const size = new ResizeObserver(fit);
    size.observe(bar);
    const content = new MutationObserver(fit);
    content.observe(bar, { childList: true, characterData: true, subtree: true });
    content.observe(document.documentElement, { attributes: true, attributeFilter: ["style"] });
    return () => {
      size.disconnect();
      content.disconnect();
    };
  }, [ref]);
}

function CrumbButton() {
  const state = useSlice("repo");
  const settings = useSlice("settings");
  const prs = useSlice("prs");
  const showBranches = useUi((s) => s.showBranches);
  const repo = state.repo;
  const branch = state.currentBranch ?? (repo ? "Detached HEAD" : "None");
  const current = prs.pullRequests.find((p) => p.number === prs.currentPr);
  return (
    <>
      <Popover
        trigger={({ open, toggle }) => (
          <button type="button" className="chrome-button crumb-button" aria-expanded={open} onClick={toggle} title={shortcut("Repository, worktree and branch. ⌘B searches branches.")} aria-label={`Repository ${repo?.displayName ?? "none"}, branch ${branch}`}>
            <span className="truncate">{repo?.displayName ?? "No repository"}</span>
            {repo && <span className="mono dim truncate" style={{ fontWeight: 400 }}>{branch}</span>}
            {repo && current && <span className="micro nums" style={{ color: prColor(current) }}>#{current.number}</span>}
            <Icon name="chevron.down" size={10} className="faint" />
          </button>
        )}
      >
        {(close) => (
          <div style={{ width: 320, maxHeight: 460, paddingBottom: 6 }}>
            <GroupLabel>Repository</GroupLabel>
            {settings.recents.slice(0, 6).map((path) => (
              <PickerRow key={path} title={baseName(path)} icon="folder" selected={repo?.path === path} onClick={() => { close(); void openRepository(path); }} />
            ))}
            <PickerRow title="Open repository…" icon="plus" onClick={() => { close(); void pickRepository(); }} />
            {state.worktrees.length > 1 && (
              <>
                <GroupLabel>Worktree</GroupLabel>
                {state.worktrees.slice(0, 8).map((w) => (
                  <PickerRow key={w.path} title={baseName(w.path)} subtitle={w.branch ?? "Detached HEAD"} icon={w.isMain ? "house" : "rectangle.stack"} selected={w.path === repo?.path} onClick={() => { close(); void openRepository(w.path); }}>
                    {w.isMain && <span className="chip tone-accent">main</span>}
                  </PickerRow>
                ))}
                {state.worktrees.length > 8 && <div className="caption faint" style={{ padding: "4px 12px" }}>{state.worktrees.length - 8} more in Worktrees</div>}
              </>
            )}
            <GroupLabel>Branch</GroupLabel>
            <PickerRow title={`Search ${plural(state.branches.length, "branch", "branches")}`} subtitle={state.currentBranch} icon="arrow.triangle.branch" onClick={() => { close(); setUi({ showBranches: true }); }}>
              <Kbd keys="⌘B" />
            </PickerRow>
          </div>
        )}
      </Popover>
      {/* the branch search hangs under the crumb, opened from it, the sidebar, the palette or ⌘B */}
      <Popover open={showBranches} onOpenChange={(v) => setUi({ showBranches: v })} trigger={() => <span style={{ width: 1, height: 52, flex: "none" }} />}>
        {(close) => <BranchPicker close={close} />}
      </Popover>
    </>
  );
}

function BranchPicker({ close }: { close: () => void }) {
  const { branches } = useSlice("repo");
  const prs = useSlice("prs").pullRequests;
  // Locals first, then remotes that have no local branch of the same name.
  const locals = branches.filter((b) => !b.isRemote);
  const names = new Set(locals.map((b) => b.name));
  const remotes = branches.filter((b) => b.isRemote && !names.has(b.name.slice(b.name.indexOf("/") + 1)));
  return (
    <FilterList
      items={[...locals, ...remotes]}
      prompt="Filter branches"
      matches={(b, q) => b.name.toLowerCase().includes(q)}
      row={(b) => {
        const pr = prs.find((p) => p.head === b.name);
        return (
          <PickerRow key={`${b.isRemote}:${b.name}`} title={b.name} icon={b.isRemote ? "cloud" : "arrow.triangle.branch"} selected={b.isCurrent} onClick={() => { close(); void run(api.git({ op: "checkout", name: b.name, isRemote: b.isRemote })); }}>
            {pr && <span className="micro nums" style={{ color: prColor(pr) }}>#{pr.number}</span>}
          </PickerRow>
        );
      }}
      footer={
        <button type="button" className="btn secondary sm" style={{ width: "100%" }} onClick={() => { close(); setUi({ newBranch: "" }); }}>
          <Icon name="plus" size={12} />
          New Branch…
        </button>
      }
    />
  );
}

function FetchButton() {
  const { repo, fetching, lastFetch } = useSlice("repo");
  const now = useNow();
  const age = lastFetch ? Math.max(0, now - new Date(lastFetch).getTime()) / 1000 : null;
  const relative = new Intl.RelativeTimeFormat("en");
  const subtitle =
    age === null ? "Never fetched"
    : age < 60 ? "Last fetched just now"
    : `Last fetched ${age < 3600 ? relative.format(-Math.round(age / 60), "minute") : age < 86_400 ? relative.format(-Math.round(age / 3600), "hour") : relative.format(-Math.round(age / 86_400), "day")}`;
  return (
    <button type="button" className="chrome-button" disabled={!repo || fetching} title={`Fetch from all remotes. ${subtitle}`} onClick={() => void run(api.git({ op: "fetch" }))}>
      {fetching ? <Spinner label="Fetching" /> : <Icon name="arrow.triangle.2.circlepath" className="dim" />}
      <span className="col word-1" style={{ gap: 0 }}>
        <span style={{ fontWeight: 600 }}>{fetching ? "Fetching…" : "Fetch all"}</span>
        <span className="micro dim" style={{ fontWeight: 400 }}>{subtitle}</span>
      </span>
    </button>
  );
}

/** What has been spent today against the day's cap, always in view, so a run never comes as a surprise on the bill. */
function SpendMeter() {
  const spent = useSlice("runs").spentToday;
  const cap = useSlice("factory").config.dailyUSD;
  const share = cap > 0 ? Math.min(spent / cap, 1) : 0;
  const tone = cap > 0 && spent >= cap ? "var(--danger)" : share > 0.8 ? "var(--warning)" : "var(--agent)";
  return (
    <button type="button" className="chrome-button" title="Spent today against the daily cap. Click for the day's runs." aria-label={`Spent today ${dollars(spent)} of ${dollars(cap)}`} onClick={() => go("mission")}>
      <span className="mono nums">{dollars(spent)}</span>
      <span className="mono nums faint word-1">/ {dollars(cap)}</span>
      <span className="word-1"><ThinBar share={share} color={tone} width={40} /></span>
      <span className="only-1"><ThinBar share={share} color={tone} width={28} /></span>
    </button>
  );
}
