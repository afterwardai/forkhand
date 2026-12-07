// Status and provenance marks used by several areas: posts to GitHub, agents, worktrees, runs, pull requests.

import type { ReactNode } from "react";
import * as api from "../lib/api";
import { tint } from "../lib/format";
import { useSlice } from "../lib/store";
import type { AgentKind, FleetStatus, JobStatus, PostKind, PullRequest } from "../lib/types";
import { pullRequest } from "../lib/ui";
import { Icon } from "./Icon";
import { Chip, Pill, type Tone } from "./primitives";

export const postKinds: Record<PostKind, { label: string; icon: string }> = {
  preview: { label: "Preview posted", icon: "photo" },
  comment: { label: "Comment posted", icon: "bubble.left" },
  description: { label: "Description updated", icon: "text.alignleft" },
  review: { label: "Review posted", icon: "checkmark.bubble" },
  push: { label: "Pushed", icon: "arrow.up.circle" },
};

/** Opens what was posted on GitHub, when its address is known. */
export function PostedLink({ url, label, children }: { url: string | null | undefined; label: string; children: ReactNode }) {
  if (!url) return <span title={label}>{children}</span>;
  return (
    <button type="button" title={`${label}. Open it on GitHub`} onClick={(e) => { e.stopPropagation(); void api.openUrl(url); }}>{children}</button>
  );
}

/** Small icons for what has been posted to a pull request, for cards and rows. */
export function PostedIcons({ pr }: { pr: number }) {
  const posted = useSlice("prs").posted[pr] ?? [];
  return (
    <span className="row" style={{ gap: 4 }}>
      {posted.map((p) => (
        <PostedLink key={p.kind} url={p.url} label={postKinds[p.kind].label}>
          <span style={{ width: 18, height: 18, display: "grid", placeItems: "center", borderRadius: 4, color: "var(--success)", background: tint("var(--success)", 12), border: `1px solid ${tint("var(--success)", 30)}` }}>
            <Icon name={postKinds[p.kind].icon} size={10} />
          </span>
        </PostedLink>
      ))}
    </span>
  );
}

const postChip = (kind: PostKind, url: string | null | undefined) => (
  <PostedLink key={kind} url={url} label={postKinds[kind].label}>
    <Chip tone="good" icon={postKinds[kind].icon}>{postKinds[kind].label + (url ? " ↗" : "")}</Chip>
  </PostedLink>
);

/** The same, written out, for a pull request's header. */
export function PostedChips({ pr }: { pr: number }) {
  const posted = useSlice("prs").posted[pr] ?? [];
  return <>{posted.map((p) => postChip(p.kind, p.url))}</>;
}

/** One post of a run, as a chip. */
export function PostChip({ post, pr }: { post: { kind: string; url?: string }; pr?: number | null }) {
  useSlice("prs");
  if (!(post.kind in postKinds)) return null;
  const page = pr == null ? null : pullRequest(pr)?.url;
  // Previews posted by older versions recorded the image's address, which isn't the comment.
  const url = post.kind === "preview" && !post.url?.includes("#issuecomment") ? page : (post.url ?? page);
  return postChip(post.kind as PostKind, url);
}

export const jobStatus: Record<JobStatus, { title: string; tone: Tone; color: string }> = {
  running: { title: "Running", tone: "agent", color: "var(--agent)" },
  done: { title: "Done", tone: "good", color: "var(--success)" },
  failed: { title: "Failed", tone: "bad", color: "var(--danger)" },
  queued: { title: "Queued", tone: "neutral", color: "var(--faint)" },
  awaitingApproval: { title: "Needs approval", tone: "warn", color: "var(--warning)" },
};

export const JobStatusChip = ({ status }: { status: JobStatus }) => (
  <Chip tone={jobStatus[status].tone} dot={status === "running" || status === "awaitingApproval"}>{jobStatus[status].title}</Chip>
);

/** The colour that says where a pull request stands. */
export function prColor(pr: PullRequest): string {
  if (pr.isDraft) return "var(--faint)";
  if (pr.checks === "failing" || pr.review === "changesRequested") return "var(--danger)";
  if (pr.review === "approved") return "var(--success)";
  if (pr.checks === "pending" || pr.review === "required") return "var(--warning)";
  return "var(--accent)";
}

export function AgentTag({ kind, assisted }: { kind: AgentKind; assisted?: boolean }) {
  return (
    <span className={`row caption nowrap ${assisted ? "faint" : "dim"}`} style={{ gap: 3 }}>
      <Icon name="sparkle" size={10} />
      {assisted ? `${kind} assisted` : kind}
    </span>
  );
}

const fleet: Record<FleetStatus, [string, string, string]> = {
  running: ["Running", "var(--success)", "circle.fill"],
  active: ["Active", "var(--accent)", "bolt.fill"],
  dirty: ["Uncommitted", "var(--warning)", "pencil"],
  inReview: ["In review", "var(--done)", "arrow.triangle.pull"],
  merged: ["Merged", "var(--faint)", "checkmark"],
  unpushed: ["Unpushed", "var(--danger)", "icloud.slash"],
  pushed: ["Pushed", "var(--accent)", "cloud"],
  stale: ["Stale", "var(--faint)", "clock"],
  clean: ["Clean", "var(--muted)", "circle"],
};

export function StatusPill({ status, running }: { status: FleetStatus; running?: AgentKind | null }) {
  const [text, color, icon] = fleet[status];
  return <Pill color={color} icon={icon} title={running ? `${running} is working in this worktree` : text}>{text}</Pill>;
}
