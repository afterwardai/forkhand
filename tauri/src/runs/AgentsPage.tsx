// The Agents page: who is on the team, every run they made, the jobs there are to start, and the templates agents are made from.
// `TeamView.swift` (AgentsPage), `JobsView.swift` (JobsView).

import { useEffect } from "react";
import { UnderlineTabs } from "../components";
import * as api from "../lib/api";
import { useSetting } from "../lib/settings";
import { useSlice } from "../lib/store";
import { setUi, showAgentsTab, useUi, type AgentsTab } from "../lib/ui";
import { Access, TaskSheet } from "../work";
import { ShowRun } from "./common";
import { JobResult } from "./JobResult";
import { JobsCatalog } from "./JobsCatalog";
import { ListenersView } from "./ListenersView";
import { RunsColumn, RunsOverview } from "./RunsList";
import { TeamView } from "./TeamView";
import { TemplatesView } from "./TemplatesView";

const select = (id: string) => setUi({ selectedJobId: id });

/** Every run, and the one you open. */
function Runs() {
  const selected = useUi((s) => s.selectedJobId);
  const exists = useSlice("runs").runs.some((r) => r.id === selected);
  if (!selected || !exists) return <RunsOverview />;
  return (
    <div className="runs-split">
      <RunsColumn />
      <ShowRun value={select}>
        <JobResult key={selected} runId={selected} />
      </ShowRun>
    </div>
  );
}

export function AgentsPage() {
  const section = useUi((s) => s.section);
  const openTask = useUi((s) => s.openTaskId);
  const [saved] = useSetting<string>("agentsTab", "team");
  const team = useSlice("team").agents.length;
  const running = useSlice("runs").runningCount;
  const factory = useSlice("factory");
  const task = factory.tasks.find((t) => t.id === openTask);
  const listening = factory.listeners.filter((l) => l.enabled).length;
  // Runs is the `jobs` section, so everything that opens a run lands on this tab.
  const tab = (section === "jobs" ? "runs" : saved === "runs" ? "team" : saved) as AgentsTab;

  useEffect(() => void api.loadWork().catch(() => {}), []);

  return (
    <div className="runs-fill">
      <div style={{ padding: "6px 12px 0", flex: "none" }}>
        <UnderlineTabs<AgentsTab>
          items={[
            { value: "team", title: "Team", count: team },
            { value: "runs", title: "Runs", count: running > 0 ? running : null },
            { value: "jobs", title: "Jobs" },
            { value: "templates", title: "Templates" },
            { value: "listeners", title: "Listeners", count: listening || null },
            { value: "access", title: "Access" },
          ]}
          value={tab}
          onChange={showAgentsTab}
        />
      </div>
      {tab === "runs" ? <Runs />
        : tab === "jobs" ? <JobsCatalog />
        : tab === "templates" ? <TemplatesView />
        : tab === "listeners" ? <ListenersView />
        : tab === "access" ? <Access />
        : <TeamView />}
      {task && <TaskSheet taskId={task.id} onClose={() => setUi({ openTaskId: null })} />}
    </div>
  );
}
