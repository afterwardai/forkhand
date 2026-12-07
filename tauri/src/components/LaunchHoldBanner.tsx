// Shown when the app opens with steps that were waiting for a turn. Opening Forkhand never starts agents on its own.

import { useEffect } from "react";
import * as api from "../lib/api";
import { plural } from "../lib/format";
import { useSlice } from "../lib/store";
import { go, run, toast } from "../lib/ui";
import { Banner, Button, shortcut } from "./primitives";

export async function resumeHeld(n: number) {
  await run(api.resumeHeld());
  toast("success", `Resumed ${plural(n, "step")}`);
}

export function LaunchHoldBanner() {
  const factory = useSlice("factory");
  const settings = useSlice("settings");
  const n = factory.heldAtLaunch.length;
  const unread = n > 0 && settings.scanKind !== "Claude account" && settings.hasScanKey === null;
  // Resume needs to know whether there is a key, so it is read (once) while the banner shows.
  useEffect(() => {
    if (unread) void api.getKey("liquid").catch(() => {});
  }, [unread]);
  if (n === 0 || factory.launchBannerDismissed) return null;
  const ready = settings.scanKind === "Claude account" || settings.hasScanKey === true;
  return (
    <Banner tone="warn" icon="pause.circle">
      <div className="fill" style={{ flexBasis: 260 }}>
        <span style={{ fontWeight: 500 }}>{n} step{n === 1 ? " was" : "s were"} waiting when Forkhand closed. </span>
        <span className="dim">They stay paused until you say so, so nothing spends money on its own.</span>
      </div>
      <Button variant="default" size="sm" disabled={!ready} onClick={() => void resumeHeld(n)}>Resume {n}</Button>
      <Button variant="outline" size="sm" onClick={() => { void run(api.dismissLaunchBanner()); go("pipeline"); }}>Review each</Button>
      <Button
        variant="ghost"
        size="sm"
        onClick={() => {
          void run(api.dismissLaunchBanner());
          toast("info", "Left paused", shortcut("Choose Resume held steps in the command palette (⌘K) when you are ready."));
        }}
      >
        Leave paused
      </Button>
    </Banner>
  );
}
