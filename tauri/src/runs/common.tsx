// Small things most files in this folder use.

import "./runs.css";
import { createContext, useState } from "react";
import { Icon } from "../components";
import { BotFace, botColor, botMood, useIdentity } from "../components";
import { catalog, useSlice } from "../lib/store";
import { tint } from "../lib/format";
import type { DeskStatus, JobRun, PullRequest } from "../lib/types";
import { openPr } from "../lib/ui";
import { deskWord, runIcon, runIsHtml, runIsPr, runLabel, runWrites } from "./logic";

/** Where a run's chat sends you when it starts a new attempt: beside the list it is in, not a new view. */
export const ShowRun = createContext<((id: string) => void) | null>(null);

export const labelOf = (r: JobRun) => runLabel(r, catalog().jobKinds);
export const iconOf = (r: JobRun) => runIcon(r, catalog().jobKinds);
export const writesOf = (r: JobRun) => runWrites(r, catalog().jobKinds);
export const isPrOf = (r: JobRun) => runIsPr(r, catalog().jobKinds);
export const isHtmlOf = (r: JobRun) => runIsHtml(r, catalog().jobKinds);

export const cost = (v: number) => `$${v.toFixed(2)}`;
export const agoWords = (a: string) => (a === "now" ? "just now" : `${a} ago`);
export const timeOf = (date: string) => new Date(date).toLocaleTimeString([], { hour: "numeric", minute: "2-digit" });

/** The open pull request a run is about, if it is still open. */
export function useOpenPr(number: number | undefined | null): PullRequest | undefined {
  return useSlice("prs").pullRequests.find((p) => p.number === number);
}

/** A pull request's title that opens it. Inside a clickable row, the click stays here. */
export function PrTitle({ number, children, className }: { number: number; children: React.ReactNode; className?: string }) {
  return (
    <span
      role="link"
      className={`hover-link truncate ${className ?? ""}`}
      title="Open the pull request"
      onClick={(e) => {
        e.stopPropagation();
        openPr(number, { event: e });
      }}
    >
      {children}
    </span>
  );
}

export const deskColor: Record<DeskStatus, string> = { working: "var(--agent)", needsYou: "var(--warning)", free: "var(--success)", paused: "var(--faint)" };

/** The agent's mark with a dot that says what it is doing. */
export function AgentGlyph({ icon, status, size = 30, identity }: { icon: string; status?: DeskStatus | null; size?: number; identity?: string | null }) {
  const colorOf = useIdentity();
  const color = identity ? colorOf(identity) : null;
  return (
    // An agent is its bot. A template or a new agent has no id yet, so it shows the icon chosen for it.
    <span className="runs-glyph" style={{ width: size, height: size, background: color ? "transparent" : "var(--secondary)", borderColor: "transparent" }}>
      {identity && color ? <BotFace seed={identity} color={botColor(color)} size={size} mood={botMood(status)} /> : <Icon name={icon} size={Math.round(size * 0.45)} style={{ color: "var(--foreground)" }} />}
      {status && <span className="runs-status" style={{ background: deskColor[status] }} role="img" aria-label={deskWord[status]} title={deskWord[status]} />}
    </span>
  );
}

/** "Copy" that says "Copied" for a moment. */
export function useFlash(): [string | null, (id: string) => void] {
  const [at, setAt] = useState<string | null>(null);
  return [at, (id) => {
    setAt(id);
    setTimeout(() => setAt((now) => (now === id ? null : now)), 1500);
  }];
}
