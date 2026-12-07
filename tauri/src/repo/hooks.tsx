// Keys for a list page, and the confirmation box the repository pages share.

import { useEffect, useRef, type ReactNode } from "react";
import { Button, Sheet } from "../components";

/** Arrow keys and the like for the page's list. Quiet while typing, and while anything floats over the page. */
export function useListKeys(handle: (key: string) => boolean) {
  const ref = useRef(handle);
  ref.current = handle;
  useEffect(() => {
    const down = (e: KeyboardEvent) => {
      if (e.metaKey || e.ctrlKey || e.altKey || e.defaultPrevented) return;
      const target = e.target as HTMLElement;
      if (target.closest?.("input, textarea, select, [contenteditable], [role=separator]")) return;
      // Space on a focused button or checkbox presses it.
      if (e.key === " " && target.closest?.("button")) return;
      if (document.querySelector(".scrim, .popover, .cover")) return;
      if (ref.current(e.key)) e.preventDefault();
    };
    window.addEventListener("keydown", down);
    return () => window.removeEventListener("keydown", down);
  }, []);
}

export function ConfirmSheet({ title, message, action, danger, onConfirm, onClose, children }: {
  title: string; message?: string; action: string; danger?: boolean; onConfirm: () => void; onClose: () => void; children?: ReactNode;
}) {
  return (
    <Sheet label={title} width={420} onClose={onClose}>
      <div className="col" style={{ padding: 16, gap: 12 }}>
        <h2 className="headline">{title}</h2>
        {message && <p className="dim">{message}</p>}
        {children}
        <div className="row">
          <span className="spacer" />
          <Button variant="outline" onClick={onClose}>Cancel</Button>
          <Button variant={danger ? "destructive" : "default"} autoFocus onClick={() => { onClose(); onConfirm(); }}>{action}</Button>
        </div>
      </div>
    </Sheet>
  );
}
