// What the macOS menu sends and what the keys do. Windows and Linux have no menu bar, so the keys are bound here for them.

import * as api from "../lib/api";
import { isMac } from "../components";
import { on } from "../lib/events";
import { pressEscape } from "../lib/hooks";
import { sections, type SectionId } from "../lib/sections";
import { getSetting, setSetting, zoom } from "../lib/settings";
import { getSlice } from "../lib/store";
import * as ui from "../lib/ui";

function stepCommit(by: 1 | -1) {
  const rows = getSlice("history").rows;
  if (ui.getUi().section !== "history" || rows.length === 0) return;
  const at = rows.findIndex((r) => r.commit.hash === ui.getUi().selectedCommit);
  const next = rows[Math.max(0, Math.min(rows.length - 1, at < 0 ? 0 : at + by))]!;
  ui.setUi({ selectedCommit: next.commit.hash });
}

async function checkForUpdate() {
  const found = await ui.run(api.checkForUpdate());
  if (found) ui.toast("info", `Version ${found.version} is available`, "Click to install and restart.", { open: () => void ui.run(api.installUpdate()) });
  else if (found === null) ui.toast("success", "forkhand is up to date");
}

export function command(id: string) {
  if (id.startsWith("go:")) return ui.go(id.slice(3) as SectionId);
  if (id.startsWith("recent:")) return void ui.openRepository(id.slice(7));
  const actions: Record<string, () => void> = {
    updates: () => void checkForUpdate(),
    settings: () => ui.go("settings"),
    palette: () => ui.setUi((s) => ({ showPalette: !s.showPalette })),
    findPr: () => ui.setUi({ showPalette: true }),
    branches: () => ui.setUi({ showBranches: true }),
    open: () => void ui.pickRepository(),
    newBranch: () => getSlice("repo").repo && ui.setUi({ newBranch: "" }),
    refresh: () => void ui.run(api.reload()),
    toggleSidebar: () => setSetting("sidebarVisible", !getSetting("sidebarVisible", true)),
    gravatar: () => setSetting("useGravatar", !getSetting("useGravatar", false)),
    zoomIn: () => zoom(1),
    zoomOut: () => zoom(-1),
    zoomReset: () => zoom(0),
    toggleView: ui.toggleView,
    trailBack: ui.trailBack,
    trailForward: ui.trailForward,
    nextView: () => ui.cycleView(1),
    previousView: () => ui.cycleView(-1),
    closeViews: ui.closeAllViews,
    nextCommit: () => stepCommit(1),
    previousCommit: () => stepCommit(-1),
    copyDiagnostics: () => void ui.run(api.copyDiagnostics()),
    crashReports: () => void ui.run(api.showCrashReports()),
  };
  actions[id]?.();
}

/** Ctrl where the Mac uses ⌘. */
export function keyCommand(e: Pick<KeyboardEvent, "key" | "ctrlKey" | "shiftKey" | "altKey">): string | null {
  if (!e.ctrlKey) return null;
  const key = e.key.length === 1 ? e.key.toLowerCase() : e.key;
  if (e.altKey) {
    return ({ ArrowRight: "nextView", ArrowLeft: "previousView", w: "closeViews", s: "toggleSidebar" } as Record<string, string>)[key] ?? null;
  }
  if (e.shiftKey && key === "n") return "newBranch";
  if (/^[1-9]$/.test(key)) return `go:${sections[Number(key) - 1]!.id}`;
  return (
    ({
      ",": "settings", k: "palette", b: "branches", f: "findPr", o: "open", r: "refresh", "=": "zoomIn", "+": "zoomIn", "-": "zoomOut", "0": "zoomReset",
      "\\": "toggleView", "[": "trailBack", "]": "trailForward", ArrowDown: "nextCommit", ArrowUp: "previousCommit",
    } as Record<string, string>)[key] ?? null
  );
}

export function startCommands(): () => void {
  const stopMenu = on("menu", ({ id }) => command(id));
  const key = (e: KeyboardEvent) => {
    if (e.key === "Escape") {
      // Escape closes the top thing; with nothing on top it closes the view on screen.
      if (pressEscape()) e.preventDefault();
      else if (ui.getUi().activeView) ui.closeView(ui.getUi().activeView!);
      return;
    }
    if (isMac) return; // the menu bar has these
    const id = keyCommand(e);
    if (!id) return;
    // Arrow keys with Ctrl move by words in a text box.
    if (id.endsWith("Commit") && e.target instanceof HTMLElement && e.target.matches("input, textarea")) return;
    e.preventDefault();
    command(id);
  };
  window.addEventListener("keydown", key);
  return () => {
    stopMenu();
    window.removeEventListener("keydown", key);
  };
}
