// The working tree, as in GitHub Desktop: one list with a checkbox per file (and per line in the diff) choosing what goes into
// the commit. `ChangesView.swift`. The choice is `ui.commit`.

import { useEffect, useState } from "react";
import { Avatar, Button, Checkbox, Counter, DiffView, EmptyState, Icon, IconButton, Menu, Popover, ResizeHandle, Sheet, TextArea, TextField, UnderlineTabs, useContextMenu, useResizable, type DiffSelector, type MenuEntry, revealTitle } from "../components";
import * as api from "../lib/api";
import { baseName, dirName, plural, tint } from "../lib/format";
import { useRenderedDiff } from "../lib/hooks";
import { useSlice } from "../lib/store";
import type { Commit, FileChange, FileDiff, StashEntry } from "../lib/types";
import { copy, getUi, run, setUi, useUi, type Ui } from "../lib/ui";
import { ChangesCommitDetail, ChangesCommits } from "./ChangesCommits";
import { ConfirmSheet, useListKeys } from "./hooks";
import * as L from "./logic";
import "./repo.css";

const edit = (change: (c: Ui["commit"]) => Partial<Ui["commit"]>) => setUi((s) => ({ commit: { ...s.commit, ...change(s.commit) } }));
const choose = (change: (c: L.Chosen) => L.Chosen) => edit((c) => change(c));

/** The diff text a partial choice of lines was made against, by path. */
const basis = new Map<string, string>();

/** Remembers a file's diff, and takes the whole file again if lines were chosen in a different one. */
function noteDiff(diff: FileDiff) {
  const old = basis.get(diff.path);
  if (old !== undefined && old !== diff.text) choose((c) => L.wholeAgain(c, diff.path));
  basis.set(diff.path, diff.text);
}

export function Changes() {
  const repo = useSlice("repo");
  const commit = useUi((s) => s.commit);
  const showStashes = useUi((s) => s.showStashes);
  const side = useResizable("changesWidth", 400, 320, 640);
  const [tab, setTab] = useState<"changes" | "commits">("changes");
  const [picked, setPicked] = useState<Commit | null>(null);
  const [path, setPath] = useState<string | null>(null);
  const [diff, setDiff] = useState<FileDiff | null>(null);
  const [query, setQuery] = useState("");
  const [kind, setKind] = useState<L.ChangeKind>("all");
  const [discarding, setDiscarding] = useState<FileChange[] | null>(null);
  const changes = repo.changes;
  const visible = L.visibleChanges(changes, commit, kind, query);
  const changesKey = changes.map((c) => `${c.index}${c.worktree}${c.path}`).join("\n");
  const file = changes.find((c) => c.path === path);

  useEffect(() => {
    void run(api.loadStashes());
    void run(api.loadAuthor());
  }, [repo.repo?.path]);
  useEffect(() => void run(api.loadBranchRules()), [repo.currentBranch, repo.githubSlug]);

  useEffect(() => {
    choose((c) => L.prune(c, changes));
    if (path && !file) setPath(visible[0]?.path ?? null);
  }, [changesKey]);

  useEffect(() => {
    if (!file) return setDiff(null);
    let alive = true;
    void run(api.fileDiff(file.path, null, L.isUntracked(file))).then((d) => {
      if (!alive || !d) return;
      noteDiff(d);
      setDiff(d);
    });
    return () => void (alive = false);
  }, [path, changesKey, repo.dataVersion]);

  // A partial choice goes back to the whole file once its diff changes, shown or not.
  useEffect(() => {
    for (const p of Object.keys(getUi().commit.selection)) {
      const f = changes.find((c) => c.path === p);
      if (f) void api.fileDiff(p, null, L.isUntracked(f)).then(noteDiff).catch(() => {});
    }
  }, [changesKey, repo.dataVersion]);

  const move = (delta: number) => {
    if (visible.length === 0) return;
    const at = visible.findIndex((f) => f.path === path);
    setPath(visible[at < 0 ? 0 : Math.min(Math.max(at + delta, 0), visible.length - 1)]!.path);
  };
  useListKeys((key) => {
    if (tab !== "changes") return false;
    if (key === "ArrowDown") move(1);
    else if (key === "ArrowUp") move(-1);
    else if (key === " " && path) choose((c) => L.toggleFile(c, path));
    else return false;
    return true;
  });

  const included = L.includedChanges(changes, commit).length;
  const all = L.allIncluded(changes, commit);
  const menu = useContextMenu();
  const bulk: MenuEntry[] = [
    { title: "Discard All Changes…", disabled: changes.length === 0, onSelect: () => setDiscarding(changes) },
    { title: "Stash All Changes…", disabled: changes.length === 0, onSelect: () => void run(api.stashAll()) },
  ];

  return (
    <div className="repo-fill repo-split">
      <div className="col" style={{ width: side.width, flex: "none", gap: 0, minHeight: 0, background: "var(--card)" }}>
        <div style={{ padding: "4px 6px 0", flex: "none" }}>
          <UnderlineTabs
            items={[
              { value: "changes" as const, title: "Changes", count: changes.length || null },
              { value: "commits" as const, title: "Commits", count: repo.ahead || null },
            ]}
            value={tab}
            onChange={setTab}
          />
        </div>
        {tab === "commits" ? (
          <ChangesCommits selected={picked} onSelect={setPicked} />
        ) : (
          <>
            <div className="row" style={{ gap: 6, padding: "8px 12px", flex: "none" }}>
              <Menu
                trigger={({ toggle }) => (
                  <button type="button" className="btn outline" style={{ width: 32, padding: 0 }} title="Filter the list" aria-label="Filter changes" onClick={toggle}>
                    <Icon name={kind === "all" ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill"} size={13} className={kind === "all" ? "dim" : "info"} />
                  </button>
                )}
                items={L.changeKinds.map((k) => ({ title: k.title, checked: kind === k.value, onSelect: () => setKind(k.value) }))}
              />
              <div className="repo-search fill">
                <Icon name="magnifyingglass" size={11} className="dim" />
                <input placeholder="Filter" aria-label="Filter" spellCheck={false} value={query} onChange={(e) => setQuery(e.target.value)} />
                {query && <IconButton icon="xmark.circle.fill" help="Clear filter" size={12} onClick={() => setQuery("")} />}
              </div>
            </div>
            <div className="row" style={{ gap: 10, padding: "0 14px", height: 32, flex: "none", borderBottom: "1px solid var(--border)" }} onContextMenu={menu.open(bulk)}>
              <Checkbox state={all} label="Include in the commit" title={all === "none" ? "Include in the commit" : "Leave out of the commit"} onChange={() => choose((c) => L.toggleAll(c, changes))} />
              <span className="strong">{plural(changes.length, "changed file")}</span>
              <span className="spacer" />
              {included !== changes.length && changes.length > 0 && <span className="caption dim">{included} included</span>}
            </div>
            <div className="scroll fill col" style={{ gap: 0 }}>
              {changes.length === 0 ? (
                <EmptyState icon="checkmark.circle" title="No local changes" detail="Edit a file and it will show up here." />
              ) : visible.length === 0 ? (
                <div className="caption dim" style={{ textAlign: "center", padding: 24 }}>No files match.</div>
              ) : (
                visible.map((f) => (
                  <FileRow key={f.path} file={f} selected={f.path === path} inclusion={L.inclusion(commit, f.path)} onSelect={() => setPath(f.path)} onContextMenu={menu.open(fileMenu(f, repo.repo?.path ?? "", L.inclusion(commit, f.path), setDiscarding, changes))} />
                ))
              )}
            </div>
            {repo.stashes.length > 0 && (
              <button type="button" className="row" style={{ gap: 10, padding: "0 14px", height: 36, flex: "none", borderTop: "1px solid var(--border)" }} onClick={() => setUi({ showStashes: true })}>
                <Icon name="tray.2" size={13} className="warn" />
                <span className="strong">Stashed Changes</span>
                <Counter n={repo.stashes.length} />
                <span className="spacer" />
                <Icon name="chevron.right" size={11} bold className="dim" />
              </button>
            )}
            <CommitBox />
          </>
        )}
      </div>
      <ResizeHandle {...side.handle} />
      <div className="repo-fill col" style={{ gap: 0, flex: "1 1 0", borderLeft: "1px solid var(--border)" }}>
        {tab === "commits" ? (
          <ChangesCommitDetail commit={picked} />
        ) : diff && diff.path === path && file ? (
          <ChangeDiff key={diff.path + (diff.status === "added" ? "+" : "")} diff={diff} />
        ) : (
          <EmptyState icon="doc.text.magnifyingglass" title="Select a file" detail="Tick a file or a line to include it in the commit. ↑ ↓ to move, Space to tick or untick." />
        )}
      </div>
      {menu.element}
      {discarding && (
        <ConfirmSheet
          title={discarding.length === 1 ? `Discard changes to ${baseName(discarding[0]!.path)}?` : `Discard changes to ${discarding.length} files?`}
          message="This can't be undone. The files go back to the last commit; new files are deleted."
          action="Discard changes"
          danger
          onClose={() => setDiscarding(null)}
          onConfirm={() => void run(api.discard(discarding.map((f) => f.path)))}
        />
      )}
      {showStashes && <StashSheet />}
    </div>
  );
}

function ChangeDiff({ diff }: { diff: FileDiff }) {
  const commit = useUi((s) => s.commit);
  const all = useRenderedDiff(diff)?.changedKeys ?? [];
  const path = diff.path;
  const selector: DiffSelector = {
    lineOn: (key) => L.lineIncluded(commit, path, key),
    toggleLine: (key) => choose((c) => L.toggleLine(c, path, key, all)),
    hunkState: (hunk) => L.hunkInclusion(commit, path, hunk, all),
    toggleHunk: (hunk) => choose((c) => L.toggleHunk(c, path, hunk, all)),
  };
  return <DiffView file={diff} selector={selector} />;
}

const glyphs: Record<string, [string, string, string]> = {
  A: ["plus", "var(--success)", "New file"],
  D: ["minus", "var(--danger)", "Deleted"],
  R: ["arrow.right", "var(--accent)", "Renamed"],
  M: ["circle.fill", "var(--warning)", "Modified"],
};

function FileRow({ file, selected, inclusion, onSelect, onContextMenu }: {
  file: FileChange; selected: boolean; inclusion: L.Inclusion; onSelect: () => void; onContextMenu: (e: React.MouseEvent) => void;
}) {
  const [symbol, color, label] = glyphs[L.changeCode(file)] ?? glyphs.M!;
  const dir = dirName(file.path);
  return (
    <div className={`repo-file-row action-row${selected ? " selected" : ""}`} style={{ borderRadius: 0 }} onClick={onSelect} onContextMenu={onContextMenu}>
      <Checkbox state={inclusion} label="Include in the commit" title={inclusion === "none" ? "Include in the commit" : "Leave out of the commit"} onChange={() => choose((c) => L.toggleFile(c, file.path))} />
      <span className="truncate" title={file.path} style={{ direction: "rtl", textAlign: "left" }}>
        <bdi>
          {dir && <span className="dim">{dir}/</span>}
          <span style={{ fontWeight: 500 }}>{baseName(file.path)}</span>
        </bdi>
      </span>
      <span className="spacer" />
      <span className="repo-glyph" title={label} style={{ color, background: tint(color, 14), border: `1px solid ${tint(color, 40)}` }}>
        <Icon name={symbol} size={symbol === "circle.fill" ? 6 : 10} bold label={label} />
      </span>
    </div>
  );
}

function fileMenu(f: FileChange, root: string, inclusion: L.Inclusion, discard: (files: FileChange[]) => void, changes: FileChange[]): MenuEntry[] {
  const dir = dirName(f.path);
  const name = baseName(f.path);
  const ext = name.lastIndexOf(".") > 0 ? name.slice(name.lastIndexOf(".") + 1) : "";
  const absolute = `${root}/${f.path}`;
  const ignore = (pattern: string) => () => void run(api.ignore(pattern));
  return [
    { title: inclusion === "none" ? "Include in Commit" : "Leave Out of Commit", onSelect: () => choose((c) => L.toggleFile(c, f.path)) },
    "divider",
    { title: "Discard Changes…", onSelect: () => discard([f]) },
    { title: "Discard All Changes…", onSelect: () => discard(changes) },
    { title: "Stash All Changes…", onSelect: () => void run(api.stashAll()) },
    "divider",
    { title: "Ignore File (Add to .gitignore)", onSelect: ignore(f.path) },
    ...(dir ? [{ title: "Ignore Folder (Add to .gitignore)", onSelect: ignore(`${dir}/`) }] : []),
    ...(ext ? [{ title: `Ignore All .${ext} Files (Add to .gitignore)`, onSelect: ignore(`*.${ext}`) }] : []),
    "divider",
    { title: "Copy File Path", onSelect: () => void copy(absolute) },
    { title: "Copy Relative File Path", onSelect: () => void copy(f.path) },
    "divider",
    { title: revealTitle, onSelect: () => void run(api.revealPath(absolute)) },
    { title: "Open with Default Program", disabled: f.index === "D" || f.worktree === "D", onSelect: () => void run(api.openFile(f.path)) },
  ];
}

function CommitBox() {
  const repo = useSlice("repo");
  const commit = useUi((s) => s.commit);
  const [busy, setBusy] = useState(false);
  const branch = repo.currentBranch ?? "HEAD";
  const included = L.includedChanges(repo.changes, commit);
  const n = included.length;
  const rules = repo.branchRules[branch] ?? 0;
  const send = async () => {
    if (n === 0 || busy) return;
    setBusy(true);
    const done = await run(api.commit(L.commitRequest(repo.changes, getUi().commit)));
    setBusy(false);
    if (done !== undefined) edit(() => ({ summary: "", description: "", coAuthors: [] }));
  };
  return (
    <div className="col" style={{ gap: 10, padding: 10, flex: "none", borderTop: "1px solid var(--border)" }}>
      <div className="row">
        <Avatar login={repo.authorName} email={repo.authorEmail || null} size={26} />
        <TextField placeholder={L.summaryPlaceholder(included)} aria-label="Commit summary" value={commit.summary} onChange={(e) => edit(() => ({ summary: e.target.value }))} />
      </div>
      <div className="repo-description">
        <textarea placeholder="Description" aria-label="Description" value={commit.description} onChange={(e) => edit(() => ({ description: e.target.value }))} />
        <div className="row wrap" style={{ padding: "0 10px 8px" }}>
          <CoAuthor />
          {commit.coAuthors.map((c) => (
            <span key={c} className="row caption" style={{ gap: 4, padding: "2px 6px", borderRadius: "var(--radius-sm)", background: "var(--secondary)" }}>
              {c.split(" <")[0]}
              <button type="button" aria-label="Remove co-author" onClick={() => edit((v) => ({ coAuthors: v.coAuthors.filter((x) => x !== c) }))}>
                <Icon name="xmark" size={9} bold />
              </button>
            </span>
          ))}
        </div>
      </div>
      {rules > 0 && (
        <div className="row" style={{ alignItems: "flex-start" }}>
          <Icon name="exclamationmark.triangle.fill" size={12} className="warn" />
          <span className="caption dim">
            {plural(rules, "rule")} apply to the branch <b>{branch}</b>. Pushing may be blocked unless you can bypass them. Proceed with caution.
          </span>
        </div>
      )}
      <Button variant="default" size="lg" busy={busy} disabled={n === 0} onClick={() => void send()}>
        <span className="truncate">Commit {plural(n, "file")} to <b>{branch}</b></span>
      </Button>
    </div>
  );
}

function CoAuthor() {
  const any = useUi((s) => s.commit.coAuthors.length > 0);
  const [name, setName] = useState("");
  const [email, setEmail] = useState("");
  return (
    <Popover trigger={({ toggle }) => <IconButton icon="person.badge.plus" help="Add co-authors" className={any ? "info" : undefined} onClick={toggle} />}>
      {(close) => (
        <form
          className="col"
          style={{ padding: 12, width: 280 }}
          onSubmit={(e) => {
            e.preventDefault();
            const [n, m] = [name.trim(), email.trim()];
            if (!n || !m.includes("@")) return;
            edit((c) => ({ coAuthors: [...c.coAuthors.filter((x) => x !== `${n} <${m}>`), `${n} <${m}>`] }));
            setName("");
            setEmail("");
            close();
          }}
        >
          <h3 className="headline">Add a co-author</h3>
          <TextField autoFocus placeholder="Name" aria-label="Name" value={name} onChange={(e) => setName(e.target.value)} />
          <TextField placeholder="Email" aria-label="Email" value={email} onChange={(e) => setEmail(e.target.value)} />
          <p className="caption dim">Adds a Co-authored-by line to the commit, so GitHub credits them.</p>
          <div className="row">
            <span className="spacer" />
            <Button variant="default" size="sm" type="submit">Add</Button>
          </div>
        </form>
      )}
    </Popover>
  );
}

/** What was set aside, with Restore and Discard on each. */
function StashSheet() {
  const stashes = useSlice("repo").stashes;
  const [files, setFiles] = useState<Record<string, string[]>>({});
  const [dropping, setDropping] = useState<StashEntry | null>(null);
  const close = () => setUi({ showStashes: false });
  // A reference names a different stash once one above it is gone, so the files are keyed by the message too.
  const key = (e: StashEntry) => `${e.reference}\n${e.message}\n${e.when}`;
  useEffect(() => void run(api.loadStashes()), []);
  useEffect(() => {
    for (const e of stashes) void api.stashFiles(e.reference).then((list) => setFiles((f) => ({ ...f, [key(e)]: list }))).catch(() => {});
  }, [stashes.map(key).join()]);
  return (
    <>
      <Sheet label="Stashed Changes" width={560} onClose={close}>
        <div className="col" style={{ gap: 0, height: 420, minHeight: 0 }}>
          <div className="row" style={{ padding: 16, borderBottom: "1px solid var(--border)" }}>
            <h2 className="title">Stashed Changes</h2>
            <span className="spacer" />
            <Button variant="default" onClick={close}>Done</Button>
          </div>
          {stashes.length === 0 ? (
            <div className="empty">Nothing is stashed.</div>
          ) : (
            <div className="scroll fill">
              {stashes.map((e) => {
                const list = files[key(e)] ?? [];
                return (
                  <div key={key(e)} className="col" style={{ gap: 6, padding: "10px 20px", borderBottom: "1px solid var(--border-muted)" }}>
                    <div className="row" style={{ gap: 10 }}>
                      <div className="col fill" style={{ gap: 2 }}>
                        <span className="strong repo-clamp2">{e.message}</span>
                        <span className="mono dim">{e.reference} · {e.when}</span>
                      </div>
                      <Button variant="outline" size="sm" onClick={() => setDropping(e)}>Discard</Button>
                      <Button variant="default" size="sm" onClick={() => void run(api.restoreStash(e.reference))}>Restore</Button>
                    </div>
                    {list.length > 0 && (
                      <pre className="mono dim" style={{ margin: 0, whiteSpace: "pre-wrap" }}>{list.slice(0, 6).join("\n") + (list.length > 6 ? `\n+ ${list.length - 6} more` : "")}</pre>
                    )}
                  </div>
                );
              })}
            </div>
          )}
        </div>
      </Sheet>
      {dropping && (
        <ConfirmSheet
          title="Discard this stash?"
          message="The stashed changes are deleted. This can't be undone."
          action="Discard stash"
          danger
          onClose={() => setDropping(null)}
          onConfirm={() => void run(api.dropStash(dropping.reference))}
        />
      )}
    </>
  );
}
