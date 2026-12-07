// Listeners start an agent by themselves when something happens to a pull request. `ListenerState.swift` (ListenersView).

import { useEffect, useState } from "react";
import { Button, Counter, IconButton, Select, TextField, Toggle } from "../components";
import * as api from "../lib/api";
import { ago, tint } from "../lib/format";
import { useNow } from "../lib/hooks";
import { catalog, useSlice } from "../lib/store";
import type { ListenerView, Trigger } from "../lib/types";
import { run as attempt } from "../lib/ui";
import { agoWords, cost } from "./common";
import { listenerExpired, listenerTitle } from "./logic";

function Row({ l }: { l: ListenerView }) {
  const now = useNow();
  const expired = listenerExpired(l, now);
  const over = l.capUSD != null && l.spent >= l.capUSD;
  const [word, color] = expired ? ["Expired", "var(--faint)"] : over ? ["Limit reached", "var(--warning)"] : l.enabled ? ["Listening", "var(--success)"] : ["Off", "var(--faint)"];
  const until = l.expiresAt
    ? expired ? `ended ${agoWords(ago(l.expiresAt, now))}` : `until ${new Date(l.expiresAt).toLocaleDateString([], { weekday: "short", day: "numeric", month: "short" })}`
    : "no end date";
  return (
    <div className="row" style={{ alignItems: "flex-start", gap: 12, padding: "10px 14px", borderBottom: "1px solid var(--border-muted)" }}>
      <span style={{ width: 8, height: 8, marginTop: 6, borderRadius: 4, background: color, flex: "none", boxShadow: `0 0 0 2px ${tint(color!, 20)}` }} />
      <div className="col fill" style={{ gap: 3 }}>
        <span className="strong">{listenerTitle(l, catalog().triggers)}</span>
        <div className="row wrap caption faint">
          <span style={{ color }}>{word}</span>
          <span>{until}</span>
          <span>{cost(l.spent) + (l.capUSD != null ? ` of ${cost(l.capUSD)}` : " spent")}</span>
          <span>started {l.firedCount} job{l.firedCount === 1 ? "" : "s"}</span>
        </div>
      </div>
      <Toggle label="Listener on" on={l.enabled} onChange={(on) => void attempt(api.setListenerEnabled(l.id, on))} />
      <IconButton icon="trash" help="Delete this listener" onClick={() => void attempt(api.deleteListener(l.id))} />
    </div>
  );
}

const Field = ({ label, children }: { label: string; children: React.ReactNode }) => (
  <div className="col" style={{ gap: 4 }}>
    <span className="caption faint">{label}</span>
    {children}
  </div>
);

export function ListenersView() {
  const listeners = useSlice("factory").listeners;
  const user = useSlice("inbox").githubUser;
  const [trigger, setTrigger] = useState<Trigger>("ciFails");
  const [days, setDays] = useState("7");
  const [cap, setCap] = useState("5");
  const [pattern, setPattern] = useState("docs/**");
  const chosen = catalog().triggers.find((t) => t.id === trigger);
  const job = catalog().jobKinds.find((k) => k.id === chosen?.job);
  const needsUser = trigger !== "filesChange" && !user;

  useEffect(() => void api.checkFileListeners().catch(() => {}), []);

  const add = () => {
    const expires = days === "0" ? null : new Date(Date.now() + Number(days) * 86_400_000).toISOString().replace(/\.\d+Z$/, "Z");
    void attempt(api.addListener(trigger, expires, cap === "0" ? null : Number(cap), trigger === "filesChange" ? pattern.trim() : null));
  };

  return (
    <div className="runs-page" style={{ padding: 24 }}>
      <div className="col" style={{ width: "100%", maxWidth: 860, gap: 18 }}>
        <div className="col" style={{ gap: 4 }}>
          <span className="title">Listeners</span>
          <span className="dim" style={{ maxWidth: 640 }}>
            A listener starts an agent by itself when something happens to a pull request, until a date or a spending limit. It starts one job at a time, never starts the same job twice for one problem, and never pushes.
          </span>
        </div>
        <div className="card col" style={{ padding: 16, gap: 12 }}>
          <span className="strong">New listener</span>
          <div className="row wrap" style={{ alignItems: "flex-end", gap: 14 }}>
            <Field label="When">
              <Select label="When" width={300} value={trigger} onChange={setTrigger} options={catalog().triggers.map((t) => ({ value: t.id, title: t.title }))} />
            </Field>
            <Field label="For">
              <Select label="For" width={140} value={days} onChange={setDays} options={[{ value: "1", title: "1 day" }, { value: "3", title: "3 days" }, { value: "7", title: "1 week" }, { value: "0", title: "Until I stop it" }]} />
            </Field>
            <Field label="Spend at most">
              <Select label="Spend at most" width={110} value={cap} onChange={setCap} options={[{ value: "2", title: "$2" }, { value: "5", title: "$5" }, { value: "10", title: "$10" }, { value: "0", title: "No limit" }]} />
            </Field>
            {trigger === "filesChange" && (
              <Field label="Files">
                <TextField className="mono" aria-label="Files" placeholder="docs/**" value={pattern} style={{ width: 180 }} onChange={(e) => setPattern(e.target.value)} />
              </Field>
            )}
          </div>
          <div className="row wrap" style={{ gap: 10 }}>
            <Button
              variant="default"
              icon="ear"
              disabled={needsUser || (trigger === "filesChange" && !pattern.trim())}
              title={needsUser ? "Needs your GitHub sign-in, so it knows which pull requests are yours" : ""}
              onClick={add}
            >
              Turn it on
            </Button>
            <span className="caption faint">Then: {chosen?.actionTitle.toLowerCase()}, as {job?.title}.</span>
          </div>
        </div>
        <div className="col" style={{ gap: 8 }}>
          <div className="row">
            <span className="headline">On now</span>
            <Counter n={listeners.filter((l) => l.enabled).length} />
          </div>
          {listeners.length === 0 ? (
            <span className="caption faint">Nothing is listening. Add one above.</span>
          ) : (
            <div className="card" style={{ overflow: "hidden" }}>{listeners.map((l) => <Row key={l.id} l={l} />)}</div>
          )}
        </div>
      </div>
    </div>
  );
}
