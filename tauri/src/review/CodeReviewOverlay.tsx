// The whole window given to reading one pull request's code. `CodeReview.swift` (CodeReviewOverlay).

import { useState } from "react";
import { Button, IconButton, PrIcon } from "../components";
import { useEscape } from "../lib/hooks";
import { useSlice } from "../lib/store";
import type { PullRequest } from "../lib/types";
import { openPr, pullRequest } from "../lib/ui";
import { PrLink, openOnGitHub, usePrUrl } from "./shared";
import { ReviewSplit } from "./ReviewSplit";

export function CodeReviewOverlay({ pr: number, path, onClose }: { pr: number; path: string | null; onClose: () => void }) {
  useSlice("prs");
  const pr = pullRequest(number);
  return pr ? <Overlay pr={pr} path={path} onClose={onClose} /> : null;
}

function Overlay({ pr, path, onClose }: { pr: PullRequest; path: string | null; onClose: () => void }) {
  const [selected, setSelected] = useState(path);
  const url = usePrUrl(pr);
  useEscape(onClose);
  return (
    <div className="review-overlay" onMouseDown={(e) => e.target === e.currentTarget && onClose()}>
      <div role="dialog" aria-modal aria-label={pr.title}>
        <div className="row review-head" style={{ height: 43, gap: 10 }}>
          <PrIcon color={pr.isDraft ? "var(--muted)" : "var(--success)"} size={15} />
          <PrLink number={pr.number} before={onClose} className="headline truncate">{pr.title}</PrLink>
          <span className="mono nums faint">#{pr.number}</span>
          <span className="mono nums good">+{pr.additions}</span>
          <span className="mono nums bad">−{pr.deletions}</span>
          <span className="spacer" />
          <Button variant="outline" size="sm" icon="sidebar.right" onClick={() => { onClose(); openPr(pr.number); }}>Back to the panel</Button>
          {url && <Button variant="outline" size="sm" icon="arrow.up.right.square" onClick={() => openOnGitHub(url)}>View on GitHub</Button>}
          <IconButton icon="xmark" help="Close (Esc)" onClick={onClose} />
        </div>
        <ReviewSplit pr={pr} selected={selected} onSelect={setSelected} listDefault={320} />
      </div>
    </div>
  );
}
