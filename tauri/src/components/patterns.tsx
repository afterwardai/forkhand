// Larger pieces that repeat across pages. `Patterns.swift` and `Brand.swift`.

import type { ReactNode } from "react";
import { Icon } from "./Icon";
import { Menu } from "./overlays";
import { cx, Swatch } from "./primitives";

/** A sentence of figures; `**bold**` parts stand out. */
export function StatLine({ text, className }: { text: string; className?: string }) {
  return (
    <div className={cx("stat-line", className)}>
      {text.split("**").map((part, i) => (i % 2 ? <b key={i}>{part}</b> : part))}
    </div>
  );
}

export function KpiTile({ label, value, detail, color, icon, onClick, children }: { label: string; value: ReactNode; detail?: ReactNode; color?: string; icon?: string; onClick?: () => void; children?: ReactNode }) {
  const body = (
    <>
      <div className="row caption dim" style={{ gap: 6 }}>
        {icon && <Icon name={icon} size={12} />}
        {label}
      </div>
      <div className="display" style={{ color }}>{value}</div>
      {detail && <div className="caption faint">{detail}</div>}
      {children}
    </>
  );
  return onClick ? <button type="button" className="kpi" onClick={onClick}>{body}</button> : <div className="kpi">{body}</div>;
}

export function ChartLegend({ items }: { items: { label: string; color: string }[] }) {
  return (
    <div className="legend">
      {items.map((x) => (
        <span key={x.label}><Swatch color={x.color} /> {x.label}</span>
      ))}
    </div>
  );
}

export interface Bar {
  key: string;
  /** Under the bar. Leave empty for bars that need none. */
  label?: string;
  parts: { value: number; color: string; label: string }[];
}

/** Columns of stacked parts, scaled to the tallest. */
export function StackedBars({ bars, height = 120, onSelect }: { bars: Bar[]; height?: number; onSelect?: (key: string) => void }) {
  const max = Math.max(1, ...bars.map((b) => b.parts.reduce((s, p) => s + p.value, 0)));
  const sparse = bars.filter((b) => b.label).length * 3 <= bars.length;
  return (
    <div style={{ display: "flex", alignItems: "flex-end", gap: 2 }}>
      {bars.map((b) => (
        <div key={b.key} style={{ flex: 1, minWidth: 0 }} title={b.parts.filter((p) => p.value > 0).map((p) => `${p.label}: ${p.value}`).join("\n") || "Nothing"} onClick={() => onSelect?.(b.key)}>
          <div style={{ height, display: "flex", flexDirection: "column-reverse" }}>
            {b.parts.filter((p) => p.value > 0).map((p, i, all) => (
              <div key={p.label} style={{ height: `${(p.value / max) * 100}%`, background: p.color, borderRadius: i === all.length - 1 ? "1.5px 1.5px 0 0" : 0 }} />
            ))}
          </div>
          {/* With only some bars labelled, a date is wider than its bar and may run over its neighbours. */}
          <div className={sparse ? "micro faint nowrap" : "micro faint truncate"} style={sparse ? { display: "flex", justifyContent: "center", height: 16 } : { textAlign: "center", height: 16 }}>{b.label}</div>
        </div>
      ))}
    </div>
  );
}

export function VisibilityPill({ children }: { children: ReactNode }) {
  return <span className="chip outline capsule">{children}</span>;
}

/** A filter button with a menu of choices. */
export function FilterMenu<V extends string>({ label, value, options, onChange, icon = "line.3.horizontal.decrease" }: { label: string; value: V; options: { value: V; title: string }[]; onChange: (v: V) => void; icon?: string }) {
  const chosen = options.find((o) => o.value === value)?.title ?? label;
  return (
    <Menu
      trigger={({ toggle }) => (
        <button type="button" className="btn outline sm" onClick={toggle} title={label}>
          <Icon name={icon} size={12} />
          {chosen}
          <Icon name="chevron.down" size={10} className="faint" />
        </button>
      )}
      items={options.map((o) => ({ title: o.title, checked: o.value === value, onSelect: () => onChange(o.value) }))}
    />
  );
}

export function SortHeader<V extends string>({ title, field, sort, onSort }: { title: string; field: V; sort: { field: V; ascending: boolean }; onSort: (next: { field: V; ascending: boolean }) => void }) {
  const on = sort.field === field;
  return (
    <button type="button" className="sort-header" onClick={() => onSort({ field, ascending: on ? !sort.ascending : false })}>
      {title}
      {on && <Icon name={sort.ascending ? "chevron.up" : "chevron.down"} size={10} />}
    </button>
  );
}

/** A 44px heading row over a group in a table; click to fold. */
export function GroupRow({ open, onToggle, children }: { open?: boolean; onToggle?: () => void; children: ReactNode }) {
  return (
    <div className="group-row card" onClick={onToggle} style={{ cursor: onToggle ? "pointer" : undefined }}>
      {open !== undefined && <Icon name={open ? "chevron.down" : "chevron.right"} size={11} className="faint" />}
      {children}
    </div>
  );
}

/** A large tile with a name beside it, at the top of a page about one thing. */
export function IdentityHeader({ tile, name, detail, children }: { tile: ReactNode; name: string; detail?: ReactNode; children?: ReactNode }) {
  return (
    <div className="row wrap" style={{ gap: 20 }}>
      <div style={{ width: 96, height: 96, display: "grid", placeItems: "center", flex: "none" }}>{tile}</div>
      <div className="col fill" style={{ gap: 6 }}>
        <h1 style={{ fontSize: "calc(36px * var(--ts))", fontWeight: 500 }} className="truncate">{name}</h1>
        {detail}
      </div>
      {children}
    </div>
  );
}

export const HatchStrip = ({ height = 6 }: { height?: number }) => <div className="hatch" style={{ height, width: "100%" }} aria-hidden />;
export const DotField = ({ height = 40 }: { height?: number }) => <div className="dot-grid" style={{ height, width: "100%" }} aria-hidden />;

/** The forkhand mark: a fork whose tines are fingers. The lead tine is you, the other two your agents. */
export function ForkhandMark({ size = 20, mono }: { size?: number; mono?: boolean }) {
  const agent = mono ? "currentColor" : "var(--agent)";
  return (
    <svg width={size} height={size} viewBox="0 0 64 64" fill="none" aria-hidden style={{ flex: "none" }}>
      <path d="M18 24V38M32 12V56M46 24V38M18 38Q18 48 32 48Q46 48 46 38" stroke="currentColor" strokeWidth={size <= 24 ? 6 : 5} strokeLinecap="round" strokeLinejoin="round" />
      <circle cx="18" cy="22" r="4.8" fill={agent} />
      <circle cx="46" cy="22" r="4.8" fill={agent} />
      <circle cx="32" cy="10" r="6.3" fill={mono ? "currentColor" : "var(--accent-emphasis)"} />
    </svg>
  );
}

export function Wordmark() {
  return (
    <div className="row nowrap" style={{ gap: 8 }} aria-label="Forkhand">
      <ForkhandMark size={22} />
      <span style={{ fontSize: "calc(14px * var(--ts))", fontWeight: 600, letterSpacing: -0.2 }}>Forkhand</span>
    </div>
  );
}
