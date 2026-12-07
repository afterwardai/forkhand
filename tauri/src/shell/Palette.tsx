// ⌘K from anywhere: go to a page, run a job on a pull request, open Settings. `Palette.swift` (CommandPalette).

import { useEffect, useState } from "react";
import { createPortal } from "react-dom";
import { Icon, Kbd, resumeHeld } from "../components";
import * as api from "../lib/api";
import { plural, prNumber } from "../lib/format";
import { useAsync, useEscape } from "../lib/hooks";
import { jobChoices, startJob } from "../lib/jobs";
import { sections } from "../lib/sections";
import { useSlice } from "../lib/store";
import { go, openPr, openPrLink, setUi } from "../lib/ui";

interface Item {
  id: string;
  group: string;
  title: string;
  icon: string;
  shortcut?: string;
  run: () => void;
}

const close = () => setUi({ showPalette: false });

export function Palette() {
  const [query, setQuery] = useState("");
  const [index, setIndex] = useState(0);
  const prs = useSlice("prs").pullRequests;
  const held = useSlice("factory").heldAtLaunch.length;
  useEscape(close);
  const { data: link } = useAsync(async () => ({ query, link: query.trim() ? await api.parsePrLink(query) : null }), [query]);
  const found = link?.query === query ? link.link : null;

  // A whole GitHub link pasted in opens straight away.
  useEffect(() => {
    if (found?.isUrl) {
      close();
      void openPrLink(found.number, found.slug);
    }
  }, [found]);

  const items = (): Item[] => {
    if (found) {
      const where = found.slug ? ` in ${found.slug}` : "";
      return [{ id: "link", group: "Pull requests", title: `Open pull request ${prNumber(found.number)}${where}`, icon: "link", run: () => void openPrLink(found.number, found.slug) }];
    }
    const all: Item[] = sections.map((s, i) => ({ id: `go-${s.id}`, group: "Go to", title: s.title, icon: s.icon, shortcut: i < 9 ? `⌘${i + 1}` : undefined, run: () => go(s.id) }));
    const recent = [...prs].sort((a, b) => (b.updatedAt ?? "").localeCompare(a.updatedAt ?? "")).slice(0, 40);
    for (const pr of recent) all.push({ id: `open-${pr.number}`, group: "Pull requests", title: `Open ${prNumber(pr.number)} ${pr.title.slice(0, 56)}`, icon: "arrow.triangle.pull", run: () => openPr(pr.number) });
    const reading = jobChoices(true).filter((c) => !c.writes);
    for (const pr of recent) {
      for (const choice of reading) {
        all.push({ id: `run-${choice.id}-${pr.number}`, group: "Run", title: `${choice.title} ${prNumber(pr.number)} ${pr.title.slice(0, 48)}`, icon: choice.icon, run: () => { void startJob(choice, pr.number); go("jobs"); } });
      }
    }
    all.push({ id: "jobs-editor", group: "Run", title: "Customize agent jobs…", icon: "slider.horizontal.3", run: () => setUi({ jobEditor: { id: null } }) });
    all.push({ id: "do-branches", group: "Do", title: "Search branches", icon: "arrow.triangle.branch", shortcut: "⌘B", run: () => setUi({ showBranches: true }) });
    if (held > 0) all.push({ id: "do-resume", group: "Do", title: `Resume ${plural(held, "held step")}`, icon: "play.circle", run: () => void resumeHeld(held) });
    all.push({ id: "do-shortcuts", group: "Do", title: "Keyboard shortcuts", icon: "keyboard", shortcut: "?", run: () => setUi({ showShortcuts: true }) });
    const q = query.trim().toLowerCase();
    const filtered = q ? all.filter((i) => i.title.toLowerCase().includes(q)) : all.filter((i) => i.group === "Go to" || i.group === "Do" || i.id === "jobs-editor");
    return filtered.slice(0, 12);
  };

  const list = items();
  const pick = (item: Item | undefined) => {
    if (!item) return;
    close();
    item.run();
  };

  return createPortal(
    <div className="scrim" onMouseDown={(e) => e.target === e.currentTarget && close()}>
      <div className="sheet palette" role="dialog" aria-label="Command palette">
        <div className="row" style={{ padding: "0 14px", height: 44, flex: "none", gap: 10 }}>
          <Icon name="magnifyingglass" size={14} className="dim" />
          <input
            autoFocus
            spellCheck={false}
            placeholder="Paste a pull request link, or type a command or page…"
            aria-label="Paste a pull request link, or type a command or page"
            value={query}
            onChange={(e) => { setQuery(e.target.value); setIndex(0); }}
            onKeyDown={(e) => {
              if (e.key === "ArrowDown") { e.preventDefault(); setIndex(Math.min(index + 1, Math.max(list.length - 1, 0))); }
              else if (e.key === "ArrowUp") { e.preventDefault(); setIndex(Math.max(index - 1, 0)); }
              else if (e.key === "Enter") pick(list[index]);
              else if (e.key === "?" && !query) { e.preventDefault(); close(); setUi({ showShortcuts: true }); }
            }}
          />
          <Kbd keys="esc" />
        </div>
        <div className="hline" />
        {list.length === 0 ? (
          <div className="caption dim" style={{ padding: 16, textAlign: "center" }}>No match. Try a PR number or the name of a page.</div>
        ) : (
          <div className="scroll" style={{ padding: 6, maxHeight: 460 }}>
            {list.map((item, i) => (
              <div key={item.id}>
                {(i === 0 || list[i - 1]!.group !== item.group) && <div className="caption dim" style={{ padding: `${i === 0 ? 2 : 10}px 10px 4px` }}>{item.group}</div>}
                <button type="button" className={`palette-row ${i === index ? "selected" : ""}`} ref={i === index ? (el) => el?.scrollIntoView({ block: "nearest" }) : undefined} onMouseMove={() => setIndex(i)} onClick={() => pick(item)}>
                  <Icon name={item.icon} size={13} className="dim" />
                  <span className="truncate fill">{item.title}</span>
                  {item.shortcut && <Kbd keys={item.shortcut} />}
                </button>
              </div>
            ))}
          </div>
        )}
      </div>
    </div>,
    document.body,
  );
}
