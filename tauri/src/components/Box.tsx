import type { CSSProperties, ReactNode } from "react";
import { Icon } from "./Icon";
import { Counter, cx } from "./primitives";

/** A card with a heading row. */
export function Box({ title, icon, count, trailing, children, className, style }: { title?: string; icon?: string; count?: number; trailing?: ReactNode; children?: ReactNode; className?: string; style?: CSSProperties }) {
  return (
    <section className={cx("card", className)} style={{ overflow: "hidden", flex: "none", ...style }}>
      {title !== undefined && (
        <header className="row" style={{ height: 40, padding: "0 16px", borderBottom: "1px solid var(--border-muted)" }}>
          {icon && <Icon name={icon} size={13} className="dim" />}
          <h3 className="headline nowrap">{title}</h3>
          {count !== undefined && <Counter n={count} />}
          <span className="spacer" />
          {trailing}
        </header>
      )}
      {children}
    </section>
  );
}

export function TagChip({ children, tone = "neutral" }: { children: ReactNode; tone?: "good" | "warn" | "bad" | "neutral" }) {
  const color = { good: "var(--success)", warn: "var(--warning)", bad: "var(--danger)", neutral: "var(--muted)" }[tone];
  return (
    <span className="micro nums nowrap" style={{ color, padding: "1px 5px", borderRadius: 3, background: `color-mix(in srgb, ${color} ${tone === "neutral" ? 10 : 14}%, transparent)` }}>
      {children}
    </span>
  );
}
