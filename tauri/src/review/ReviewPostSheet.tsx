// Post a review as GitHub reviews are meant to be read: a short summary, and each finding as a comment on the line it is about.
// `PostReview.swift`.

import { useEffect, useState } from "react";
import { Button, Checkbox, Chip, Icon, IconButton, SegmentedTabs, Sheet, Spinner, TextArea } from "../components";
import * as api from "../lib/api";
import { baseName } from "../lib/format";
import { useSlice } from "../lib/store";
import type { InlineDraft, ReviewEvent, ReviewFinding } from "../lib/types";
import { run } from "../lib/ui";
import { reviewEvents } from "./RiskCard";

const tone = (d: InlineDraft) =>
  d.category === "tests" ? "accent" : d.category === "hygiene" ? "neutral" : d.severity >= 3 ? "bad" : d.severity === 2 ? "warn" : "accent";

export function ReviewPostSheet({ runId, onClose }: { runId: string; onClose: () => void }) {
  const runs = useSlice("runs");
  const number = runs.runs.find((r) => r.id === runId)?.prNumber ?? null;
  const busy = runs.posting.includes(runId);
  const [drafts, setDrafts] = useState<InlineDraft[]>([]);
  const [general, setGeneral] = useState<ReviewFinding[]>([]);
  const [auto, setAuto] = useState("");
  /** The summary once it has been typed in; until then it follows the ticked comments. */
  const [edited, setEdited] = useState<string | null>(null);
  const [event, setEvent] = useState<ReviewEvent>("comment");
  const [ready, setReady] = useState(false);
  const [open, setOpen] = useState<string[]>([]);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    let alive = true;
    void (async () => {
      if (number !== null) await run(api.loadPrDetail(number));
      const found = await run(api.reviewPlan(runId));
      if (!alive) return;
      if (found) {
        setDrafts(found.plan.inline);
        setGeneral(found.plan.general);
        setAuto(found.body);
      }
      setReady(true);
    })();
    return () => void (alive = false);
  }, [runId, number]);

  const included = drafts.filter((d) => d.include);

  useEffect(() => {
    if (!ready) return;
    let alive = true;
    void run(api.reviewSummary(runId, included.length)).then((text) => alive && text != null && setAuto(text));
    return () => void (alive = false);
  }, [ready, included.length]);
  const body = edited ?? auto;
  const change = (id: string, patch: Partial<InlineDraft>) => setDrafts((list) => list.map((d) => (d.id === id ? { ...d, ...patch } : d)));
  const post = async () => {
    const problem = await run(api.postReviewWithComments(runId, body, event, included));
    if (problem === null) onClose();
    else setError(problem ?? null);
  };

  return (
    <Sheet label={`Post the review on #${number ?? 0}`} onClose={onClose} width={760}>
      <div className="review-sheet" style={{ height: 700, padding: 22, gap: 14 }}>
        <h2 className="title">Post the review on #{number ?? 0}</h2>
        <p className="caption dim">Each finding that points at a changed line becomes a comment on that line. It is written on the pull request from your GitHub account, so read it first.</p>
        {!ready ? (
          <div className="empty"><Spinner /><span className="caption">Reading the diff to find each line…</span></div>
        ) : (
          <>
            <div className="scroll fill col" style={{ gap: 14 }}>
              <div className="col" style={{ gap: 6, flex: "none" }}>
                <span className="strong">Review summary</span>
                <TextArea className="mono" rows={8} aria-label="Review summary" value={body} onChange={(e) => setEdited(e.target.value)} />
              </div>
              <div className="col" style={{ flex: "none" }}>
                <div className="row">
                  <span className="strong">Comments on lines</span>
                  <span className="mono nums faint">{included.length} of {drafts.length}</span>
                  <span className="spacer" />
                  <Button variant="link" size="sm" disabled={drafts.length === 0}
                    onClick={() => { const all = included.length !== drafts.length; setDrafts((list) => list.map((d) => ({ ...d, include: all }))); }}>
                    {included.length === drafts.length ? "Select none" : "Select all"}
                  </Button>
                </div>
                {drafts.length === 0 ? (
                  <p className="caption dim" style={{ padding: 10 }}>None of the findings point at a changed line, so the review is one summary.</p>
                ) : (
                  <div className="card">
                    {drafts.map((d) => {
                      const shown = open.includes(d.id);
                      return (
                        <div key={d.id} className="col review-line" style={{ padding: "7px 12px", gap: 6, opacity: d.include ? 1 : 0.5 }}>
                          <div className="row" style={{ gap: 10 }}>
                            <Checkbox state={d.include} onChange={() => change(d.id, { include: !d.include })} label={`Include ${d.title}`} />
                            <Chip tone={tone(d)}>{d.badge}</Chip>
                            <span className="truncate">{d.title}</span>
                            <span className="spacer" />
                            <span className="mono dim nowrap">{baseName(d.path)}:{d.line}</span>
                            <IconButton icon={shown ? "chevron.up" : "chevron.down"} help="Read or edit the comment" size={10}
                              onClick={() => setOpen(shown ? open.filter((x) => x !== d.id) : [...open, d.id])} />
                          </div>
                          {shown && (
                            <>
                              <span className="mono faint">{d.path}:{d.line}</span>
                              <TextArea rows={5} aria-label={`Comment on ${d.path}:${d.line}`} value={d.body} onChange={(e) => change(d.id, { body: e.target.value })} />
                            </>
                          )}
                        </div>
                      );
                    })}
                  </div>
                )}
              </div>
              {general.length > 0 && (
                <span className="row caption dim" style={{ flex: "none" }}>
                  <Icon name="info.circle" size={12} />
                  {general.length} finding{general.length === 1 ? " isn't" : "s aren't"} on a changed line, so {general.length === 1 ? "it is" : "they are"} in the summary instead.
                </span>
              )}
            </div>
            <div className="row" style={{ gap: 10 }}>
              <span className="caption dim">Post as</span>
              <SegmentedTabs items={reviewEvents} value={event} onChange={setEvent} label="Post as" />
            </div>
          </>
        )}
        {error && <p className="caption bad">{error}</p>}
        <div className="row">
          <span className="spacer" />
          <Button onClick={onClose}>Cancel</Button>
          <Button variant="default" busy={busy} disabled={!ready || !body.trim()} onClick={() => void post()}>
            {included.length === 0 ? "Post review" : `Post review with ${included.length} comment${included.length === 1 ? "" : "s"}`}
          </Button>
        </div>
      </div>
    </Sheet>
  );
}
