// The forms behind the History commit menu. Each says what it will do before it does it, and warns when it rewrites or
// discards work. `CommitSheets.swift`.

import { useEffect, useState, type ReactNode } from "react";
import { Button, Icon, SegmentedTabs, Sheet, TextArea, TextField, Toggle } from "../components";
import * as api from "../lib/api";
import { useAsync } from "../lib/hooks";
import { catalog } from "../lib/store";
import type { CommitFacts, GitAction, ResetMode } from "../lib/types";
import { run, setUi, type CommitSheet } from "../lib/ui";

const close = () => setUi({ commitSheet: null });

export function CommitSheetHost({ sheet }: { sheet: CommitSheet }) {
  if (sheet.kind === "amend") return <Amend sha={sheet.sha} />;
  if (sheet.kind === "reset") return <Reset sha={sheet.sha} />;
  return <Name sha={sheet.sha} tag={sheet.kind === "tag"} />;
}

function Frame({ title, children }: { title: string; children: ReactNode }) {
  return (
    <Sheet label={title} width={520} onClose={close}>
      <div className="col" style={{ padding: 16, gap: 12 }}>
        <h2 style={{ fontSize: "calc(15px * var(--ts))", fontWeight: 600 }}>{title}</h2>
        {children}
      </div>
    </Sheet>
  );
}

const Warning = ({ children }: { children: ReactNode }) => (
  <div className="row warn" style={{ alignItems: "flex-start" }}>
    <Icon name="exclamationmark.triangle.fill" size={13} />
    <span>{children}</span>
  </div>
);

const noFacts: CommitFacts = { message: "", onRemote: false, commitsUndone: 0, dirty: false };

/** Runs the action, then closes the sheet it came from. */
function useAct() {
  const [busy, setBusy] = useState(false);
  return {
    busy,
    act: async (action: GitAction) => {
      setBusy(true);
      await run(api.git(action));
      close();
    },
  };
}

function Amend({ sha }: { sha: string }) {
  const facts = useAsync(() => api.commitFacts(sha), [sha]).data;
  const [message, setMessage] = useState("");
  const { busy, act } = useAct();
  useEffect(() => void (facts && setMessage(facts.message)), [facts]);
  return (
    <Frame title="Amend the last commit">
      <p className="dim">Changes the message of the latest commit. Anything staged goes into it too.</p>
      <TextArea style={{ height: 120, resize: "none" }} aria-label="Commit message" value={message} onChange={(e) => setMessage(e.target.value)} />
      {facts?.onRemote && <Warning>This commit is already on a remote branch. Amending it rewrites history, so the next push has to be a force push.</Warning>}
      <div className="row">
        <span className="spacer" />
        <Button onClick={close}>Cancel</Button>
        <Button variant="default" busy={busy} disabled={!facts || !message.trim()} onClick={() => void act({ op: "amend", message: message.trim() })}>Amend</Button>
      </div>
    </Frame>
  );
}

function Reset({ sha }: { sha: string }) {
  const facts = useAsync(() => api.commitFacts(sha), [sha]).data ?? noFacts;
  const [mode, setMode] = useState<ResetMode>("mixed");
  const { busy, act } = useAct();
  const modes = catalog().resetModes;
  const chosen = modes.find((m) => m.id === mode)!;
  return (
    <Frame title={`Reset the branch to ${sha.slice(0, 7)}`}>
      <SegmentedTabs items={modes.map((m) => ({ value: m.id, title: m.title }))} value={mode} onChange={setMode} label="Kind of reset" />
      <p className="dim">{chosen.explanation}</p>
      <p style={{ fontWeight: 500 }}>{facts.commitsUndone === 1 ? "1 commit will come off this branch." : `${facts.commitsUndone} commits will come off this branch.`}</p>
      {facts.onRemote && <Warning>Some of them are on a remote branch. Pushing afterwards needs a force push.</Warning>}
      {mode === "hard" && facts.dirty && <Warning>You have uncommitted changes. A hard reset deletes them and they can't be brought back.</Warning>}
      {mode === "hard" && <Warning>The undone commits stay reachable through the reflog for a while, but their changes are gone from your files.</Warning>}
      <div className="row">
        <span className="spacer" />
        <Button onClick={close}>Cancel</Button>
        <Button variant={mode === "hard" ? "destructive" : "default"} busy={busy} onClick={() => void act({ op: "reset", sha, mode })}>Reset ({chosen.title.toLowerCase()})</Button>
      </div>
    </Frame>
  );
}

function Name({ sha, tag }: { sha: string; tag: boolean }) {
  const [name, setName] = useState("");
  const [note, setNote] = useState("");
  const [checkout, setCheckout] = useState(true);
  const { busy, act } = useAct();
  const check = useAsync(async () => ({ name, valid: await api.isValidRefName(name, tag) }), [name, tag]);
  // Only an answer about what is typed now counts.
  const answered = check.data?.name === name;
  const valid = answered && check.data!.valid;
  const create = () => {
    if (!valid) return;
    void act(tag ? { op: "createTag", name, sha, message: note.trim() ? note : null } : { op: "createBranchAt", name, sha, checkout });
  };
  return (
    <Frame title={(tag ? "Create a tag at " : "Create a branch at ") + sha.slice(0, 7)}>
      <form className="col" style={{ gap: 12 }} onSubmit={(e) => { e.preventDefault(); create(); }}>
        <TextField autoFocus placeholder={tag ? "Tag name, for example v1.2.0" : "Branch name"} aria-label={tag ? "Tag name" : "Branch name"} value={name} onChange={(e) => setName(e.target.value)} />
        {name && answered && !valid && <p className="caption bad">That isn't a valid name.</p>}
        {tag ? (
          <TextField placeholder="Message (optional: makes an annotated tag)" aria-label="Tag message" value={note} onChange={(e) => setNote(e.target.value)} />
        ) : (
          <div className="row">
            <Toggle on={checkout} onChange={setCheckout} label="Check out the new branch" />
            <span>Check out the new branch</span>
          </div>
        )}
        <div className="row">
          <span className="spacer" />
          <Button onClick={close}>Cancel</Button>
          <Button variant="default" type="submit" busy={busy} disabled={!valid}>{tag ? "Create tag" : "Create branch"}</Button>
        </div>
      </form>
    </Frame>
  );
}
