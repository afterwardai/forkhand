// Every worktree, what each one is doing, and which can safely go. `AgentsView.swift`.

import { useEffect, useState, type ReactNode } from "react";
import { AgentTag, Box, Button, Chip, Counter, EmptyState, Icon, IconButton, Menu, PrNumber, Sheet, Spinner, StatusPill, UnderlineTabs, prColor, useElementWidth, type MenuEntry, revealTitle } from "../components";
import * as api from "../lib/api";
import { prNumber, tint } from "../lib/format";
import { useAsync, useNow } from "../lib/hooks";
import { useSlice } from "../lib/store";
import type { FleetRow, FleetStatus } from "../lib/types";
import { copy, openPr, openRepository, run } from "../lib/ui";
import * as L from "./logic";
import "./repo.css";

export function Worktrees() {
  const fleet = useSlice("fleet");
  const path = useSlice("repo").repo?.path;
  const [tab, setTab] = useState<L.FleetTab>("all");
  const [query, setQuery] = useState("");
  const [sort, setSort] = useState<L.FleetSort>("status");
  const [removing, setRemoving] = useState<FleetRow[] | null>(null);
  const [ref, width] = useElementWidth<HTMLDivElement>();

  useEffect(() => {
    // Switching tabs shouldn't rescan 160 worktrees every time.
    const old = !fleet.scannedAt || Date.now() - new Date(fleet.scannedAt).getTime() > 120_000;
    if (!fleet.loading && (fleet.entries.length === 0 || old)) void run(api.loadFleet());
  }, [path]);

  const found = useAsync(() => api.fleetOverlaps(), [fleet]).data;
  const rows = fleet.entries;
  const removable = rows.filter((r) => found?.removable.includes(r.path));
  const missing = rows.filter((r) => r.isPrunable).length;

  return (
    <div className="repo-fill col" style={{ gap: 0 }}>
      <div className="row wrap" style={{ padding: "10px 16px", gap: 12, flex: "none", borderBottom: "1px solid var(--border)" }}>
        <h1 className="title">Worktrees</h1>
        {fleet.loading && (
          <>
            <Spinner label="Inspecting" />
            <span className="caption dim">{fleet.total > 0 ? `Inspecting ${fleet.done} of ${fleet.total}` : "Starting…"}</span>
          </>
        )}
        <span className="spacer" />
        <div className="repo-search" style={{ height: 27, background: "var(--inset)", width: 200 }}>
          <Icon name="magnifyingglass" size={12} className="faint" />
          <input placeholder="Filter worktrees" aria-label="Filter worktrees" spellCheck={false} value={query} onChange={(e) => setQuery(e.target.value)} />
          {query && <IconButton icon="xmark.circle.fill" help="Clear filter" size={12} onClick={() => setQuery("")} />}
        </div>
        <Button icon="arrow.clockwise" disabled={fleet.loading} onClick={() => void run(api.loadFleet())}>Rescan</Button>
      </div>
      <div ref={ref} className="fill col" style={{ gap: 0, overflow: "auto" }}>
        {rows.length === 0 && fleet.loading ? (
          <div className="empty">
            <Spinner />
            Inspecting worktrees…
          </div>
        ) : rows.length === 0 ? (
          <EmptyState icon="cpu" title="No worktrees" detail="Agents working in git worktrees show up here, with what each one is doing." />
        ) : (
          <div className="col" style={{ padding: 13, gap: 16, flex: "none" }}>
            <Summary rows={rows} base={fleet.base} />
            {removable.length > 0 && (
              <Callout color="var(--accent)" icon="checkmark.seal.fill">
                <div className="col fill" style={{ gap: 2, flexBasis: 260 }}>
                  <span style={{ fontWeight: 600 }}>{removable.length} worktree{removable.length === 1 ? "" : "s"} already landed</span>
                  <span className="dim">
                    Their work is in {fleet.base} through a merged pull request, and they have nothing uncommitted. Removing deletes the folders only; branches and commits stay.
                  </span>
                </div>
                <Button variant="default" onClick={() => setRemoving(removable)}>Review and remove…</Button>
              </Callout>
            )}
            {missing > 0 && (
              <Callout color="var(--warning)" icon="folder.badge.questionmark">
                <span className="fill">{missing} worktree record{missing === 1 ? "" : "s"} point{missing === 1 ? "s" : ""} to folders that no longer exist.</span>
                <Button onClick={() => void run(api.pruneWorktrees())}>Clear records</Button>
              </Callout>
            )}
            {!fleet.prDataOk && (
              <Callout color="var(--warning)" icon="exclamationmark.triangle.fill">
                <span className="fill">GitHub's merged pull requests couldn't be loaded, so merge detection is limited to what git shows. A deleted remote branch is treated as merged.</span>
              </Callout>
            )}
            {found && found.overlaps.length > 0 && <Radar overlaps={found.overlaps} />}
            <Box>
              <div style={{ padding: "0 8px" }}>
                <UnderlineTabs items={L.fleetTabs.map((t) => ({ value: t.value, title: t.title, count: rows.filter((r) => L.inTab(t.value, r.status)).length }))} value={tab} onChange={setTab} />
              </div>
              <Table rows={L.visibleFleet(rows, tab, query, sort)} wide={width >= 860} sort={sort} onSort={setSort} removable={found?.removable ?? []} onRemove={(r) => setRemoving([r])} />
            </Box>
          </div>
        )}
      </div>
      {removing && <RemoveSheet targets={removing} onClose={() => setRemoving(null)} />}
    </div>
  );
}

function Callout({ color, icon, children }: { color: string; icon: string; children: ReactNode }) {
  return (
    <div className="row wrap" style={{ padding: 12, gap: 12, borderRadius: 6, background: tint(color, 8), border: `1px solid ${tint(color, 35)}` }}>
      <Icon name={icon} size={18} style={{ color }} />
      {children}
    </div>
  );
}

function Summary({ rows, base }: { rows: FleetRow[]; base: string }) {
  const n = (...s: FleetStatus[]) => rows.filter((r) => s.includes(r.status)).length;
  const cells: [string, number, string, string][] = [
    ["Worktrees", rows.length, "var(--foreground)", `against ${base}`],
    ["Running", n("running"), n("running") ? "var(--success)" : "var(--muted)", "agent process inside"],
    ["Needs attention", n("dirty", "unpushed"), n("dirty", "unpushed") ? "var(--warning)" : "var(--muted)", `${n("unpushed")} unpushed, ${n("dirty")} uncommitted`],
    ["In review", n("inReview", "pushed"), "var(--done)", `${n("inReview")} with an open PR`],
    ["Landed", n("merged"), n("merged") ? "var(--accent)" : "var(--muted)", "safe to remove"],
  ];
  return (
    <Box>
      <div className="repo-cells" style={{ flexWrap: "nowrap" }}>
        {cells.map(([label, value, color, detail], i) => (
          <div key={label} className="repo-cell" style={{ borderLeft: i ? "1px solid var(--border)" : undefined }}>
            <span className="caption dim truncate">{label}</span>
            <span className="repo-big" style={{ color }}>{value}</span>
            <span className="micro faint truncate">{detail}</span>
          </div>
        ))}
      </div>
    </Box>
  );
}

function Radar({ overlaps }: { overlaps: { file: string; worktrees: string[]; isHot: boolean }[] }) {
  const [all, setAll] = useState(false);
  const hot = overlaps.filter((o) => o.isHot).length;
  return (
    <Box title="Overlapping changes" count={overlaps.length} trailing={<span className="caption dim truncate">{hot} with an agent working or uncommitted edits</span>}>
      {(all ? overlaps : overlaps.slice(0, 6)).map((o) => (
        <div key={o.file} className="repo-tr" style={{ height: 34, gap: 10 }}>
          <Icon name="exclamationmark.triangle.fill" size={11} className={o.isHot ? "warn" : "faint"} />
          <span className="mono truncate" title={o.file} style={{ direction: "rtl" }}><bdi>{o.file}</bdi></span>
          <span className="spacer" />
          <span className="caption dim truncate">{o.worktrees.slice(0, 3).join(", ") + (o.worktrees.length > 3 ? ` +${o.worktrees.length - 3}` : "")}</span>
          <Counter n={o.worktrees.length} />
        </div>
      ))}
      {overlaps.length > 6 && (
        <button type="button" className="repo-link" style={{ padding: 10 }} onClick={() => setAll(!all)}>{all ? "Show fewer" : `Show all ${overlaps.length}`}</button>
      )}
    </Box>
  );
}

function Table({ rows, wide, sort, onSort, removable, onRemove }: {
  rows: FleetRow[]; wide: boolean; sort: L.FleetSort; onSort: (s: L.FleetSort) => void; removable: string[]; onRemove: (r: FleetRow) => void;
}) {
  const head = (title: string, key: L.FleetSort) => (
    <button type="button" className="repo-sort" aria-pressed={sort === key} onClick={() => onSort(key)}>
      {title}
      {sort === key && <Icon name="arrow.down" size={9} bold label="Sorted descending" />}
    </button>
  );
  return (
    <>
      <div className="repo-thead">
        <span style={{ width: 112, flex: "none" }}>{head("Status", "status")}</span>
        <span className="fill">{head("Worktree", "name")}</span>
        {wide && <span style={{ width: 120, flex: "none" }}>Changes</span>}
        {wide && <span style={{ width: 92, flex: "none" }}>Pull request</span>}
        <span style={{ width: 52, flex: "none", textAlign: "right" }}>{head("Active", "activity")}</span>
        <span style={{ width: 26, flex: "none" }} />
      </div>
      {rows.length === 0 ? (
        <EmptyState icon="tray" title="Nothing here" detail="No worktrees match this view." />
      ) : (
        rows.map((r) => <Row key={r.path} row={r} wide={wide} removable={removable.includes(r.path)} onRemove={() => onRemove(r)} />)
      )}
    </>
  );
}

function Row({ row: e, wide, removable, onRemove }: { row: FleetRow; wide: boolean; removable: boolean; onRemove: () => void }) {
  const running = L.runningIn(useSlice("fleet").running, e.path);
  const now = useNow();
  const items: MenuEntry[] = [
    { title: "Open worktree", onSelect: () => void openRepository(e.path) },
    { title: revealTitle, onSelect: () => void run(api.revealPath(e.path)) },
    "divider",
    { title: "Copy path", onSelect: () => void copy(e.path) },
    ...(e.branch ? [{ title: "Copy branch name", onSelect: () => void copy(e.branch!) }] : []),
    ...(removable ? ["divider" as const, { title: "Remove worktree…", danger: true, onSelect: onRemove }] : []),
  ];
  return (
    <div className="repo-tr action-row" style={{ height: 58, borderRadius: 0, cursor: "default" }}>
      <span style={{ width: 112, flex: "none" }}><StatusPill status={e.status} running={running?.kind} /></span>
      <div className="col fill" style={{ gap: 5 }}>
        <div className="row">
          <button type="button" className="headline truncate" title="Open this worktree" onClick={() => void openRepository(e.path)}>{e.name}</button>
          {e.agent ? <AgentTag kind={e.agent} /> : e.assistedBy && <AgentTag kind={e.assistedBy} assisted />}
          {e.isMain && <Chip tone="accent">main checkout</Chip>}
          {e.isLocked && <Icon name="lock.fill" size={10} className="dim" label="Locked" />}
        </div>
        <div className="row">
          {e.branch ? <span className="branch-ref truncate">{e.branch}</span> : <span className="micro faint">detached</span>}
          {e.lastSubject && <span className="caption dim truncate">{e.lastSubject}</span>}
        </div>
      </div>
      {wide && (
        <div className="col caption nums" style={{ width: 120, flex: "none", gap: 3 }}>
          {e.dirtyFiles.length > 0 && <span className="warn">{e.dirtyFiles.length} uncommitted</span>}
          <span className="row dim">
            {e.ahead > 0 && <span>↑{e.ahead}</span>}
            {e.behind > 0 && <span className="faint">↓{e.behind}</span>}
            {e.unpushed > 0 && e.status !== "merged" && (
              <span className="bad" title={`${e.unpushed} commits exist only here`}><Icon name="icloud.slash" size={12} label={`${e.unpushed} commits exist only here`} /></span>
            )}
          </span>
        </div>
      )}
      {wide && <span style={{ width: 92, flex: "none" }}><PrCell row={e} /></span>}
      <span className="caption dim nums" style={{ width: 52, flex: "none", textAlign: "right" }}>{e.lastActivity ? L.shortAge(e.lastActivity, now) : "—"}</span>
      <Menu align="end" trigger={({ toggle }) => <IconButton icon="ellipsis" help="More actions" onClick={toggle} />} items={items} />
    </div>
  );
}

function PrCell({ row }: { row: FleetRow }) {
  const pr = useSlice("prs").pullRequests.find((p) => p.head === row.branch);
  const slug = useSlice("repo").githubSlug;
  if (pr) {
    return (
      <button type="button" title="Open this pull request" style={{ color: prColor(pr) }} onClick={(event) => openPr(pr.number, { event })}>
        <PrNumber n={pr.number} />
      </button>
    );
  }
  const landed = row.prLanded;
  if (landed === null) return <span className="faint">—</span>;
  return (
    <span className="row" style={{ gap: 4, color: "var(--done)" }} title="Merged">
      <button type="button" className="hover-link mono" disabled={!slug} onClick={() => slug && void api.openUrl(`https://github.com/${slug}/pull/${landed}`)}>{prNumber(landed)}</button>
      <Icon name="checkmark" size={9} bold label="Merged" />
    </span>
  );
}

function RemoveSheet({ targets, onClose }: { targets: FleetRow[]; onClose: () => void }) {
  const title = `Remove ${targets.length} worktree${targets.length === 1 ? "" : "s"}?`;
  return (
    <Sheet label={title} width={520} onClose={onClose}>
      <div className="col" style={{ padding: 16, gap: 14 }}>
        <div className="row" style={{ gap: 10 }}>
          <Icon name="trash" size={17} className="bad" />
          <h2 style={{ fontSize: "calc(15px * var(--ts))" }}>{title}</h2>
        </div>
        <p className="dim">
          Each one's work is already in the base branch through a merged pull request, and nothing in it is uncommitted. Only the worktree folders are deleted. Branches and commits stay in the repository.
        </p>
        <div className="scroll" style={{ maxHeight: 240, background: "var(--background)", border: "1px solid var(--border)", borderRadius: 6 }}>
          {targets.map((e) => (
            <div key={e.path} className="row" style={{ gap: 10, padding: "0 12px", height: 29, borderBottom: "1px solid var(--border-muted)" }}>
              <span className="strong truncate">{e.name}</span>
              <span className="spacer" />
              {e.prLanded !== null ? <span className="caption dim">merged in {prNumber(e.prLanded)}</span> : e.isMerged && <span className="caption dim">in the base branch</span>}
            </div>
          ))}
        </div>
        <div className="row">
          <span className="spacer" />
          <Button onClick={onClose}>Cancel</Button>
          <Button variant="destructive" onClick={() => { onClose(); void run(api.removeWorktrees(targets.map((t) => t.path))); }}>Remove {targets.length}</Button>
        </div>
      </div>
    </Sheet>
  );
}
