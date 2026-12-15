// Pictures of people and agents. `Avatars.swift` and the agent identity in `Brand.swift`.

import { useEffect, useState } from "react";
import * as api from "../lib/api";
import { hue, initials, personGradient, tint } from "../lib/format";
import { useSetting } from "../lib/settings";
import { useSlice } from "../lib/store";
import { BotFace } from "./BotFace";
import { Icon } from "./Icon";

const found = new Map<string, Promise<string | null>>();

/** The first candidate address that loads as a picture. */
function picture(login: string, email: string | null, gravatar: boolean, pixels: number): Promise<string | null> {
  const key = `${login}|${email}|${gravatar}|${pixels}`;
  let work = found.get(key);
  if (!work) {
    work = api.avatarCandidates(login, email, gravatar, pixels).then(async (urls) => {
      for (const url of urls) {
        const ok = await new Promise<boolean>((done) => {
          const img = new Image();
          img.onload = () => done(true);
          img.onerror = () => done(false);
          img.src = url;
        });
        if (ok) return url;
      }
      return null;
    });
    found.set(key, work);
  }
  return work;
}

/** A person's picture, or their initials. Apps and bots are rounded squares, as GitHub draws them. */
export function Avatar({ login, email = null, size = 22, ring }: { login: string; email?: string | null; size?: number; ring?: string }) {
  const [gravatar] = useSetting("useGravatar", false);
  const [url, setUrl] = useState<string | null>(null);
  useEffect(() => {
    let alive = true;
    setUrl(null);
    void picture(login, email, gravatar, size * 3).then((u) => alive && setUrl(u)).catch(() => {});
    return () => void (alive = false);
  }, [login, email, gravatar, size]);
  const isApp = login.startsWith("app/") || login.endsWith("[bot]");
  return (
    <span className="avatar" title={login} style={{ width: size, height: size, fontSize: size * 0.4, background: personGradient(login), borderRadius: isApp ? size * 0.26 : "50%", boxShadow: ring ? `0 0 0 2px ${ring}` : undefined }}>
      {initials(login)}
      {url && <img src={url} alt="" />}
    </span>
  );
}

/** One colour for each agent, the same wherever it shows: from its place on the team, among the lane colours without the blue. */
export function useIdentity() {
  const agents = useSlice("team").agents;
  return (id: string | null | undefined): string => {
    if (!id) return "var(--agent)";
    const at = agents.findIndex((a) => a.id === id);
    const i = at >= 0 ? at : Math.floor(hue(id) * 360) % 97;
    const color = `var(--lane-${1 + (i % 5)})`;
    return i < 5 ? color : tint(color, 62);
  };
}

/** The bright partner of an agent's identity colour, which is made to be read as text. */
export const botColor = (identity: string) => identity.replace("var(--agent)", "var(--bot-6)").replace("--lane-", "--bot-");

/** A working agent hops, a paused one holds still. */
export const botMood = (status: string | null | undefined) => (status === "working" ? "working" : status === "paused" ? "still" : "idle");

/** An agent as its own little bot, in its own colour. */
export function AgentAvatar({ id, size = 26 }: { id: string | null | undefined; icon?: string; size?: number }) {
  const identity = useIdentity();
  const status = useSlice("team").desks[id ?? ""]?.status;
  return <BotFace seed={id || "agent"} color={botColor(identity(id))} size={size} mood={botMood(status)} />;
}
