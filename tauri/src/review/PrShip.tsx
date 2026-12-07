// What a pull request has on this computer that GitHub doesn't, and the things you do about it. `LocalWorkState.swift` (PRShip,
// CommitLocalSheet). Three shapes: `chips` says it and offers Commit and Push beside it (a table row); `menu` is every way to ship
// it behind one button; `bar` is both, written out (the page).

import { useState } from "react";
import { Button, Icon, IconButton, Menu, Sheet, TextArea, type MenuEntry } from "../components";
import * as api from "../lib/api";
import { plural } from "../lib/format";
import { useSlice } from "../lib/store";
import type { LocalWork, PullRequest } from "../lib/types";
import { run } from "../lib/ui";
import { tilde } from "./logic";
import { ConfirmSheet, perform, useMergeMenu } from "./shared";

const uncommittedText = (w: LocalWork) => (w.uncommitted > 0 ? plural(w.uncommitted, "uncommitted file") : null);
const unpushedText = (w: LocalWork) => (w.unpushed > 0 ? `${plural(w.unpushed, "commit")} not pushed` : null);
const summary = (w: LocalWork) => [uncommittedText(w), unpushedText(w)].filter(Boolean).join(", ");

export function PrShip({ pr, style = "chips" }: { pr: PullRequest; style?: "chips" | "menu" | "bar" }) {
  const held = useSlice("repo").localWork[pr.head];
  const busy = useSlice("prs").actionBusy[pr.number] !== undefined;
  const work = held && (held.uncommitted > 0 || held.unpushed > 0) ? held : null;
  const [committing, setCommitting] = useState(false);
  const [pushing, setPushing] = useState(false);
  const merge = useMergeMenu(pr, work ? `This Mac still has ${summary(work)}, which won't be part of the merge. ` : "");

  const buttons = (w: LocalWork, size: "xs" | "sm") => (
    <>
      {w.uncommitted > 0 && <Button variant="outline" size={size} disabled={busy} title="Commit the changed files in this pull request's worktree" onClick={() => setCommitting(true)}>Commit…</Button>}
      {w.unpushed > 0 && <Button variant="outline" size={size} disabled={busy} title={`Push to ${pr.head} on origin`} onClick={() => setPushing(true)}>Push {plural(w.unpushed, "commit")}</Button>}
    </>
  );

  let body = null;
  if (style === "chips" && work) {
    body = (
      <div className="row wrap" style={{ gap: 6 }}>
        {work.uncommitted > 0 && (
          <span className="row micro nums warn" style={{ gap: 3 }} title={`${uncommittedText(work)}${work.path ? ` in ${work.path}` : ""}`}>
            <Icon name="pencil" size={11} />{work.uncommitted} uncommitted
          </span>
        )}
        {work.unpushed > 0 && (
          <span className="row micro nums info" style={{ gap: 3 }} title={unpushedText(work) ?? ""}>
            <Icon name="arrow.up" size={11} />{work.unpushed} not pushed
          </span>
        )}
        {buttons(work, "xs")}
      </div>
    );
  } else if (style === "bar" && work) {
    body = (
      <div className="row wrap" style={{ gap: 10, padding: 12, borderRadius: "var(--radius-lg)", background: "color-mix(in srgb, var(--warning) 8%, transparent)" }}>
        <Icon name="laptopcomputer" className="warn" />
        <div className="col fill" style={{ gap: 2, flexBasis: 220 }}>
          <span className="strong">This Mac has work GitHub doesn't</span>
          <span className="caption dim">{summary(work)}{work.path ? ` in ${tilde(work.path)}` : ""}</span>
        </div>
        {buttons(work, "sm")}
      </div>
    );
  } else if (style === "menu") {
    const items: MenuEntry[] = [
      ...(work
        ? [
            ...(work.uncommitted > 0 ? [{ title: `Commit ${plural(work.uncommitted, "file")}…`, onSelect: () => setCommitting(true) }] : []),
            ...(work.unpushed > 0 ? [{ title: `Push ${plural(work.unpushed, "commit")}`, onSelect: () => setPushing(true) }] : []),
            "divider" as const,
          ]
        : []),
      ...(pr.isDraft ? [{ title: "Mark ready for review", onSelect: () => perform(pr.number, "ready") }] : merge.items.filter((i) => i !== "divider")),
    ];
    body = <Menu align="end" items={items} trigger={({ toggle }) => <IconButton icon="ellipsis" help="Commit, push, merge or queue this pull request" disabled={busy} onClick={toggle} />} />;
  }

  return (
    // Menus and sheets are drawn elsewhere, but their clicks still reach the row this sits in.
    <div onClick={(e) => e.stopPropagation()} onContextMenu={(e) => e.stopPropagation()} style={{ display: "contents" }}>
      {body}
      {committing && <CommitLocalSheet pr={pr} onClose={() => setCommitting(false)} />}
      {pushing && (
        <ConfirmSheet title={`Push ${held?.unpushed ?? 0} commit(s) to ${pr.head}?`} confirm="Push" onClose={() => setPushing(false)}
          message="A plain push to origin. Git refuses it if the branch has moved on GitHub; nothing is forced."
          onConfirm={() => void run(api.pushLocal(pr.number))} />
      )}
      {merge.element}
    </div>
  );
}

/** A message for the commit, then Commit, or Commit and push. */
function CommitLocalSheet({ pr, onClose }: { pr: PullRequest; onClose: () => void }) {
  const work = useSlice("repo").localWork[pr.head];
  const [message, setMessage] = useState("");
  const ok = message.trim() !== "";
  const commit = (push: boolean) => {
    void run(api.commitLocal(pr.number, message, push));
    onClose();
  };
  return (
    <Sheet label={`Commit to ${pr.head}`} onClose={onClose} width={460}>
      <div className="review-sheet">
        <h3 className="headline">Commit to {pr.head}</h3>
        <p className="caption dim">{(work && uncommittedText(work)) ?? "Changes"} in {tilde(work?.path ?? "")}. Every changed file is included.</p>
        <TextArea autoFocus rows={4} aria-label="Commit message" value={message} onChange={(e) => setMessage(e.target.value)} />
        <div className="row">
          <span className="spacer" />
          <Button variant="outline" onClick={onClose}>Cancel</Button>
          <Button disabled={!ok} onClick={() => commit(false)}>Commit</Button>
          <Button variant="default" disabled={!ok} onClick={() => commit(true)}>Commit and push</Button>
        </div>
      </div>
    </Sheet>
  );
}
