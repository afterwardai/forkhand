// "Ask about this PR". `ChatView.swift` (PRChat).

import type { PullRequest } from "../lib/types";
import { PullRequestChat } from "./Chat";

export function PrChat({ pr }: { pr: PullRequest }) {
  return <PullRequestChat pr={pr} />;
}
