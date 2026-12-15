// The whole window in an ordinary browser, without the app: `preview.html`. Rust is stood in for by
// made-up state, so every command does nothing.

import { createRoot } from "react-dom/client";
import { mockIPC, mockWindows } from "@tauri-apps/api/mocks";
import "../theme/palettes.css";
import "../theme/base.css";
import { startStore } from "../lib/store";
import { App } from "../shell/App";
import { BotFace } from "../components/BotFace";
import { names, slices } from "./previewData";
import { sampleEngine } from "./sample";
import { putEngine } from "./store";

const dark = new URLSearchParams(location.search).has("dark");
slices.settings.values.appTheme = dark ? "forkhandDark" : "forkhandLight";

putEngine(sampleEngine());
// Commands that answer with a list. `null` would crash the page that draws it.
const lists = new Set(["owner_groups", "avatar_candidates", "commit_diff", "commit_sessions", "confirm_start", "factory_validate", "head_log", "highlight", "markdown_parse", "model_maker", "model_search", "parse_patch", "parse_reviewers", "permission_cautions", "recent_activity", "select_commit", "stash_files", "worktree_commit_diff", "worktree_diff", "worktree_sessions"]);
mockWindows("main");
mockIPC((cmd) => (cmd === "snapshot" ? { rev: 1, slices } : cmd === "catalog" ? names : lists.has(cmd) ? [] : null), { shouldMockEvents: true });
/** `?bots` lays the faces out side by side, to judge them. */
const Bots = () => (
  <div className="row wrap" style={{ gap: 20, padding: 28, justifyContent: "center", alignContent: "center", height: "100%", background: "var(--background)" }}>
    {Array.from({ length: 24 }, (_, i) => <BotFace key={i} seed={`agent-${i}`} color={`var(--bot-${i % 8})`} size={96} mood={i < 10 ? "working" : "idle"} />)}
  </div>
);
const gallery = new URLSearchParams(location.search).has("bots");
void startStore().then(() => {
  document.documentElement.dataset.theme = slices.settings.values.appTheme as string;
  createRoot(document.getElementById("root")!).render(gallery ? <Bots /> : <App />);
});
