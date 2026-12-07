// A model's maker mark and short name, wherever a model is named. `ModelIcon.swift`.

import { useEffect, useState } from "react";
import * as api from "../lib/api";
import { Icon } from "./Icon";
import { modelIconData } from "./modelIcons";

const makers = new Map<string, string | null>();
let wanted: string[] = [];
let asking: Promise<void> | null = null;

/** Asks about every model seen in this frame at once. */
function makerOf(model: string): Promise<void> {
  wanted.push(model);
  asking ??= Promise.resolve().then(async () => {
    const list = [...new Set(wanted)];
    wanted = [];
    asking = null;
    const found = await api.modelMaker(list);
    list.forEach((m, i) => makers.set(m, found[i] ?? null));
  });
  return asking;
}

export function ModelIcon({ model, size = 14 }: { model: string; size?: number }) {
  const [, redraw] = useState(0);
  useEffect(() => {
    let alive = true;
    if (!makers.has(model)) void makerOf(model).then(() => alive && redraw((n) => n + 1)).catch(() => {});
    return () => void (alive = false);
  }, [model]);
  const maker = makers.get(model);
  const data = maker ? modelIconData[maker] : undefined;
  if (!data) return <Icon name="cpu" size={size * 0.9} className="faint" />;
  return <img src={`data:image/jpeg;base64,${data}`} alt="" title={maker!} width={size} height={size} style={{ borderRadius: size * 0.24, flex: "none" }} />;
}

export const shortModel = (model: string) => model.replaceAll("cc.anthropic/", "").replaceAll("claude-", "");

export function ModelLabel({ model, size = 14, className = "mono" }: { model: string; size?: number; className?: string }) {
  return (
    <span className="row" style={{ gap: 5 }}>
      <ModelIcon model={model} size={size} />
      <span className={`${className} truncate`}>{shortModel(model)}</span>
    </span>
  );
}
