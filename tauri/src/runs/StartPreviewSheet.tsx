// Asking to start agents on one or more pull requests. Nothing starts until the sheet says what will happen and you agree.
// `StartPreview.swift`.

import { useEffect, useState } from "react";
import { Button, Sheet } from "../components";
import * as api from "../lib/api";
import { dollars } from "../lib/format";
import { useAsync } from "../lib/hooks";
import { catalog, useSlice } from "../lib/store";
import type { JobKind } from "../lib/types";
import { run as attempt } from "../lib/ui";
import "./common";
import { providerReady, ruleCommand } from "./logic";

const Row = ({ label, children }: { label: string; children: React.ReactNode }) => (
  <div className="runs-ask">
    <span>{label}</span>
    <div className="fill">{children}</div>
  </div>
);

export function StartPreviewSheet({ kind, prs, onClose }: { kind: JobKind; prs: number[]; onClose: () => void }) {
  const open = useSlice("prs").pullRequests;
  const settings = useSlice("settings");
  const chosen = prs.flatMap((n) => open.find((p) => p.number === n) ?? []);
  const n = chosen.length;
  const title = catalog().jobKinds.find((k) => k.id === kind)?.title ?? kind;
  const preview = useAsync(() => api.startPreview(kind, n), [kind, n]).data;
  const [starting, setStarting] = useState(false);
  const ready = providerReady(null, settings);
  const canStart = ready && !!preview && n > 0 && !starting;

  const start = async () => {
    if (!canStart) return;
    setStarting(true);
    onClose();
    await attempt(api.confirmStart(kind, chosen.map((p) => p.number)));
  };

  // Return starts, as the button says.
  useEffect(() => {
    const key = (e: KeyboardEvent) => {
      if (e.key !== "Enter" || e.repeat || (e.target instanceof HTMLElement && e.target.closest("button, input, textarea"))) return;
      e.preventDefault();
      void start();
    };
    window.addEventListener("keydown", key);
    return () => window.removeEventListener("keydown", key);
  });

  const allowed = preview?.grants.allow ?? [];
  const spent = preview?.spent ?? 0;
  const total = preview?.total ?? 0;
  return (
    <Sheet label={`Start ${title}`} width={520} onClose={onClose}>
      <div className="col" style={{ padding: "18px 20px 8px", gap: 4 }}>
        <span className="headline">{n === 1 ? `${title} on #${chosen[0]!.number}?` : `Start ${n} agents?`}</span>
        <span className="dim runs-clamp2">{n === 1 ? chosen[0]!.title : `${title}, one agent on each.`}</span>
      </div>
      <div style={{ padding: "0 20px" }}>
        <Row label="Works on">
          <div className="col" style={{ gap: 3 }}>
            {chosen.slice(0, 4).map((p) => (
              <div key={p.number} className="row">
                <span className="mono faint">#{p.number}</span>
                <span className="truncate">{p.title}</span>
              </div>
            ))}
            {n > 4 && <span className="faint">and {n - 4} more</span>}
          </div>
        </Row>
        <Row label="Where">A new worktree for each, cut from the pull request's branch. Your checkout is not touched.</Row>
        <Row label="May run">
          {!preview ? "…" : allowed.length === 0 ? "Only what is allowed in Settings, which is nothing yet." : (
            <div className="row wrap" style={{ gap: 4 }}>
              {allowed.slice(0, 5).map((r) => <span key={r} className="runs-code">{ruleCommand(r)}</span>)}
              {allowed.length > 5 && <span className="faint">+{allowed.length - 5}</span>}
            </div>
          )}
        </Row>
        <Row label="Cannot">
          <div className="row wrap" style={{ gap: 4 }}>
            <span className="runs-code no">git push</span>
            <span className="runs-code no">gh pr merge</span>
          </div>
        </Row>
        <Row label="Cost">
          {preview ? (
            <div className="col" style={{ gap: 2 }}>
              <span>About {dollars(preview.each)} each. <b>{dollars(total)}</b> in all.</span>
              <span className={preview.overBudget ? "warn" : "faint"}>
                Today: {dollars(spent)} of {dollars(preview.cap)}, then {dollars(spent + total)}.{preview.overBudget ? " That is over your cap." : ""}
              </span>
            </div>
          ) : "…"}
        </Row>
      </div>
      <div className="row" style={{ padding: "14px 20px", borderTop: "1px solid var(--border)" }}>
        <span className="caption faint" style={{ flex: 1, minWidth: 0 }}>Nothing is pushed. You can discard each worktree afterwards.</span>
        <Button variant="outline" onClick={onClose}>Cancel</Button>
        <Button variant="default" disabled={!canStart} title={ready ? "" : "Add an API key in Settings first"} onClick={() => void start()}>
          {preview?.overBudget ? "Start anyway" : "Start"} <span className="mono">⏎</span>
        </Button>
      </div>
    </Sheet>
  );
}
