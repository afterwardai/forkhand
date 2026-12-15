// The head of a page that shares a sidebar entry with others: where you are, its tabs and, for a repository, autopilot.

import { Button, SegmentedTabs, Toggle } from "../components";
import { repoKey, setAutopilot, useEngines } from "../engine";
import { areaOf, section, type SectionId } from "../lib/sections";
import { useSlice } from "../lib/store";
import { go, setUi, useUi } from "../lib/ui";

export function AreaBar() {
  const current = useUi((s) => s.section);
  const repo = useSlice("repo").repo;
  const { engines } = useEngines();
  const area = areaOf(current);
  if (!area || (area.repo && !repo)) return null;
  const on = !!engines[repoKey(repo)]?.on;
  const title = (id: SectionId) => (id === "today" ? "Needs you" : section(id).title);
  const tabs = area.tabs.map((id: SectionId) => ({ value: id, title: title(id) }));
  return (
    <div className="area-bar row">
      <strong className="headline">{area.title}</strong>
      {area.repo && <span className="caption faint truncate">{repo!.displayName}</span>}
      {tabs.length > 1 && (
        <SegmentedTabs<SectionId> label={area.title} value={current} items={tabs} onChange={go} />
      )}
      <span className="spacer" />
      {area.id === "code" && <Button size="sm" icon="arrow.triangle.branch" onClick={() => setUi({ showBranches: true })}>Branches</Button>}
      {area.repo && (
        <span className="row caption" style={{ gap: 6 }}>
          Autopilot
          <Toggle on={on} label="Autopilot" onChange={(next) => setAutopilot(repo!, next)} />
        </span>
      )}
    </div>
  );
}
