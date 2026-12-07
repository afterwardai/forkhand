// Toasts confirm an action that finished somewhere you may not be looking. Bottom right, at most three.

import { Icon, Spinner } from "../components";
import type { ToastKind } from "../lib/types";
import { dismissToast, useUi } from "../lib/ui";

const icons: Record<Exclude<ToastKind, "loading">, [string, string, string]> = {
  success: ["checkmark.circle", "good", "Success"],
  info: ["info.circle", "info", "Info"],
  warning: ["exclamationmark.triangle", "warn", "Warning"],
  error: ["xmark.octagon", "bad", "Error"],
};

export function Toaster() {
  const toasts = useUi((s) => s.toasts);
  return (
    <div className="toaster" aria-live="polite">
      {toasts.map((t) => (
        <div key={t.id} className="toast" style={{ cursor: t.open ? "pointer" : undefined }} title={t.open ? "Open" : undefined} onClick={() => { if (t.open) { dismissToast(t.id); t.open(); } }}>
          {t.kind === "loading" ? <span className="agent"><Spinner /></span> : <Icon name={icons[t.kind][0]} className={icons[t.kind][1]} label={icons[t.kind][2]} />}
          <div className="col fill" style={{ gap: 2 }}>
            <span className="strong">{t.title}</span>
            {t.detail && <span className="caption dim">{t.detail}</span>}
          </div>
          {t.undo && <button type="button" className="strong info" onClick={(e) => { e.stopPropagation(); dismissToast(t.id); t.undo!(); }}>Undo</button>}
          <button type="button" className="faint" aria-label="Dismiss" title="Dismiss" onClick={(e) => { e.stopPropagation(); dismissToast(t.id); }}>
            <Icon name="xmark" size={11} />
          </button>
        </div>
      ))}
    </div>
  );
}
