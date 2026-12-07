// Where a PR leads, grouped by why: stacked PRs, PRs that may conflict, PRs its description mentions. `DrawerStack.swift`.

import { useState } from "react";
import { Button, Icon } from "../components";
import { useSlice } from "../lib/store";
import type { PullRequest } from "../lib/types";
import { openPr, pullRequest } from "../lib/ui";
import { relatedGroups } from "./logic";

const shown = 5;

export function RelatedBar({ pr, body, viewId }: { pr: PullRequest; body: string; viewId: string }) {
  const prs = useSlice("prs");
  const [open, setOpen] = useState(true);
  const [expanded, setExpanded] = useState<string[]>([]);
  const groups = relatedGroups(pr, prs.pullRequests, prs.conflicts, body, (n) => !!pullRequest(n));
  const total = groups.reduce((n, g) => n + g.items.length, 0);
  if (total === 0) return null;
  return (
    <div className="card col" style={{ padding: "8px 14px", flex: "none", marginBottom: 16 }}>
      <button type="button" className="row" style={{ gap: 6 }} aria-expanded={open} onClick={() => setOpen(!open)}>
        <Icon name={open ? "chevron.down" : "chevron.right"} size={9} className="faint" />
        <span className="strong">Related</span>
        <span className="mono nums faint">{total}</span>
        <span className="caption faint">open beside this one</span>
      </button>
      {open && groups.map((g) => {
        const all = expanded.includes(g.title);
        return (
          <div key={g.title} className="col" style={{ gap: 5 }}>
            <span className="row caption" style={{ gap: 5, color: g.color }}><Icon name={g.icon} size={11} />{g.title} · {g.items.length}</span>
            <div className="row wrap" style={{ gap: 5 }}>
              {(all ? g.items : g.items.slice(0, shown)).map((r) => {
                const title = pullRequest(r.number)?.title ?? "";
                const shares = r.files === null ? "" : ` shares ${r.files} file${r.files === 1 ? "" : "s"} with this PR`;
                return (
                  <Button key={r.number} variant="outline" size="xs" title={`#${r.number} ${title}${shares}`} onClick={(e) => openPr(r.number, { event: e, from: viewId })}>
                    <span className="mono nums">#{r.number}</span>
                    {r.files === null
                      ? <span className="caption faint truncate" style={{ maxWidth: 130 }}>{title}</span>
                      : <span className="caption" style={{ color: g.color }}>{r.files} file{r.files === 1 ? "" : "s"}</span>}
                  </Button>
                );
              })}
              {g.items.length > shown && (
                <Button variant="link" size="xs" onClick={() => setExpanded((x) => (all ? x.filter((t) => t !== g.title) : [...x, g.title]))}>
                  {all ? "Show fewer" : `+${g.items.length - shown} more`}
                </Button>
              )}
            </div>
          </div>
        );
      })}
    </div>
  );
}
