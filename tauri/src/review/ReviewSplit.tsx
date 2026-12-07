// The files of a pull request and the diff of the one chosen, side by side. `CodeReview.swift` (ReviewSplit, ReviewFileList).

import { useEffect, useMemo, useState } from "react";
import { DiffView, Icon, IconButton, ResizeHandle, SegmentedTabs, Spinner } from "../components";
import * as api from "../lib/api";
import type { RiskFile } from "../lib/api";
import { baseName, dirName } from "../lib/format";
import { useAsync, usePr } from "../lib/hooks";
import { useSetting } from "../lib/settings";
import type { PullRequest } from "../lib/types";
import { run } from "../lib/ui";
import { RiskMeter } from "./shared";

/** The file shown when none has been chosen: the riskiest that a person wrote. */
export const firstFile = (files: RiskFile[]) => (files.find((f) => f.category !== "Generated") ?? files[0])?.path ?? null;

export function ReviewSplit({ pr, selected, onSelect, listDefault = 230, stacked }: {
  pr: PullRequest; selected: string | null; onSelect: (path: string | null) => void; listDefault?: number; stacked?: boolean;
}) {
  const page = usePr(pr.number);
  const [saved, save] = useSetting("reviewListWidth", 0);
  const [dragged, setDragged] = useState<number | null>(null);
  const width = dragged ?? (saved > 0 ? saved : listDefault);
  const detail = page?.detail ?? null;
  const files = useMemo(() => page?.risk ?? [], [page?.risk]);
  const path = selected ?? firstFile(files);
  const file = page?.patches?.find((f) => f.path === path);

  useEffect(() => void run(api.loadPrDetail(pr.number)), [pr.number]);

  return (
    <div className={`review-split ${stacked ? "stacked" : ""}`}>
      {stacked ? (
        <>
          <div className="review-files" style={{ height: Math.min(Math.max(files.length, 2) * 28 + 36, 210) }}>
            <FileChooser files={files} selected={path} showReason={false} pick={onSelect} />
          </div>
          <div className="hline" />
        </>
      ) : (
        <>
          <div className="review-files" style={{ width: Math.min(520, Math.max(150, width)) }}>
            <FileChooser files={files} selected={path} showReason={width >= 260} pick={onSelect} />
          </div>
          <ResizeHandle width={width} onChange={setDragged} onCommit={(w) => { save(w); setDragged(null); }} min={150} max={520} reset={listDefault} />
        </>
      )}
      <div className="review-fill" style={{ minWidth: 0, background: "var(--background)" }}>
        {file ? (
          <DiffView key={file.path} file={file} remote={page?.comments ?? []} />
        ) : !page || page.loading || (!detail && !page.error) ? (
          <div className="empty"><Spinner label="Loading the diff" /><span className="caption">Loading the diff…</span></div>
        ) : (
          <div className="empty"><span className="caption">{files.length === 0 ? "This pull request has no files." : "Pick a file to read its changes."}</span></div>
        )}
      </div>
    </div>
  );
}

/** The changed files, in reading order (riskiest first) or as a folder tree. The choice is remembered. */
function FileChooser({ files, selected, showReason, pick }: { files: RiskFile[]; selected: string | null; showReason: boolean; pick: (path: string) => void }) {
  const [asTree, setAsTree] = useSetting("reviewFilesAsTree", false);
  const [collapsed, setCollapsed] = useState<string[]>([]);
  const { data: tree } = useAsync(async () => (asTree ? api.fileTree(files, collapsed) : null), [asTree, files, collapsed]);

  // A chosen file is never hidden.
  useEffect(() => {
    if (selected) setCollapsed((list) => (list.some((f) => selected.startsWith(`${f}/`)) ? list.filter((f) => !selected.startsWith(`${f}/`)) : list));
  }, [selected]);

  const order = asTree ? (tree?.rows.filter((r) => !r.isFolder).map((r) => r.path) ?? []) : files.map((f) => f.path);
  const step = (by: number) => {
    if (order.length === 0) return;
    const at = order.indexOf(selected ?? "");
    pick(order[at < 0 ? 0 : Math.min(Math.max(at + by, 0), order.length - 1)]!);
  };

  return (
    <div className="review-fill" tabIndex={0} style={{ outline: "none" }}
      onKeyDown={(e) => {
        if (e.key !== "ArrowDown" && e.key !== "ArrowUp") return;
        e.preventDefault();
        step(e.key === "ArrowDown" ? 1 : -1);
      }}>
      <div className="row review-line" style={{ height: 34, flex: "none", padding: "0 10px", gap: 6 }}>
        <SegmentedTabs items={[{ value: "risk", title: "Risk" }, { value: "tree", title: "Tree" }]} value={asTree ? "tree" : "risk"} onChange={(v) => setAsTree(v === "tree")} />
        <span className="spacer" />
        {asTree && (
          <IconButton icon={collapsed.length === 0 ? "chevron.up.2" : "chevron.down.2"} help={collapsed.length === 0 ? "Collapse all folders" : "Expand all folders"}
            onClick={() => setCollapsed(collapsed.length === 0 ? (tree?.folders ?? []) : [])} />
        )}
      </div>
      <div className="scroll fill">
        {asTree
          ? tree?.rows.slice(0, 2000).map((r) => {
              const indent = 10 + r.depth * 14;
              if (r.isFolder) {
                const open = !collapsed.includes(r.path);
                return (
                  <button key={`d:${r.path}`} type="button" className="review-tree-row micro nums" style={{ paddingLeft: indent }} aria-expanded={open}
                    onClick={() => setCollapsed(open ? [...collapsed, r.path] : collapsed.filter((p) => p !== r.path))}>
                    <Icon name={open ? "chevron.down" : "chevron.right"} size={9} className="faint" />
                    <Icon name={open ? "folder.fill" : "folder"} size={11} className="dim" />
                    <span className="caption truncate" style={{ fontWeight: 500 }}>{r.name}</span>
                    <span className="spacer" />
                    {!open && <span className="faint">{r.fileCount}</span>}
                    <span className="good">+{r.additions}</span>
                    <span className="bad">−{r.deletions}</span>
                  </button>
                );
              }
              return (
                <button key={r.path} type="button" className={`review-tree-row micro nums ${r.path === selected ? "selected" : ""}`} style={{ paddingLeft: indent }} title={r.path} onClick={() => pick(r.path)}>
                  <span style={{ width: 10, flex: "none" }} />
                  <Icon name="doc.text" size={11} className="faint" />
                  <span className="caption truncate">{r.name}</span>
                  <span className="spacer" />
                  <RiskMeter score={r.score} width={22} />
                  <span className="good">+{r.additions}</span>
                  <span className="bad">−{r.deletions}</span>
                </button>
              );
            })
          : files.slice(0, 600).map((r) => {
              const dir = dirName(r.path);
              const why = r.reasons.find((x) => x !== "Generated" && x !== r.category);
              return (
                <button key={r.path} type="button" className={`review-file ${r.path === selected ? "selected" : ""}`}
                  title={[r.path, ...r.reasons.filter((x) => x !== "Generated")].join("\n")} onClick={() => pick(r.path)}>
                  <span className="row micro nums" style={{ gap: 6 }}>
                    <span className="body truncate" style={{ fontWeight: 500 }}>{baseName(r.path)}</span>
                    <span className="spacer" />
                    <span className="good">+{r.additions}</span>
                    <span className="bad">−{r.deletions}</span>
                  </span>
                  <span className="row micro" style={{ gap: 6, marginTop: 3 }}>
                    <RiskMeter score={r.score} width={28} />
                    <span className={`nowrap ${r.category === "Generated" ? "faint" : "dim"}`}>{r.category}</span>
                    {why && showReason && <span className="warn truncate">{why}</span>}
                    <span className="faint review-head-path"><bdi>{dir ? `${dir}/` : ""}</bdi></span>
                  </span>
                </button>
              );
            })}
      </div>
    </div>
  );
}
