// The small parts several pull request views share.

import { useState, type MouseEvent, type ReactNode } from "react";
import { Button, Icon, Sheet, Spinner, cmdKey } from "../components";
import * as api from "../lib/api";
import { useSlice } from "../lib/store";
import type { JobKind, PRAction, PRRisk, PullRequest } from "../lib/types";
import { copy, openPr, run, setUi } from "../lib/ui";
import { tierColor, tierTitle } from "./logic";

/** Whether an agent can be started: the same test the launch banner makes. */
export function useAgentReady(): boolean {
  const settings = useSlice("settings");
  return settings.scanKind === "Claude account" || settings.hasScanKey === true;
}

export const perform = (number: number, action: PRAction) => void run(api.performPrAction(number, action));

/** Starts a job on a pull request and hands back the run's id. */
export async function startRun(kind: JobKind, prNumber: number): Promise<string | null> {
  const id = await run(api.runJob({ kind, prNumber }));
  if (id) setUi({ selectedJobId: id });
  return id ?? null;
}

export const previewStart = (kind: JobKind, prs: PullRequest[]) => {
  if (prs.length > 0) setUi({ startPreview: { kind, prs: prs.map((p) => p.number) } });
};

/** The address on GitHub: the pull request's own, or one made from the repository's name. */
export function usePrUrl(pr: PullRequest): string | null {
  const slug = useSlice("repo").githubSlug;
  return pr.url ?? (slug ? `https://github.com/${slug}/pull/${pr.number}` : null);
}

export const openOnGitHub = (url: string) => void run(api.openUrl(url));

/** A pull request's title that opens its page, also inside a row that is itself clickable. */
export function PrLink({ number, before, className, children }: { number: number; before?: () => void; className?: string; children: ReactNode }) {
  const open = (event: MouseEvent) => {
    event.stopPropagation();
    before?.();
    openPr(number, { event });
  };
  return (
    <span role="link" tabIndex={0} className={`review-pr-link ${className ?? ""}`} title={`Open pull request #${number}. Hold ${cmdKey} to add it to Views.`} onClick={open}>
      {children}
    </span>
  );
}

export function riskTip(r: PRRisk): string {
  const lines = [`${tierTitle[r.tier]} risk${r.agent ? ", read by an agent" : ", from file signals only"}`];
  if (r.agent) lines.push(r.agent.summary);
  lines.push(...r.signals.slice(0, 4).map((s) => `${s.points > 0 ? "+" : ""}${s.points}  ${s.title}`));
  lines.push(...r.floors.slice(0, 2).map((f) => `Needs a person: ${f}`));
  if (r.unknown.length) lines.push(`Not checked: ${r.unknown.join(", ")}`);
  return lines.join("\n");
}

/** A dot and a word. Hover for the main reasons. */
export function RiskLabel({ risk, scanning }: { risk: PRRisk | undefined; scanning?: boolean }) {
  if (!risk) return scanning ? <Spinner label="Scanning" /> : <span className="caption faint">—</span>;
  return (
    <span className="row caption nowrap" style={{ gap: 5 }} title={riskTip(risk)}>
      <span className="dot" style={{ color: tierColor[risk.tier] }} />
      <span className={risk.tier === "low" ? "dim" : undefined}>{tierTitle[risk.tier]}</span>
      {risk.agent ? <Icon name="sparkle" size={9} className="faint" label="Read by an agent" /> : risk.unknown.length > 0 && <span className="faint">?</span>}
    </span>
  );
}

export function RiskMeter({ score, width }: { score: number; width: number }) {
  const color = score >= 80 ? "var(--danger)" : score >= 60 ? "var(--warning)" : score >= 35 ? "var(--accent)" : "var(--faint)";
  return (
    <span className="thin-bar" style={{ width, height: 5, flex: "none", display: "inline-block" }} title={`Risk ${score} of 100`}>
      <span style={{ width: `${score}%`, minWidth: 4, background: color }} />
    </span>
  );
}

export const copyThen = (text: string, done: (copied: boolean) => void) => {
  void copy(text);
  done(true);
  setTimeout(() => done(false), 2000);
};

/** A question with one thing to say yes to. */
export function ConfirmSheet({ title, message, confirm, danger, onConfirm, onClose }: {
  title: string; message: ReactNode; confirm: string; danger?: boolean; onConfirm: () => void; onClose: () => void;
}) {
  return (
    <Sheet label={title} onClose={onClose} width={420}>
      <div className="review-sheet">
        <h3 className="headline">{title}</h3>
        <p className="dim">{message}</p>
        <div className="row">
          <span className="spacer" />
          <Button variant="outline" onClick={onClose}>Cancel</Button>
          <Button variant={danger ? "destructive" : "default"} onClick={() => { onClose(); onConfirm(); }}>{confirm}</Button>
        </div>
      </div>
    </Sheet>
  );
}

const mergeTitles = { squash: "Squash and merge", merge: "Create a merge commit", rebase: "Rebase and merge" } as const;
export type Merge = keyof typeof mergeTitles;

/** The merge entries of a menu and the questions they ask. `note` is said before the usual warning. */
export function useMergeMenu(pr: PullRequest, note = "") {
  const [asking, setAsking] = useState<Merge | "queue" | null>(null);
  const close = () => setAsking(null);
  return {
    items: [
      ...(Object.keys(mergeTitles) as Merge[]).map((m) => ({ title: mergeTitles[m], onSelect: () => setAsking(m) })),
      "divider" as const,
      { title: "Merge when ready (squash)", onSelect: () => perform(pr.number, { merge: { method: "squash", auto: true } }) },
      { title: "Add to the merge queue", onSelect: () => setAsking("queue") },
    ],
    element:
      asking === "queue" ? (
        <ConfirmSheet title={`Add #${pr.number} to the merge queue?`} confirm="Add to the queue" onClose={close}
          message="For repositories that merge through a queue. GitHub merges it when its turn comes and the checks pass."
          onConfirm={() => perform(pr.number, { merge: { method: null, auto: false } })} />
      ) : asking ? (
        <ConfirmSheet title={`${mergeTitles[asking]}: #${pr.number} into ${pr.base}?`} confirm={mergeTitles[asking]} onClose={close}
          message={`${note}This merges on GitHub now. It can't be undone from here.`}
          onConfirm={() => perform(pr.number, { merge: { method: asking, auto: false } })} />
      ) : null,
  };
}
