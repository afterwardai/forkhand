// One commit in a pull or push preview, and the parts the two previews share. `PushPreviewView.swift`.

import { Avatar, Icon } from "../components";
import { tint } from "../lib/format";
import type { CommitStat } from "../lib/types";
import { agoWords } from "./logic";
import "./repo.css";

function CommitStatRow({ c }: { c: CommitStat }) {
  const a = c.attribution;
  const who = a.model ?? a.agent ?? "Agent-assisted";
  return (
    <div className="repo-stat-row">
      <Avatar login={c.name} email={c.email} size={24} />
      <div className="col fill" style={{ gap: 3 }}>
        <span className="strong truncate">{c.subject || "(no message)"}</span>
        <span className="row micro dim" style={{ fontWeight: 400 }}>
          <span className="truncate">{c.name}</span>
          {(a.role === "agent" || a.role === "assisted") && <span title={who} style={{ color: "var(--done)", display: "flex" }}><Icon name="sparkle" size={9} bold label={who} /></span>}
          <span className="nowrap">{agoWords(c.date)}</span>
          <span className="mono faint">{c.hash.slice(0, 7)}</span>
        </span>
      </div>
      {c.files > 0 && (
        <span className="row micro nums" style={{ gap: 5 }}>
          <span className="good">+{c.additions}</span>
          <span className="bad">−{c.deletions}</span>
        </span>
      )}
    </div>
  );
}

export function CommitStatList({ commits, total }: { commits: CommitStat[]; total: number }) {
  const hidden = Math.max(0, total - commits.length);
  return (
    <div className="scroll" style={{ maxHeight: 300, borderTop: "1px solid var(--border)" }}>
      {commits.map((c) => <CommitStatRow key={c.hash} c={c} />)}
      {hidden > 0 && <div className="caption dim" style={{ padding: 10 }}>and {hidden} more older commits</div>}
    </div>
  );
}

export function RangeSummary({ commits, files, additions, deletions }: { commits: number; files: number; additions: number; deletions: number }) {
  return (
    <div className="row nums" style={{ gap: 12 }}>
      <span style={{ fontWeight: 600 }}>{commits} commit{commits === 1 ? "" : "s"}</span>
      <span className="dim">{files} file{files === 1 ? "" : "s"}</span>
      <span className="row" style={{ gap: 6 }}>
        <span className="good">+{additions}</span>
        <span className="bad">−{deletions}</span>
      </span>
    </div>
  );
}

export function Notice({ tone, icon = "exclamationmark.triangle.fill", children }: { tone: "warning" | "danger" | "accent"; icon?: string; children: React.ReactNode }) {
  const color = `var(--${tone})`;
  return (
    <div className="repo-notice" style={{ background: tint(color, 10), borderColor: tint(color, 40) }}>
      <Icon name={icon} size={13} style={{ color }} />
      <span>{children}</span>
    </div>
  );
}

export function PreviewHeader({ title, target, checking }: { title: string; target: string | undefined; checking: boolean }) {
  return (
    <div className="row" style={{ padding: "0 14px", height: 40, flex: "none", borderBottom: "1px solid var(--border)" }}>
      <span style={{ fontWeight: 600 }}>{title}</span>
      {target && <span className="branch-ref truncate">{target}</span>}
      <span className="spacer" />
      {checking && (
        <>
          <span className="spinner" role="status" aria-label="Checking" />
          <span className="caption dim">Checking…</span>
        </>
      )}
    </div>
  );
}
