// Small parts several work pages draw.

import type { ReactNode } from "react";
import { useNow } from "../lib/hooks";
import { useSlice } from "../lib/store";
import { openPr } from "../lib/ui";
import { cx } from "../components";
import { clock } from "./util";
import "./work.css";

/** Text that opens its pull request when clicked; plain text when there is none. */
export function PrText({ pr, className, children, title }: { pr: number | null | undefined; className?: string; children: ReactNode; title?: string }) {
  if (pr === null || pr === undefined) return <span className={className} title={title}>{children}</span>;
  return (
    <span className={cx("work-prlink", className)} title={title} onClick={(e) => { e.stopPropagation(); openPr(pr, { event: e }); }}>{children}</span>
  );
}

/** How long something has been going, moving each second. */
export function Clock({ from, className }: { from: string; className?: string }) {
  const now = useNow(1000);
  return <span className={cx("nums", className)}>{clock(from, now)}</span>;
}

/** The agent with this id, and its name as the pages say it. */
export function useAgents() {
  const agents = useSlice("team").agents;
  const find = (id: string | null | undefined) => agents.find((a) => a.id === id);
  const name = (id: string) => (id === "you" ? "You" : id === "team" ? "the team" : id === "factory" ? "Factory" : (find(id)?.name ?? id));
  return { agents, find, name };
}
