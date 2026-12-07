// A filterable list, used by every picker: repositories, worktrees and long branch lists all need one.

import { useState, type ReactNode } from "react";
import { Icon } from "./Icon";

export function FilterList<I>({ items, prompt, matches, row, footer, empty = "Nothing matches" }: {
  items: I[];
  prompt: string;
  matches: (item: I, query: string) => boolean;
  row: (item: I) => ReactNode;
  footer?: ReactNode;
  empty?: string;
}) {
  const [query, setQuery] = useState("");
  const q = query.toLowerCase();
  const shown = q ? items.filter((i) => matches(i, q)) : items;
  return (
    <div className="filter-list">
      <div className="search">
        <Icon name="magnifyingglass" size={13} className="faint" />
        <input autoFocus placeholder={prompt} aria-label={prompt} value={query} spellCheck={false} onChange={(e) => setQuery(e.target.value)} />
        {query && (
          <button type="button" className="faint" aria-label="Clear search" onClick={() => setQuery("")}><Icon name="xmark.circle.fill" size={13} /></button>
        )}
      </div>
      <div className="list">
        {/* a long list stays quick: the first 300 are enough to find anything by typing */}
        {shown.slice(0, 300).map(row)}
        {shown.length === 0 && <div className="dim" style={{ textAlign: "center", padding: 20 }}>{empty}</div>}
      </div>
      {footer && <div className="footer">{footer}</div>}
    </div>
  );
}

export function PickerRow({ title, subtitle, icon, selected, onClick, children }: { title: string; subtitle?: string | null; icon: string; selected?: boolean; onClick: () => void; children?: ReactNode }) {
  return (
    <button type="button" className="picker-row" onClick={onClick}>
      <Icon name={icon} size={14} className={selected ? "good" : "dim"} />
      <span className="col fill" style={{ gap: 0 }}>
        <span className="truncate" style={{ fontWeight: selected ? 600 : 400 }}>{title}</span>
        {subtitle && <span className="micro dim truncate">{subtitle}</span>}
      </span>
      {children}
      {selected && <Icon name="checkmark" size={12} bold className="good" />}
    </button>
  );
}
