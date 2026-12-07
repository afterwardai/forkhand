import { useEffect, useRef, useState, type ReactNode } from "react";
import { useSetting } from "../lib/settings";
import { cx } from "./primitives";

export interface ResizeHandleProps {
  width: number;
  onChange: (width: number) => void;
  /** Called when the drag ends, to save. */
  onCommit?: (width: number) => void;
  min: number;
  max: number;
  /** 1 when the panel is on the left of the handle, -1 when it is on the right. */
  direction?: 1 | -1;
  reset: number;
  /** Takes the gap between two islands instead of overlapping a border. */
  gap?: boolean;
}

export function ResizeHandle({ width, onChange, onCommit, min, max, direction = 1, reset, gap }: ResizeHandleProps) {
  const [dragging, setDragging] = useState(false);
  const start = useRef({ x: 0, width: 0, last: 0 });
  const clamp = (v: number) => Math.min(max, Math.max(min, v));
  return (
    <div
      className={cx("resize-handle", gap && "gap", dragging && "dragging")}
      role="separator"
      aria-orientation="vertical"
      aria-valuenow={width}
      tabIndex={0}
      title="Drag to resize. Double-click to reset."
      onPointerDown={(e) => {
        e.currentTarget.setPointerCapture(e.pointerId);
        start.current = { x: e.clientX, width, last: width };
        setDragging(true);
      }}
      onPointerMove={(e) => {
        if (!dragging) return;
        const next = clamp(start.current.width + (e.clientX - start.current.x) * direction);
        start.current.last = next;
        onChange(next);
      }}
      onPointerUp={() => {
        setDragging(false);
        onCommit?.(start.current.last);
      }}
      onDoubleClick={() => { onChange(reset); onCommit?.(reset); }}
      onKeyDown={(e) => {
        const step = e.key === "ArrowRight" ? 16 : e.key === "ArrowLeft" ? -16 : 0;
        if (!step) return;
        e.preventDefault();
        const next = clamp(width + step * direction);
        onChange(next);
        onCommit?.(next);
      }}
    />
  );
}

/** A panel width the person can drag, saved under `key`. Spread `handle` into `<ResizeHandle>`. */
export function useResizable(key: string, reset: number, min: number, max: number, direction: 1 | -1 = 1) {
  const [saved, save] = useSetting(key, reset);
  const [width, setWidth] = useState(saved);
  useEffect(() => setWidth(saved), [saved]);
  const shown = Math.min(max, Math.max(min, width));
  return { width: shown, handle: { width: shown, onChange: setWidth, onCommit: save, min, max, direction, reset } };
}

export function useElementWidth<E extends HTMLElement>() {
  const ref = useRef<E>(null);
  const [width, setWidth] = useState(0);
  useEffect(() => {
    if (!ref.current) return;
    const watch = new ResizeObserver(([entry]) => setWidth(entry!.contentRect.width));
    watch.observe(ref.current);
    return () => watch.disconnect();
  }, []);
  return [ref, width] as const;
}

/** Content with a side column; the column moves under the content when the page is narrow. */
export function Adaptive({ side, sideWidth, breakpoint = 860, children }: { side: ReactNode; sideWidth: number; breakpoint?: number; children: ReactNode }) {
  const [ref, width] = useElementWidth<HTMLDivElement>();
  const wide = width >= breakpoint;
  return (
    <div ref={ref} style={{ display: "flex", flexDirection: wide ? "row" : "column", gap: "var(--gap)", alignItems: wide ? "flex-start" : "stretch" }}>
      <div style={{ flex: wide ? "1 1 0" : "none", minWidth: 0 }}>{children}</div>
      <div style={{ width: wide ? sideWidth : "auto", flex: "none" }}>{side}</div>
    </div>
  );
}
