// The jobs a person can start: the built-in kinds and the ones in `.factory/tasks/`.

import * as api from "./api";
import { catalog, getSlice } from "./store";
import type { JobKind } from "./types";
import { run } from "./ui";

export interface JobChoice {
  /** The kind, or `custom:<id>`. */
  id: string;
  kind: JobKind;
  templateId?: string;
  title: string;
  icon: string;
  summary: string;
  isPr: boolean;
  writes: boolean;
}

export function jobChoices(pullRequest: boolean): JobChoice[] {
  const builtin = catalog()
    .jobKinds.filter((k) => k.listed)
    .map((k) => ({ id: k.id, kind: k.id, title: k.title, icon: k.icon, summary: k.summary, isPr: k.isPr, writes: k.writes }));
  const custom = getSlice("factory").customJobs.map((t) => ({
    id: `custom:${t.id}`,
    kind: "custom" as const,
    templateId: t.id,
    title: t.name,
    icon: t.icon,
    summary: t.summary || t.instructions.slice(0, 140),
    isPr: t.scope === "pull_request",
    writes: t.canEdit,
  }));
  return [...builtin, ...custom].filter((c) => c.isPr === pullRequest);
}

/** Resolves to the new run's id, or null when it did not start. */
export const startJob = (choice: JobChoice, prNumber: number | null, task?: string) =>
  run(api.runJob({ kind: choice.kind, templateId: choice.templateId, prNumber, task }));
