// The shell's own boxes: keyboard shortcuts, a failed git command, a new branch. `Shortcuts.swift`, `Toolbar.swift` (FailureSheet).

import { Button, Icon, Sheet, shortcut, TextField } from "../components";
import * as api from "../lib/api";
import { useSlice } from "../lib/store";
import { copy, openRepository, run, setUi, useUi } from "../lib/ui";
import type { Failure } from "../lib/types";

const keys: [string, string][] = [
  ["⌘K", "Jump to a page or run a command"], ["⌘B", "Search branches"], ["⌘1 to ⌘9", "Go to a page"],
  ["J  K", "Move down or up in Decide"], ["⏎", "Accept, in Decide"], ["S", "Skip, in Decide"],
  ["⌘[  ⌘]", "Back and forward along the path"], ["⌘+  ⌘−", "Text size"], ["Esc", "Close a panel or the palette"],
];

export function ShortcutsSheet() {
  const close = () => setUi({ showShortcuts: false });
  return (
    <Sheet label="Keyboard shortcuts" width={440} onClose={close}>
      <div className="col" style={{ padding: 20, gap: 4 }}>
        <h2 style={{ fontSize: "calc(17px * var(--ts))", fontWeight: 500 }}>Keyboard shortcuts</h2>
        <p className="dim" style={{ paddingBottom: 8 }}>Every list works the same way.</p>
        {keys.map(([k, what]) => (
          <div key={k} className="row" style={{ gap: 14, padding: "4px 0" }}>
            <span className="mono" style={{ width: 96, flex: "none" }}>{shortcut(k)}</span>
            <span className="dim">{what}</span>
          </div>
        ))}
        <div className="row" style={{ paddingTop: 10 }}>
          <span className="spacer" />
          <Button variant="outline" onClick={close}>Close</Button>
        </div>
      </div>
    </Sheet>
  );
}

export function FailureSheet({ failure }: { failure: Failure }) {
  const path = useSlice("repo").repo?.path;
  const close = () => setUi({ failure: null });
  const advice = failure.advice;
  const worktree = advice?.worktreePath;
  return (
    <Sheet label={failure.title} width={520} onClose={close}>
      <div className="col" style={{ padding: 16, gap: 14 }}>
        <div className="row" style={{ gap: 10 }}>
          <Icon name="exclamationmark.triangle.fill" size={18} className="warn" />
          <h2 style={{ fontSize: "calc(15px * var(--ts))" }}>{failure.title}</h2>
        </div>
        {advice && (
          <div className="col" style={{ gap: 10, padding: 10, borderRadius: 10, background: "color-mix(in srgb, var(--accent) 12%, transparent)", border: "1px solid color-mix(in srgb, var(--accent) 35%, transparent)" }}>
            <div className="row" style={{ alignItems: "flex-start" }}>
              <Icon name="lightbulb.fill" className="info" />
              <span className="caption">{advice.summary}</span>
            </div>
            {advice.commands.length > 0 && (
              <>
                <pre className="mono inset selectable" style={{ margin: 0, padding: 10, whiteSpace: "pre-wrap" }}>{advice.commands.map((c) => `$ ${c}`).join("\n")}</pre>
                <Button icon="doc.on.doc" style={{ alignSelf: "flex-start" }} onClick={() => void copy(advice.commands.join("\n"))}>Copy commands</Button>
              </>
            )}
          </div>
        )}
        <span className="micro dim">Details</span>
        <pre className="mono inset selectable scroll" style={{ margin: 0, padding: 10, maxHeight: 160, whiteSpace: "pre-wrap" }}>{failure.message}</pre>
        <div className="row">
          <span className="spacer" />
          <Button onClick={() => void copy(`${failure.title}\n${failure.message}`)}>Copy Details</Button>
          {worktree && worktree !== path && <Button onClick={() => { close(); void openRepository(worktree); }}>Open Worktree</Button>}
          <Button variant="default" autoFocus onClick={close}>OK</Button>
        </div>
      </div>
    </Sheet>
  );
}

export function NewBranchSheet() {
  const name = useUi((s) => s.newBranch) ?? "";
  const close = () => setUi({ newBranch: null });
  const create = () => {
    if (!name.trim()) return;
    close();
    void run(api.git({ op: "createBranch", name: name.trim() }));
  };
  return (
    <Sheet label="New branch" width={360} onClose={close}>
      <form className="col" style={{ padding: 16 }} onSubmit={(e) => { e.preventDefault(); create(); }}>
        <h2 className="headline">New branch</h2>
        <p className="caption dim">Created from the current commit and checked out.</p>
        <TextField autoFocus placeholder="Branch name" aria-label="Branch name" value={name} onChange={(e) => setUi({ newBranch: e.target.value })} />
        <div className="row">
          <span className="spacer" />
          <Button variant="outline" onClick={close}>Cancel</Button>
          <Button variant="default" type="submit" disabled={!name.trim()}>Create</Button>
        </div>
      </form>
    </Sheet>
  );
}
