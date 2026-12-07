// GitHub-flavoured Markdown: for pull request descriptions and for what agents write. Everything is built as elements, so nothing in
// the text can become markup. `MarkdownRender.swift`.

import { memo, useState, type ReactNode } from "react";
import * as api from "../lib/api";
import { useAsync } from "../lib/hooks";
import { useSetting } from "../lib/settings";
import { catalog } from "../lib/store";
import type { MarkdownBlock } from "../lib/types";
import { Icon } from "./Icon";
import { parseInline, type Inline } from "./inline";
import { ReportFrame } from "./ReportFrame";

function nodes(list: Inline[]): ReactNode {
  return list.map((n, i) => {
    switch (n.type) {
      case "text": return n.text;
      case "code": return <code key={i}>{n.text}</code>;
      case "strong": return <strong key={i}>{nodes(n.children)}</strong>;
      case "em": return <em key={i}>{nodes(n.children)}</em>;
      case "del": return <del key={i}>{nodes(n.children)}</del>;
      case "link": return <a key={i} title={n.href} onClick={() => void api.openUrl(n.href).catch(() => {})}>{nodes(n.children)}</a>;
    }
  });
}

/** One line of Markdown without blocks, for titles and table cells. */
export const InlineMarkdown = ({ text }: { text: string }) => <>{nodes(parseInline(text))}</>;

function Block({ block }: { block: MarkdownBlock }) {
  const k = block.kind;
  const text = <InlineMarkdown text={block.text} />;
  const item = (level: number, mark: ReactNode, muted = false) => (
    <div className="li" style={{ paddingLeft: Math.min(level, 5) * 18 }}>
      <span className="mark nums">{mark}</span>
      <span className={muted ? "dim" : undefined} style={{ minWidth: 0 }}>{text}</span>
    </div>
  );
  switch (k.type) {
    case "heading": {
      const Tag = `h${Math.min(Math.max(k.level, 1), 6)}` as "h1";
      return <Tag>{text}</Tag>;
    }
    case "bullet": return item(k.level, "•");
    case "numbered": return item(k.level, `${k.number}.`);
    case "task": return item(k.level, <Icon name={k.done ? "checkmark.square.fill" : "square"} size={13} className={k.done ? "good" : "faint"} label={k.done ? "Completed" : "Not completed"} />, k.done);
    case "quote": return <blockquote>{text}</blockquote>;
    case "rule": return <hr />;
    case "code": return <pre>{block.text}</pre>;
    case "mermaid": return <Mermaid source={block.text} />;
    case "table": {
      const columns = Math.max(k.header.length, ...k.rows.map((r) => r.length), 0);
      const cells = Array.from({ length: columns }, (_, c) => c);
      return (
        <div className="scroll">
          <table>
            <thead><tr>{cells.map((c) => <th key={c}><InlineMarkdown text={k.header[c] ?? ""} /></th>)}</tr></thead>
            <tbody>{k.rows.map((r, i) => <tr key={i}>{cells.map((c) => <td key={c}><InlineMarkdown text={r[c] ?? ""} /></td>)}</tr>)}</tbody>
          </table>
        </div>
      );
    }
    case "para": return <p>{text}</p>;
  }
}

export const Markdown = memo(function Markdown({ text }: { text: string }) {
  const { data } = useAsync(() => api.markdownParse(text), [text]);
  if (!data) return <div className="markdown"><p>{text}</p></div>;
  return <div className="markdown">{data.map((b) => <Block key={b.id} block={b} />)}</div>;
});

// ---- diagrams

/** The page that draws one diagram. The source goes in as escaped text, so nothing in it can run as script. */
function mermaidPage(source: string, dark: boolean): string {
  const css = getComputedStyle(document.documentElement);
  const v = (name: string) => css.getPropertyValue(`--${name}`).trim();
  const [text, line, node, strong, card, back, inset] = ["foreground", "muted", "secondary", "border-strong", "card", "background", "inset"].map(v);
  const vars = {
    darkMode: dark, background: inset, primaryColor: node, primaryTextColor: text, primaryBorderColor: strong, lineColor: line,
    secondaryColor: card, tertiaryColor: back, textColor: text, mainBkg: node, nodeBorder: strong, clusterBkg: back, clusterBorder: strong,
    edgeLabelBackground: inset, actorBkg: node, actorBorder: strong, actorTextColor: text, signalColor: line, signalTextColor: text,
    labelBoxBkgColor: node, labelBoxBorderColor: strong, labelTextColor: text, noteBkgColor: card, noteTextColor: text,
    noteBorderColor: strong, activationBkgColor: card, sequenceNumberColor: back, fontSize: "13px",
  };
  const escaped = source.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
  return `<!doctype html><html><head><meta charset="utf-8"><style>html,body{margin:0;overflow:hidden;background:${inset}}body{padding:14px;font:13px system-ui,sans-serif;color:${text}}#d{display:flex;justify-content:center}#d svg{max-width:100%;height:auto}</style></head>
<body><pre id="src" hidden>${escaped}</pre><div id="d"></div>
<script>function tell(m){parent.postMessage(Object.assign({type:'forkhand-mermaid'},m),'*')}</script>
<script src="https://cdn.jsdelivr.net/npm/mermaid@10.9.1/dist/mermaid.min.js"></script>
<script>(async function(){if(!window.mermaid){tell({error:'Mermaid could not be loaded. Check the network.'});return}
try{mermaid.initialize({startOnLoad:false,securityLevel:'strict',theme:'base',fontFamily:'system-ui, sans-serif',themeVariables:${JSON.stringify(vars)}});
var out=await mermaid.render('g',document.getElementById('src').textContent);document.getElementById('d').innerHTML=out.svg;
requestAnimationFrame(function(){tell({height:Math.ceil(document.body.scrollHeight)})})}catch(e){tell({error:String(e&&e.message||e).split('\\n')[0]})}})();</script></body></html>`;
}

function Mermaid({ source }: { source: string }) {
  const [theme] = useSetting("appTheme", catalog().standardTheme);
  const [height, setHeight] = useState(0);
  const [failed, setFailed] = useState<string | null>(null);
  const [showSource, setShowSource] = useState(false);
  const dark = catalog().themes.find((t) => t.id === theme)?.dark ?? true;
  const { data: page } = useAsync(async () => mermaidPage(source, dark), [source, theme]);
  return (
    <div className="col" style={{ gap: 6 }}>
      {(failed || showSource) && <pre>{source}</pre>}
      {!failed && page && (
        <ReportFrame
          html={page}
          title="Diagram"
          // The frame doesn't scroll, so the page behind it does.
          style={{ height: Math.max(height, 60), borderRadius: 6, pointerEvents: "none" }}
          onMessage={(m) => {
            if (typeof m.height === "number") setHeight(Math.min(Math.max(m.height, 60), 1400));
            if (typeof m.error === "string") setFailed(m.error);
          }}
        />
      )}
      {failed ? (
        <span className="caption faint">The diagram couldn't be drawn: {failed}</span>
      ) : (
        <button type="button" className="caption faint" style={{ alignSelf: "flex-start" }} onClick={() => setShowSource(!showSource)}>
          {showSource ? "Hide the source" : "Show the source"}
        </button>
      )}
    </div>
  );
}
