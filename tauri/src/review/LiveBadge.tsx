// On a pull request's page: that it is kept current, when it was last checked, and how much of the hour's allowance is left. Click to
// stop or start. `LiveSyncState.swift`.

import * as api from "../lib/api";
import { useAsync, useNow } from "../lib/hooks";
import { useSetting } from "../lib/settings";
import { useSlice } from "../lib/store";

export function LiveBadge({ pr }: { pr: number }) {
  const prs = useSlice("prs");
  const [live, setLive] = useSetting("liveSync", true);
  const now = useNow(1000);
  const paused = prs.livePaused;
  // The wait it names is in minutes.
  const note = useAsync(() => api.liveNote(), [prs.liveRemaining, prs.liveReset, Math.floor(now / 60_000)]).data ?? "";
  const on = live && !paused;
  const checked = prs.liveChecked[pr];
  const since = checked ? Math.max(0, Math.floor((now - Date.parse(checked)) / 1000)) : null;
  const text = !live ? "Live off" : paused ? "Live paused" : since === null || since < 2 ? "Live" : `Live · ${since}s ago`;
  return (
    <button type="button" className="chip capsule caption nums" onClick={() => setLive(!live)}
      title={!live ? "This page is not being kept current. Click to turn live updates on." : `${note} Checking a pull request that hasn't changed costs nothing. Click to turn live updates off.`}>
      <span className="dot" style={{ color: on ? "var(--success)" : paused && live ? "var(--warning)" : "var(--faint)" }} />
      {text}
    </button>
  );
}
