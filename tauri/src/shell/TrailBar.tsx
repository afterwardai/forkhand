// The path you took, across the top of the page. `TrailState.swift`.

import { Icon, IconButton, shortcut } from "../components";
import { prNumber } from "../lib/format";
import { section } from "../lib/sections";
import { catalog, useSlice } from "../lib/store";
import { canGoBack, canGoForward, shown } from "../lib/trail";
import { goToStep, pullRequest, trailBack, trailForward, useUi, type TrailStep } from "../lib/ui";

export function TrailBar() {
  const trail = useUi((s) => s.trail);
  const runs = useSlice("runs").runs;
  useSlice("prs");

  const label = (step: TrailStep): { icon: string; text: string } => {
    if (step.type === "section") return { icon: section(step.id).icon, text: section(step.id).title };
    if (step.type === "pr") return { icon: "arrow.triangle.pull", text: `${prNumber(step.number)} ${pullRequest(step.number)?.title ?? "Pull request"}` };
    const r = runs.find((x) => x.id === step.id);
    const icon = r?.custom?.icon ?? catalog().jobKinds.find((k) => k.id === r?.kind)?.icon ?? "sparkles";
    return { icon, text: r?.title ?? "Run" };
  };

  return (
    <div className="trail-bar">
      <IconButton icon="chevron.left" help={shortcut("Back (⌘[)")} disabled={!canGoBack(trail)} onClick={trailBack} />
      <IconButton icon="chevron.right" help={shortcut("Forward (⌘])")} disabled={!canGoForward(trail)} onClick={trailForward} />
      <div className="vline" style={{ height: 14, alignSelf: "center", margin: "0 6px" }} />
      {shown(trail).map((i, pos) => (
        <span key={pos} className="row" style={{ gap: 2, flex: i === trail.index ? "none" : "0 1 auto" }}>
          {pos > 0 && <Icon name="chevron.right" size={10} className="faint" />}
          {i === null ? (
            <span className="caption faint" title="Steps not shown. Use Back to reach them.">…</span>
          ) : (
            (() => {
              const step = trail.steps[i]!;
              const { icon, text } = label(step);
              const here = i === trail.index;
              const ahead = i > trail.index;
              return (
                <button type="button" className={`crumb ${here ? "here" : ahead ? "ahead" : ""}`} disabled={here} title={here ? "You are here" : `${ahead ? "Go forward to" : "Go back to"} ${text}`} onClick={() => goToStep(step)}>
                  <Icon name={icon} size={11} />
                  <span className="truncate">{text}</span>
                </button>
              );
            })()
          )}
        </span>
      ))}
    </div>
  );
}
