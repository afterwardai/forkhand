// What each agent may do, side by side: whether it may edit, where, which extra commands it may run, and whether the checks are
// off. The settings themselves are on each agent's page and in Settings; this is where they are compared. `AccessView.swift`.

import { tint } from "../lib/format";
import { useSlice } from "../lib/store";
import type { FactoryAgent } from "../lib/types";
import { go, setUi, showAgentsTab } from "../lib/ui";
import { Button, Chip, Icon } from "../components";
import "./work.css";

const mono = (text: string) => <span key={text} className="inset mono truncate" style={{ padding: "0 6px", lineHeight: "18px", maxWidth: "100%" }} title={text}>{text}</span>;

export function Access() {
  const global = useSlice("settings").globalPermissions;
  const agents = useSlice("team").agents;
  const n = global.allow.length;
  return (
    <div className="work-scroll">
      <div className="col" style={{ gap: 18, padding: 24, maxWidth: 1000 }}>
        <div className="col" style={{ gap: 4 }}>
          <h1 className="title">Access</h1>
          <p className="dim" style={{ maxWidth: 680 }}>What each agent may do without asking. A run gets the app's rules, then its agent's, then whatever you approved for that run. Anything else is refused and waits in Decide.</p>
        </div>
        <div className="row" style={{ gap: 12, padding: 14, borderRadius: "var(--radius-lg)", background: global.yolo ? tint("var(--danger)", 8) : "var(--card)", border: `1px solid ${global.yolo ? tint("var(--danger)", 40) : "var(--border)"}` }}>
          <Icon name={global.yolo ? "bolt.fill" : "checkmark.shield"} size={16} className={global.yolo ? "bad" : "good"} />
          <div className="col fill" style={{ gap: 2 }}>
            <span className="strong">{global.yolo ? "Every agent skips permission checks (YOLO)" : "Permission checks are on for every agent"}</span>
            <span className="caption dim">{n} command{n === 1 ? "" : "s"} allowed for everyone, besides the read-only git commands every job has.</span>
          </div>
          <Button variant="outline" size="sm" onClick={() => go("settings")}>Change in Settings</Button>
        </div>
        <div className="card" style={{ overflow: "hidden" }}>
          <div className="work-grid caption dim" style={{ fontWeight: 600, background: "var(--card)", borderBottom: "1px solid var(--border)", padding: "6px 14px" }}>
            <span>Agent</span><span>May edit</span><span>Extra commands</span><span />
          </div>
          {agents.map((a) => <Row key={a.id} agent={a} />)}
        </div>
      </div>
    </div>
  );
}

function Row({ agent: a }: { agent: FactoryAgent }) {
  const p = a.permissions;
  const paths = p?.editPaths ?? [];
  const allow = p?.allow ?? [];
  return (
    <div className="work-grid">
      <div className="row" style={{ alignItems: "flex-start" }}>
        <Icon name={a.icon} size={13} className="agent" />
        <div className="col fill" style={{ gap: 1 }}>
          <span className="strong truncate">{a.name}</span>
          {a.paused && <span className="caption faint">Paused</span>}
        </div>
      </div>
      <div className="row wrap caption" style={{ gap: 4 }}>
        {!a.canEdit ? <span className="faint">Nothing: it reads and reports</span> : paths.length === 0 ? <span>Any file in its worktree</span> : paths.map(mono)}
      </div>
      <div className="row wrap caption" style={{ gap: 4 }}>
        {p?.yolo ? <Chip tone="bad" icon="bolt.fill">YOLO: checks off</Chip>
          : allow.length === 0 ? <span className="faint">None of its own</span>
          : <>{allow.slice(0, 4).map(mono)}{allow.length > 4 && <span className="faint">+{allow.length - 4}</span>}</>}
      </div>
      <Button variant="ghost" size="sm" onClick={() => { setUi({ teamDraft: { agent: a, isNew: false } }); showAgentsTab("team"); }}>Edit</Button>
    </div>
  );
}
