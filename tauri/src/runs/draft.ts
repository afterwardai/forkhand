// The agent being written on the Team tab: a new one or an edit. Kept in `ui.teamDraft` so it survives a change of tab.

import type { FactoryAgent } from "../lib/types";
import { setUi } from "../lib/ui";

export function editAgent(a: FactoryAgent, isNew: boolean, { copy = false, keepName = false } = {}) {
  let agent = a;
  if (isNew) {
    agent = {
      ...a, id: "", custom: true, paused: undefined,
      name: keepName ? a.name : copy ? `${a.name} 2` : "",
      summary: copy ? a.summary : "",
      standing: copy ? a.standing : undefined,
      ...(copy ? {} : { icon: "sparkles", jobs: undefined, skills: undefined }),
    };
  }
  setUi({ teamDraft: { agent, isNew } });
}
