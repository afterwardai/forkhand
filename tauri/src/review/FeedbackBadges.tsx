// The reviewing state of a PR in a list row: who approved, how many are asked, and how many comments are still open.
// `FeedbackCard.swift` (FeedbackBadges).

import { Icon } from "../components";
import { useSlice } from "../lib/store";
import type { PullRequest } from "../lib/types";

const threads = (n: number) => `${n} comment thread${n === 1 ? "" : "s"}`;

export function FeedbackBadges({ pr }: { pr: PullRequest }) {
  const s = useSlice("prs").feedbackSummaries[pr.number];
  if (!s || (pr.isDraft && s.unresolved === 0 && s.approved.length === 0)) return null;
  const badge = (icon: string, count: number, color: string, help: string) => (
    <span className="row micro nums" style={{ gap: 3, color }} title={help} aria-label={help}>
      <Icon name={icon} size={10} />
      {count}
    </span>
  );
  return (
    <span className="row" style={{ gap: 6 }}>
      {s.unresolved > 0
        ? badge("bubble.left", s.unresolved, "var(--warning)", `${threads(s.unresolved)} still open`)
        : s.resolved > 0 && badge("checkmark.bubble", s.resolved, "var(--success)", `All ${threads(s.resolved)} resolved`)}
      {s.approved.length > 0 && badge("checkmark.circle.fill", s.approved.length, "var(--success)", `Approved by ${s.approved.join(", ")}`)}
      {s.changes.length > 0 && badge("plusminus", s.changes.length, "var(--danger)", `Changes requested by ${s.changes.join(", ")}`)}
      {s.requested.length > 0 && s.approved.length === 0 && s.changes.length === 0 &&
        badge("person.crop.circle.dashed", s.requested.length, "var(--muted)", `Review requested from ${s.requested.join(", ")}`)}
    </span>
  );
}
