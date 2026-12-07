// The starting points for an agent: the app's and the ones you saved. `TeamView.swift` (TemplatesView).

import { useState } from "react";
import { Button, Chip, Sheet, thisComputer } from "../components";
import * as api from "../lib/api";
import { jobChoices } from "../lib/jobs";
import { catalog, useSlice } from "../lib/store";
import type { AgentTemplate, Catalog } from "../lib/types";
import { run as attempt, showAgentsTab } from "../lib/ui";
import { AgentGlyph } from "./common";
import { editAgent } from "./draft";
import { agentFromTemplate, standingShort } from "./logic";

type Pack = Catalog["skillPacks"][number];

function TeamCard({ team, icon, blurb, pack, onPack }: { team: string; icon: string; blurb: string; pack?: Pack; onPack: (p: Pack) => void }) {
  const { templates, agents, skills, skillPackBusy } = useSlice("team");
  const members = templates.filter((t) => t.team === team);
  const hired = agents.filter((a) => members.some((m) => m.name === a.name)).length;
  const wanted = [...new Set(members.flatMap((m) => m.skills))];
  const have = wanted.filter((w) => skills.some((s) => s.name === w)).length;
  const full = hired >= members.length;
  return (
    <div className="runs-card">
      <div className="row" style={{ gap: 10 }}>
        <AgentGlyph icon={icon} />
        <div className="col" style={{ gap: 1 }}>
          <span className="headline">{team} team</span>
          <span className="caption faint">{members.length} agents{hired > 0 ? `, ${hired} on your team` : ""}</span>
        </div>
      </div>
      <span className="dim">{blurb}</span>
      <span className="caption dim">{members.map((m) => m.name).join(" · ")}</span>
      {wanted.length > 0 && <span className={`caption ${have === wanted.length ? "good" : "faint"}`}>{have} of {wanted.length} of their skills are on {thisComputer}</span>}
      <span className="spacer" />
      <div className="row">
        <Button variant="default" size="sm" disabled={full} onClick={() => void attempt(api.hireTeam(team))}>
          {full ? "On your team" : hired > 0 ? "Hire the rest" : "Hire the team"}
        </Button>
        {pack && (
          <Button variant="outline" size="sm" disabled={skillPackBusy !== null} onClick={() => onPack(pack)}>
            {skillPackBusy === pack.id ? "Downloading…" : "Add the skills"}
          </Button>
        )}
      </div>
    </div>
  );
}

function Card({ t }: { t: AgentTemplate }) {
  const skills = useSlice("team").skills;
  const choices = [...jobChoices(true), ...jobChoices(false)];
  const jobs = t.jobs.flatMap((id) => choices.find((c) => c.id === id)?.title ?? []);
  const have = t.skills.filter((n) => skills.some((s) => s.name === n));
  const needsEdit = (id: string) => !!catalog().standingWork.find((w) => w.id === id)?.needsEdit;
  const fact = (label: string, value: string) => (
    <div className="runs-fact">
      <span>{label}</span>
      <span className="runs-clamp2">{value}</span>
    </div>
  );
  return (
    <div className="runs-card">
      <div className="row" style={{ alignItems: "flex-start", gap: 10 }}>
        <AgentGlyph icon={t.icon} />
        <div className="col" style={{ gap: 2 }}>
          <div className="row" style={{ gap: 6 }}>
            <span className="headline truncate">{t.name}</span>
            {t.mine && <Chip tone="outline" capsule>yours</Chip>}
          </div>
          <span className="dim runs-clamp2">{t.summary}</span>
        </div>
      </div>
      <div className="col" style={{ gap: 5 }}>
        {fact("May", t.canEdit ? "Edit and commit" : "Read only")}
        {fact("Jobs", jobs.length ? jobs.join(", ") : "Steps of a goal only")}
        {fact("Skills", t.skills.length === 0 ? "None" : have.length === 0 ? `${t.skills.length} named, none on ${thisComputer}` : have.join(", "))}
        {t.standing.length > 0 && fact("Picks up", t.standing.flatMap((s) => standingShort[s] ?? []).join(", "))}
      </div>
      <span className="spacer" />
      <div className="row">
        <Button
          size="sm"
          onClick={() => {
            editAgent(agentFromTemplate(t, skills.map((s) => s.name), needsEdit), true, { copy: true, keepName: true });
            showAgentsTab("team");
          }}
        >
          Create agent
        </Button>
        {t.mine && <Button variant="ghost" size="sm" className="bad" onClick={() => void attempt(api.deleteTemplate(t.id))}>Delete</Button>}
      </div>
    </div>
  );
}

export function TemplatesView() {
  const { templates, skills } = useSlice("team");
  const [pack, setPack] = useState<Pack | null>(null);
  useSlice("factory");
  const marketing = catalog().skillPacks.find((p) => p.id === "marketing") ?? catalog().skillPacks[0];
  return (
    <div className="runs-page">
      <div className="runs-narrow col" style={{ gap: 16 }}>
        <div className="col" style={{ gap: 4 }}>
          <span className="title">Agent templates</span>
          <span className="dim">A template is a role ready to hire: its brief, what it may touch, and the jobs, skills and standing work that go with it. Save any agent as one from its profile.</span>
        </div>
        <div className="runs-cards">
          <TeamCard team="Marketing" icon="megaphone" pack={marketing} onPack={setPack}
            blurb="Positioning, conversion copy, search and AI visibility, and lifecycle email. Built on Corey Haines's marketing skills." />
          <TeamCard team="Security" icon="shield.lefthalf.filled" onPack={setPack}
            blurb="Scan, investigate, re-check, then fix, in the stages Vercel's deepsec uses. Only the last stage may change code." />
        </div>
        <div className="runs-cards">
          {templates.map((t) => <Card key={`${t.id}${t.mine ? "-mine" : ""}`} t={t} />)}
        </div>
        <span className="caption faint">
          {skills.length} skills found on {thisComputer} in ~/.claude/skills and this repository's .claude/skills. A template only gives an agent the skills you have.
        </span>
      </div>
      {pack && (
        <Sheet label={`Add ${pack.name} to this Mac?`} width={460} onClose={() => setPack(null)}>
          <div className="col" style={{ padding: 18, gap: 12 }}>
            <span className="headline">Add {pack.name} to this Mac?</span>
            <span className="dim">
              This downloads {pack.repo.replace("https://github.com/", "").replace(".git", "")} from GitHub ({pack.license} licence) and copies its skills you do not have into ~/.claude/skills. Only each skill's instructions and notes are copied: no scripts. Skills you already have are not touched.
            </span>
            <div className="row" style={{ justifyContent: "flex-end" }}>
              <Button variant="outline" onClick={() => setPack(null)}>Cancel</Button>
              <Button variant="default" onClick={() => { setPack(null); void attempt(api.installSkillPack(pack.id)); }}>Download and add</Button>
            </div>
          </div>
        </Sheet>
      )}
    </div>
  );
}
