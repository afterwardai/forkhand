// Creating and editing an agent. `TeamView.swift` (AgentForm).

import { useState } from "react";
import { Button, Icon, SegmentedTabs, TextArea, TextField, thisComputer } from "../components";
import * as api from "../lib/api";
import { jobChoices } from "../lib/jobs";
import { useSetting } from "../lib/settings";
import { catalog, useSlice } from "../lib/store";
import type { FactoryAgent } from "../lib/types";
import { run as attempt } from "../lib/ui";
import { useEscape } from "../lib/hooks";
import { PermissionsEditor } from "../work";
import { AgentPicker } from "./AgentPicker";
import { AgentGlyph } from "./common";
import { agentFromTemplate } from "./logic";

const icons = ["sparkles", "hammer", "checkmark.seal", "building.columns", "magnifyingglass", "shield", "doc.text", "book", "paintbrush", "chart.bar", "ladybug", "shippingbox", "lock", "globe", "wrench.and.screwdriver", "text.bubble"];

const toggled = (id: string, list: string[] | undefined) => {
  const next = (list ?? []).includes(id) ? list!.filter((x) => x !== id) : [...(list ?? []), id];
  return next.length ? next : undefined;
};

function Pill({ icon, on, children, onClick, dim }: { icon: string; on: boolean; children: React.ReactNode; onClick: () => void; dim?: boolean }) {
  return (
    <button
      type="button"
      className="row caption"
      aria-pressed={on}
      style={{ gap: 5, height: 24, padding: "0 9px", borderRadius: 999, border: `1px solid ${on ? "var(--accent)" : "var(--border)"}`, background: on ? "color-mix(in srgb, var(--accent) 15%, transparent)" : undefined, color: on ? "var(--foreground)" : "var(--muted)", opacity: dim ? 0.5 : 1 }}
      onClick={onClick}
    >
      <Icon name={icon} size={10} />
      {children}
    </button>
  );
}

const Field = ({ title, note, children }: { title: string; note?: string; children: React.ReactNode }) => (
  <div className="col fill" style={{ gap: 5, flex: "none" }}>
    <div className="row" style={{ alignItems: "baseline", gap: 6 }}>
      <span className="strong">{title}</span>
      {note && <span className="caption dim truncate">{note}</span>}
    </div>
    {children}
  </div>
);

const dollarsFrom = (text: string) => {
  const n = Number(text.replace("$", "").replace(",", ".").trim());
  return Number.isFinite(n) && n > 0 ? n : undefined;
};

export function AgentForm({ draft, cancel, saved }: { draft: { agent: FactoryAgent; isNew: boolean }; cancel: () => void; saved: (id: string) => void }) {
  const [agent, setAgent] = useState(draft.agent);
  const [perStep, setPerStep] = useState(draft.agent.perStepUSD?.toFixed(2) ?? "");
  const [perDay, setPerDay] = useState(draft.agent.perDayUSD?.toFixed(2) ?? "");
  const [query, setQuery] = useState("");
  const { templates, skills } = useSlice("team");
  const settings = useSlice("settings");
  useSlice("factory");
  const [appYolo] = useSetting("agentYolo", false);
  const known = skills.map((s) => s.name);
  const needsEdit = (id: string) => !!catalog().standingWork.find((w) => w.id === id)?.needsEdit;
  const patch = (p: Partial<FactoryAgent>) => setAgent((a) => ({ ...a, ...p }));
  const ok = !!agent.name.trim() && !!agent.instructions.trim();

  useEscape(cancel);

  const save = async () => {
    const summary = agent.summary.trim();
    const mine = agent.skills?.filter((s) => known.includes(s));
    const a: FactoryAgent = {
      ...agent,
      name: agent.name.trim().slice(0, 40),
      summary: summary ? summary.slice(0, 140) : "A role you defined.",
      perStepUSD: dollarsFrom(perStep),
      perDayUSD: dollarsFrom(perDay),
      skills: mine?.length ? mine : undefined,
      standing: agent.canEdit ? agent.standing : agent.standing?.filter((w) => !needsEdit(w)),
    };
    if (draft.isNew) {
      const id = await attempt(api.addAgent(a));
      if (id !== undefined) saved(id);
    } else {
      await attempt(api.saveAgent(a));
      saved(a.id);
    }
  };

  const mine = agent.skills ?? [];
  const q = query.trim().toLowerCase();
  const rest = skills.filter((s) => !mine.includes(s.name) && (!q || s.name.toLowerCase().includes(q) || s.summary.toLowerCase().includes(q)));

  return (
    <div className="runs-fill">
      <div className="runs-band row" style={{ padding: "16px 18px 12px", alignItems: "flex-start", gap: 10 }}>
        <AgentGlyph icon={agent.icon} />
        <div className="col" style={{ gap: 2 }}>
          <span className="headline truncate">{draft.isNew ? "New agent" : `Edit ${draft.agent.name}`}</span>
          <span className="dim">A role with its own brief, permissions and budget.</span>
        </div>
      </div>
      <div className="scroll fill" style={{ padding: "14px 18px" }}>
        <div className="col" style={{ gap: 14 }}>
          {draft.isNew && (
            <Field title="Start from">
              <div className="row wrap" style={{ gap: 6 }}>
                {templates.map((t) => (
                  <Pill
                    key={`${t.id}${t.mine ? "-mine" : ""}`}
                    icon={t.icon}
                    on={agent.instructions === t.instructions}
                    onClick={() => {
                      const a = agentFromTemplate(t, known, needsEdit);
                      patch({ instructions: a.instructions, canEdit: a.canEdit, jobs: a.jobs, skills: a.skills, standing: a.standing, icon: a.icon, summary: agent.summary || a.summary });
                    }}
                  >
                    {t.name}
                  </Pill>
                ))}
                <Pill icon="square.dashed" on={!agent.instructions} onClick={() => patch({ instructions: "", jobs: undefined, skills: undefined, standing: undefined })}>Blank</Pill>
              </div>
            </Field>
          )}
          <Field title="Name"><TextField placeholder="Docs Writer" aria-label="Name" value={agent.name} onChange={(e) => patch({ name: e.target.value })} /></Field>
          <Field title="What it is for" note="One line, shown on its row and told to the planner.">
            <TextField placeholder="Keeps the docs in step with the code" aria-label="What it is for" value={agent.summary} onChange={(e) => patch({ summary: e.target.value })} />
          </Field>
          <Field title="Brief" note="Written to the agent, like briefing a new colleague.">
            <TextArea aria-label="Brief" rows={7} value={agent.instructions} onChange={(e) => patch({ instructions: e.target.value })} />
          </Field>
          <Field title="May">
            <div>
              <SegmentedTabs items={[{ value: "read", title: "Read only" }, { value: "edit", title: "Edit and commit" }]} value={agent.canEdit ? "edit" : "read"} onChange={(v) => patch({ canEdit: v === "edit" })} />
            </div>
          </Field>
          <Field title="Jobs" note="What it can be asked to run.">
            <div className="row wrap" style={{ gap: 6 }}>
              {[...jobChoices(true), ...jobChoices(false)].map((c) => {
                const on = !!agent.jobs?.includes(c.id);
                return <Pill key={c.id} icon={c.icon} on={on} dim={c.writes && !agent.canEdit && !on} onClick={() => patch({ jobs: toggled(c.id, agent.jobs) })}>{c.title}</Pill>;
              })}
            </div>
          </Field>
          <Field title="Skills" note={`${mine.length} of ${skills.length} on ${thisComputer}`}>
            {mine.length > 0 && (
              <div className="row wrap" style={{ gap: 6 }}>
                {mine.map((n) => <Pill key={n} icon="xmark" on onClick={() => patch({ skills: toggled(n, agent.skills) })}>{n}</Pill>)}
              </div>
            )}
            {skills.length === 0 ? (
              <span className="caption dim">No skills were found in ~/.claude/skills or this repository's .claude/skills.</span>
            ) : (
              <>
                <TextField placeholder="Find a skill" aria-label="Find a skill" value={query} onChange={(e) => setQuery(e.target.value)} />
                <div className="inset scroll" style={{ maxHeight: 132 }}>
                  {rest.slice(0, 200).map((s) => (
                    <button key={s.path} type="button" className="row action-row" style={{ width: "100%", height: 26, padding: "0 8px" }} title={s.summary} onClick={() => patch({ skills: toggled(s.name, agent.skills) })}>
                      <Icon name="plus" size={9} className="faint" />
                      <span className="strong nowrap">{s.name}</span>
                      <span className="caption dim truncate">{s.summary}</span>
                    </button>
                  ))}
                </div>
              </>
            )}
          </Field>
          <Field title="Model">
            <div className="row wrap" style={{ gap: 10 }}>
              <SegmentedTabs items={[{ value: "settings", title: "From Settings" }, { value: "own", title: "Its own" }]} value={agent.model ? "own" : "settings"} onChange={(v) => patch({ model: v === "own" ? settings.defaultAgent : undefined })} />
              {agent.model && <AgentPicker selection={agent.model} onChange={(model) => patch({ model })} />}
            </div>
          </Field>
          <Field title="Permissions" note="What it may do without asking. Its own rules and YOLO switch, on top of the app's.">
            <PermissionsEditor
              permissions={agent.permissions ?? { allow: [], yolo: false }}
              onChange={(p) => patch({ permissions: p.allow.length === 0 && !p.yolo && !p.editPaths?.length ? undefined : p })}
              agentName={agent.name || "this agent"}
              appYolo={appYolo}
            />
          </Field>
          <div className="row" style={{ alignItems: "flex-start", gap: 12 }}>
            <Field title="Dollars a step" note="Empty: the factory's"><TextField placeholder="1.00" aria-label="Dollars a step" value={perStep} onChange={(e) => setPerStep(e.target.value)} /></Field>
            <Field title="Dollars a day" note="Empty: no limit"><TextField placeholder="10.00" aria-label="Dollars a day" value={perDay} onChange={(e) => setPerDay(e.target.value)} /></Field>
          </div>
          <Field title="Mark">
            <div className="row wrap" style={{ gap: 4 }}>
              {icons.map((i) => (
                <button key={i} type="button" className="runs-icon-pick" style={{ width: 28, height: 28 }} aria-pressed={agent.icon === i} aria-label={`Icon ${i}`} onClick={() => patch({ icon: i })}>
                  <Icon name={i} size={12} />
                </button>
              ))}
            </div>
          </Field>
          <div className="row" style={{ justifyContent: "flex-end" }}>
            <Button variant="outline" onClick={cancel}>Cancel</Button>
            <Button variant="default" disabled={!ok} onClick={() => void save()}>{draft.isNew ? "Create agent" : "Save"}</Button>
          </div>
        </div>
      </div>
    </div>
  );
}
