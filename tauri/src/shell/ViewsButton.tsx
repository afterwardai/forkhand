// The Views menu: what you have open, searched, sorted, and gathered into stacks. `PRPage.swift` (ViewsButton, ViewsPopover).

import { useState } from "react";
import { Ago, Button, Counter, FilterMenu, Icon, jobStatus, Popover, prColor, PrIcon, cmdKey } from "../components";
import * as api from "../lib/api";
import { prNumber } from "../lib/format";
import { useAsync } from "../lib/hooks";
import { useSetting } from "../lib/settings";
import { useSlice } from "../lib/store";
import { closeAllViews, closeView, openPr, openRun, pullRequest, toggleView, useUi, type View } from "../lib/ui";

export function ViewsButton() {
  const views = useUi((s) => s.views);
  const active = useUi((s) => s.activeView);
  return (
    <Popover
      align="end"
      trigger={({ open, toggle }) => (
        <button type="button" className={`chrome-button ${active ? "" : "dim"}`} aria-expanded={open} onClick={toggle} title={`Pull requests and runs you have opened. ${cmdKey}-click one anywhere to add it here.`}>
          <Icon name="square.on.square" size={13} />
          <span className="word-1">Views</span>
          {views.length > 0 && <Counter n={views.length} />}
          <Icon name="chevron.down" size={10} className="faint" />
        </button>
      )}
    >
      {(close) => <ViewsList close={close} />}
    </Popover>
  );
}

function ViewsList({ close }: { close: () => void }) {
  const views = useUi((s) => s.views);
  const active = useUi((s) => s.activeView);
  const runs = useSlice("runs").runs;
  useSlice("prs");
  const [query, setQuery] = useState("");
  const [sort, setSort] = useSetting<"newest" | "number">("viewsSort", "newest");

  const items: api.ViewItem[] = views.map((v) => {
    if (v.kind.type === "pr") {
      const pr = pullRequest(v.kind.number);
      return { id: v.id, pr: v.kind.number, isRun: false, title: pr?.title ?? "Pull request", extra: "", date: pr?.updatedAt ?? null };
    }
    const id = v.kind.id;
    const r = runs.find((x) => x.id === id);
    return { id: v.id, pr: r?.prNumber ?? null, isRun: true, title: r?.title ?? "Run", extra: r ? `${r.title} ${jobStatus[r.status].title}` : "", date: r?.startedAt ?? null };
  });
  const { data: sections } = useAsync(() => api.viewsSections(items, query, sort), [JSON.stringify(items), query, sort]);

  const show = (view: View, event: React.MouseEvent) => {
    close();
    if (view.kind.type === "pr") openPr(view.kind.number, { event });
    else openRun(view.kind.id, { event });
  };

  if (views.length === 0) {
    return (
      <div className="col" style={{ width: 440, padding: 14, gap: 6 }}>
        <span className="strong">No views yet</span>
        <span className="caption dim">Open a pull request or a run and it is kept here. Hold {cmdKey} while you click to add it without leaving the page you are on.</span>
      </div>
    );
  }

  const row = (item: api.ViewItem, indent: number) => {
    const view = views.find((v) => v.id === item.id);
    if (!view) return null;
    const pr = item.pr === null ? undefined : pullRequest(item.pr);
    const r = view.kind.type === "run" ? runs.find((x) => x.id === (view.kind as { id: string }).id) : undefined;
    return (
      <div key={item.id} className={`row action-row ${item.id === active ? "selected" : ""}`} style={{ height: 32, paddingLeft: 12 + indent, paddingRight: 6, borderRadius: 0 }} onClick={(e) => show(view, e)}>
        {view.kind.type === "pr" ? <PrIcon size={13} color={pr ? prColor(pr) : "var(--faint)"} /> : <Icon name="sparkles" size={12} style={{ color: r ? jobStatus[r.status].color : "var(--faint)" }} />}
        <span className="truncate fill">{item.isRun ? item.title : `${prNumber(item.pr!)} ${item.title}`}</span>
        {item.date && <Ago date={item.date} className="caption faint" />}
        <button type="button" className="icon-button" aria-label="Remove from Views" title="Remove from Views" onClick={(e) => { e.stopPropagation(); closeView(item.id); }}>
          <Icon name="xmark" size={11} />
        </button>
      </div>
    );
  };

  return (
    <div style={{ width: 440 }}>
      <div className="row" style={{ padding: 10 }}>
        <input className="field fill" autoFocus placeholder="Search by title, number or author" aria-label="Search by title, number or author" value={query} onChange={(e) => setQuery(e.target.value)} />
        <FilterMenu label="Sort the list" value={sort} onChange={setSort} options={[{ value: "newest", title: "Newest" }, { value: "number", title: "PR number" }]} />
      </div>
      <div className="hline" />
      {sections && sections.length === 0 && (
        <div className="col" style={{ padding: 14 }}>
          <span className="strong">Nothing matches “{query}”</span>
          <span className="caption dim">Search a title, a number such as #3916, an author or a branch.</span>
          <Button variant="outline" size="sm" style={{ alignSelf: "flex-start" }} onClick={() => setQuery("")}>Clear search</Button>
        </div>
      )}
      <div className="scroll" style={{ maxHeight: 440 }}>
        {sections?.map((s) => (
          <div key={s.id}>
            {s.kind === "stack" && (
              <div className="row card" style={{ height: 28, padding: "0 12px", border: 0, borderRadius: 0 }}>
                <Icon name="square.stack.3d.up" size={12} className="faint" />
                <span className="caption dim">Stack of {s.stackSize}</span>
                {s.trunk && <span className="mono faint truncate">on {s.trunk}</span>}
                <span className="spacer" />
                <span className="caption faint">{s.groups.length} open</span>
              </div>
            )}
            {s.groups.map((g, i) => {
              const indent = s.kind === "stack" ? 14 + Math.min(g.depth, 3) * 10 : 0;
              const number = g.pr;
              return (
                <div key={i}>
                  {g.prItem
                    ? row(g.prItem, indent)
                    : number !== null && (
                        <button type="button" className="row action-row" style={{ width: "100%", height: 28, paddingLeft: 12 + indent, paddingRight: 12 }} title="Open this pull request and add it to Views" onClick={(e) => { close(); openPr(number, { event: e }); }}>
                          <Icon name="arrow.triangle.pull" size={12} className="faint" />
                          <span className="caption dim truncate fill">{prNumber(number)} {pullRequest(number)?.title ?? "Pull request"}</span>
                          <span className="caption info">Open</span>
                        </button>
                      )}
                  {g.runs.map((r) => row(r, indent + (number !== null ? 22 : 0)))}
                </div>
              );
            })}
          </div>
        ))}
      </div>
      <div className="hline" />
      <div className="row" style={{ padding: 8 }}>
        {active && <Button variant="ghost" size="sm" onClick={() => { toggleView(); close(); }}>Back to the page</Button>}
        <span className="caption faint">{views.length} open</span>
        <span className="spacer" />
        <Button variant="ghost" size="sm" onClick={() => { closeAllViews(); close(); }}>Close all</Button>
      </div>
    </div>
  );
}
