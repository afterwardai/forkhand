// HTML written by a model, on a page of its own in a sandboxed frame. Never put such HTML into the app's own document.

import { convertFileSrc } from "@tauri-apps/api/core";
import { useEffect, useRef, useState, type CSSProperties } from "react";
import * as api from "../lib/api";

export interface FrameMessage {
  type: string;
  [key: string]: unknown;
}

export function ReportFrame({ html, title, style, className, onMessage }: { html: string; title: string; style?: CSSProperties; className?: string; onMessage?: (m: FrameMessage) => void }) {
  const frame = useRef<HTMLIFrameElement>(null);
  const [src, setSrc] = useState<string>();
  const handler = useRef(onMessage);
  handler.current = onMessage;

  useEffect(() => {
    let alive = true;
    void api.putReport(html).then((id) => alive && setSrc(convertFileSrc(id, "report")));
    return () => void (alive = false);
  }, [html]);

  useEffect(() => {
    const listen = (e: MessageEvent) => {
      if (e.source !== frame.current?.contentWindow || typeof e.data?.type !== "string") return;
      if (e.data.type === "forkhand-open-url") void api.openUrl(String(e.data.url));
      else handler.current?.(e.data as FrameMessage);
    };
    window.addEventListener("message", listen);
    return () => window.removeEventListener("message", listen);
  }, []);

  return <iframe ref={frame} src={src} title={title} sandbox="allow-scripts" className={className} style={{ border: 0, width: "100%", height: "100%", ...style }} />;
}
