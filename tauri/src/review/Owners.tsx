// The pull request table: a list of people beside it (Flat), or every pull request laid out as stacks. `Owners.swift`.

import { Fragment, useState } from "react";
import {
  AgentTag, Avatar, BranchRef, DiffStat, EmptyState, Icon, IconButton, Menu, Pill, PostedIcons, PrIcon, ResizeHandle, Spinner,
  UnderlineTabs, useContextMenu, useElementWidth, useResizable, type MenuEntry,
} from "../components";
import * as api from "../lib/api";
import { lane, money, prNumber } from "../lib/format";
import { useAsync } from "../lib/hooks";
import { jobChoices, startJob } from "../lib/jobs";
import { useSetting } from "../lib/settings";
import { useSlice } from "../lib/store";
import type { PRStack, PullRequest, RunSummary } from "../lib/types";
import { copy, go, openPr, openPrLink, run } from "../lib/ui";
import { FeedbackBadges } from "./FeedbackBadges";
import { conflictCount, prMatches, shortAge, sortPrs, stackPlaces, stackSummary, tableCols, titleMin, type PRSort, type StackPlaces, type TableCols } from "./logic";
import { PrError } from "./PrError";
import { PrShip } from "./PrShip";
import { RunsChip, RunsList, RunsToggle } from "./RunsAccordion";
import { ConfirmSheet, RiskLabel, openOnGitHub, useAgentReady } from "./shared";

export type StackFilter = "All" | "Stacked" | "Conflicting";
type Role = "author" | "reviewer";

export function Owners({ stacksFilter }: { stacksFilter: StackFilter | null }) {
  const prs = useSlice("prs");
  const [ref, width] = useElementWidth<HTMLDivElement>();
  const people = useResizable("ownersWidth", 230, 200, 380, 1);
  const [role, setRole] = useState<Role>("author");
  /** Null is everyone. */
  const [selected, setSelected] = useState<string | null>(null);
  const { data } = useAsync(() => Promise.all([api.ownerGroups("author"), api.ownerGroups("reviewer")]), [prs.pullRequests]);
  const [authors, reviewers] = data ?? [[], []];
  const groups = (role === "author" ? authors : reviewers).map((g) => ({ owner: g.owner, prs: g.stacks.flatMap((s) => s.entries.map((e) => e.pr)) }));
  // Falls back to everyone if the person is gone.
  const current = groups.find((g) => g.owner === selected);

  const showList = width >= 640 && stacksFilter === null;
  const listWidth = Math.min(people.width, width * 0.4);

  return (
    <div ref={ref} className="review-split">
      {prs.error ? (
        <PrError message={prs.error} />
      ) : prs.pullRequests.length === 0 && !prs.loading ? (
        <EmptyState icon="tray" title="No open pull requests" detail="Open PRs on this repository appear here, grouped by person." />
      ) : (
        <>
          {showList && (
            <>
              <div className="review-fill" style={{ flex: "none", width: listWidth }}>
                <div style={{ padding: "4px 8px 0" }}>
                  <UnderlineTabs
                    items={[{ value: "author", title: "Authors", count: authors.length }, { value: "reviewer", title: "Reviewers", count: reviewers.length }]}
                    value={role}
                    onChange={(v) => { setRole(v as Role); setSelected(null); }}
                  />
                </div>
                <div className="scroll fill col" style={{ gap: 2, padding: "5px 0" }}>
                  <PersonRow title="Everyone" count={prs.pullRequests.length} blocked={0} on={!current} pick={() => setSelected(null)} />
                  <div className="hline muted" style={{ margin: "4px 8px", flex: "none" }} />
                  {groups.map((g) => (
                    <PersonRow key={g.owner} login={g.owner} title={g.owner} count={g.prs.length} on={current?.owner === g.owner} pick={() => setSelected(g.owner)}
                      blocked={g.prs.filter((p) => prs.health[p.number] === "blocked").length} />
                  ))}
                </div>
              </div>
              <ResizeHandle {...people.handle} />
            </>
          )}
          <Detail
            owner={stacksFilter === null ? (current?.owner ?? null) : null}
            role={role}
            prs={stacksFilter === null ? (current?.prs ?? prs.pullRequests) : prs.pullRequests}
            groups={groups}
            select={setSelected}
            showPicker={!showList && stacksFilter === null}
            stacksFilter={stacksFilter}
            width={width - (showList ? listWidth + 1 : 0)}
          />
        </>
      )}
    </div>
  );
}

function PersonRow({ login, title, count, blocked, on, pick }: { login?: string; title: string; count: number; blocked: number; on: boolean; pick: () => void }) {
  return (
    <button type="button" className={`review-people-row action-row ${on ? "selected" : ""}`} aria-current={on} onClick={pick}>
      {login ? <Avatar login={login} size={20} /> : <span style={{ width: 20, display: "grid", placeItems: "center" }}><Icon name="person.2.fill" size={11} className="dim" /></span>}
      <span className="truncate" style={{ fontWeight: on ? 600 : 400 }}>{title}</span>
      <span className="spacer" />
      {blocked > 0 && <span className="dot" style={{ color: "var(--danger)" }} role="img" title={`${blocked} blocked`} aria-label={`${blocked} blocked`} />}
      <span className="counter">{count}</span>
    </button>
  );
}

function Detail({ owner, role, prs, groups, select, showPicker, stacksFilter, width }: {
  owner: string | null; role: Role; prs: PullRequest[]; groups: { owner: string; prs: PullRequest[] }[]; select: (owner: string | null) => void;
  showPicker: boolean; stacksFilter: StackFilter | null; width: number;
}) {
  const state = useSlice("prs");
  const slug = useSlice("repo").githubSlug;
  const runs = useSlice("runs").runs;
  const [query, setQuery] = useState("");
  const [sort, setSort] = useState<PRSort>("updated");
  const [ascending, setAscending] = useState(false);
  const [picked, setPicked] = useState<number | null>(null);
  /** The pull requests whose agent runs are showing. */
  const [expanded, setExpanded] = useState<number[]>([]);
  const menu = useContextMenu();

  const places = stackPlaces(state.stacks);
  const stacked = state.stacks.filter((s) => s.entries.length > 1);
  const laneColor = (n: number) => {
    const i = stacked.findIndex((s) => s.entries.some((e) => e.pr.number === n));
    return i < 0 ? null : lane(i);
  };
  // `tableCols` budgets for the title and the row's actions; the margins round the table, the runs toggle and the third action are extra.
  const cols = { ...tableCols(width - 100, owner === null || role === "reviewer"), ...(stacksFilter !== null ? { stack: false } : {}) };

  // The stacks the filter keeps, bottom of each stack first. A search keeps the pull requests that match.
  const tree = stacksFilter === null ? [] : state.stacks.flatMap((stack) => {
    if (stacksFilter === "Stacked" && stack.entries.length < 2) return [];
    if (stacksFilter === "Conflicting" && !stack.entries.some((e) => conflictCount(state.conflicts, e.pr.number) > 0)) return [];
    const entries = stack.entries.filter((e) => prMatches(e.pr, query));
    return entries.length ? [{ stack, entries }] : [];
  });
  const rows = stacksFilter !== null
    ? tree.flatMap((t) => t.entries.map((e) => e.pr))
    : sortPrs(prs.filter((p) => prMatches(p, query)), sort, ascending, state.health, places);

  const typed = (value: string) => {
    setQuery(value);
    // A whole GitHub link pasted here opens that pull request.
    void run(api.parsePrLink(value)).then((link) => {
      if (link?.isUrl) {
        setQuery("");
        void openPrLink(link.number, link.slug);
      }
    });
  };
  const submit = () => void run(api.parsePrLink(query)).then((link) => {
    if (!link) return;
    setQuery("");
    void openPrLink(link.number, link.slug ?? slug);
  });

  const contextMenu = (pr: PullRequest): MenuEntry[] => [
    ...(pr.url ? [{ title: "Open on GitHub", onSelect: () => openOnGitHub(pr.url!) }] : []),
    { title: "Open details", onSelect: () => openPr(pr.number) },
    { submenu: "Run job", items: jobChoices(true).map((c) => ({ title: c.title, icon: c.icon, onSelect: () => { void startJob(c, pr.number); go("jobs"); } })) },
    "divider",
    { title: state.freshVerdicts.includes(pr.number) ? "Rescan with agent" : "Scan with agent", onSelect: () => void run(api.scanWithAgent(pr.number)) },
    "divider",
    { title: "Copy branch name", onSelect: () => void copy(pr.head) },
    { title: "Copy PR number", onSelect: () => void copy(prNumber(pr.number)) },
  ];

  const block = (pr: PullRequest, depth: number, railed: boolean) => {
    const mine = runs.filter((r) => r.prNumber === pr.number);
    const open = expanded.includes(pr.number);
    return (
      <Fragment key={pr.number}>
        <Row pr={pr} cols={cols} places={places} depth={depth} runs={mine} open={open} picked={picked === pr.number}
          lane={railed ? laneColor(pr.number) : null}
          toggle={() => setExpanded((x) => (open ? x.filter((n) => n !== pr.number) : [...x, pr.number]))}
          onOpen={(event) => { setPicked(pr.number); openPr(pr.number, { event }); }}
          onMenu={menu.open(contextMenu(pr))} />
        {open && <RunsList pr={pr} runs={mine} indent={16 + 22 + 12 + 30 + depth * 22} />}
      </Fragment>
    );
  };

  const head = (title: string, key: PRSort) =>
    stacksFilter !== null ? title : (
      <button type="button" className="row" style={{ gap: 3, color: sort === key ? "var(--foreground)" : undefined, fontWeight: "inherit" }}
        onClick={() => { if (sort === key) setAscending(!ascending); else { setSort(key); setAscending(key === "title" || key === "author"); } }}>
        {title}
        {sort === key && <Icon name={ascending ? "arrow.up" : "arrow.down"} size={8} bold label={ascending ? "Sorted ascending" : "Sorted descending"} />}
      </button>
    );

  const health = (h: string) => prs.filter((p) => state.health[p.number] === h).length;
  const pill = (h: string, color: string) => health(h) > 0 && <Pill color={color}>{health(h)} {h}</Pill>;

  return (
    <div className="review-fill" style={{ minWidth: 0 }}>
      <div className="row" style={{ gap: 10, padding: "11px 16px", flex: "none" }}>
        {owner && <Avatar login={owner} size={28} />}
        <h1 className="title truncate">{stacksFilter !== null ? "Stacks" : (owner ?? "Everyone")}</h1>
        {showPicker && (
          <Menu
            items={[{ title: "Everyone", onSelect: () => select(null) }, "divider", ...groups.map((g) => ({ title: `${g.owner} (${g.prs.length})`, onSelect: () => select(g.owner) }))]}
            trigger={({ toggle }) => <IconButton icon="person.2" help="Choose owner" onClick={toggle} />}
          />
        )}
        <span className="spacer" />
        <ScanMenu rows={rows} />
        <label className="review-search" style={{ height: 27 }}>
          <Icon name="magnifyingglass" size={12} className="faint" />
          <input style={{ width: 200 }} placeholder="Filter, or paste a PR link" aria-label="Filter, or paste a PR link" value={query}
            onChange={(e) => typed(e.target.value)} onKeyDown={(e) => e.key === "Enter" && submit()} />
          {query && <IconButton icon="xmark.circle.fill" help="Clear filter" size={12} onClick={() => setQuery("")} />}
        </label>
      </div>
      <div className="review-fill" style={{ padding: "0 16px 16px" }}>
        <div className="review-table" style={{ background: "var(--background)" }}>
          <div className="row review-line" style={{ height: 40, flex: "none", padding: "0 16px", gap: 10, background: "var(--card)" }}>
            <PrIcon color="var(--success)" size={16} />
            <span className="strong">{prs.length} Open</span>
            <span className="spacer" />
            {pill("blocked", "var(--danger)")}
            {pill("waiting", "var(--warning)")}
            {pill("ready", "var(--success)")}
            {pill("draft", "var(--muted)")}
          </div>
          <div className="review-columns caption">
            <div className="fill" style={{ paddingLeft: 30 + 22 + 12, minWidth: titleMin - 30 }}>{head("Title", "title")}</div>
            {cols.review && <div style={{ width: 128, flex: "none" }}>{head("Review", "review")}</div>}
            {cols.checks && <div style={{ width: 48, flex: "none", textAlign: "center" }}>Checks</div>}
            {cols.risk && <div style={{ width: 68, flex: "none" }}>Risk</div>}
            {cols.changes && <div className="row" style={{ width: cols.compact ? 92 : 150, flex: "none", justifyContent: "flex-end" }}>{head("Changes", "size")}</div>}
            {cols.updated && <div className="row" style={{ width: 84, flex: "none", justifyContent: "flex-end" }}>{head("Updated", "updated")}</div>}
            {cols.stack && <div style={{ width: 56, flex: "none" }}>{head("Stack", "stack")}</div>}
            {cols.author && <div style={{ width: 140, flex: "none" }}>{head("Author", "author")}</div>}
            <div style={{ width: 90, flex: "none" }} />
          </div>
          {rows.length === 0 ? (
            <EmptyState icon="tray" title={query === "" ? "No pull requests" : "No matches"}
              detail={query !== "" ? "Try a different search." : stacksFilter === null ? "Nothing open for this person." : "No stack matches this filter."} />
          ) : (
            <div className="scroll fill">
              {stacksFilter === null
                ? rows.map((pr) => block(pr, 0, false))
                : tree.map(({ stack, entries }) => (
                    <Fragment key={stack.entries[0]!.pr.number}>
                      {stack.entries.length > 1 && <StackHeader stack={stack} color={laneColor(stack.entries[0]!.pr.number)} />}
                      {entries.map((e) => block(e.pr, e.depth, true))}
                    </Fragment>
                  ))}
            </div>
          )}
        </div>
      </div>
      {menu.element}
    </div>
  );
}

/** Asks the agent to read every pull request in the current view that it hasn't read yet. It costs money, so it asks first. */
function ScanMenu({ rows }: { rows: PullRequest[] }) {
  const prs = useSlice("prs");
  const settings = useSlice("settings");
  const [budget] = useSetting("agentScanBudget", 0.75);
  const [asking, setAsking] = useState(false);
  const todo = rows.filter((p) => !prs.freshVerdicts.includes(p.number));
  const busy = prs.agentScanning.length > 0;
  const s = todo.length === 1 ? "" : "s";
  return (
    <>
      <Menu
        align="end"
        items={[
          { title: `Scan ${todo.length} unscanned PR${s} in this view…`, disabled: todo.length === 0 || busy, onSelect: () => setAsking(true) },
          "divider",
          { title: "Agent settings", onSelect: () => go("settings") },
        ]}
        trigger={({ toggle }) => (
          <button type="button" className="row nowrap" style={{ gap: 6 }} onClick={toggle}>
            {busy ? <><Spinner />Scanning {prs.agentScanning.length}…</> : <><Icon name="sparkle" size={12} />Risk scan</>}
            <Icon name="chevron.down" size={9} className="faint" />
          </button>
        )}
      />
      {asking && (
        <ConfirmSheet
          title={`Scan ${todo.length} pull request${s} with an agent?`}
          message={`Each scan sends the diff to ${settings.scanKind === "API endpoint" ? settings.scanModel : "your Claude account"} with secrets removed, and costs up to ${money(budget)}. At most ${money(todo.length * budget)} in all.`}
          confirm={`Scan ${todo.length}`}
          onClose={() => setAsking(false)}
          onConfirm={() => void run(api.scanPrs(todo.map((p) => p.number)))}
        />
      )}
    </>
  );
}

/** A line above a stack of two or more: how big it is and where it stands. */
function StackHeader({ stack, color }: { stack: PRStack; color: string | null }) {
  const prs = useSlice("prs");
  return (
    <div className="review-group mono nums" style={{ height: 31 }}>
      <span style={{ width: 9, height: 9, borderRadius: 2, flex: "none", background: color ?? "var(--muted)" }} />
      <span className="strong nowrap">Stack of {stack.entries.length}</span>
      <span className="caption dim truncate">{stackSummary(stack, prs.health, prs.conflicts)}</span>
      <span className="spacer" />
      <span className="good">+{stack.entries.reduce((n, e) => n + e.pr.additions, 0)}</span>
      <span className="bad">−{stack.entries.reduce((n, e) => n + e.pr.deletions, 0)}</span>
    </div>
  );
}

function ReviewCell({ pr }: { pr: PullRequest }) {
  if (pr.isDraft) return <Pill color="var(--muted)">Draft</Pill>;
  if (pr.review === "approved") return <Pill color="var(--success)" icon="checkmark">Approved</Pill>;
  if (pr.review === "changesRequested") return <Pill color="var(--danger)" icon="plusminus">Changes requested</Pill>;
  if (pr.review === "required") return <Pill color="var(--warning)" icon="circle.dashed">Review required</Pill>;
  return <span className="faint">—</span>;
}

function ChecksCell({ pr }: { pr: PullRequest }) {
  const look =
    pr.checks === "passing" ? { icon: "checkmark", className: "good", text: "All checks passed", size: 12 }
    : pr.checks === "failing" ? { icon: "xmark", className: "bad", text: "Some checks failed", size: 12 }
    : pr.checks === "pending" ? { icon: "circle.fill", className: "warn", text: "Checks are running", size: 8 }
    : null;
  if (!look) return <span className="faint">—</span>;
  return <span title={look.text}><Icon name={look.icon} size={look.size} bold className={look.className} label={look.text} /></span>;
}

function Row({ pr, cols, places, depth, runs, open, picked, lane: rail, toggle, onOpen, onMenu }: {
  pr: PullRequest; cols: TableCols; places: StackPlaces; depth: number; runs: RunSummary[]; open: boolean; picked: boolean; lane: string | null;
  toggle: () => void; onOpen: (event: { metaKey: boolean; ctrlKey: boolean }) => void; onMenu: (event: React.MouseEvent) => void;
}) {
  const state = useSlice("prs");
  const risk = <RiskLabel risk={state.risks[pr.number]} scanning={state.riskScanning} />;
  const lines = (
    <span className="row caption nums" style={{ gap: 4 }}>
      <span className="good">+{pr.additions}</span>
      <span className="bad">−{pr.deletions}</span>
    </span>
  );
  const place = places.get(pr.number);
  return (
    <div className={`review-row ${picked ? "selected" : ""}`} role="button" tabIndex={0} style={{ minHeight: 50, padding: "6px 16px" }}
      onClick={onOpen} onKeyDown={(e) => e.key === "Enter" && e.target === e.currentTarget && openPr(pr.number)}
      onContextMenu={onMenu}>
      {rail && <span className="review-lane" style={{ background: rail }} />}
      <RunsToggle count={runs.length} open={open} toggle={toggle} />
      <div className="row fill" style={{ alignItems: "flex-start", gap: 12, minWidth: titleMin - 30 }}>
        {depth > 0 && (
          // The elbow that joins an indented pull request to the one it sits on.
          <svg width={16} height={24} aria-hidden style={{ flex: "none", overflow: "visible", marginLeft: (depth - 1) * 22 + 2, marginRight: -4 }}>
            <path d="M2 -6 V14 Q2 20 8 20 H16" fill="none" stroke={rail ?? "var(--faint)"} strokeOpacity={0.8} strokeWidth={1.5} strokeLinecap="round" />
          </svg>
        )}
        <span style={{ width: 18, flex: "none", marginTop: 2 }} title={pr.isDraft ? "Draft pull request" : "Open pull request"}>
          <PrIcon color={pr.isDraft ? "var(--faint)" : "var(--success)"} size={16} />
        </span>
        <div className="col" style={{ gap: 5, minWidth: 0 }}>
          <span className="headline review-clamp" style={{ WebkitLineClamp: 2 }}>{pr.title}</span>
          <div className="row wrap">
            <span className="mono dim">{prNumber(pr.number)}</span>
            {runs.length > 0 && <RunsChip count={runs.length} open={open} toggle={toggle} />}
            <BranchRef name={pr.head} />
            {state.agents[pr.number] && <AgentTag kind={state.agents[pr.number]!} />}
            <PostedIcons pr={pr.number} />
            <FeedbackBadges pr={pr} />
            {!cols.updated && pr.updatedAt && <span className="caption faint">{shortAge(pr.updatedAt)}</span>}
          </div>
          <PrShip pr={pr} />
          {/* What a dropped column would have said. */}
          {!(cols.review && cols.risk && cols.changes) ? (
            <div className="row wrap" style={{ gap: 10 }}>
              {!cols.review && <ReviewCell pr={pr} />}
              {!cols.risk && risk}
              {!cols.changes && lines}
              {!cols.checks && <ChecksCell pr={pr} />}
            </div>
          ) : !cols.checks && <ChecksCell pr={pr} />}
        </div>
      </div>
      {cols.review && <div style={{ width: 128, flex: "none" }}><ReviewCell pr={pr} /></div>}
      {cols.checks && <div style={{ width: 48, flex: "none", textAlign: "center" }}><ChecksCell pr={pr} /></div>}
      {cols.risk && <div style={{ width: 68, flex: "none" }}>{risk}</div>}
      {cols.changes && (
        <div className="row" style={{ width: cols.compact ? 92 : 150, flex: "none", justifyContent: "flex-end" }}>
          {lines}
          {!cols.compact && <DiffStat add={pr.additions} del={pr.deletions} />}
        </div>
      )}
      {cols.updated && <div className="caption dim nums" style={{ width: 84, flex: "none", textAlign: "right" }}>{pr.updatedAt ? shortAge(pr.updatedAt) : "—"}</div>}
      {cols.stack && <div style={{ width: 56, flex: "none" }}>{place ? <Pill color="var(--accent)">{place.pos} of {place.size}</Pill> : <span className="faint">—</span>}</div>}
      {cols.author && (
        <div className="row" style={{ width: 140, flex: "none", gap: 6 }}>
          <Avatar login={pr.author} size={20} />
          <span className="dim truncate">{pr.author}</span>
        </div>
      )}
      <Actions pr={pr} />
    </div>
  );
}

/** Two quick actions per row: have the agent read the pull request, and open it. Then the ways to ship it. */
function Actions({ pr }: { pr: PullRequest }) {
  const prs = useSlice("prs");
  const ready = useAgentReady();
  const scanning = prs.agentScanning.includes(pr.number);
  const scanned = prs.freshVerdicts.includes(pr.number);
  const help = scanning ? "An agent is reading this PR" : scanned ? "Scanned. Open the result" : "Request a risk scan from an agent";
  return (
    <div className="row" style={{ width: 90, flex: "none", justifyContent: "flex-end", gap: 4 }} onClick={(e) => e.stopPropagation()}>
      {scanning ? (
        <span title={help} style={{ width: 26, display: "grid", placeItems: "center" }}><Spinner label={help} /></span>
      ) : (
        <IconButton icon={scanned ? "sparkles" : "sparkle"} help={help} className={scanned ? "info" : undefined}
          onClick={(e) => {
            if (scanned) return openPr(pr.number, { event: e });
            void run(api.scanWithAgent(pr.number));
            // The page explains what is missing.
            if (!ready) openPr(pr.number, { event: e });
          }} />
      )}
      <IconButton icon="eye" help="Preview this pull request" onClick={(e) => openPr(pr.number, { event: e })} />
      <PrShip pr={pr} style="menu" />
    </div>
  );
}
