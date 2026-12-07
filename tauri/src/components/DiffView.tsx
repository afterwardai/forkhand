// One file's changes, drawn like a code editor: line numbers, hunk headers, syntax colours, changed words, comments on lines.
// `DiffViewer.swift` and `LineNotes.swift`.

import { Fragment, memo, useMemo, useState, type ReactNode } from "react";
import * as api from "../lib/api";
import { baseName, dirName } from "../lib/format";
import { useEscape, useRenderedDiff } from "../lib/hooks";
import { useSetting } from "../lib/settings";
import { useSlice } from "../lib/store";
import { tint } from "../lib/format";
import type { DiffStatus, FileDiff, InlineComment, LineKey, LineNote, RenderLine } from "../lib/types";
import { copy, run } from "../lib/ui";
import { Icon } from "./Icon";
import { useContextMenu } from "./overlays";
import { Button, Checkbox, cx, EmptyState, IconButton, Lines, Spinner, TextArea, type Inclusion } from "./primitives";
import { pieces } from "./pieces";

export function StatusBadge({ status }: { status: DiffStatus }) {
  const [letter, color] = { added: ["A", "var(--success)"], deleted: ["D", "var(--danger)"], renamed: ["R", "var(--accent)"], modified: ["M", "var(--warning)"] }[status] as [string, string];
  return (
    <span title={status} style={{ width: 18, height: 18, flex: "none", display: "inline-grid", placeItems: "center", borderRadius: 4, color, background: tint(color, 14), border: `1px solid ${tint(color, 45)}`, font: "700 10px var(--font-mono)" }}>
      {letter}
    </span>
  );
}

/** "directory/" quiet, the file name loud. */
export function FilePath({ path, strong }: { path: string; strong?: boolean }) {
  const dir = dirName(path);
  return (
    <span className="truncate" title={path} style={{ direction: "rtl", textAlign: "left" }}>
      <bdi>
        {dir && <span className="dim">{dir}/</span>}
        <span style={{ fontWeight: strong ? 600 : 500 }}>{baseName(path)}</span>
      </bdi>
    </span>
  );
}

/** The files of a change; choosing one shows it in a `DiffView`. */
export function FileList({ files, selected, onSelect }: { files: FileDiff[]; selected: string | undefined; onSelect: (path: string) => void }) {
  return (
    <div className="scroll">
      {files.map((f) => (
        <div key={f.path} className={cx("row action-row", f.path === selected && "selected")} style={{ height: 27, padding: "0 12px", borderRadius: 0 }} onClick={() => onSelect(f.path)}>
          <StatusBadge status={f.status} />
          <FilePath path={f.path} strong={f.path === selected} />
          <span className="spacer" />
          {f.isBinary ? <span className="micro faint">binary</span> : <Lines add={f.additions} del={f.deletions} />}
        </div>
      ))}
    </div>
  );
}

/** Lets the viewer show a checkbox beside each changed line and hunk, for choosing what goes into a commit. */
export interface DiffSelector {
  lineOn: (key: LineKey) => boolean;
  toggleLine: (key: LineKey) => void;
  hunkState: (hunk: number) => Inclusion;
  toggleHunk: (hunk: number) => void;
}

export interface DiffViewProps {
  file: FileDiff;
  /** Only as tall as the content, up to this many pixels, for a diff inside a scrolling page. Without it the viewer fills its parent. */
  fitUpTo?: number;
  selector?: DiffSelector;
  /** Comments already on the pull request on GitHub, shown under their lines. */
  remote?: InlineComment[];
  /** Hides the path bar, where the caller shows its own. */
  bare?: boolean;
  /** Extra buttons in the path bar. */
  actions?: ReactNode;
}

const maxLines = 6000;

/** Which line of the file a row is: `L` for removed lines, `R` for the rest. */
function anchor(line: RenderLine): { side: "R" | "L"; line: number } | null {
  if (line.kind === "delete") return line.oldNumber === null ? null : { side: "L", line: line.oldNumber };
  if (line.kind === "noNewline") return null;
  return line.newNumber === null ? null : { side: "R", line: line.newNumber };
}

/** "@@ -189,7 +189,6 @@ mod tests {" → "-189,7 +189,6" */
const hunkRange = (header: string) => {
  const parts = header.split(" ");
  return parts.length >= 3 ? `${parts[1]} ${parts[2]}` : header;
};

const Code = memo(function Code({ line }: { line: RenderLine }) {
  return (
    <span className="diff-code">
      {pieces(line.text, line.tokens, line.changed).map((p, i) =>
        p.syntax || p.changed ? <span key={i} className={cx(p.syntax && `syn-${p.syntax}`, p.changed && "changed")}>{p.text}</span> : <Fragment key={i}>{p.text}</Fragment>,
      )}
      {line.text === "" && " "}
    </span>
  );
});

export function DiffView({ file, fitUpTo, selector, remote = [], bare, actions }: DiffViewProps) {
  const [wrap, setWrap] = useSetting("diffWrap", false);
  const rendered = useRenderedDiff(file);
  const notes = useSlice("notes");
  const repo = useSlice("repo").repo?.path ?? "";
  const [composing, setComposing] = useState<string | null>(null);
  const menu = useContextMenu();

  const byLine = useMemo(() => {
    const map = new Map<string, { mine: LineNote[]; remote: InlineComment[] }>();
    const at = (key: string) => map.get(key) ?? map.set(key, { mine: [], remote: [] }).get(key)!;
    for (const n of notes) if (n.repo === repo && n.path === file.path) at(`${n.side}${n.line}`).mine.push(n);
    for (const c of remote) if (c.path === file.path && c.line !== null) at(`R${c.line}`).remote.push(c);
    return map;
  }, [notes, remote, repo, file.path]);

  let shown = 0;
  let truncated = 0;
  const body = file.isBinary ? (
    <EmptyState icon="doc.zipper" title="Binary file" detail="This file can't be shown as text." />
  ) : !rendered ? (
    <div className="empty"><Spinner label="Reading the diff" /></div>
  ) : rendered.hunks.length === 0 ? (
    <EmptyState icon="doc" title="No textual changes" detail="The file was created empty, or only its mode changed." />
  ) : (
    <div className="diff-rows">
      {rendered.hunks.map((hunk, h) => (
        <Fragment key={h}>
          <div className="diff-hunk" style={{ paddingLeft: selector ? 8 : 100 }}>
            {selector && <Checkbox state={selector.hunkState(h)} onChange={() => selector.toggleHunk(h)} label="Include this in the commit" />}
            <span>{hunkRange(hunk.header)}</span>
            <span className="dim">{hunk.context}</span>
          </div>
          {hunk.lines.map((line, i) => {
            if (shown >= maxLines) {
              truncated++;
              return null;
            }
            shown++;
            if (line.kind === "noNewline") return <div key={i} className="diff-note">{line.text}</div>;
            const a = anchor(line);
            const key = a ? `${a.side}${a.line}` : "";
            const found = byLine.get(key);
            const changed = line.kind === "add" || line.kind === "delete";
            const lead = selector ? 26 : 0;
            return (
              <Fragment key={i}>
                <div
                  className={cx("diff-line", line.kind)}
                  onContextMenu={menu.open([
                    ...(a ? [{ title: "Comment on this line", onSelect: () => setComposing(key) }] : []),
                    { title: "Copy line", onSelect: () => void copy(line.text) },
                    { title: "Copy path and line", onSelect: () => void copy(`${file.path}:${line.newNumber ?? line.oldNumber ?? ""}`) },
                  ])}
                >
                  {selector && (
                    <span className="diff-check">
                      {changed && <Checkbox state={selector.lineOn({ hunk: h, line: i })} onChange={() => selector.toggleLine({ hunk: h, line: i })} label="Include this line in the commit" />}
                    </span>
                  )}
                  <span className="diff-gutter">{line.oldNumber}</span>
                  <span className="diff-gutter">{line.newNumber}</span>
                  <span className="diff-marker">{line.kind === "add" ? "+" : line.kind === "delete" ? "−" : ""}</span>
                  <Code line={line} />
                  {a && (
                    <button type="button" className="diff-comment" style={{ left: lead + 72 }} aria-label="Comment on this line" title="Comment on this line" onClick={() => setComposing(composing === key ? null : key)}>
                      <Icon name="plus" size={11} bold />
                    </button>
                  )}
                </div>
                {a && (found || composing === key) && (
                  <div className="diff-notes" style={{ marginLeft: lead + 92 }}>
                    {found?.remote.map((c, n) => <NoteCard key={n} author={c.author} text={c.body} tag="GitHub" />)}
                    {found?.mine.map((n) => <NoteCard key={n.id} author="You" text={n.text} tag="Note" onDelete={() => void run(api.deleteNote(n.id))} />)}
                    {composing === key && <Composer path={file.path} side={a.side} line={a.line} close={() => setComposing(null)} />}
                  </div>
                )}
              </Fragment>
            );
          })}
        </Fragment>
      ))}
      {truncated > 0 && <div className="dim" style={{ padding: 10 }}>{truncated} more changed lines not shown. Open the file in your editor to see everything.</div>}
    </div>
  );

  return (
    <div className={cx("diff", wrap && "wrapped")} style={fitUpTo ? { flex: "none", maxHeight: fitUpTo } : undefined}>
      {!bare && (
        <div className="diff-head">
          <StatusBadge status={file.status} />
          <FilePath path={file.path} strong />
          <span className="spacer" />
          <Lines add={file.additions} del={file.deletions} />
          {actions}
          <IconButton icon={wrap ? "text.alignleft" : "arrow.left.and.right"} help={wrap ? "Stop wrapping long lines" : "Wrap long lines"} onClick={() => setWrap(!wrap)} />
          <IconButton icon="doc.on.doc" help="Copy file path" onClick={() => void copy(file.path)} />
        </div>
      )}
      <div className="diff-body">{body}</div>
      {menu.element}
    </div>
  );
}

function NoteCard({ author, text, tag, onDelete }: { author: string; text: string; tag: string; onDelete?: () => void }) {
  return (
    <div className="inset selectable" style={{ padding: 10, background: "var(--background)" }}>
      <div className="row" style={{ gap: 6 }}>
        <span className="strong">{author}</span>
        <span className="micro faint">{tag}</span>
        <span className="spacer" />
        {onDelete && <IconButton icon="trash" help="Delete this note" size={11} onClick={onDelete} />}
      </div>
      <div style={{ whiteSpace: "pre-wrap" }}>{text}</div>
    </div>
  );
}

function Composer({ path, side, line, close }: { path: string; side: "R" | "L"; line: number; close: () => void }) {
  const [draft, setDraft] = useState("");
  const send = () => {
    if (!draft.trim()) return;
    void run(api.addNote(path, side, line, draft));
    close();
  };
  useEscape(close);
  return (
    <div className="col">
      <TextArea autoFocus rows={3} placeholder={`Comment on line ${line}`} value={draft} onChange={(e) => setDraft(e.target.value)} onKeyDown={(e) => e.key === "Enter" && (e.metaKey || e.ctrlKey) && send()} />
      <div className="row">
        <span className="spacer" />
        <Button variant="outline" onClick={close}>Cancel</Button>
        <Button variant="default" onClick={send} disabled={!draft.trim()}>Comment</Button>
      </div>
    </div>
  );
}
