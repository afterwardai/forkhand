// The model picker: every model the signed-in accounts offer, with its prices. `ModelPicker.swift`.

import { useEffect, useRef, useState } from "react";
import { Icon, IconButton, ModelIcon, SegmentedTabs } from "../components";
import * as api from "../lib/api";
import { tint } from "../lib/format";
import { useAsync } from "../lib/hooks";
import { useSetting } from "../lib/settings";
import { useSlice } from "../lib/store";
import type { AgentChoice, ModelOption, Source } from "../lib/types";
import { run } from "../lib/ui";
import * as L from "./logic";
import "./repo.css";

const page = 40;

export function ModelPickerPanel({ selection, onChange, onClose, onAddKey }: { selection: AgentChoice; onChange: (next: AgentChoice) => void; onClose: () => void; onAddKey?: () => void }) {
  const models = useSlice("models");
  const settings = useSlice("settings");
  const [origin] = useSetting("scanOrigin", "https://router.inference.ai.exchange");
  const [query, setQuery] = useState("");
  const [filter, setFilter] = useState<Source | "all">("all");
  const [hot, setHot] = useState(0);
  const [limit, setLimit] = useState(page);
  const list = useRef<HTMLDivElement>(null);
  const sentinel = useRef<HTMLDivElement>(null);
  const follow = useRef(true);
  const q = query.trim();

  const options = useAsync(() => api.modelOptions(), [models, settings.scanModel]).data;
  const search = useAsync(async () => (q ? { q, hits: await api.modelSearch(q) } : null), [q, models]).data;

  useEffect(() => {
    if (settings.hasScanKey === null) void run(api.getKey("liquid"));
    if (settings.hasOpenCodeKey === null) void run(api.getKey("openCode"));
  }, []);

  const title = (s: Source) => (s === "liquid" ? L.endpointTitle(origin) : L.sourceTitle[s]);
  const note = (s: Source) => {
    if (s === "claude") return "billed to your plan";
    const has = s === "liquid" ? settings.hasScanKey : settings.hasOpenCodeKey;
    return has === false ? "no key" : null;
  };
  const rows = L.pickerRows({
    all: options?.all ?? [],
    suggested: options?.suggested ?? [],
    // While a new query is still being answered, the last answer stays.
    hits: q ? (search?.hits ?? []) : null,
    filter: filter === "all" ? null : filter,
    title,
    note,
  });
  const choices = rows.flatMap((r) => (r.type === "option" ? [r] : []));
  const chosenAt = choices.findIndex((r) => r.option.source === selection.source && r.option.model === selection.model);
  const shown = L.paged(rows, limit);

  // Open on the current model; start at the top of each new search.
  const placed = useRef(false);
  useEffect(() => {
    if (placed.current || !options) return;
    placed.current = true;
    const at = Math.max(0, chosenAt);
    follow.current = true;
    setHot(at);
    setLimit(Math.max(page, at + 10));
  }, [options]);
  const restart = () => {
    follow.current = true;
    setHot(0);
    setLimit(page);
  };

  useEffect(() => {
    if (!follow.current) return;
    const row = list.current?.querySelector(`[data-at="${hot}"]`);
    if (!row) return;
    follow.current = false;
    row.scrollIntoView({ block: "nearest" });
  });
  useEffect(() => {
    const el = sentinel.current;
    if (!el) return;
    const watch = new IntersectionObserver((e) => e[0]?.isIntersecting && setLimit((n) => n + page), { root: list.current });
    watch.observe(el);
    return () => watch.disconnect();
  }, [shown.more, limit]);

  const pick = (o: ModelOption) => {
    onChange({ source: o.source, model: o.model });
    onClose();
  };
  const move = (delta: number) => {
    if (choices.length === 0) return;
    const next = Math.min(Math.max(hot + delta, 0), choices.length - 1);
    follow.current = true;
    setHot(next);
    if (next >= limit - 1) setLimit(next + page);
  };

  let at = -1;
  return (
    <div
      className="repo-picker"
      onKeyDown={(e) => {
        if (e.key === "ArrowDown") move(1);
        else if (e.key === "ArrowUp") move(-1);
        else if (e.key === "Enter" && (e.target as HTMLElement).tagName === "INPUT" && choices[hot]) pick(choices[hot].option);
        else return;
        e.preventDefault();
      }}
    >
      <div className="col" style={{ gap: 8, padding: 10, borderBottom: "1px solid var(--border)" }}>
        <div className="repo-search">
          <Icon name="magnifyingglass" size={12} className="faint" />
          <input autoFocus spellCheck={false} placeholder="Search models, makers, “fast”, “recommended”" aria-label="Search models" value={query} onChange={(e) => { setQuery(e.target.value); restart(); }} />
          {query && <IconButton icon="xmark.circle.fill" help="Clear search" size={12} onClick={() => { setQuery(""); restart(); }} />}
        </div>
        <div>
          <SegmentedTabs
            label="Account"
            items={[{ value: "all", title: "All" }, { value: "claude", title: "Claude plan" }, { value: "opencode", title: "OpenCode" }, { value: "liquid", title: "Liquid" }]}
            value={filter}
            onChange={(v) => { setFilter(v as Source | "all"); restart(); }}
          />
        </div>
      </div>
      <div className="row micro faint" style={{ gap: 10, padding: "4px 14px", borderBottom: "1px solid var(--border-muted)" }}>
        <span className="fill">MODEL</span>
        <span className="repo-price">IN</span>
        <span className="repo-price">OUT</span>
        <span className="repo-price">CACHE</span>
      </div>
      <div ref={list} className="scroll fill col" style={{ gap: 0 }}>
        {options && rows.length === 0 && (!q || search?.q === q) && (
          <div className="col" style={{ alignItems: "center", textAlign: "center", padding: 30, gap: 4 }}>
            <span className="strong">No model matches “{q}”</span>
            <span className="caption dim">Try a maker (anthropic), a size (mini) or a word like fast.</span>
          </div>
        )}
        {shown.rows.map((r) => {
          if (r.type === "header") {
            return (
              <div key={r.id} className="row caption" style={{ padding: "10px 14px 4px", flex: "none" }}>
                <span style={{ fontWeight: 600 }}>{r.title}</span>
                <span className="faint nums">{r.count}</span>
                <span className="spacer" />
                {r.note && <span className={r.note === "no key" ? "warn" : "faint"}>{r.note}</span>}
              </div>
            );
          }
          const index = ++at;
          const o = r.option;
          return (
            <Row
              key={r.id}
              option={o}
              index={index}
              hot={index === hot}
              selected={o.source === selection.source && o.model === selection.model}
              subtitle={L.optionSubtitle(o, r.showSource ? title(o.source) : null)}
              onHover={() => setHot(index)}
              onPick={() => pick(o)}
            />
          );
        })}
        {shown.more && <div ref={sentinel} className="caption faint" style={{ padding: 10, textAlign: "center", flex: "none" }}>Loading more…</div>}
      </div>
      <div className="row micro" style={{ gap: 10, padding: "8px 14px", borderTop: "1px solid var(--border)" }}>
        <span className="faint">USD per million tokens. ≈ worked out from the output price with the maker's published ratios.</span>
        <span className="spacer" />
        {onAddKey && (
          <button type="button" className="repo-link nowrap" onClick={() => { onClose(); onAddKey(); }}>
            {settings.hasOpenCodeKey ? "OpenCode key…" : "Add OpenCode key…"}
          </button>
        )}
      </div>
    </div>
  );
}

function Row({ option: o, index, hot, selected, subtitle, onHover, onPick }: {
  option: ModelOption; index: number; hot: boolean; selected: boolean; subtitle: string; onHover: () => void; onPick: () => void;
}) {
  const advice = o.advice ? L.adviceLabel[o.advice] : null;
  const p = o.price;
  const about = p?.basis === "estimated" ? "≈" : "";
  const tag = (text: string, color: string) => <span className="repo-tag" style={{ color, borderColor: tint(color, 40) }}>{text}</span>;
  return (
    <button type="button" className={`repo-picker-row${hot ? " hot" : ""}`} data-at={index} aria-pressed={selected} title={L.priceHelp(o.source, p)} onMouseMove={onHover} onClick={onPick}>
      <span style={{ width: 12, flex: "none" }}>{selected && <Icon name="checkmark" size={11} bold className="info" label="Selected" />}</span>
      <ModelIcon model={o.model} size={18} />
      <span className="col fill" style={{ gap: 1 }}>
        <span className="row" style={{ gap: 6 }}>
          <span className="truncate" style={{ fontWeight: selected ? 600 : 500 }}>{o.name}</span>
          {advice && tag(advice, o.advice === "recommended" ? "var(--accent)" : "var(--muted)")}
          {o.supportsTools === false && tag("no tools", "var(--warning)")}
        </span>
        <span className="micro faint truncate">{subtitle}</span>
      </span>
      {p?.basis === "included" ? (
        <span className="caption faint" style={{ width: 212, flex: "none", textAlign: "right" }}>in your plan</span>
      ) : !p ? (
        <span className="caption faint" style={{ width: 212, flex: "none", textAlign: "right" }}>{o.source === "claude" ? "" : "price not listed"}</span>
      ) : (
        <>
          <span className="repo-price mono nums">{p.input === null ? "—" : about + L.priceText(p.input)}</span>
          <span className="repo-price mono nums">{L.priceText(p.output)}</span>
          <span className="repo-price mono nums dim">{p.cacheRead === null ? "—" : about + L.priceText(p.cacheRead)}</span>
        </>
      )}
    </button>
  );
}
