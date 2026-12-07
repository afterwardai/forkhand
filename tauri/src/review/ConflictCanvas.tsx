// The pull requests that may conflict, as dots joined by lines, with a side panel that runs the real merge for a pair.
// `ConflictCanvas.swift`.

import { useEffect, useMemo, useRef, useState, type PointerEvent as ReactPointerEvent } from "react";
import { BranchRef, Button, Icon } from "../components";
import * as api from "../lib/api";
import { prNumber } from "../lib/format";
import { useAsync } from "../lib/hooks";
import { useSlice } from "../lib/store";
import type { PRConflict, PullRequest, RiskTier } from "../lib/types";
import { openPr, run } from "../lib/ui";
import { conflictGraph, conflictId, liveConflicts, mostEntangled, otherOf, realFiles, tierColor, tierTitle } from "./logic";
import { PrLink, RiskLabel } from "./shared";

const severityColor: Record<RiskTier, string> = { low: "var(--muted)", medium: "var(--warning)", high: "var(--danger)" };
const clamp = (zoom: number) => Math.min(4, Math.max(0.3, zoom));

export function ConflictView({ minimum, showStacks }: { minimum: RiskTier; showStacks: boolean }) {
  const [selected, setSelected] = useState<number | null>(null);
  return (
    <div className="review-split">
      <Canvas minimum={minimum} showStacks={showStacks} selected={selected} onSelect={setSelected} />
      <div className="vline" />
      <Inspector selected={selected} onSelect={setSelected} />
    </div>
  );
}

function Canvas({ minimum, showStacks, selected, onSelect }: { minimum: RiskTier; showStacks: boolean; selected: number | null; onSelect: (n: number | null) => void }) {
  const prs = useSlice("prs");
  const box = useRef<HTMLDivElement>(null);
  const drag = useRef<{ x: number; y: number; panX: number; panY: number; moved: boolean } | null>(null);
  const [size, setSize] = useState({ width: 0, height: 0 });
  const [zoom, setZoom] = useState(1);
  const [pan, setPan] = useState({ x: 0, y: 0 });
  const [hover, setHover] = useState<number | null>(null);

  const graph = useMemo(
    () => conflictGraph(prs.pullRequests, prs.stacks, prs.conflicts, minimum, showStacks),
    [prs.pullRequests, prs.stacks, prs.conflicts, minimum, showStacks],
  );
  // The layout only depends on what is joined to what, so a refresh that changes neither keeps the dots where they are.
  const shape = JSON.stringify([graph.nodes, graph.edges]);
  const { data: positions } = useAsync(() => api.conflictLayout(graph.nodes, graph.edges), [shape]);

  useEffect(() => {
    const el = box.current;
    if (!el) return;
    const watch = new ResizeObserver(([entry]) => setSize({ width: entry!.contentRect.width, height: entry!.contentRect.height }));
    watch.observe(el);
    // Added by hand: React's wheel listener is passive, so it can't stop the page from scrolling.
    const wheel = (e: WheelEvent) => {
      e.preventDefault();
      if (e.metaKey || e.ctrlKey) setZoom((z) => clamp(z * (1 - e.deltaY * 0.01)));
      else setPan((p) => ({ x: p.x - e.deltaX, y: p.y - e.deltaY }));
    };
    el.addEventListener("wheel", wheel, { passive: false });
    return () => {
      watch.disconnect();
      el.removeEventListener("wheel", wheel);
    };
  }, []);

  const at = (n: number) => {
    const v = positions?.[n];
    if (!v) return null;
    const side = Math.min(size.width, size.height) * 0.78 * zoom;
    return { x: size.width / 2 + pan.x + (v.x - 0.5) * side * (size.width > size.height ? 1.15 : 1), y: size.height / 2 + pan.y + (v.y - 0.5) * side };
  };
  const byNumber = new Map(prs.pullRequests.map((p) => [p.number, p]));
  const radius = (n: number) => {
    const pr = byNumber.get(n);
    return pr ? 6 + Math.min(9, Math.log2(pr.additions + pr.deletions + 1) * 0.9) : 8;
  };
  const focus = selected ?? hover;
  const near = new Set(graph.edges.filter((e) => e.a === focus || e.b === focus).flatMap((e) => [e.a, e.b]));
  const severity = new Map(prs.conflicts.map((c) => [conflictId(c.a, c.b), c.severity]));
  const tipFor = hover ?? selected;
  const tip = tipFor === null ? null : at(tipFor);

  const down = (e: ReactPointerEvent) => {
    drag.current = { x: e.clientX, y: e.clientY, panX: pan.x, panY: pan.y, moved: false };
  };
  const move = (e: ReactPointerEvent) => {
    const d = drag.current;
    if (!d) return;
    const dx = e.clientX - d.x;
    const dy = e.clientY - d.y;
    if (!d.moved && Math.hypot(dx, dy) < 3) return;
    if (!d.moved) e.currentTarget.setPointerCapture(e.pointerId);
    d.moved = true;
    setPan({ x: d.panX + dx, y: d.panY + dy });
  };
  const up = (e: ReactPointerEvent) => {
    const d = drag.current;
    drag.current = null;
    if (!d || d.moved) return;
    const node = (e.target as Element).closest("[data-node]");
    onSelect(node ? Number(node.getAttribute("data-node")) : null);
  };

  return (
    <div ref={box} className="review-canvas">
      <svg onPointerDown={down} onPointerMove={move} onPointerUp={up} role="img" aria-label="Which open pull requests change the same files">
        {graph.edges.map((e) => {
          const a = at(e.a);
          const b = at(e.b);
          if (!a || !b) return null;
          const incident = focus === null || e.a === focus || e.b === focus;
          return e.kind === "stack" ? (
            <line key={`s${e.a}-${e.b}`} x1={a.x} y1={a.y} x2={b.x} y2={b.y} stroke="var(--faint)" strokeOpacity={incident ? 0.7 : 0.18} strokeWidth={1.2} strokeDasharray="3 4" />
          ) : (
            <line key={`c${e.a}-${e.b}`} x1={a.x} y1={a.y} x2={b.x} y2={b.y} stroke={severityColor[severity.get(conflictId(e.a, e.b)) ?? "low"]}
              strokeOpacity={incident ? 0.85 : 0.12} strokeWidth={1 + 3.2 * e.strength} strokeLinecap="round" />
          );
        })}
        {graph.nodes.map((n) => {
          const c = at(n);
          if (!c) return null;
          const r = radius(n);
          const on = n === focus;
          const dim = focus !== null && !on && !near.has(n);
          const tier = prs.risks[n]?.tier;
          return (
            <g key={n} data-node={n} onPointerEnter={() => setHover(n)} onPointerLeave={() => setHover(null)} style={{ cursor: "pointer" }}
              tabIndex={0} role="button" aria-label={`Pull request ${n}`} onKeyDown={(e) => e.key === "Enter" && onSelect(n)}>
              <circle cx={c.x} cy={c.y} r={r} fill="var(--card)" fillOpacity={dim ? 0.5 : 1} stroke={tier ? tierColor[tier] : "var(--muted)"}
                strokeOpacity={dim ? 0.25 : 1} strokeWidth={on ? 3.5 : 2.2} />
              {on && <circle cx={c.x} cy={c.y} r={r + 4} fill="none" stroke="var(--accent)" strokeOpacity={0.7} strokeWidth={1.5} />}
              {(zoom >= 0.7 || on || near.has(n)) && (
                <text x={c.x} y={c.y + r + 12} textAnchor="middle" className="mono" fontSize={10.5} fontWeight={on ? 600 : 400} fill={dim ? "var(--faint)" : "var(--muted)"}>#{n}</text>
              )}
            </g>
          );
        })}
      </svg>
      {tip && tipFor !== null && byNumber.get(tipFor) && (
        <div className="caption nowrap" style={{
          position: "absolute", left: Math.min(Math.max(80, tip.x), size.width - 80), top: Math.max(8, tip.y - radius(tipFor) - 34), transform: "translateX(-50%)",
          pointerEvents: "none", padding: "4px 8px", fontWeight: 500, background: "var(--popover)", border: "1px solid var(--border)", borderRadius: "var(--radius-md)",
        }}>
          {Array.from(byNumber.get(tipFor)!.title).slice(0, 70).join("")}
        </div>
      )}
      <div className="review-zoom">
        <button type="button" aria-label="Zoom out" onClick={() => setZoom((z) => clamp(z / 1.25))}><Icon name="minus" size={11} /></button>
        <button type="button" className="caption" onClick={() => { setZoom(1); setPan({ x: 0, y: 0 }); }}>Fit</button>
        <button type="button" aria-label="Zoom in" onClick={() => setZoom((z) => clamp(z * 1.25))}><Icon name="plus" size={11} /></button>
      </div>
    </div>
  );
}

function Inspector({ selected, onSelect }: { selected: number | null; onSelect: (n: number | null) => void }) {
  const prs = useSlice("prs");
  const pr = prs.pullRequests.find((p) => p.number === selected);
  return (
    <div className="scroll" style={{ width: 340, flex: "none", background: "var(--card)" }}>
      <div className="col" style={{ gap: 14, padding: 13 }}>
        {pr ? <Detail pr={pr} onSelect={onSelect} /> : <Overview onSelect={onSelect} />}
      </div>
    </div>
  );
}

function Overview({ onSelect }: { onSelect: (n: number) => void }) {
  const prs = useSlice("prs");
  const real = liveConflicts(prs.conflicts);
  const hot = mostEntangled(prs.conflicts);
  const stat = (value: number, label: string) => (
    <div className="col" style={{ gap: 1 }}>
      <span className="nums" style={{ fontSize: "calc(20px * var(--ts))", fontWeight: 600 }}>{value}</span>
      <span className="caption dim">{label}</span>
    </div>
  );
  return (
    <>
      <h3 className="headline">Conflict radar</h3>
      <p className="caption dim">Each dot is an open PR. A line joins two PRs that change some of the same files. Thick red lines are the likely painful ones; dashed grey lines are stacks.</p>
      <div className="row" style={{ gap: 16 }}>
        {stat(real.length, "pairs overlap")}
        {stat(real.filter((c) => c.severity === "high").length, "high")}
        {stat(real.filter((c) => c.severity === "medium").length, "medium")}
      </div>
      {hot.length > 0 && <span className="micro faint">Most entangled</span>}
      {hot.map(([n, count]) => {
        const pr = prs.pullRequests.find((p) => p.number === n);
        return pr && (
          <div key={n} className="row" role="button" tabIndex={0} style={{ cursor: "pointer" }} onClick={() => onSelect(n)} onKeyDown={(e) => e.key === "Enter" && onSelect(n)}>
            <span className="mono dim">#{n}</span>
            <PrLink number={n} className="caption truncate">{pr.title}</PrLink>
            <span className="spacer" />
            <span className="caption faint nums">{count}</span>
          </div>
        );
      })}
      <p className="micro faint">This is a prediction from file lists. Two PRs can edit one file in different places and merge cleanly: select a PR and check a pair to run the real merge.</p>
    </>
  );
}

function Detail({ pr, onSelect }: { pr: PullRequest; onSelect: (n: number | null) => void }) {
  const prs = useSlice("prs");
  const mine = prs.conflicts.filter((c) => (c.a === pr.number || c.b === pr.number) && realFiles(c).length > 0);
  const { data } = useAsync(() => api.getPr(pr.number), [pr.number]);
  return (
    <>
      <div className="col" style={{ gap: 6, alignItems: "flex-start" }}>
        <div className="row" style={{ width: "100%" }}>
          <button type="button" className="row caption info" onClick={() => onSelect(null)}><Icon name="chevron.left" size={10} />All</button>
          <span className="spacer" />
          <RiskLabel risk={prs.risks[pr.number]} />
        </div>
        <button type="button" className="headline" style={{ textAlign: "left" }} title="Open this pull request" onClick={(e) => openPr(pr.number, { event: e })}>{pr.title}</button>
        <div className="row"><span className="mono dim">{prNumber(pr.number)}</span><BranchRef name={pr.head} /></div>
        <div className="row caption nums">
          <span className="dim">{pr.author}</span><span className="good">+{pr.additions}</span><span className="bad">−{pr.deletions}</span>
        </div>
      </div>
      {mine.length === 0 ? (
        <span className="caption dim">{data?.detail ? "No other open PR changes the same files." : "Its files haven't been read yet."}</span>
      ) : (
        <>
          <span className="micro faint">May conflict with · {mine.length}</span>
          {mine.map((c) => <Pair key={conflictId(c.a, c.b)} c={c} me={pr.number} onSelect={onSelect} />)}
        </>
      )}
    </>
  );
}

function Pair({ c, me, onSelect }: { c: PRConflict; me: number; onSelect: (n: number) => void }) {
  const prs = useSlice("prs");
  const other = otherOf(c, me);
  const id = conflictId(c.a, c.b);
  const check = prs.conflictChecks[id];
  const running = prs.conflictChecking.includes(id);
  const outcome = check?.outcome;
  const files = realFiles(c);
  const path = (f: string, className: string) => (
    <span key={f} className={`mono review-head-path ${className}`} style={{ paddingLeft: 15 }} title={f}><bdi>{f}</bdi></span>
  );
  return (
    <div className="review-pair">
      <div className="row" style={{ alignItems: "flex-start" }}>
        <span className="dot" style={{ color: outcome?.outcome === "clean" ? "var(--success)" : severityColor[c.severity], marginTop: 5 }} />
        <div className="col" style={{ gap: 1, alignItems: "flex-start" }}>
          <button type="button" className="strong review-clamp" style={{ WebkitLineClamp: 2, textAlign: "left" }} onClick={() => onSelect(other)}>
            #{other}  {prs.pullRequests.find((p) => p.number === other)?.title ?? ""}
          </button>
          <span className="micro dim">{files.length} shared file{files.length === 1 ? "" : "s"} · {tierTitle[c.severity].toLowerCase()}</span>
        </div>
      </div>
      {files.slice(0, 4).map((f) => path(f.path, "faint"))}
      {files.length > 4 && <span className="micro faint" style={{ paddingLeft: 15 }}>+{files.length - 4} more</span>}
      <div className="row caption" style={{ paddingLeft: 15 }}>
        {outcome?.outcome === "clean" ? (
          <span className="row good" style={{ gap: 4 }}><Icon name="checkmark.circle.fill" size={12} />Merges cleanly</span>
        ) : outcome?.outcome === "conflicts" ? (
          <span className="row bad" style={{ gap: 4 }}><Icon name="xmark.octagon.fill" size={12} />Conflicts in {outcome.value.length} file{outcome.value.length === 1 ? "" : "s"}</span>
        ) : outcome && <span className="warn">{outcome.value}</span>}
        <span className="spacer" />
        <Button size="sm" busy={running} onClick={() => void run(api.checkConflict(c.a, c.b))}>{check ? "Recheck" : "Check merge"}</Button>
      </div>
      {outcome?.outcome === "conflicts" && outcome.value.slice(0, 5).map((f) => path(f, "bad"))}
    </div>
  );
}
