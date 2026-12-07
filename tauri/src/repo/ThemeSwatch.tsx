// One theme to pick, drawn in its own colours. `ThemeSwatch.swift`.

import { Icon } from "../components";
import type { ThemeId } from "../lib/types";

export function ThemeSwatch({ id, title, selected, onPick }: { id: ThemeId; title: string; selected: boolean; onPick: () => void }) {
  const bar = (width: number, color: string, height = 4) => <span style={{ width, height, borderRadius: 2, background: color, flex: "none" }} />;
  return (
    <button type="button" className="repo-swatch" aria-pressed={selected} title={title} onClick={onPick}>
      <span data-theme={id} style={{ display: "flex", height: 54 }}>
        <span style={{ width: 34, flex: "none", background: "var(--sidebar)" }} />
        <span style={{ flex: 1, padding: 6, background: "var(--background)", display: "flex" }}>
          <span className="col" style={{ flex: 1, gap: 5, padding: 8, background: "var(--card)", justifyContent: "center" }}>
            {bar(70, "var(--foreground)")}
            {bar(46, "var(--muted)")}
            <span className="row" style={{ gap: 4 }}>
              {["success", "danger", "accent", "agent", "done"].map((c) => <span key={c} style={{ width: 7, height: 7, borderRadius: "50%", background: `var(--${c})` }} />)}
              <span className="spacer" />
              {bar(22, "var(--cta)", 8)}
            </span>
          </span>
        </span>
      </span>
      <span className="row caption" style={{ gap: 6, padding: "6px 8px", background: "var(--card)" }}>
        <Icon name={selected ? "largecircle.fill.circle" : "circle"} size={11} className={selected ? "info" : "faint"} />
        <span className="truncate" style={{ fontWeight: selected ? 600 : 400 }}>{title.replace("GitHub ", "")}</span>
      </span>
    </button>
  );
}
