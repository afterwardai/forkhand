// Things that float over the page: popovers, menus, sheets.

import { useLayoutEffect, useRef, useState, type CSSProperties, type MouseEvent, type ReactNode } from "react";
import { createPortal } from "react-dom";
import { useEscape } from "../lib/hooks";
import { Icon } from "./Icon";
import { cx } from "./primitives";

type Anchor = { left: number; top: number; right: number; bottom: number };

/** A panel under `anchor`, kept inside the window. Closes on Escape or a click elsewhere. */
export function Floating({ anchor, onClose, children, className, align = "start" }: { anchor: Anchor; onClose: () => void; children: ReactNode; className?: string; align?: "start" | "end" }) {
  const panel = useRef<HTMLDivElement>(null);
  const [style, setStyle] = useState<CSSProperties>({ visibility: "hidden", left: 0, top: 0 });
  useEscape(onClose);
  useLayoutEffect(() => {
    const place = () => {
      const el = panel.current;
      if (!el) return;
      const { offsetWidth: w, scrollHeight: h } = el;
      const left = Math.max(8, Math.min(align === "end" ? anchor.right - w : anchor.left, window.innerWidth - w - 8));
      const below = window.innerHeight - anchor.bottom - 12;
      const up = h > below && anchor.top - 12 > below;
      const maxHeight = up ? anchor.top - 12 : below;
      setStyle({ left, maxHeight, top: up ? Math.max(8, anchor.top - 4 - Math.min(h, maxHeight)) : anchor.bottom + 4 });
    };
    place();
    const watch = new ResizeObserver(place);
    if (panel.current) watch.observe(panel.current);
    return () => watch.disconnect();
  }, [anchor, align]);
  return createPortal(
    <>
      <div style={{ position: "fixed", inset: 0, zIndex: 59 }} onMouseDown={onClose} onContextMenu={(e) => { e.preventDefault(); onClose(); }} />
      <div ref={panel} className={cx("popover", className)} style={style} role="dialog">{children}</div>
    </>,
    document.body,
  );
}

/** A button and the panel it opens. `children` gets `close`. */
export function Popover({ trigger, children, className, align, onClose, open: controlled, onOpenChange }: {
  trigger: (props: { open: boolean; toggle: () => void }) => ReactNode;
  children: (close: () => void) => ReactNode;
  className?: string;
  align?: "start" | "end";
  onClose?: () => void;
  open?: boolean;
  onOpenChange?: (open: boolean) => void;
}) {
  const [own, setOwn] = useState(false);
  const open = controlled ?? own;
  const host = useRef<HTMLSpanElement>(null);
  const [anchor, setAnchor] = useState<Anchor | null>(null);
  const set = (v: boolean) => {
    setOwn(v);
    onOpenChange?.(v);
    if (!v) onClose?.();
  };
  useLayoutEffect(() => {
    setAnchor(open ? (host.current?.firstElementChild?.getBoundingClientRect() ?? null) : null);
  }, [open]);
  return (
    <span ref={host} style={{ display: "contents" }}>
      {trigger({ open, toggle: () => set(!open) })}
      {open && anchor && <Floating anchor={anchor} onClose={() => set(false)} className={className} align={align}>{children(() => set(false))}</Floating>}
    </span>
  );
}

export type MenuEntry =
  | { title: string; icon?: string; checked?: boolean; danger?: boolean; disabled?: boolean; onSelect: (e: MouseEvent) => void }
  | { heading: string }
  | { submenu: string; icon?: string; disabled?: boolean; items: MenuEntry[] }
  | "divider";

export function MenuItems({ items, close }: { items: MenuEntry[]; close: () => void }) {
  return (
    <>
      {items.map((m, i) =>
        m === "divider" ? <hr key={i} />
        : "heading" in m ? <div key={i} className="group-label">{m.heading}</div>
        : "submenu" in m ? <Submenu key={i} entry={m} close={close} />
        : (
          <button key={i} type="button" role="menuitem" className={cx(m.danger && "danger")} disabled={m.disabled} onClick={(e) => { close(); m.onSelect(e); }}>
            {m.checked !== undefined ? <Icon name="checkmark" size={12} style={{ visibility: m.checked ? "visible" : "hidden" }} /> : m.icon && <Icon name={m.icon} size={13} />}
            {m.title}
          </button>
        ),
      )}
    </>
  );
}

/** A row that opens its own menu beside it, on hover, click or the right arrow. */
function Submenu({ entry, close }: { entry: Extract<MenuEntry, { submenu: string }>; close: () => void }) {
  const row = useRef<HTMLButtonElement>(null);
  const panel = useRef<HTMLDivElement>(null);
  const [at, setAt] = useState<CSSProperties | null>(null);
  const open = () => {
    const r = row.current?.getBoundingClientRect();
    if (r && !entry.disabled) setAt({ left: r.right - 2, top: r.top - 5, visibility: "hidden" });
  };
  // Kept inside the window: to the left of its row, or higher, when there is no room.
  useLayoutEffect(() => {
    const el = panel.current, r = row.current?.getBoundingClientRect();
    if (!el || !r || at?.visibility !== "hidden") return;
    const left = r.right - 2 + el.offsetWidth > window.innerWidth - 8 ? Math.max(8, r.left - el.offsetWidth + 2) : r.right - 2;
    const height = Math.min(el.scrollHeight, window.innerHeight - 16);
    setAt({ left, top: Math.max(8, Math.min(r.top - 5, window.innerHeight - height - 8)), maxHeight: height });
  }, [at]);
  return (
    <div onMouseLeave={() => setAt(null)} style={{ display: "contents" }}>
      <button ref={row} type="button" role="menuitem" aria-haspopup="menu" aria-expanded={!!at} disabled={entry.disabled}
        onMouseEnter={open} onClick={open}
        onKeyDown={(e) => { if (e.key === "ArrowRight") open(); if (e.key === "ArrowLeft") setAt(null); }}>
        {entry.icon && <Icon name={entry.icon} size={13} />}
        {entry.submenu}
        <Icon name="chevron.right" size={10} className="faint" style={{ marginLeft: "auto" }} />
      </button>
      {at && createPortal(<div ref={panel} className="popover menu" role="menu" style={{ ...at, zIndex: 61 }}><MenuItems items={entry.items} close={close} /></div>, document.body)}
    </div>
  );
}

/** A dropdown menu. */
export function Menu({ trigger, items, align }: { trigger: (props: { open: boolean; toggle: () => void }) => ReactNode; items: MenuEntry[]; align?: "start" | "end" }) {
  return (
    <Popover trigger={trigger} className="menu" align={align}>
      {(close) => <MenuItems items={items} close={close} />}
    </Popover>
  );
}

/** A right-click menu: `const menu = useContextMenu(); <div onContextMenu={menu.open(items)}/> {menu.element}`. */
export function useContextMenu() {
  const [at, setAt] = useState<{ anchor: Anchor; items: MenuEntry[] } | null>(null);
  return {
    open: (items: MenuEntry[]) => (e: MouseEvent) => {
      e.preventDefault();
      e.stopPropagation();
      setAt({ anchor: { left: e.clientX, right: e.clientX, top: e.clientY, bottom: e.clientY }, items });
    },
    element: at && (
      <Floating anchor={at.anchor} onClose={() => setAt(null)} className="menu">
        <MenuItems items={at.items} close={() => setAt(null)} />
      </Floating>
    ),
  };
}

/** A modal box over a dimmed window. Escape and a click outside close it. */
export function Sheet({ onClose, children, width = 520, label }: { onClose: () => void; children: ReactNode; width?: number; label: string }) {
  useEscape(onClose);
  return createPortal(
    <div className="scrim" onMouseDown={(e) => e.target === e.currentTarget && onClose()}>
      <div className="sheet" style={{ width }} role="dialog" aria-modal aria-label={label}>{children}</div>
    </div>,
    document.body,
  );
}
