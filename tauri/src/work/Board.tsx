// Whether this repository's tasks are shared on a Vercel Board, and the way to change that: edits `.factory/board.yml`, and says
// plainly what leaves the machine. `BoardSetup.swift`.

import { useEffect, useState, type ReactNode } from "react";
import * as api from "../lib/api";
import { useAsync } from "../lib/hooks";
import { useSlice } from "../lib/store";
import { run } from "../lib/ui";
import { Button, Checkbox, Icon, Sheet, Spinner, TextField, Toggle, cx } from "../components";
import { boardYaml } from "./util";

/** One small button for a page header. */
export function BoardShareButton() {
  const board = useSlice("board");
  const mac = useSlice("settings").platform === "macos";
  const [setup, setSetup] = useState(false);
  const { config, identity, lastError } = board;
  useEffect(() => {
    if (config.enabled && !identity) void run(api.checkBoard());
  }, [JSON.stringify(config)]);
  return (
    <>
      <Button
        variant="ghost"
        size="sm"
        icon={config.enabled ? "antenna.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right.slash"}
        className={config.enabled ? (lastError ? "warn" : "good") : "dim"}
        title={config.enabled ? (lastError ?? identity ?? "Tasks are shared on a Vercel Board.") : `Tasks stay on this ${mac ? "Mac" : "computer"}. Share them on a Vercel Board so teammates and other agents see them.`}
        onClick={() => setSetup(true)}
      >
        {config.enabled ? "Shared" : "Share"}
      </Button>
      {setup && <BoardSetupSheet onClose={() => setSetup(false)} />}
    </>
  );
}

const Row = ({ label, children }: { label: string; children: ReactNode }) => (
  <div className="row" style={{ gap: 12 }}>
    <span className="strong" style={{ width: 84, flex: "none" }}>{label}</span>
    <div style={{ width: 240 }}>{children}</div>
  </div>
);

export function BoardSetupSheet({ onClose }: { onClose: () => void }) {
  const board = useSlice("board");
  const [form, setForm] = useState(board.config);
  const set = (patch: Partial<typeof form>) => setForm((f) => ({ ...f, ...patch }));
  const text = boardYaml(form);
  const problems = useAsync(() => api.boardParse(text), [text]).data?.problems ?? [];
  const field = (key: "channel" | "profile" | "name" | "scope", label: string, placeholder: string) => (
    <Row label={label}><TextField value={form[key]} aria-label={label} placeholder={placeholder} disabled={!form.enabled} onChange={(e) => set({ [key]: e.target.value })} /></Row>
  );
  return (
    <Sheet label="Share tasks on a Vercel Board" width={580} onClose={onClose}>
      <div className="col" style={{ gap: 14, padding: 22 }}>
        <h2 className="title">Share tasks on a Vercel Board</h2>
        <div className="inset col" style={{ gap: 6, padding: 10 }}>
          <span className="strong">What is sent</span>
          <span className="caption dim">Each task's title, brief, the agent's questions, your answers and a one-line result go to your team's board on Vercel, under the name below. Diffs, code and reports are not sent, and secrets are removed from the text first. Everyone on the Vercel team can read the channel unless you close it there.</span>
        </div>
        <div className="row"><Toggle on={form.enabled} onChange={(enabled) => set({ enabled })} label="Share this repository's tasks" /><span>Share this repository's tasks</span></div>
        <div className="col" style={{ gap: 14, opacity: form.enabled ? 1 : 0.5 }}>
          {field("channel", "Channel", "factory")}
          {field("profile", "Write as", "forkhand")}
          {field("name", "Board", "The team's default board")}
          {field("scope", "Team", "Your default team")}
          <div className="row">
            <Checkbox state={form.shareToPlatforms} label="Also send to the Slack, GitHub or Linear threads the board syncs with" onChange={() => form.enabled && set({ shareToPlatforms: !form.shareToPlatforms })} />
            <span>Also send to the Slack, GitHub or Linear threads the board syncs with</span>
          </div>
        </div>
        {problems.map((p) => <span key={p} className="caption bad">{p}</span>)}
        {form.enabled && (
          <div className={cx("row caption", board.lastError ? "warn" : "good")}>
            {board.checking ? <Spinner /> : board.lastError ? <><Icon name="exclamationmark.triangle" />{board.lastError}</> : board.identity ? <><Icon name="checkmark.circle" />{board.identity}</> : null}
          </div>
        )}
        <span className="caption faint">Saved as .factory/board.yml in the repository, so turning it on is a change your team can review.</span>
        <div className="row">
          <Button
            disabled={!form.enabled || problems.length > 0 || board.checking}
            title="Asks the board who you are. Nothing is posted."
            onClick={() => void run(api.checkBoard(text))}
          >
            Check the connection
          </Button>
          <span className="spacer" />
          <Button onClick={onClose}>Cancel</Button>
          <Button variant="default" disabled={problems.length > 0} onClick={() => { void run(api.saveBoardConfig(text)); onClose(); }}>Save</Button>
        </div>
      </div>
    </Sheet>
  );
}
