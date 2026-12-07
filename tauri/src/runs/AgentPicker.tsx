// The model button: the current model, and every account's models. Picking one changes it for this run or chat only.

import { useEffect, useState } from "react";
import { Button, Icon, ModelIcon, Popover, shortModel, TextField } from "../components";
import * as api from "../lib/api";
import { useSetting } from "../lib/settings";
import { catalog, useSlice } from "../lib/store";
import type { AgentChoice } from "../lib/types";
import { run } from "../lib/ui";
import { ModelPickerPanel } from "../repo";
import "./common";

export function AgentPicker({ selection, onChange }: { selection: AgentChoice; onChange: (next: AgentChoice) => void }) {
  const [open, setOpen] = useState(false);
  const [askKey, setAskKey] = useState(false);
  const [key, setKey] = useState("");
  const zen = useSlice("models").openCodeModels.length;
  const [origin] = useSetting("scanOrigin", "https://router.inference.ai.exchange");
  useEffect(() => {
    if (zen === 0) void api.fetchOpenCodeModels().catch(() => {});
  }, [zen]);

  const title = (id: AgentChoice["source"]) => catalog().agentSources.find((s) => s.id === id)?.title ?? id;
  const account = selection.source === "liquid" && !origin.includes("inference.ai.exchange") ? "API endpoint" : title(selection.source);
  const name = shortModel(selection.model);

  const save = async () => {
    const k = key.trim();
    if (!k) return;
    setAskKey(false);
    await run(api.setKey("openCode", k));
    void run(api.fetchOpenCodeModels());
  };

  return (
    <>
      <Popover
        open={open}
        onOpenChange={setOpen}
        trigger={({ toggle }) => (
          <Button variant="ghost" size="xs" onClick={toggle} title={`${account} · ${selection.model}. Applies to this conversation only.`} aria-label={`Model: ${name}`}>
            <ModelIcon model={selection.model} size={13} />
            <span className="mono">{name}</span>
            <Icon name="chevron.up.chevron.down" size={9} className="faint" />
          </Button>
        )}
      >
        {(close) => (
          <ModelPickerPanel
            selection={selection}
            onChange={onChange}
            onClose={close}
            onAddKey={() => {
              close();
              setKey("");
              setAskKey(true);
            }}
          />
        )}
      </Popover>
      <Popover open={askKey} onOpenChange={setAskKey} trigger={() => <span />}>
        {() => (
          <div className="col" style={{ padding: 12, gap: 10 }}>
            <span className="strong">OpenCode Zen key</span>
            <span className="caption dim">Kept in your Keychain. Sent only to opencode.ai.</span>
            <TextField type="password" placeholder="sk-…" value={key} autoFocus style={{ width: 300 }} onChange={(e) => setKey(e.target.value)} onKeyDown={(e) => e.key === "Enter" && void save()} />
            <div className="row" style={{ justifyContent: "flex-end" }}>
              <Button variant="outline" size="sm" onClick={() => setAskKey(false)}>Cancel</Button>
              <Button variant="default" size="sm" disabled={!key.trim()} onClick={() => void save()}>Save</Button>
            </div>
          </div>
        )}
      </Popover>
    </>
  );
}
