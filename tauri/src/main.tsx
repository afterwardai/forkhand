import { createRoot } from "react-dom/client";
import "./theme/palettes.css";
import "./theme/base.css";
import { startStore, useReady } from "./lib/store";
import { App } from "./shell/App";

function Root() {
  return useReady() ? <App /> : <div data-tauri-drag-region style={{ height: "100%" }} />;
}

const root = createRoot(document.getElementById("root")!);
root.render(<Root />);
startStore().catch((error) => {
  root.render(<pre style={{ padding: 20, whiteSpace: "pre-wrap" }}>forkhand could not start: {String(error)}</pre>);
});
