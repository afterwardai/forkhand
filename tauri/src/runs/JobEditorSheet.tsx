// Create, copy and edit the jobs agents run. They are saved in `.factory/tasks/` so a team shares them like code.
// `JobEditor.swift` (JobEditorSheet).

import { useState } from "react";
import { Button, GroupLabel, Icon, Menu, SegmentedTabs, Sheet, TextArea, TextField, Toggle, type MenuEntry, thisComputer } from "../components";
import * as api from "../lib/api";
import { baseName } from "../lib/format";
import { useAsync } from "../lib/hooks";
import { catalog, getSlice, useSlice } from "../lib/store";
import type { JobKind, JobTemplate } from "../lib/types";
import { run as attempt } from "../lib/ui";
import { cost } from "./common";
import { uniqueId } from "./logic";

const icons = ["sparkles", "lock.shield", "checklist", "text.bubble", "wand.and.rays", "checkmark.seal", "doc.text", "gauge.with.needle",
  "externaldrive.badge.checkmark", "trash.slash", "books.vertical", "hammer", "eye", "ladybug", "bolt", "flag", "magnifyingglass", "wrench.and.screwdriver"];

/** The built-in jobs whose instructions can be copied, by the icon their copy carries. */
const copies: Partial<Record<JobKind, string>> = { reviewPR: "checklist", writeDescription: "text.alignleft" };

const blank: JobTemplate = { id: "", name: "", icon: "sparkles", summary: "", scope: "pull_request", instructions: "", canEdit: false, budget: null, isGlobal: false };

const unique = (base: string) =>
  uniqueId(base, [...getSlice("factory").customJobs.map((t) => t.id), ...catalog().factory.files.map((f) => baseName(f).replace(".yml", ""))]);

const Field = ({ title, children }: { title: string; children: React.ReactNode }) => (
  <div className="col" style={{ gap: 6, flex: "none" }}>
    <span className="strong">{title}</span>
    {children}
  </div>
);

function Form({ draft, setDraft, saved, original, onSaved, onDelete }: {
  draft: JobTemplate; setDraft: (t: JobTemplate) => void; saved: number; original: string | null; onSaved: (id: string) => void; onDelete: () => void;
}) {
  const factory = useSlice("factory");
  const [budget, setBudget] = useState(draft.budget == null ? "" : String(draft.budget));
  const problems = useAsync(() => api.jobProblems(draft), [JSON.stringify(draft), saved]).data?.problems ?? [];
  const patch = (p: Partial<JobTemplate>) => setDraft({ ...draft, ...p });

  const save = async () => {
    let t = { ...draft, name: draft.name.trim() };
    if (original === null) {
      const check = await attempt(api.jobProblems(t));
      if (!check) return;
      t = { ...t, id: unique(check.slug) };
    }
    // If the job was moved between the repository and this Mac, its old file is removed.
    const before = factory.customJobs.find((j) => j.id === original)?.isGlobal;
    const failed = await attempt(api.saveJob(t, before === undefined || before === t.isGlobal ? null : before).then(() => false));
    if (failed === undefined) return;
    setDraft(t);
    onSaved(t.id);
  };

  return (
    <div className="runs-fill">
      <div className="scroll fill" style={{ padding: 20 }}>
        <div className="col" style={{ gap: 16 }}>
          <Field title="Name"><TextField aria-label="Name" placeholder="Security audit" value={draft.name} onChange={(e) => patch({ name: e.target.value })} /></Field>
          <Field title="Kept in">
            <div>
              <SegmentedTabs items={[{ value: "repo", title: "This repository" }, { value: "global", title: `Global, on ${thisComputer}` }]} value={draft.isGlobal ? "global" : "repo"} onChange={(v) => patch({ isGlobal: v === "global" })} />
            </div>
            <span className="caption faint">
              {draft.isGlobal
                ? `Offered in every repository you open. It is a file on ${thisComputer} and never shows up as a change in git.`
                : `Saved as .factory/tasks/${draft.id || "name"}.yml, so it shows up as a change to commit and the team gets it too.`}
            </span>
          </Field>
          <Field title="Applies to">
            <div>
              <SegmentedTabs items={[{ value: "pull_request", title: "Pull request" }, { value: "repository", title: "Whole repository" }]} value={draft.scope} onChange={(scope) => patch({ scope })} />
            </div>
            <span className="caption faint">{draft.scope === "pull_request" ? "The agent is given the PR's title, description, commits, linked issue and diff." : "The agent explores the repository on its own."}</span>
          </Field>
          <Field title="Icon">
            <div className="runs-icon-grid">
              {icons.map((i) => (
                <button key={i} type="button" className="runs-icon-pick" aria-pressed={draft.icon === i} aria-label={`Icon ${i}`} onClick={() => patch({ icon: i })}>
                  <Icon name={i} size={13} />
                </button>
              ))}
            </div>
          </Field>
          <Field title="Short description"><TextField aria-label="Short description" placeholder="One line shown on the job's card" value={draft.summary} onChange={(e) => patch({ summary: e.target.value })} /></Field>
          <Field title="Instructions">
            <TextArea aria-label="Instructions" rows={10} value={draft.instructions} onChange={(e) => patch({ instructions: e.target.value })} />
            <span className="caption faint">Write it like a brief to a colleague: what to look for, what to leave alone, how long the answer should be. The agent also sees the repository's CLAUDE.md.</span>
          </Field>
          <Field title="Can it change files?">
            <div className="row">
              <Toggle label="Let it edit files and commit" on={draft.canEdit} onChange={(canEdit) => patch({ canEdit })} />
              <span>Let it edit files and commit</span>
            </div>
            <span className={`caption ${draft.canEdit ? "warn" : "faint"}`}>
              {draft.canEdit
                ? "It works in its own git worktree on a new branch and commits there. Nothing is pushed, and your checkout isn't touched."
                : "Read-only: it can read and search the repository and run read-only git commands."}
            </span>
          </Field>
          <Field title="Budget per run (optional)">
            <TextField
              aria-label="Budget per run"
              style={{ width: 160 }}
              placeholder={`Default (${cost(factory.config.perRunUSD)})`}
              value={budget}
              onChange={(e) => {
                setBudget(e.target.value);
                const n = Number(e.target.value.trim());
                patch({ budget: e.target.value.trim() && Number.isFinite(n) ? n : null });
              }}
            />
          </Field>
        </div>
      </div>
      <div className="row" style={{ minHeight: 54, padding: "0 20px", gap: 10, borderTop: "1px solid var(--border)", flex: "none" }}>
        {problems[0] && <span className="caption warn">{problems[0]}</span>}
        <span className="spacer" />
        {original !== null && <Button variant="destructive" onClick={onDelete}>Delete</Button>}
        <Button variant="default" disabled={problems.length > 0} onClick={() => void save()}>Save job</Button>
      </div>
    </div>
  );
}

export function JobEditorSheet({ jobId, onClose }: { jobId: string | null; onClose: () => void }) {
  const factory = useSlice("factory");
  const [draft, setDraft] = useState<JobTemplate | null>(() => factory.customJobs.find((t) => t.id === jobId) ?? null);
  const [original, setOriginal] = useState<string | null>(draft?.id ?? null);
  const [viewing, setViewing] = useState<JobKind | null>(null);
  const [confirmDelete, setConfirmDelete] = useState(false);
  /** Changes when another job is loaded into the form, so its fields start again. */
  const [loads, setLoads] = useState(0);
  const [saved, setSaved] = useState(0);

  const load = (t: JobTemplate | null, from: string | null) => {
    setDraft(t);
    setOriginal(from);
    setViewing(null);
    setLoads((n) => n + 1);
  };
  const startNew = (t: JobTemplate) => load({ ...t, id: unique(t.id || "job") }, null);

  const row = (key: string, title: string, icon: string, selected: boolean, action: () => void) => (
    <button key={key} type="button" className={`row action-row ${selected ? "selected" : ""}`} style={{ height: 27, margin: "0 8px", padding: "0 10px", gap: 10, flex: "none" }} onClick={action}>
      <Icon name={icon} size={12} className="dim" />
      <span className={`truncate ${selected ? "" : "dim"}`}>{title}</span>
    </button>
  );

  const newItems: MenuEntry[] = [
    { title: "Blank job", onSelect: () => startNew(blank) },
    "divider",
    { heading: "From a template" },
    ...catalog().starterJobs.map((t) => ({ title: t.name, icon: t.icon, onSelect: () => startNew(t) })),
  ];

  const kind = viewing ? catalog().jobKinds.find((k) => k.id === viewing) : undefined;
  const copy = kind && copies[kind.id] ? catalog().builtinJobs.find((t) => t.icon === copies[kind.id]) : undefined;

  return (
    <Sheet label="Agent jobs" width={860} onClose={onClose}>
      <div className="runs-fill" style={{ height: 600, flex: "none" }}>
        <div className="row" style={{ height: 56, padding: "0 20px", borderBottom: "1px solid var(--border)", flex: "none" }}>
          <span className="title">Agent jobs</span>
          <span className="spacer" />
          <Button variant="default" onClick={onClose}>Done</Button>
        </div>
        <div className="runs-split">
          <div className="runs-list" style={{ width: 250 }}>
            <div className="scroll fill col" style={{ gap: 1 }}>
              <GroupLabel>Your jobs</GroupLabel>
              {factory.customJobs.length === 0 && <span className="caption faint" style={{ padding: "0 16px 4px" }}>None yet.</span>}
              {factory.customJobs.map((t) => row(t.id, t.name + (t.isGlobal ? "  ·  global" : ""), t.icon, original === t.id, () => load(t, t.id)))}
              <GroupLabel>Built in</GroupLabel>
              {catalog().jobKinds.filter((k) => k.listed).map((k) => row(k.id, k.title, k.icon, viewing === k.id, () => { load(null, null); setViewing(k.id); }))}
            </div>
            <div style={{ padding: 10, borderTop: "1px solid var(--border)" }}>
              <Menu items={newItems} trigger={({ toggle }) => <Button variant="ghost" icon="plus" style={{ width: "100%" }} onClick={toggle}>New job</Button>} />
            </div>
          </div>
          <div className="runs-fill">
            {draft ? (
              <Form key={loads} draft={draft} setDraft={setDraft} saved={saved} original={original} onSaved={(id) => { setOriginal(id); setSaved((n) => n + 1); }} onDelete={() => setConfirmDelete(true)} />
            ) : kind ? (
              <div className="col" style={{ padding: 20, gap: 12, alignItems: "flex-start" }}>
                <div className="row" style={{ gap: 10 }}>
                  <Icon name={kind.icon} size={18} className="info" />
                  <span className="title">{kind.title}</span>
                </div>
                <span className="dim">{kind.summary}</span>
                <span className="caption faint">Built in jobs are part of the app and can't be edited.</span>
                {copy ? (
                  <>
                    <Button variant="default" icon="doc.on.doc" onClick={() => startNew(copy)}>Make my own copy to edit</Button>
                    <span className="caption faint">Copies its instructions into a new job you can change.</span>
                  </>
                ) : (
                  <span className="caption faint">This one writes a structured report, so it has no editable instructions. Start a new job from a template instead.</span>
                )}
              </div>
            ) : (
              <div className="empty">
                <Icon name="slider.horizontal.3" size={26} className="faint" />
                <h3>Pick a job to edit, or create a new one</h3>
                <p className="caption">Start from a template such as a security audit or release notes, or write your own instructions. Keep a job in this repository, where the team shares it, or globally on {thisComputer} for every repository.</p>
              </div>
            )}
          </div>
        </div>
      </div>
      {confirmDelete && (
        <Sheet label="Delete this job?" width={380} onClose={() => setConfirmDelete(false)}>
          <div className="col" style={{ padding: 18, gap: 12 }}>
            <span className="headline">Delete this job?</span>
            <span className="dim">Its file is removed. Past runs are kept.</span>
            <div className="row" style={{ justifyContent: "flex-end" }}>
              <Button variant="outline" onClick={() => setConfirmDelete(false)}>Cancel</Button>
              <Button
                variant="destructive"
                onClick={() => {
                  setConfirmDelete(false);
                  if (original !== null) void attempt(api.deleteJob(original));
                  load(null, null);
                }}
              >
                Delete job
              </Button>
            </div>
          </div>
        </Sheet>
      )}
    </Sheet>
  );
}
