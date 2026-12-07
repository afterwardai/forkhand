// The small parts every page is made of. `Theme.swift` and `Chrome.swift`.

import { useState, type ButtonHTMLAttributes, type CSSProperties, type HTMLAttributes, type ReactNode, type ComponentProps } from "react";
import { ago, prNumber, tint } from "../lib/format";
import { useNow } from "../lib/hooks";
import { Icon } from "./Icon";

export type Tone = "good" | "warn" | "bad" | "accent" | "agent" | "done" | "neutral" | "outline";
export type ButtonVariant = "default" | "secondary" | "outline" | "ghost" | "destructive" | "agent" | "link";
export type ButtonSize = "xs" | "sm" | "md" | "lg" | "icon";

export const cx = (...names: (string | false | null | undefined)[]) => names.filter(Boolean).join(" ");

export interface ButtonProps extends ButtonHTMLAttributes<HTMLButtonElement> {
  /** `default` is the only filled one: one per screen. */
  variant?: ButtonVariant;
  size?: ButtonSize;
  icon?: string;
  busy?: boolean;
}

export function Button({ variant = "secondary", size = "md", icon, busy, className, children, disabled, ...rest }: ButtonProps) {
  return (
    <button type="button" className={cx("btn", variant, size, className)} disabled={disabled || busy} {...rest}>
      {busy ? <Spinner /> : icon && <Icon name={icon} size={size === "xs" ? 11 : 13} />}
      {children}
    </button>
  );
}

export interface IconButtonProps extends ButtonHTMLAttributes<HTMLButtonElement> {
  icon: string;
  /** The tooltip and the accessible name. */
  help: string;
  size?: number;
}

export function IconButton({ icon, help, size = 13, className, ...rest }: IconButtonProps) {
  return (
    <button type="button" className={cx("icon-button", className)} title={help} aria-label={help} {...rest}>
      <Icon name={icon} size={size} />
    </button>
  );
}

export const Spinner = ({ label = "Working" }: { label?: string }) => <span className="spinner" role="status" aria-label={label} />;

/** A coloured label. `dot` draws a dot and no box. */
export function Chip({ tone = "neutral", dot, capsule, icon, children, className, ...rest }: HTMLAttributes<HTMLSpanElement> & { tone?: Tone; dot?: boolean; capsule?: boolean; icon?: string }) {
  return (
    <span className={cx("chip", `tone-${tone}`, tone === "outline" && "outline", dot && "dotted", capsule && "capsule", className)} {...rest}>
      {dot && <span className="dot" />}
      {icon && <Icon name={icon} size={11} />}
      {children}
    </span>
  );
}

/** A dot or icon and quiet text. */
export function Pill({ color = "var(--muted)", icon, children, title }: { color?: string; icon?: string; children: ReactNode; title?: string }) {
  return (
    <span className="row caption dim nowrap" style={{ gap: 5 }} title={title}>
      {icon ? <Icon name={icon} size={12} style={{ color }} /> : <span className="dot" style={{ color }} />}
      {children}
    </span>
  );
}

export const Counter = ({ n }: { n: number }) => <span className="counter">{n}</span>;
export const NavBadge = ({ n, tone = "neutral" }: { n: number; tone?: "warn" | "agent" | "neutral" }) => <span className={cx("nav-badge", `tone-${tone}`)}>{n}</span>;
export const GroupLabel = ({ children }: { children: ReactNode }) => <div className="group-label">{children}</div>;
export const Kbd = ({ keys }: { keys: string }) => <kbd>{shortcut(keys)}</kbd>;

export const isMac = typeof navigator !== "undefined" && /Mac/.test(navigator.userAgent);

/** "this Mac", or what to call it elsewhere. */
export const thisComputer = isMac ? "this Mac" : "this computer";
export const revealTitle = isMac ? "Reveal in Finder" : "Show in folder";

/** The key held with a click: ⌘ on the Mac. */
export const cmdKey = isMac ? "⌘" : "Ctrl";

/** Writes a Mac shortcut the way this system does: "⌘K" becomes "Ctrl+K" elsewhere. */
export function shortcut(keys: string): string {
  if (isMac) return keys;
  return keys.replace(/⌃⌘/g, "Ctrl+Alt+").replace(/⌘⌥/g, "Ctrl+Alt+").replace(/⌘⇧/g, "Ctrl+Shift+").replace(/⌘/g, "Ctrl+").replace(/⏎/g, "Enter");
}

export const Rule = ({ muted }: { muted?: boolean }) => <div className={cx("hline", muted && "muted")} />;

export function ThinBar({ share, color = "var(--accent)", width }: { share: number; color?: string; width?: number | string }) {
  return (
    <div className="thin-bar" style={{ width }}>
      <span style={{ width: `${Math.max(0, Math.min(1, share)) * 100}%`, background: color }} />
    </div>
  );
}

/** A field of small squares, `rows` high, filled to `filled` of `total`. */
export function DotMatrix({ filled, total, color = "var(--accent)", rows = 9 }: { filled: number; total: number; color?: string; rows?: number }) {
  return (
    <div style={{ display: "grid", gridAutoFlow: "column", gridTemplateRows: `repeat(${rows}, 5px)`, gap: 2, justifyContent: "start" }} aria-hidden>
      {Array.from({ length: total }, (_, i) => (
        <span key={i} style={{ width: 5, height: 5, borderRadius: 1, background: i < filled ? color : "var(--border)" }} />
      ))}
    </div>
  );
}

export const BranchRef = ({ name }: { name: string }) => (
  <span className="branch-ref truncate" title={name}>{name}</span>
);

/** Five squares in the proportion of lines added and removed. */
export function DiffStat({ add, del }: { add: number; del: number }) {
  const total = add + del;
  let green = total === 0 ? 0 : Math.round((add / total) * 5);
  if (add > 0) green = Math.max(green, 1);
  if (del > 0) green = Math.min(green, 4);
  const red = total === 0 ? 0 : 5 - green;
  return (
    <span className="diffstat" aria-label={`${add} added, ${del} removed`}>
      {Array.from({ length: 5 }, (_, i) => (
        <span key={i} style={{ background: i < green ? "var(--success)" : i < green + red ? "var(--danger)" : undefined }} />
      ))}
    </span>
  );
}

export const Lines = ({ add, del }: { add: number; del: number }) => (
  <span className="mono nums nowrap">
    <span className="good">+{add}</span> <span className="bad">−{del}</span>
  </span>
);

export const PrNumber = ({ n, className }: { n: number; className?: string }) => <span className={cx("mono nums", className)}>{prNumber(n)}</span>;

/** The pull request mark in a state colour. */
export function PrIcon({ color = "currentColor", size = 16, label }: { color?: string; size?: number; label?: string }) {
  return (
    <svg width={size} height={size} viewBox="0 0 16 16" fill="none" stroke={color} strokeWidth={1.5} strokeLinecap="round" strokeLinejoin="round" style={{ flex: "none" }} aria-hidden={label ? undefined : true} aria-label={label}>
      <circle cx="3.5" cy="3.5" r="2.1" />
      <circle cx="3.5" cy="12.5" r="2.1" />
      <circle cx="12.5" cy="12.5" r="2.1" />
      <path d="M3.5 5.6V10.4M12.5 10.4V6.5Q12.5 4.5 10.5 4.5H8.5M10 2.9L8.4 4.5L10 6.1" />
    </svg>
  );
}

export function HoverLink({ onClick, children, className, title }: { onClick: () => void; children: ReactNode; className?: string; title?: string }) {
  return (
    <button type="button" className={cx("hover-link", className)} onClick={onClick} title={title}>{children}</button>
  );
}

export interface TabItem<V extends string> {
  value: V;
  title: ReactNode;
  count?: number | null;
  icon?: string;
}

function Tabs<V extends string>({ kind, items, value, onChange, label }: { kind: string; items: TabItem<V>[]; value: V; onChange: (v: V) => void; label?: string }) {
  return (
    <div className={kind} role="tablist" aria-label={label}>
      {items.map((t) => (
        <button key={t.value} type="button" role="tab" aria-selected={t.value === value} onClick={() => onChange(t.value)}>
          {t.icon && <Icon name={t.icon} size={13} />}
          {t.title}
          {t.count !== undefined && t.count !== null && <Counter n={t.count} />}
        </button>
      ))}
    </div>
  );
}

export const SegmentedTabs = <V extends string>(p: { items: TabItem<V>[]; value: V; onChange: (v: V) => void; label?: string }) => <Tabs kind="segmented" {...p} />;
export const UnderlineTabs = <V extends string>(p: { items: TabItem<V>[]; value: V; onChange: (v: V) => void; label?: string }) => <Tabs kind="underline-tabs" {...p} />;

export const TextField = ({ className, ...rest }: ComponentProps<"input">) => <input className={cx("field", className)} spellCheck={false} {...rest} />;
export const TextArea = ({ className, ...rest }: ComponentProps<"textarea">) => <textarea className={cx("field", className)} {...rest} />;

export function Select<V extends string>({ value, options, onChange, label, width }: { value: V; options: { value: V; title: string }[]; onChange: (v: V) => void; label: string; width?: number }) {
  return (
    <select className="field" style={{ width: width ?? "auto" }} value={value} aria-label={label} onChange={(e) => onChange(e.target.value as V)}>
      {options.map((o) => <option key={o.value} value={o.value}>{o.title}</option>)}
    </select>
  );
}

export type Inclusion = "all" | "some" | "none";

export function Checkbox({ state, onChange, label, title }: { state: Inclusion | boolean; onChange: () => void; label: string; title?: string }) {
  const s: Inclusion = state === true ? "all" : state === false ? "none" : state;
  return (
    <button type="button" role="checkbox" className="check" aria-checked={s === "some" ? "mixed" : s === "all"} aria-label={label} title={title} onClick={(e) => { e.stopPropagation(); onChange(); }}>
      {s === "all" && <Icon name="checkmark" size={10} bold />}
      {s === "some" && <Icon name="minus" size={10} bold />}
    </button>
  );
}

export function Toggle({ on, onChange, label, disabled }: { on: boolean; onChange: (v: boolean) => void; label: string; disabled?: boolean }) {
  return <button type="button" role="switch" className="switch" aria-checked={on} aria-label={label} disabled={disabled} onClick={() => onChange(!on)} />;
}

export function EmptyState({ icon, title, detail, children }: { icon?: string; title: string; detail?: ReactNode; children?: ReactNode }) {
  return (
    <div className="empty">
      {icon && <Icon name={icon} size={34} className="faint" />}
      <h3>{title}</h3>
      {detail && <p>{detail}</p>}
      {children}
    </div>
  );
}

/** "5m", kept current; the full date on hover. */
export function Ago({ date, className }: { date: string | number | Date; className?: string }) {
  const now = useNow();
  return (
    <time className={cx("nums", className)} title={new Date(date).toLocaleString()}>{ago(date, now)}</time>
  );
}

export const Swatch = ({ color, size = 8 }: { color: string; size?: number }) => (
  <span style={{ width: size, height: size, borderRadius: 2, background: color, flex: "none", display: "inline-block" }} />
);

/** The thin rail that marks which stream of work a card belongs to. */
export function LaneCard({ edge = "var(--border)", children, className, style, ...rest }: HTMLAttributes<HTMLDivElement> & { edge?: string; style?: CSSProperties }) {
  return (
    <div className={cx("lane-card", className)} style={style} {...rest}>
      <span className="lane-rail" style={{ background: edge }} />
      {children}
    </div>
  );
}

export function Banner({ tone = "warn", icon, children }: { tone?: "good" | "warn" | "bad" | "accent" | "agent"; icon?: string; children: ReactNode }) {
  const color = `var(--${{ good: "success", warn: "warning", bad: "danger", accent: "accent", agent: "agent" }[tone]})`;
  return (
    <div className="row wrap" style={{ padding: "10px 14px", gap: 12, borderRadius: "var(--radius-md)", background: tint(color, 10), border: `1px solid ${tint(color, 35)}` }}>
      {icon && <Icon name={icon} style={{ color }} />}
      {children}
    </div>
  );
}

/** A button that confirms in place: the first click arms it, the second does it. */
export function ConfirmButton({ confirm, onConfirm, children, ...rest }: ButtonProps & { confirm: string; onConfirm: () => void }) {
  const [armed, setArmed] = useState(false);
  return (
    <Button {...rest} variant={armed ? "destructive" : rest.variant} onBlur={() => setArmed(false)} onClick={() => { if (armed) onConfirm(); setArmed(!armed); }}>
      {armed ? confirm : children}
    </Button>
  );
}
