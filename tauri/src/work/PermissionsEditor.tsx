// The permissions form, for the whole app (Settings) or for one agent (its edit page): a YOLO switch and a list of commands and
// tools the agent may use without asking. A background agent has nobody to ask, so anything it needs and does not have here is
// refused. `PermissionsView.swift`.

import { useState } from "react";
import * as api from "../lib/api";
import { tint } from "../lib/format";
import { useAsync } from "../lib/hooks";
import { catalog } from "../lib/store";
import type { AgentPermissions } from "../lib/types";
import { run } from "../lib/ui";
import { Button, Chip, Icon, IconButton, Sheet, TextField, Toggle } from "../components";
import "./work.css";

interface Props {
  permissions: AgentPermissions;
  onChange: (next: AgentPermissions) => void;
  /** Set for one agent's own form; left out for the whole app's. */
  agentName?: string;
  /** The app-wide YOLO switch is on, so an agent's own switch changes nothing until it is turned off. */
  appYolo?: boolean;
}

export function PermissionsEditor({ permissions, onChange, agentName, appYolo }: Props) {
  const app = agentName === undefined;
  const [confirm, setConfirm] = useState(false);
  return (
    <div className="col" style={{ gap: 16 }}>
      <div className="col" style={{ padding: 12, borderRadius: "var(--radius-lg)", background: permissions.yolo ? tint("var(--danger)", 8) : undefined, border: `1px solid ${permissions.yolo ? tint("var(--danger)", 40) : "var(--border)"}` }}>
        <div className="row" style={{ alignItems: "flex-start", gap: 12 }}>
          <div className="col fill" style={{ gap: 3 }}>
            <div className="row" style={{ gap: 6 }}>
              <Icon name="bolt.fill" size={12} className={permissions.yolo ? "bad" : "faint"} />
              <span style={{ fontWeight: 600 }}>YOLO mode</span>
              {permissions.yolo && <span className="micro bad">on</span>}
            </div>
            <span className="caption dim">
              {app ? "Skips every permission check for all agents. They run any command and edit any file without asking."
                : "Skips every permission check for this agent only. It runs any command and edits any file without asking."}
            </span>
          </div>
          <Toggle label="YOLO mode" on={permissions.yolo} onChange={(on) => (on ? setConfirm(true) : onChange({ ...permissions, yolo: false }))} />
        </div>
        {appYolo && !app && <span className="caption warn">YOLO is on for the whole app, so this agent skips checks whatever this says.</span>}
      </div>
      <div className="hline muted" />
      <Allowed permissions={permissions} onChange={onChange} app={app} />
      {!app && (
        <>
          <div className="hline muted" />
          <EditPaths permissions={permissions} onChange={onChange} />
        </>
      )}
      {confirm && (
        <Sheet label="Turn on YOLO mode" width={440} onClose={() => setConfirm(false)}>
          <div className="col" style={{ padding: 20, gap: 10 }}>
            <h2 className="headline">Turn on YOLO mode for {agentName ?? "every agent"}?</h2>
            <p className="dim">
              {app ? "Every agent" : "This agent"} will run any command and edit any file without asking, in your repository or its worktree. Nothing is pushed for you, but a command can still reach outside the repository, such as the network or your home folder. Use it only for work you trust.
            </p>
            <div className="row" style={{ justifyContent: "flex-end" }}>
              <Button onClick={() => setConfirm(false)}>Cancel</Button>
              <Button variant="destructive" onClick={() => { onChange({ ...permissions, yolo: true }); setConfirm(false); }}>Turn on YOLO</Button>
            </div>
          </div>
        </Sheet>
      )}
    </div>
  );
}

type Part = Pick<Props, "permissions" | "onChange">;

function Allowed({ permissions, onChange, app }: Part & { app: boolean }) {
  const [draft, setDraft] = useState("");
  const parsed = useAsync(async () => ({ draft, rules: (await api.permissionRules(draft)).rules }), [draft]).data;
  const rules = parsed?.draft === draft ? parsed.rules : undefined;
  const cautions = useAsync(async () => {
    const answer = await api.permissionCautions(permissions.allow);
    return new Map(permissions.allow.map((r, i) => [r, answer[i]]));
  }, [permissions.allow.join("\n")]).data;
  const allow = (add: string[]) => onChange({ ...permissions, allow: [...permissions.allow, ...add.filter((r) => !permissions.allow.includes(r))] });
  const add = async () => {
    const found = (await run(api.permissionRules(draft)))?.rules ?? [];
    if (found.length === 0) return;
    allow([...new Set(found.map((r) => r.rule))]);
    setDraft("");
  };
  const open = catalog().permissionSuggestions.filter(([, rule]) => !permissions.allow.includes(rule));
  return (
    <div className="col" style={{ gap: 10 }}>
      <div className="row"><span style={{ fontWeight: 600 }}>Always allowed</span><span className="micro faint nums">{permissions.allow.length}</span></div>
      <span className="caption dim">
        {app ? "Commands and tools any agent may use without asking, on top of the read-only git commands every job already has."
          : "Commands and tools only this agent may use without asking, on top of the app's list and the read-only git commands every job has."}
      </span>
      {permissions.allow.length === 0 ? <span className="caption faint">Nothing extra yet.</span> : (
        <div className="inset">
          {permissions.allow.map((rule) => (
            <div key={rule} className="row work-line" style={{ height: 30, padding: "0 10px" }}>
              <span className="mono selectable truncate" title={rule}>{rule}</span>
              {cautions?.get(rule) && <Chip tone="warn">{cautions.get(rule)}</Chip>}
              <span className="spacer" />
              <IconButton icon="xmark" size={11} help="Stop allowing this" aria-label={`Remove ${rule}`} onClick={() => onChange({ ...permissions, allow: permissions.allow.filter((r) => r !== rule) })} />
            </div>
          ))}
        </div>
      )}
      <div className="row">
        <TextField className="mono" value={draft} aria-label="Command to allow" placeholder="git fetch   or   Bash(npm run test:*)" onChange={(e) => setDraft(e.target.value)} onKeyDown={(e) => { if (e.key === "Enter") { e.preventDefault(); void add(); } }} />
        <Button variant="outline" disabled={!rules?.length} onClick={() => void add()}>Add</Button>
      </div>
      {draft.trim() !== "" && rules?.length === 0 && <span className="caption bad">That is not one command. Put each command on its own line, without && or |.</span>}
      {open.length > 0 && (
        <div className="col" style={{ gap: 6 }}>
          <span className="caption faint">Commonly needed</span>
          <div className="row wrap" style={{ gap: 6 }}>
            {open.map(([label, rule]) => (
              <Button key={rule} variant="outline" size="xs" icon="plus" className="mono" title={`Allow ${rule}`} aria-label={`Allow ${label}`} onClick={() => allow([rule])}>{label}</Button>
            ))}
          </div>
        </div>
      )}
      <span className="caption faint">Rules are Claude Code's: Bash(git fetch:*) allows git fetch with any arguments. Pushing is never offered here; add it yourself if you want it.</span>
    </div>
  );
}

/** Where it may write. */
function EditPaths({ permissions, onChange }: Part) {
  const [draft, setDraft] = useState("");
  const parsed = useAsync(async () => ({ draft, path: (await api.permissionRules(draft)).path }), [draft]).data;
  const clean = parsed?.draft === draft ? parsed.path : undefined;
  const paths = permissions.editPaths ?? [];
  const add = async () => {
    const path = (await run(api.permissionRules(draft)))?.path;
    if (!path) return;
    if (!paths.includes(path)) onChange({ ...permissions, editPaths: [...paths, path] });
    setDraft("");
  };
  return (
    <div className="col" style={{ gap: 10 }}>
      <span style={{ fontWeight: 600 }}>Where it may write</span>
      <span className="caption dim">
        {paths.length === 0 ? "Any file in its worktree. Add a path to limit it: anything else is refused, not just discouraged."
          : "Only these. An edit anywhere else is refused, and shows up in Decide so you can allow it."}
      </span>
      {paths.length > 0 && (
        <div className="row wrap" style={{ gap: 6 }}>
          {paths.map((p) => (
            <span key={p} className="inset row mono" style={{ gap: 6, height: 24, padding: "0 8px" }}>
              {p}
              <button type="button" className="faint" aria-label={`Remove ${p}`} onClick={() => onChange({ ...permissions, editPaths: paths.filter((x) => x !== p) })}><Icon name="xmark" size={10} /></button>
            </span>
          ))}
        </div>
      )}
      <div className="row">
        <TextField className="mono" value={draft} aria-label="Path it may write" placeholder="docs/**   or   rs/api-gateway/src/*.rs" onChange={(e) => setDraft(e.target.value)} onKeyDown={(e) => { if (e.key === "Enter") { e.preventDefault(); void add(); } }} />
        <Button variant="outline" disabled={!clean} onClick={() => void add()}>Add</Button>
      </div>
      {draft.trim() !== "" && clean === null && <span className="caption bad">Use a path inside the repository, such as docs/**. No leading slash, no “..”.</span>}
    </div>
  );
}
