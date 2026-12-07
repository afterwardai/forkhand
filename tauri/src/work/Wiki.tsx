// A wiki written from the code, shown as the interactive web page it is. Agents read the same pages as context for plans and
// implementation. `WikiView.swift`.

import { useEffect, useState } from "react";
import * as api from "../lib/api";
import { useAsync } from "../lib/hooks";
import { useSetting } from "../lib/settings";
import { catalog, useSlice } from "../lib/store";
import type { RunSummary } from "../lib/types";
import { copy, run, showInRuns } from "../lib/ui";
import { Button, Icon, Menu, Pill, ReportFrame, Spinner } from "../components";
import { providerReady, relative, wikiMarkdown } from "./util";
import "./work.css";

export function Wiki() {
  const wiki = useSlice("wiki");
  const runs = useSlice("runs").runs;
  const settings = useSlice("settings");
  const repo = useSlice("repo").repo;
  const [theme] = useSetting("appTheme", catalog().standardTheme);
  const [copied, setCopied] = useState(false);
  const pages = wiki.pages;
  const written = runs.find((r) => r.kind === "wiki" && r.status === "done");
  const building = runs.find((r) => r.kind === "wiki" && (r.status === "running" || r.status === "queued"));
  const ready = providerReady(settings);
  const mac = settings.platform === "macos";
  const inRepo = wiki.inRepo;

  useEffect(() => {
    if (repo) void run(api.loadWikiVault());
  }, [repo?.path]);
  const html = useAsync(async () => (pages.length ? api.wikiHtml(theme) : ""), [pages, theme, written?.id]).data;
  useEffect(() => {
    if (!copied) return;
    const t = setTimeout(() => setCopied(false), 2000);
    return () => clearTimeout(t);
  }, [copied]);

  return (
    <div className="col" style={{ height: "100%", gap: 0 }}>
      <header className="row wrap" style={{ flex: "none", gap: 10, padding: "8px 24px", minHeight: 50, borderBottom: "1px solid var(--border)" }}>
        <h1 className="title">Wiki</h1>
        {repo && <Pill color="var(--faint)">{repo.displayName}</Pill>}
        <span className="spacer" />
        {written?.finishedAt && <span className="caption faint nowrap">Refreshed {relative(written.finishedAt)}</span>}
        {building && <Spinner />}
        {pages.length > 0 && (
          <>
            <Button icon={copied ? "checkmark" : "doc.on.doc"} onClick={() => { void copy(wikiMarkdown(pages)); setCopied(true); }}>{copied ? "Copied" : "Copy as markdown"}</Button>
            <Button icon="safari" onClick={() => void run(api.openWiki())}>Open in browser</Button>
            <Button icon="square.and.arrow.down" onClick={() => void run(api.saveWiki())}>Save HTML…</Button>
            <Menu
              align="end"
              items={[
                { title: "Open in Obsidian", onSelect: () => void run(api.openWikiInObsidian()) },
                { title: mac ? "Show the vault in Finder" : "Show the vault folder", onSelect: () => void run(api.revealWikiVault()) },
                { title: "Read the vault again", onSelect: () => void run(api.loadWikiVault()) },
                "divider",
                { title: mac ? "Keep the vault on this Mac" : "Keep the vault on this computer", checked: !inRepo, onSelect: () => void run(api.setWikiVaultInRepo(false)) },
                { title: "Keep the vault in the repository (docs/wiki)", checked: inRepo, onSelect: () => void run(api.setWikiVaultInRepo(true)) },
              ]}
              trigger={({ toggle }) => (
                <Button icon="folder" title="The wiki is a folder of Markdown notes that Obsidian opens. Notes you edit or add there show up here." onClick={toggle}>
                  Vault <Icon name="chevron.down" size={10} />
                </Button>
              )}
            />
          </>
        )}
        <Button variant={pages.length === 0 ? "default" : "secondary"} disabled={!!building || !ready} onClick={() => void run(api.runJob({ kind: "wiki" }))}>
          {pages.length === 0 ? "Write the wiki" : "Refresh"}
        </Button>
      </header>
      {pages.length === 0 ? <Empty building={building} ready={ready} /> : (
        <div className="fill">{html && <ReportFrame html={html} title={`Wiki of ${repo?.displayName ?? "this repository"}`} style={{ display: "block" }} />}</div>
      )}
    </div>
  );
}

function Empty({ building, ready }: { building: RunSummary | undefined; ready: boolean }) {
  return (
    <div className="empty">
      <Icon name="books.vertical" size={28} className="faint" />
      <h3>{building ? "An agent is reading the repository…" : "No wiki yet"}</h3>
      <p style={{ maxWidth: 460 }}>It writes an overview, the architecture as a diagram you can click through, getting started, a glossary and a page for each package, as one web page with search. Plan and Implement runs read these pages first.</p>
      {!ready && <span className="caption warn">Add an API key in Settings first.</span>}
      {building && <Button onClick={() => showInRuns(building.id)}>Watch it work</Button>}
    </div>
  );
}
