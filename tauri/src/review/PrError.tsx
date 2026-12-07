// Why the pull requests could not be read, and what to do. `PRViews.swift` (PRErrorView).

import { Button, EmptyState } from "../components";
import * as api from "../lib/api";
import { run } from "../lib/ui";

export function PrError({ message }: { message: string }) {
  const m = message.toLowerCase();
  const retry = <Button onClick={() => void run(api.loadPullRequests())}>Try again</Button>;
  if (m.includes("no git remotes")) {
    return <EmptyState icon="link.badge.plus" title="No GitHub remote" detail="Add a GitHub remote to this repository to see its pull requests." />;
  }
  if (m.includes("http 5") || m.includes("timeout") || m.includes("timed out")) {
    return (
      <EmptyState icon="clock.badge.exclamationmark" title="GitHub didn't respond in time" detail="GitHub returned a server error while loading pull requests. This is usually temporary.">{retry}</EmptyState>
    );
  }
  if (["auth", "login", "401", "not logged"].some((w) => m.includes(w))) {
    return <EmptyState icon="person.crop.circle.badge.exclamationmark" title="GitHub CLI isn't signed in" detail="Run `gh auth login` in Terminal, then try again.">{retry}</EmptyState>;
  }
  return <EmptyState icon="exclamationmark.triangle" title="Can't load pull requests" detail={message}>{retry}</EmptyState>;
}
