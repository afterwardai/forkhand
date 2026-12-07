// The bell in the top bar: what toasts said recently, newest first. `Palette.swift` (NotificationsButton).

import { Ago, Icon, Popover } from "../components";
import { setUi, useUi } from "../lib/ui";

export function NotificationsButton() {
  const notices = useUi((s) => s.notices);
  const unread = notices.filter((n) => !n.read).length;
  return (
    <Popover
      align="end"
      onClose={() => setUi((s) => ({ notices: s.notices.map((n) => ({ ...n, read: true })) }))}
      trigger={({ open, toggle }) => (
        <button type="button" className="chrome-button" aria-expanded={open} onClick={toggle} title="Notifications" aria-label={unread ? `Notifications, ${unread} unread` : "Notifications"}>
          <Icon name={unread ? "bell.badge" : "bell"} size={15} className={unread ? "agent" : "dim"} />
        </button>
      )}
    >
      {(close) => (
        <div style={{ width: 340 }}>
          <div className="row" style={{ padding: 12 }}>
            <span className="strong">Notifications</span>
            <span className="spacer" />
            {notices.length > 0 && <button type="button" className="caption dim" onClick={() => setUi({ notices: [] })}>Clear</button>}
          </div>
          <div className="hline muted" />
          {notices.length === 0 && <div className="caption faint" style={{ padding: 12 }}>Nothing yet.</div>}
          <div className="scroll" style={{ maxHeight: 360 }}>
            {notices.map((n) => (
              <button key={n.id} type="button" disabled={!n.open} onClick={() => { close(); n.open?.(); }} style={{ display: "block", width: "100%", padding: "8px 12px", borderBottom: "1px solid var(--border-muted)" }}>
                <span className="row" style={{ gap: 6 }}>
                  <span className="strong fill">{n.title}</span>
                  <Ago date={n.date} className="caption faint" />
                </span>
                {n.detail && <span className="caption dim" style={{ display: "block" }}>{n.detail}</span>}
              </button>
            ))}
          </div>
        </div>
      )}
    </Popover>
  );
}
