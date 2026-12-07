// The commit graph, with the chosen commit (or its pull request) beside it. `HistoryView.swift`, `HistoryPRPane.swift`.

import { memo, useEffect, useRef, useState } from "react";
import { Avatar, EmptyState, Icon, Menu, Pill, ResizeHandle, SegmentedTabs, useContextMenu, useElementWidth, useResizable, type MenuEntry } from "../components";
import * as api from "../lib/api";
import { lane, plural, prNumber, tint } from "../lib/format";
import { useAsync, useEscape, useNow } from "../lib/hooks";
import { useSetting } from "../lib/settings";
import { useSlice } from "../lib/store";
import type { Commit, FileDiff, GraphRow } from "../lib/types";
import { copy, go, pullRequest, run, setUi, useUi } from "../lib/ui";
import { PrPage } from "../review";
import { CommitDetail } from "./CommitDetail";
import { CommitSheetHost } from "./CommitSheets";
import { ConfirmSheet, useListKeys } from "./hooks";
import { columns, graph, laneX, refChips, shortAge, type Columns } from "./logic";
import "./repo.css";

type Confirm = { kind: "revert" | "cherryPick"; commit: Commit };

function select(hash: string | null) {
  setUi({ selectedCommit: hash });
}

export function History() {
  const history = useSlice("history");
  const repo = useSlice("repo");
  const selected = useUi((s) => s.selectedCommit);
  const sheet = useUi((s) => s.commitSheet);
  const [confirm, setConfirm] = useState<Confirm | null>(null);
  const [ref, total] = useElementWidth<HTMLDivElement>();
  const detail = useResizable("detailWidth", 480, 320, Math.min(1000, Math.max(320, total * 0.68)), -1);
  const menu = useContextMenu();
  const list = useRef<HTMLDivElement>(null);
  const now = useNow();
  const rows = history.rows;

  // Wide: always show the detail pane. Narrow: only once a commit is selected.
  const showDetail = total >= 1000 || selected !== null;
  const cols = columns(total - (showDetail ? detail.width + 1 : 0));
  const lanes = Math.max(1, Math.min(rows.reduce((m, r) => Math.max(m, r.laneCount), 1), graph.maxLanes));
  const graphWidth = Math.max(44, lanes * graph.laneWidth + 12);

  const move = (delta: number) => {
    if (rows.length === 0) return;
    const at = rows.findIndex((r) => r.commit.hash === selected);
    const next = at < 0 ? (delta > 0 ? 0 : rows.length - 1) : Math.min(Math.max(at + delta, 0), rows.length - 1);
    select(rows[next]!.commit.hash);
  };
  useListKeys((key) => {
    const steps: Record<string, number> = { ArrowDown: 1, j: 1, ArrowUp: -1, k: -1, PageDown: 15, PageUp: -15, Home: -rows.length, End: rows.length };
    const step = steps[key];
    if (step === undefined) return false;
    if (key === "Home") rows[0] && select(rows[0].commit.hash);
    else if (key === "End") rows.length && select(rows.at(-1)!.commit.hash);
    else move(step);
    return true;
  });
  useEscape(() => select(null), selected !== null);

  useEffect(() => {
    list.current?.querySelector(`[data-hash="${selected}"]`)?.scrollIntoView({ block: "nearest" });
  }, [selected]);

  const commitMenu = (c: Commit): MenuEntry[] => {
    const isHead = c.hash === history.headSha;
    const onBranch = history.headAncestors.includes(c.hash);
    const tags = c.refs.filter((r) => r.kind === "tag").map((r) => r.name);
    const url = repo.githubSlug ? `https://github.com/${repo.githubSlug}/commit/${c.hash}` : null;
    const open = (kind: "amend" | "reset" | "branch" | "tag") => () => setUi({ commitSheet: { kind, sha: c.hash } });
    return [
      { title: "Amend Commit…", disabled: !isHead, onSelect: open("amend") },
      { title: "Reset to Commit…", disabled: isHead || !onBranch, onSelect: open("reset") },
      { title: "Checkout Commit", disabled: isHead, onSelect: () => void run(api.git({ op: "checkoutCommit", sha: c.hash })) },
      "divider",
      { title: "Revert Changes in Commit", onSelect: () => setConfirm({ kind: "revert", commit: c }) },
      "divider",
      { title: "Create Branch from Commit…", onSelect: open("branch") },
      { title: "Create Tag…", onSelect: open("tag") },
      { title: "Cherry-pick Commit…", disabled: onBranch, onSelect: () => setConfirm({ kind: "cherryPick", commit: c }) },
      "divider",
      { title: "Copy SHA", onSelect: () => void copy(c.hash) },
      tags.length > 1
        ? { submenu: "Copy Tag", items: tags.map((t) => ({ title: t, onSelect: () => void copy(t) })) }
        : { title: "Copy Tag", disabled: tags.length === 0, onSelect: () => void copy(tags[0]!) },
      { title: "View on GitHub", disabled: !url, onSelect: () => url && void api.openUrl(url) },
    ];
  };

  const branch = repo.currentBranch ?? "this branch";
  return (
    <div ref={ref} className="repo-fill repo-split">
      <div className="col repo-fill" style={{ gap: 0, flex: "1 1 0" }}>
        <ScopeBar />
        <div className="repo-graph-head">
          <span style={{ width: cols.gutter, textAlign: "right", paddingRight: 10, flex: "none" }}>Branch</span>
          <div className="repo-graph-cells">
            <span style={{ width: graphWidth, flex: "none" }}>Graph</span>
            <span className="fill">Message</span>
            {cols.author !== null && <span style={{ width: cols.author, flex: "none" }}>Author</span>}
            {cols.sha && <span style={{ width: 58, flex: "none" }}>SHA</span>}
            <span style={{ width: 34, flex: "none", textAlign: "right" }}>When</span>
          </div>
        </div>
        <div ref={list} className="scroll fill">
          {repo.changes.length > 0 && <WipRow count={repo.changes.length} laneIndex={rows[0]?.lane ?? 0} graphWidth={graphWidth} cols={cols} />}
          {rows.map((row) => (
            <CommitRow
              key={row.commit.hash}
              row={row}
              graphWidth={graphWidth}
              cols={cols}
              selected={selected === row.commit.hash}
              age={shortAge(row.commit.date, now)}
              onContextMenu={(e) => menu.open(commitMenu(row.commit))(e)}
            />
          ))}
        </div>
      </div>
      {showDetail && total > 0 && (
        <>
          <ResizeHandle {...detail.handle} />
          <div className="repo-fill col" style={{ width: detail.width, flex: "none", gap: 0, background: "var(--card)", borderLeft: "1px solid var(--border)" }}>
            <HistoryDetail key={selected ?? ""} row={rows.find((r) => r.commit.hash === selected) ?? null} />
          </div>
        </>
      )}
      {menu.element}
      {sheet && <CommitSheetHost sheet={sheet} />}
      {confirm && (
        <ConfirmSheet
          title={confirm.kind === "revert" ? "Revert this commit?" : "Cherry-pick this commit?"}
          message={
            confirm.kind === "revert"
              ? `Adds a new commit on ${branch} that undoes “${confirm.commit.subject}”. Nothing is rewritten.`
              : `Adds a copy of “${confirm.commit.subject}” to ${branch} as a new commit.`
          }
          action={confirm.kind === "revert" ? "Revert" : "Cherry-pick"}
          onClose={() => setConfirm(null)}
          onConfirm={() => void run(api.git({ op: confirm.kind, sha: confirm.commit.hash }))}
        />
      )}
    </div>
  );
}

/** What the list shows: every branch, the one you are on, or any other. */
function ScopeBar() {
  const { rows, scope } = useSlice("history");
  const repo = useSlice("repo");
  const locals = repo.branches.filter((b) => !b.isRemote).map((b) => b.name).sort();
  const label = scope === "" ? "All branches" : scope === "@current" ? (repo.currentBranch ?? "Current branch") : scope;
  const choose = (value: string, title: string): MenuEntry => ({ title, checked: scope === value, onSelect: () => void run(api.setHistoryScope(value)) });
  return (
    <div className="row repo-scope-bar">
      <Menu
        trigger={({ toggle }) => (
          <button type="button" className="row nowrap" style={{ gap: 6, minWidth: 0 }} onClick={toggle}>
            <Icon name="arrow.triangle.branch" size={11} />
            <span className="faint">Show</span>
            <span className="truncate" style={{ fontWeight: 500 }}>{label}</span>
            <Icon name="chevron.down" size={10} className="faint" />
          </button>
        )}
        items={[
          choose("", "All branches"),
          choose("@current", `Current branch${repo.currentBranch ? ` (${repo.currentBranch})` : ""}`),
          "divider",
          { submenu: "Another branch", items: locals.slice(0, 60).map((b) => choose(b, b)) },
        ]}
      />
      <span className="spacer" />
      <span className="caption faint nums">{rows.length} commits</span>
    </div>
  );
}

function WipRow({ count, laneIndex, graphWidth, cols }: { count: number; laneIndex: number; graphWidth: number; cols: Columns }) {
  return (
    <div className="repo-commit-row" onClick={() => go("changes")}>
      <span style={{ width: cols.gutter, flex: "none" }} />
      <div className="repo-graph-cells" style={{ background: `linear-gradient(to right, ${tint("var(--warning)", 12)}, transparent)` }}>
        <svg width={graphWidth} height={graph.rowHeight} style={{ flex: "none" }} aria-hidden>
          <circle cx={laneX(laneIndex)} cy={graph.rowHeight / 2} r={8} fill="none" stroke="var(--warning)" strokeWidth={1.6} strokeDasharray="3 2.5" />
        </svg>
        <span className="dim" style={{ fontStyle: "italic" }}>Working changes</span>
        <Pill color="var(--warning)">{plural(count, "file")}</Pill>
      </div>
    </div>
  );
}

const CommitRow = memo(function CommitRow({ row, graphWidth, cols, selected, age, onContextMenu }: {
  row: GraphRow; graphWidth: number; cols: Columns; selected: boolean; age: string; onContextMenu: (e: React.MouseEvent) => void;
}) {
  const c = row.commit;
  const color = lane(row.lane);
  return (
    <div className="repo-commit-row" data-hash={c.hash} aria-selected={selected} onClick={() => select(c.hash)} onContextMenu={onContextMenu}>
      <RefGutter row={row} color={color} cols={cols} />
      <div className="repo-graph-cells" style={{ background: `linear-gradient(to right, ${tint(color, selected ? 34 : 13)}, ${tint(color, selected ? 10 : 0)})` }}>
        <GraphCell row={row} width={graphWidth} />
        <span className="fill truncate">{c.subject}</span>
        {cols.author !== null && <span className="truncate dim" style={{ width: cols.author, flex: "none" }}>{c.author}</span>}
        {cols.sha && <span className="mono faint" style={{ width: 58, flex: "none" }}>{c.hash.slice(0, 7)}</span>}
        <span className="micro faint nums" style={{ width: 34, flex: "none", textAlign: "right" }}>{age}</span>
      </div>
    </div>
  );
});

/** The first label of a commit, how many more there are, and a stub that wires into the graph. */
function RefGutter({ row, color, cols }: { row: GraphRow; color: string; cols: Columns }) {
  const all = refChips(row.commit.refs);
  const c = all[0];
  return (
    <div className="row" style={{ width: cols.gutter, flex: "none", justifyContent: "flex-end", gap: 4 }}>
      {c && (
        <>
          {all.length > 1 && <span className="micro dim" title={all.slice(1).map((x) => x.name).join("\n")}>+{all.length - 1}</span>}
          <span
            className="repo-ref-chip"
            title={c.name}
            style={{ maxWidth: cols.chipMax, fontWeight: c.current ? 700 : 500, background: c.current ? color : tint(color, 18), color: c.current ? "var(--background)" : color }}
          >
            <Icon name={c.kind === "tag" ? "tag.fill" : c.current ? "checkmark" : "arrow.triangle.branch"} size={9} bold />
            <span className="truncate">{c.name}</span>
            {c.kind === "local" && c.remote && <Icon name="cloud.fill" size={9} label="Also on the remote" />}
          </span>
          <span style={{ width: 12, height: 2, flex: "none", background: color }} />
        </>
      )}
    </div>
  );
}

/** Lane lines with an avatar node on top. */
function GraphCell({ row, width }: { row: GraphRow; width: number }) {
  const h = graph.rowHeight;
  const mid = h / 2;
  const nx = laneX(row.lane);
  const merge = row.commit.parents.length > 1;
  const path = (l: number, d: string, key: string) => <path key={key} d={d} stroke={lane(l)} strokeOpacity={0.9} strokeWidth={2} strokeLinecap="round" fill="none" />;
  const role = row.commit.attribution.role;
  return (
    <span style={{ position: "relative", width, height: h, flex: "none" }}>
      <svg width={width} height={h} style={{ display: "block", overflow: "visible" }} aria-hidden>
        {row.passing.map((l) => path(l, `M${laneX(l)} 0V${h}`, `p${l}`))}
        {row.incoming.map((l) => path(l, l === row.lane ? `M${nx} 0V${mid}` : `M${laneX(l)} 0C${laneX(l)} ${mid * 0.7} ${nx} ${mid * 0.3} ${nx} ${mid}`, `i${l}`))}
        {row.outgoing.map((l) => path(l, l === row.lane ? `M${nx} ${mid}V${h}` : `M${nx} ${mid}C${nx} ${mid * 1.7} ${laneX(l)} ${mid * 1.3} ${laneX(l)} ${h}`, `o${l}`))}
        {row.commit.refs.length > 0 && path(row.lane, `M0 ${mid}H${nx}`, "ref")}
        {merge && <circle cx={nx} cy={mid} r={5} fill="var(--background)" stroke={lane(row.lane)} strokeWidth={2.2} />}
      </svg>
      {!merge && (
        <span style={{ position: "absolute", left: nx - 11, top: mid - 11, display: "flex" }}>
          <Avatar login={row.commit.author} email={row.commit.email} size={22} ring={lane(row.lane)} />
          {role !== "human" && (
            <span className="repo-attribution" style={{ background: role === "bot" ? "var(--faint)" : "var(--done)" }}>
              <Icon name={role === "bot" ? "gearshape.fill" : "sparkles"} size={8} bold label={role === "bot" ? "Bot" : "Made with an agent"} />
            </span>
          )}
        </span>
      )}
    </span>
  );
}

/** A commit that belongs to an open pull request shows that pull request, fitted to the pane. The commit's own changes are one
 *  click away, and a commit with no pull request shows them directly. */
function HistoryDetail({ row }: { row: GraphRow | null }) {
  const commit = row?.commit ?? null;
  const dataVersion = useSlice("repo").dataVersion;
  const prs = useSlice("prs");
  const sessions = useSlice("sessions");
  const [showPr, setShowPr] = useSetting("historyShowsPR", true);
  const [files, setFiles] = useState<{ hash: string; list: FileDiff[] }>();
  const hash = commit?.hash;

  useEffect(() => {
    if (!sessions.loaded && !sessions.loading) void run(api.loadSessions());
  }, []);
  useEffect(() => {
    if (!hash) return;
    let alive = true;
    // Wait a moment so holding an arrow key doesn't spawn a `git show` per row.
    const timer = setTimeout(() => void run(api.selectCommit(hash)).then((list) => alive && list && setFiles({ hash, list })), 90);
    return () => {
      alive = false;
      clearTimeout(timer);
    };
  }, [hash, dataVersion]);
  const number = useAsync(async () => (hash ? api.prForCommit(hash) : null), [hash, dataVersion, prs.pullRequests]).data;
  const pr = typeof number === "number" ? pullRequest(number) : undefined;
  const detail = <CommitDetail commit={commit} files={files && files.hash === hash ? files.list : undefined} />;

  if (!commit || !pr) return detail;
  return (
    <>
      <div className="row" style={{ padding: "0 12px", height: 38, flex: "none", borderBottom: "1px solid var(--border)", background: "var(--background)" }}>
        <SegmentedTabs
          items={[{ value: "pr", title: `Pull request ${prNumber(pr.number)}` }, { value: "commit", title: `Commit ${commit.hash.slice(0, 7)}` }]}
          value={showPr ? "pr" : "commit"}
          onChange={(v) => setShowPr(v === "pr")}
        />
      </div>
      <div className="repo-fill col" style={{ gap: 0, background: "var(--background)" }}>
        {showPr ? <PrPage key={pr.number} number={pr.number} viewId="history" embedded /> : detail}
      </div>
    </>
  );
}
