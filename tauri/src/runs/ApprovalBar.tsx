// Shown when an agent was refused commands that need a person's approval. A background run can't stop and ask, so it finishes
// without them; this asks afterwards.

import { useContext, useState } from "react";
import { Button, Icon, Menu, Sheet, type MenuEntry } from "../components";
import * as api from "../lib/api";
import { tint } from "../lib/format";
import { useSlice } from "../lib/store";
import type { JobRun } from "../lib/types";
import { run as attempt, setUi } from "../lib/ui";
import { isPrOf, ShowRun, writesOf } from "./common";
import { providerReady } from "./logic";

export function ApprovalBar({ run }: { run: JobRun }) {
  const [confirmYolo, setConfirmYolo] = useState(false);
  const show = useContext(ShowRun);
  const pr = useSlice("prs").pullRequests.find((p) => p.number === run.prNumber);
  const settings = useSlice("settings");
  const agent = useSlice("team").agents.find((a) => a.id === run.by);
  const canRun = providerReady(null, settings) && !(isPrOf(run) && !pr);
  const n = run.denials.length;

  const started = async (work: Promise<string | null>) => {
    const id = await attempt(work);
    if (!id) return;
    setUi({ selectedJobId: id });
    show?.(id);
  };

  const always: MenuEntry[] = [{ title: "For every agent", onSelect: () => void started(api.alwaysAllow(run.id, false)) }];
  if (agent) always.push({ title: `Only for ${agent.name}`, onSelect: () => void started(api.alwaysAllow(run.id, true)) });

  return (
    <div className="runs-band col runs-pad" style={{ background: tint("var(--warning)", 8), gap: 10 }}>
      <div className="row">
        <Icon name="hand.raised.fill" className="warn" />
        <b>{n === 1 ? "The agent needs your approval to run this" : `The agent needs your approval to run these ${n} commands`}</b>
      </div>
      <span className="caption dim">It ran without anyone to ask, so these were refused and it stopped short. Approve them to run the job again with them allowed.</span>
      <div className="inset col" style={{ padding: 10, gap: 4 }}>
        {run.denials.slice(0, 6).map((d, i) => (
          <div key={i} className="row" style={{ alignItems: "baseline" }}>
            <span className="caption faint" style={{ fontWeight: 600 }}>{d.tool}</span>
            <span className="mono runs-pre runs-clamp2">{d.command}</span>
          </div>
        ))}
        {n > 6 && <span className="caption dim">and {n - 6} more</span>}
      </div>
      <div className="row wrap">
        <Button
          variant="default"
          icon="checkmark.shield"
          disabled={!canRun}
          title={`Allow ${[...new Set(run.denialRules)].sort().join(", ")} and run the job again as a new run`}
          onClick={() => void started(api.resolveDenials(run.id, false))}
        >
          Approve and run again
        </Button>
        <Menu
          items={always}
          trigger={({ toggle }) => (
            <Button variant="outline" icon="checklist.checked" disabled={!canRun} title="Add these commands to the allowed list, so no job is refused them again, and run this one again" onClick={toggle}>
              Always allow
            </Button>
          )}
        />
        <Button variant="destructive" icon="bolt.fill" disabled={!canRun} title="Run again with every permission check off" onClick={() => setConfirmYolo(true)}>YOLO</Button>
        <Button variant="ghost" title="I'll do these steps myself" onClick={() => void attempt(api.dismissDenials(run.id))}>Dismiss</Button>
      </div>
      {confirmYolo && (
        <Sheet label="Run with every permission check off?" width={440} onClose={() => setConfirmYolo(false)}>
          <div className="col" style={{ padding: 18, gap: 12 }}>
            <span className="headline">Run with every permission check off?</span>
            <span className="dim">
              {writesOf(run)
                ? "The agent can run any command without asking, inside its own worktree copy of the repository. Nothing is pushed for you, but commands can still reach outside it, such as the network or your home folder."
                : "The agent can run any command without asking, in your repository, not a worktree copy. Use it only when you trust the job."}
            </span>
            <div className="row" style={{ justifyContent: "flex-end" }}>
              <Button variant="outline" onClick={() => setConfirmYolo(false)}>Cancel</Button>
              <Button
                variant="destructive"
                onClick={() => {
                  setConfirmYolo(false);
                  void started(api.resolveDenials(run.id, true));
                }}
              >
                YOLO
              </Button>
            </div>
          </div>
        </Sheet>
      )}
    </div>
  );
}
