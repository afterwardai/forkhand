// The inline part of Markdown: code, links, bold, italic, struck. Blocks are parsed by Rust (`markdownParse`).

export type Inline =
  | { type: "text" | "code"; text: string }
  | { type: "strong" | "em" | "del"; children: Inline[] }
  | { type: "link"; href: string; children: Inline[] };

const rules: [RegExp, (m: RegExpExecArray) => Inline][] = [
  [/`([^`]+)`/, (m) => ({ type: "code", text: m[1]! })],
  [/!?\[((?:\[[^\]]*\]|[^\]])*)\]\(\s*<?((?:\([^()\s]*\)|[^()\s>])+)>?(?:\s+"[^"]*")?\s*\)/, (m) => ({ type: "link", href: m[2]!, children: parseInline(m[1]! || m[2]!) })],
  [/\*\*(?=\S)([\s\S]*?\S)\*\*|(?<![A-Za-z0-9_])__(?=\S)([\s\S]*?\S)__(?![A-Za-z0-9_])/, (m) => ({ type: "strong", children: parseInline(m[1] ?? m[2]!) })],
  [/~~(?=\S)([\s\S]*?\S)~~/, (m) => ({ type: "del", children: parseInline(m[1]!) })],
  [/\*(?=[^\s*])([^*]*[^\s*])\*|(?<![A-Za-z0-9_])_(?=\S)([^_]*\S)_(?![A-Za-z0-9_])/, (m) => ({ type: "em", children: parseInline(m[1] ?? m[2]!) })],
  [/<(https?:\/\/[^\s>]+)>|(https?:\/\/[^\s<>()"']+[^\s<>()"'.,;:!?*_~`\]])/, (m) => ({ type: "link", href: (m[1] ?? m[2])!, children: [{ type: "text", text: (m[1] ?? m[2])! }] })],
];

export function parseInline(text: string): Inline[] {
  const out: Inline[] = [];
  let rest = text;
  while (rest) {
    let best: { at: number; length: number; node: Inline } | null = null;
    for (const [pattern, make] of rules) {
      const m = pattern.exec(rest);
      if (m && (!best || m.index < best.at)) best = { at: m.index, length: m[0].length, node: make(m) };
    }
    if (!best) {
      out.push({ type: "text", text: rest });
      break;
    }
    if (best.at > 0) out.push({ type: "text", text: rest.slice(0, best.at) });
    out.push(best.node);
    rest = rest.slice(best.at + best.length);
  }
  return out;
}
