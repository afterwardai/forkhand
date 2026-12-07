// How each reason to look at something is drawn. `InboxView.swift` (InboxKind).

import { isMac } from "../components";
import { catalog } from "../lib/store";
import type { InboxKind } from "../lib/types";

const looks: Record<InboxKind, { color: string; icon: string; hint: string }> = {
  reviewRequested: { color: "var(--accent)", icon: "eye", hint: "Someone is waiting on you" },
  conflicts: { color: "var(--danger)", icon: "arrow.triangle.merge", hint: "Yours, and no longer merges" },
  changesRequested: { color: "var(--danger)", icon: "plusminus", hint: "Yours, sent back by a reviewer" },
  ciFailing: { color: "var(--danger)", icon: "xmark.circle", hint: "Yours, with red checks" },
  needsRestack: { color: "var(--warning)", icon: "arrow.triangle.2.circlepath", hint: "The pull request under it has merged" },
  readyToMerge: { color: "var(--success)", icon: "checkmark.circle", hint: "Yours, approved, and still open" },
  unpushedWork: { color: "var(--danger)", icon: "icloud.slash", hint: `Commits that exist only on this ${isMac ? "Mac" : "computer"}` },
  idleChanges: { color: "var(--warning)", icon: "pencil", hint: "Uncommitted work with no agent running" },
};

export const inboxLook = (kind: InboxKind) => ({ ...looks[kind], title: catalog().inboxKinds.find((k) => k.id === kind)?.title ?? kind });
