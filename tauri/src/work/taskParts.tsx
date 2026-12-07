// Words a task is shown with, the same on its card, in its sheet and in the composer.

import { useSlice } from "../lib/store";
import { jobChoices } from "../lib/jobs";
import { useAgents } from "./shared";

/** What a task's job is called. */
export function useJobTitle() {
  useSlice("factory"); // custom jobs live here
  const { find } = useAgents();
  return (job: string) =>
    [...jobChoices(true), ...jobChoices(false)].find((c) => c.id === job)?.title ??
    (job === "follow-up" ? "Follow-up" : job.startsWith("agent:") ? (find(job.slice(6))?.name ?? job) : job);
}
