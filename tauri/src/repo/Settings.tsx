// Settings: looks, where agents run, which model, what scanning may spend, and what agents may do without asking.
// `SettingsView.swift`.

import { useEffect, useRef, useState, type ReactNode } from "react";
import { Box, Button, Icon, IconButton, Menu, ModelIcon, SegmentedTabs, Spinner, TextField, Toggle, isMac } from "../components";
import * as api from "../lib/api";
import { money, tint } from "../lib/format";
import { setSetting, textScale, useSetting } from "../lib/settings";
import { catalog, useSlice } from "../lib/store";
import type { AgentPermissions, ModelInfo, ScanProviderKind } from "../lib/types";
import { run } from "../lib/ui";
import { PermissionsEditor } from "../work";
import { modelSubtitle, relativeNamed, tokensText, withPrefix } from "./logic";
import { ThemeSwatch } from "./ThemeSwatch";
import "./repo.css";

const defaults = { origin: "https://router.inference.ai.exchange", prefix: "cc.anthropic/" };

export function Settings() {
  const settings = useSlice("settings");
  const endpoint = settings.scanKind === "API endpoint";
  return (
    <div className="page" style={{ alignItems: "center" }}>
      <div className="col" style={{ width: "100%", maxWidth: 720, gap: 20, flex: "none" }}>
        <div className="col" style={{ gap: 4 }}>
          <h1 style={{ fontSize: "calc(22px * var(--ts))", fontWeight: 600 }}>Settings</h1>
          <span className="dim">Agents</span>
        </div>
        <Appearance />
        <Provider />
        {endpoint && <Endpoint />}
        {endpoint && <Model />}
        <Scanning />
        <Permissions />
        <p className="caption faint">Keys are kept in your Keychain. Diffs are redacted for secrets before an agent sees them, and agents get read-only tools.</p>
      </div>
    </div>
  );
}

const Body = ({ children, gap = 10 }: { children: ReactNode; gap?: number }) => <div className="col" style={{ padding: 12, gap }}>{children}</div>;

function Field({ label, children }: { label: string; children: ReactNode }) {
  return (
    <div className="col" style={{ gap: 5 }}>
      <span className="caption dim" style={{ fontWeight: 500 }}>{label}</span>
      {children}
    </div>
  );
}

/** A text field on a saved value: what is typed stays put while the save comes back. */
function SettingField({ value, onChange, label, placeholder, width }: { value: string; onChange: (v: string) => void; label: string; placeholder: string; width?: number }) {
  const [draft, setDraft] = useState(value);
  const typing = useRef(false);
  useEffect(() => {
    if (!typing.current) setDraft(value);
  }, [value]);
  return (
    <TextField
      aria-label={label}
      placeholder={placeholder}
      style={width ? { maxWidth: width } : undefined}
      value={draft}
      onFocus={() => (typing.current = true)}
      onBlur={() => (typing.current = false)}
      onChange={(e) => {
        setDraft(e.target.value);
        onChange(e.target.value);
      }}
    />
  );
}

function Appearance() {
  const [theme, setTheme] = useSetting("appTheme", catalog().standardTheme);
  const [scale, setScale] = useSetting("textScale", textScale.standard);
  const [follow, setFollow] = useSetting("followSystem", false);
  const followLabel = isMac ? "Match the Mac's light or dark setting" : "Match the system's light or dark setting";
  const sizes = [0.86, textScale.standard, 1.08, 1.2];
  const nearest = sizes.reduce((a, b) => (Math.abs(b - scale) < Math.abs(a - scale) ? b : a));
  return (
    <Box title="Appearance">
      <Body>
        <div className="row">
          <Toggle on={follow} onChange={setFollow} label={followLabel} />
          <span className="strong">{followLabel}</span>
        </div>
        <span className="caption dim">
          Switches between forkhand Light and forkhand Dark when {isMac ? "macOS" : "the system"} does. Pick a different theme below and it stays until {isMac ? "the Mac" : "the system"} changes.
        </span>
        <span className="strong">Theme</span>
        <div className="repo-swatches">
          {catalog().themes.map((t) => <ThemeSwatch key={t.id} id={t.id} title={t.title} selected={t.id === theme} onPick={() => setTheme(t.id)} />)}
        </div>
        <p className="caption dim">GitHub's own themes. The colourblind themes mark added and removed with blue and orange in place of green and red.</p>
        <div className="hline muted" />
        <div className="row wrap" style={{ gap: 12 }}>
          <span className="strong">Text size</span>
          <SegmentedTabs label="Text size" items={["Small", "Default", "Large", "Largest"].map((title, i) => ({ value: String(sizes[i]), title }))} value={String(nearest)} onChange={(v) => setScale(Number(v))} />
          <span className="mono nums faint">{Math.round((scale / textScale.standard) * 100)}%</span>
        </div>
        <p className="caption dim">Applies to the whole app. ⌘+ and ⌘− zoom in steps; ⌘0 goes back to the default. Paths, numbers and code stay in a fixed-width font.</p>
      </Body>
    </Box>
  );
}

function Provider() {
  const kind = useSlice("settings").scanKind;
  return (
    <Box title="Where agents run">
      <Body>
        <div>
          <SegmentedTabs<ScanProviderKind> label="Where agents run" items={[{ value: "API endpoint", title: "API endpoint" }, { value: "Claude account", title: "Claude account" }]} value={kind} onChange={(v) => setSetting("scanKind", v)} />
        </div>
        <p className="dim">
          {kind === "API endpoint" ? (
            "Claude Code runs against any Anthropic- or OpenAI-compatible endpoint you point it at: your own router, a hosted API, or a local server."
          ) : (
            <>Uses the account the <code className="mono">claude</code> command is signed in to. Run <code className="mono">claude</code> in a terminal to sign in.</>
          )}
        </p>
      </Body>
    </Box>
  );
}

function Endpoint() {
  const models = useSlice("models");
  const [origin, setOrigin] = useSetting("scanOrigin", defaults.origin);
  const [retention, setRetention] = useSetting("scanRetention", "allowed");
  const [prefix, setPrefix] = useSetting("scanModelPrefix", defaults.prefix);
  const [key, setKey] = useState("");
  const [shown, setShown] = useState(false);
  const saved = useRef<string | null>(null);
  const draft = useRef("");
  draft.current = key.trim();

  const commit = () => {
    if (saved.current === null || draft.current === saved.current) return;
    saved.current = draft.current;
    void run(api.setKey("liquid", draft.current));
  };
  const connect = () => {
    commit();
    void run(api.fetchModels(origin, draft.current));
  };
  useEffect(() => {
    void run(api.getKey("liquid")).then((value) => {
      if (value === undefined) return;
      saved.current = value;
      setKey(value);
      if (value && models.models.length === 0) void run(api.fetchModels());
    });
    return commit;
  }, []);

  const preset = (name: string, to: string, modelPrefix: string) => ({
    title: name,
    onSelect: () => {
      setOrigin(to);
      setPrefix(modelPrefix);
      void run(api.clearModels());
    },
  });
  const notes: Record<string, string> = {
    allowed: "Sends x-architect-retention: allowed, so any provider may take a scan. A guardrail on your key can still require zero retention; a request can't loosen it.",
    none: "Sends x-architect-retention: none. Only providers that promise not to keep the prompt can take a scan.",
    unset: "Sends no retention rule, so your key's defaults apply.",
  };
  return (
    <Box title="Endpoint">
      <Body gap={14}>
        <Field label="Base URL">
          <div className="row">
            <SettingField label="Base URL" placeholder={defaults.origin} value={origin} onChange={setOrigin} />
            <Menu
              align="end"
              trigger={({ toggle }) => (
                <Button variant="ghost" onClick={toggle}>
                  Presets
                  <Icon name="chevron.down" size={10} className="faint" />
                </Button>
              )}
              items={[
                preset("Liquid Inference", defaults.origin, defaults.prefix),
                preset("Anthropic", "https://api.anthropic.com", ""),
                preset("OpenAI", "https://api.openai.com", ""),
                preset("Ollama (local)", "http://localhost:11434", ""),
              ]}
            />
          </div>
        </Field>
        <Field label="API key">
          <div className="row">
            <TextField
              type={shown ? "text" : "password"}
              aria-label="API key"
              placeholder="sk-liquid-… or sk-ant-…"
              autoComplete="off"
              value={key}
              onChange={(e) => setKey(e.target.value)}
              onBlur={commit}
              onKeyDown={(e) => e.key === "Enter" && commit()}
            />
            <IconButton icon={shown ? "eye.slash" : "eye"} help={shown ? "Hide the key" : "Show the key"} onClick={() => setShown(!shown)} />
          </div>
        </Field>
        <div className="row wrap" style={{ gap: 10 }}>
          <Button variant={models.models.length === 0 ? "default" : "secondary"} icon="arrow.clockwise" busy={models.loading} onClick={connect}>
            {models.models.length === 0 ? "Connect and list models" : "Refresh models"}
          </Button>
          {models.error ? (
            <span className="row caption warn">
              <Icon name="exclamationmark.triangle.fill" size={12} />
              {models.error}
            </span>
          ) : (
            models.models.length > 0 && (
              <span className="row caption dim">
                <Icon name="checkmark.circle.fill" size={12} />
                {models.models.length} models · {models.fetchedAt ? relativeNamed(models.fetchedAt) : "saved list"}
              </span>
            )
          )}
        </div>
        <Field label="Data retention">
          <div>
            <SegmentedTabs label="Data retention" items={[{ value: "allowed", title: "Allowed" }, { value: "none", title: "Zero retention only" }, { value: "unset", title: "Don't send" }]} value={retention} onChange={setRetention} />
          </div>
          <p className="caption faint">{notes[retention]}</p>
        </Field>
        <details className="dim">
          <summary>Advanced</summary>
          <div className="col" style={{ paddingTop: 8 }}>
            <Field label="Model id prefix">
              <SettingField label="Model id prefix" placeholder={defaults.prefix} width={260} value={prefix} onChange={setPrefix} />
            </Field>
            <p className="caption faint">Added in front of the chosen model when the endpoint routes Claude Code by prefixed ids. Leave empty for Anthropic, OpenAI and most local servers.</p>
          </div>
        </details>
      </Body>
    </Box>
  );
}

function Model() {
  const all = useSlice("models").models;
  const selected = useSlice("settings").scanModel;
  const [prefix] = useSetting("scanModelPrefix", defaults.prefix);
  const [filter, setFilter] = useState("");
  const [kind, setKind] = useState<"text" | "all">("text");
  const pool = kind === "text" ? all.filter((m) => !m.modality || m.modality === "text") : all;
  const q = filter.toLowerCase();
  const shown = q ? pool.filter((m) => m.id.toLowerCase().includes(q) || (m.name ?? "").toLowerCase().includes(q)) : pool;
  const sent = withPrefix(selected, prefix);
  return (
    <Box title="Model" count={all.length ? pool.length : undefined}>
      <Body gap={12}>
        <Field label="Selected">
          <SettingField label="Selected model" placeholder="model id" value={selected} onChange={(v) => setSetting("scanModel", v)} />
        </Field>
        {all.length === 0 ? (
          <p className="dim">Connect to the endpoint to pick from its model list, or type a model id above.</p>
        ) : (
          <>
            <div className="row" style={{ gap: 10 }}>
              <div className="repo-search fill" style={{ height: 27, background: "var(--inset)" }}>
                <Icon name="magnifyingglass" size={12} className="faint" />
                <input placeholder="Filter models" aria-label="Filter models" spellCheck={false} value={filter} onChange={(e) => setFilter(e.target.value)} />
              </div>
              {all.some((m) => m.modality) && <SegmentedTabs label="Kind of model" items={[{ value: "text", title: "Text" }, { value: "all", title: "All" }]} value={kind} onChange={setKind} />}
            </div>
            {shown.length === 0 ? (
              <p className="dim">No model matches.</p>
            ) : (
              <div className="scroll col" style={{ gap: 0, maxHeight: 280, border: "1px solid var(--border-muted)", borderRadius: 6 }}>
                {shown.map((m) => <ModelRow key={m.id} model={m} on={m.id === selected} />)}
              </div>
            )}
          </>
        )}
        {sent !== selected && <span className="mono faint">Sent to the endpoint as {sent}</span>}
      </Body>
    </Box>
  );
}

function ModelRow({ model: m, on }: { model: ModelInfo; on: boolean }) {
  const subtitle = modelSubtitle(m);
  const price = m.outputPrice;
  return (
    <button type="button" className="repo-model-row" aria-pressed={on} onClick={() => setSetting("scanModel", m.id)}>
      <Icon name={on ? "largecircle.fill.circle" : "circle"} size={13} className={on ? "info" : "faint"} />
      <ModelIcon model={m.id} size={18} />
      <span className="col fill" style={{ gap: 1 }}>
        <span className="truncate" style={{ fontWeight: on ? 600 : 400 }}>{m.name || m.id}</span>
        {subtitle && <span className="micro faint truncate">{subtitle}</span>}
      </span>
      {m.isRouter && <span className="micro info nowrap">picks for you</span>}
      {m.supportsTools === false && <span className="micro warn nowrap" title="This model doesn't list tool use, which an agent needs.">no tools</span>}
      {m.providers !== undefined && <span className="micro faint nowrap" style={{ minWidth: 70, textAlign: "right" }}>{m.providers} provider{m.providers === 1 ? "" : "s"}</span>}
      {price !== undefined && <span className="micro faint nums nowrap" style={{ minWidth: 58, textAlign: "right" }} title="Cheapest live offer, per million generated tokens">{money(price)}/M</span>}
      {m.contextLength !== undefined && <span className="micro faint nums" style={{ minWidth: 44, textAlign: "right" }}>{tokensText(m.contextLength)}</span>}
      {m.modality && m.modality !== "text" && <span className="micro faint">{m.modality}</span>}
    </button>
  );
}

function Stepper({ title, value, min, max, step, format, onChange }: { title: string; value: number; min: number; max: number; step: number; format: (v: number) => string; onChange: (v: number) => void }) {
  const set = (v: number) => onChange(Math.min(max, Math.max(min, v)));
  return (
    <div className="row">
      <span>{title}</span>
      <span className="spacer" />
      <span className="dim nums" style={{ minWidth: 56, textAlign: "right" }}>{format(value)}</span>
      <span className="row" style={{ gap: 0 }}>
        <IconButton className="repo-boxed" icon="minus" help={`Less: ${title}`} disabled={value <= min} onClick={() => set(value - step)} />
        <IconButton className="repo-boxed" icon="plus" help={`More: ${title}`} disabled={value >= max} onClick={() => set(value + step)} />
      </span>
    </div>
  );
}

function Scanning() {
  const [enabled, setEnabled] = useSetting("agentScanEnabled", true);
  const [limit, setLimit] = useSetting("agentScanLimit", 12);
  const [budget, setBudget] = useSetting("agentScanBudget", 0.75);
  const [minutes, setMinutes] = useSetting("agentScanTimeoutMinutes", 7);
  const spent = useSlice("runs").agentSpend;
  return (
    <Box title="PR scanning">
      <Body gap={12}>
        <div className="row">
          <Toggle on={enabled} onChange={setEnabled} label="Scan open PRs with an agent in the background" />
          <span>Scan open PRs with an agent in the background</span>
        </div>
        <Stepper title="Newest PRs scanned automatically" value={limit} min={1} max={40} step={1} format={String} onChange={setLimit} />
        <Stepper title="Spend limit per scan" value={Math.round(budget * 100)} min={10} max={500} step={25} format={(c) => `$${(c / 100).toFixed(2)}`} onChange={(c) => setBudget(c / 100)} />
        <Stepper title="Time limit per scan" value={minutes} min={1} max={30} step={1} format={(m) => `${m} min`} onChange={setMinutes} />
        {spent > 0 && <span className="caption faint nums">${spent.toFixed(2)} spent this session</span>}
      </Body>
    </Box>
  );
}

function Permissions() {
  const permissions = useSlice("settings").globalPermissions;
  const change = (next: AgentPermissions) => {
    setSetting("agentAllow", next.allow);
    setSetting("agentYolo", next.yolo);
  };
  return (
    <Box title="Permissions" style={permissions.yolo ? { borderColor: tint("var(--danger)", 45) } : undefined}>
      <Body>
        <PermissionsEditor permissions={permissions} onChange={change} />
      </Body>
    </Box>
  );
}
