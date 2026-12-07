// A list of changed files beside the diff of the chosen one, wherever changes are shown outside a pull request.
// `WorktreeBar.swift` (DiffBrowser).

import { useState } from "react";
import { DiffView, Spinner } from "../components";
import { baseName } from "../lib/format";
import type { FileDiff } from "../lib/types";
import "./repo.css";

export function DiffBrowser({ files, loading }: { files: FileDiff[]; loading?: boolean }) {
  const [chosen, setChosen] = useState<string | null>(null);
  const current = files.find((f) => f.path === chosen) ?? files[0];
  return (
    <div className="repo-fill repo-split">
      <div className="scroll" style={{ width: 260, flex: "none", background: "var(--card)", borderRight: "1px solid var(--border)" }}>
        {files.map((f) => (
          <button
            key={f.path}
            type="button"
            className={`row action-row mono nums${f.path === current?.path ? " selected" : ""}`}
            style={{ width: "100%", height: 27, padding: "0 12px", borderRadius: 0 }}
            title={f.path}
            onClick={() => setChosen(f.path)}
          >
            <span className="truncate" style={{ fontFamily: "var(--font-ui)" }}>{baseName(f.path)}</span>
            <span className="spacer" />
            <span className="good">+{f.additions}</span>
            <span className="bad">−{f.deletions}</span>
          </button>
        ))}
      </div>
      <div className="repo-fill col" style={{ gap: 0, flex: "1 1 0" }}>
        {current ? (
          <DiffView key={current.path} file={current} />
        ) : loading ? (
          <div className="empty">
            <Spinner />
            <span className="caption">Reading the changes…</span>
          </div>
        ) : (
          <div className="empty caption">Nothing changed.</div>
        )}
      </div>
    </div>
  );
}
