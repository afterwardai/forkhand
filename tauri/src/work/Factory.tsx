// The factory's rules as files in the repository: tasks, gates, triggers and budgets. Changing them is a reviewed change.
// `FactoryView.swift`.

import { useEffect, useRef, useState } from "react";
import * as api from "../lib/api";
import { dollars } from "../lib/format";
import { useAsync } from "../lib/hooks";
import { catalog, useSlice } from "../lib/store";
import { go, run } from "../lib/ui";
import { Box, Button, Icon, Pill, cx } from "../components";
import "./work.css";

export function Factory() {
  const factory = useSlice("factory");
  const repo = useSlice("repo").repo;
  const [path, setPath] = useState("tasks/review-pr.yml");
  const [text, setText] = useState("");
  const saved = factory.files[path] ?? "";
  const dirty = text !== saved;

  useEffect(() => {
    void run(api.loadFactory());
    void run(api.loadFactoryHistory());
  }, [repo?.path]);

  // Takes what is on disk when another file is chosen, and when the files change under an editor with nothing unsaved.
  const seen = useRef({ path: "", saved: "" });
  useEffect(() => {
    const before = seen.current;
    if (before.path !== path || text === before.saved) setText(saved);
    seen.current = { path, saved };
  }, [path, saved]);

  const problems = useAsync(() => api.factoryValidate(path, text), [path, text]).data ?? [];
  const empty = Object.keys(factory.files).length === 0 && repo !== null;
  const files = catalog().factory.files;
  const tasks = [...files.filter((f) => f.startsWith("tasks/")), ...factory.customJobs.filter((j) => !j.isGlobal).map((j) => `tasks/${j.id}.yml`)];

  const group = (title: string, list: string[]) => (
    <>
      <div className="caption faint" style={{ padding: "14px 18px 4px" }}>.factory/{title}</div>
      {list.map((f) => (
        <button key={f} type="button" className={cx("action-row row", f === path && "selected")} style={{ gap: 8, height: 25, flex: "none", margin: "0 8px 0 16px", padding: "0 10px" }} onClick={() => setPath(f)}>
          <Icon name="doc.text" size={13} className="faint" />
          <span className={cx("truncate", f !== path && "dim")} style={{ fontWeight: f === path ? 600 : 400 }}>{f.split("/").at(-1)}</span>
          {factory.files[f] === undefined && <span className="micro faint nowrap">not created</span>}
        </button>
      ))}
    </>
  );

  return (
    <div className="col" style={{ height: "100%", gap: 0 }}>
      <header className="row" style={{ flex: "none", gap: 10, padding: "0 24px", height: 56, borderBottom: "1px solid var(--border)" }}>
        <h1 className="title">Factory</h1>
        <span className="dim truncate">Tasks, gates and triggers live in the repository, so changing them is a reviewed change</span>
        <span className="spacer" />
        <Pill color={problems.length ? "var(--warning)" : "var(--success)"}>{problems.length ? `${problems.length} problem${problems.length === 1 ? "" : "s"}` : "Valid"}</Pill>
        <Button variant="default" disabled={!dirty || problems.length > 0} onClick={() => void run(api.saveFactoryFile(path, text))}>Save</Button>
      </header>
      {empty ? (
        <div className="empty">
          <Icon name="curlybraces" size={28} className="faint" />
          <h3>This repository has no .factory folder yet</h3>
          <p>Add starting files for the tasks, gates, triggers and budgets. Until then the app uses its own defaults.</p>
          <Button variant="default" onClick={() => void run(api.createFactoryDefaults())}>Create the starting files</Button>
        </div>
      ) : (
        <div className="work-split fill">
          <nav className="col scroll" style={{ width: 250, flex: "none", gap: 1, background: "var(--card)", borderRight: "1px solid var(--border)" }}>
            {group("tasks", tasks)}
            {group("rules", files.filter((f) => !f.startsWith("tasks/")))}
            <div className="caption faint" style={{ padding: "14px 18px 4px" }}>context</div>
            <button type="button" className="row dim action-row" style={{ gap: 8, height: 25, flex: "none", margin: "0 8px 0 16px", padding: "0 10px" }} onClick={() => go("wiki")}>
              <Icon name="books.vertical" size={13} />wiki/ (generated)
            </button>
          </nav>
          <div className="col fill" style={{ gap: 0, borderRight: "1px solid var(--border)" }}>
            <div className="row" style={{ height: 32, flex: "none", padding: "0 16px", background: "var(--card)", borderBottom: "1px solid var(--border)" }}>
              <span className="mono dim truncate">.factory/{path}</span>
              {dirty && <span className="dot warn" aria-label="Unsaved changes" role="img" />}
            </div>
            <textarea className="work-code" value={text} spellCheck={false} aria-label={`.factory/${path}`} onChange={(e) => setText(e.target.value)} />
            {problems.length > 0 && (
              <div className="col" style={{ flex: "none", gap: 3, padding: 10, background: "var(--card)" }}>
                {problems.map((p) => <div key={p} className="row caption warn" style={{ gap: 6 }}><Icon name="exclamationmark.triangle.fill" size={12} />{p}</div>)}
              </div>
            )}
          </div>
          <Summary />
        </div>
      )}
    </div>
  );
}

function Summary() {
  const factory = useSlice("factory");
  const c = factory.config;
  const row = (k: string, v: string) => <div className="row"><span className="dim">{k}</span><span className="spacer" /><span className="nums">{v}</span></div>;
  return (
    <aside className="col scroll" style={{ width: 360, flex: "none", gap: 14, padding: 13 }}>
      <Box title="What the factory does now">
        <div className="col" style={{ gap: 9, padding: 13 }}>
          {row("Agents at once", String(c.slots))}
          {row("Spend per day", dollars(c.dailyUSD))}
          {row("Budget per run", `$${c.perRunUSD.toFixed(2)}`)}
          {row("Tries before it stops", String(c.maxTries))}
          {!factory.hasBudgets && <span className="caption faint">No budgets.yml yet, so the app's own settings apply.</span>}
        </div>
      </Box>
      <Box title="Gates the agent can't edit">
        <div className="col" style={{ padding: 13 }}>
          {c.gates.map((g) => (
            <div key={g.name + g.paths.join()} className="row">
              <span className="dot good" />
              <span className="truncate">{g.name}</span>
              <span className="spacer" />
              <span className="caption faint truncate" title={g.note}>{g.note}</span>
            </div>
          ))}
          <span className="caption dim">Read from the base branch, so a PR can't loosen its own rules.</span>
        </div>
      </Box>
      <Box title="History">
        <div className="col selectable" style={{ padding: 13 }}>
          {factory.history.length === 0 && <span className="caption faint">No commits touch .factory/ yet.</span>}
          {factory.history.map((line) => {
            const [hash, subject, author, when] = line.split("|");
            return when === undefined ? null : (
              <div key={line}>
                <span className="mono info">{hash}</span>  <span>{subject}</span>  <span className="micro faint">{author} · {when}</span>
              </div>
            );
          })}
        </div>
      </Box>
    </aside>
  );
}
