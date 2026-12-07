// The jobs that apply to one pull request. `JobsView.swift` (RunJobMenu).

import { Button, Menu, type MenuEntry } from "../components";
import { jobChoices, startJob, type JobChoice } from "../lib/jobs";
import { useSlice } from "../lib/store";
import type { PullRequest } from "../lib/types";
import { go, openRun, setUi } from "../lib/ui";
import "./common";

export function RunJobMenu({ pr, viewId, after }: { pr: PullRequest; viewId?: string; after?: () => void }) {
  useSlice("factory");
  const start = async (choice: JobChoice) => {
    const id = await startJob(choice, pr.number);
    if (id) setUi({ selectedJobId: id });
    after?.();
    if (viewId && id) openRun(id, { from: viewId });
    else go("jobs");
  };
  const items: MenuEntry[] = [
    ...jobChoices(true).map((c) => ({ title: c.title, icon: c.icon, onSelect: () => void start(c) })),
    "divider",
    { title: "Customize jobs…", onSelect: () => setUi({ jobEditor: { id: null } }) },
  ];
  return (
    <Menu
      items={items}
      trigger={({ toggle }) => (
        <Button variant="ghost" size="sm" icon="wand.and.stars" title="Review it, draw it, or write its description with an agent" onClick={toggle}>Run job</Button>
      )}
    />
  );
}
