// What is about to be written on a pull request, shown before it is.

import { useState } from "react";
import { Button, Icon, Sheet, Spinner, TextArea, Toggle } from "../components";
import * as api from "../lib/api";
import { useAsync } from "../lib/hooks";
import { useSlice } from "../lib/store";
import type { JobRun } from "../lib/types";
import { isFailure, run as attempt } from "../lib/ui";

/** Captures the page as an image, shows it, and posts it to the pull request on confirmation. */
export function PostPreviewSheet({ run, onClose }: { run: JobRun; onClose: () => void }) {
  const busy = useSlice("runs").posting.includes(run.id);
  const png = useAsync(() => api.captureHtml(run.output ?? ""), [run.id]);
  const [text, setText] = useState("");
  const [error, setError] = useState<string | null>(null);
  const failure = png.error ? (isFailure(png.error) ? png.error.message : String(png.error)) : null;

  const post = async () => {
    if (!png.data) return;
    const problem = await attempt(api.postPreview(run.id, png.data, text));
    if (problem === null) onClose();
    else setError(problem ?? null);
  };

  return (
    <Sheet label="Post a preview" width={680} onClose={onClose}>
      <div className="col" style={{ padding: 16, gap: 12 }}>
        <span className="headline">Post a preview on #{run.prNumber}</span>
        <span className="caption dim">
          The page is captured as an image and saved on a branch called forkhand-previews in this repository, then shown in a comment on the pull request. Anyone who can see the repository can see it.
        </span>
        {png.data ? (
          // The page is tall, so it scrolls at a readable width instead of shrinking to a thumbnail.
          <div className="scroll" style={{ height: 380, flex: "none", border: "1px solid var(--border)", borderRadius: 6 }}>
            <img src={`data:image/png;base64,${png.data}`} alt="The captured page" style={{ width: "100%", display: "block" }} />
          </div>
        ) : failure ? (
          <div className="row warn" style={{ minHeight: 72 }}><Icon name="exclamationmark.triangle.fill" />{failure}</div>
        ) : (
          <div className="row dim" style={{ minHeight: 72 }}><Spinner />Capturing the page…</div>
        )}
        <label className="col" style={{ gap: 6 }}>
          <span className="micro dim">Comment text (optional)</span>
          <TextArea rows={3} value={text} onChange={(e) => setText(e.target.value)} />
        </label>
        {error && <span className="caption bad runs-pre">{error}</span>}
        <div className="row" style={{ justifyContent: "flex-end" }}>
          <Button onClick={onClose}>Cancel</Button>
          <Button variant="default" busy={busy} disabled={!png.data} onClick={() => void post()}>Post to #{run.prNumber}</Button>
        </div>
      </div>
    </Sheet>
  );
}

/** An editable preview of text that is about to go onto the pull request: a comment, or a new description. */
export function PostTextSheet({ run, onClose }: { run: JobRun; onClose: () => void }) {
  const busy = useSlice("runs").posting.includes(run.id);
  const [text, setText] = useState(run.text ?? run.output ?? "");
  const [asComment, setAsComment] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const isDescription = run.kind === "writeDescription" && !asComment;

  const post = async () => {
    const problem = await attempt(isDescription ? api.applyJobDescription(run.id, text) : api.postJobComment(run.id, text));
    if (problem === null) onClose();
    else setError(problem ?? null);
  };

  return (
    <Sheet label="Post to the pull request" width={680} onClose={onClose}>
      <div className="col" style={{ padding: 16, gap: 12 }}>
        <span className="headline">{(isDescription ? "Replace the description of " : "Post a comment on ") + `#${run.prNumber}`}</span>
        <span className={`caption ${isDescription ? "warn" : "dim"}`}>
          {isDescription ? "This overwrites the current description. Anything not copied here is lost." : "This is written on the pull request from your GitHub account. Edit it first if you like."}
        </span>
        <TextArea className="mono" aria-label="Text to post" style={{ minHeight: 300 }} value={text} onChange={(e) => setText(e.target.value)} />
        {run.kind === "writeDescription" && (
          <div className="row">
            <Toggle label="Post as a comment instead" on={asComment} onChange={setAsComment} />
            <span>Post as a comment instead</span>
          </div>
        )}
        {error && <span className="caption bad runs-pre">{error}</span>}
        <div className="row" style={{ justifyContent: "flex-end" }}>
          <Button onClick={onClose}>Cancel</Button>
          <Button variant={isDescription ? "destructive" : "default"} busy={busy} disabled={!text.trim()} onClick={() => void post()}>
            {isDescription ? "Replace description" : "Post comment"}
          </Button>
        </div>
      </div>
    </Sheet>
  );
}
