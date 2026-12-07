import type { Range, SyntaxKind, SyntaxToken } from "../lib/types";

export interface Piece {
  text: string;
  syntax?: SyntaxKind;
  changed?: boolean;
}

/** Cuts a line where its syntax colours and changed words start and end. Offsets count Unicode scalars, not UTF-16 units.
 *  Very long (minified) lines stay plain: cheap and readable. */
export function pieces(text: string, tokens: SyntaxToken[], changed: Range[]): Piece[] {
  const chars = Array.from(text);
  const n = chars.length;
  if (n > 600 || (tokens.length === 0 && changed.length === 0)) return text ? [{ text }] : [];
  const cuts = new Set<number>([0, n]);
  for (const r of [...tokens.map((t) => t.range), ...changed]) {
    cuts.add(Math.min(r.start, n));
    cuts.add(Math.min(r.end, n));
  }
  const points = [...cuts].sort((a, b) => a - b);
  const out: Piece[] = [];
  for (let i = 0; i + 1 < points.length; i++) {
    const from = points[i]!;
    const to = points[i + 1]!;
    const inside = (r: Range) => r.start <= from && to <= r.end;
    const piece: Piece = { text: chars.slice(from, to).join("") };
    // Later tokens paint over earlier ones.
    const token = tokens.findLast((t) => inside(t.range));
    if (token) piece.syntax = token.kind;
    if (changed.some(inside)) piece.changed = true;
    out.push(piece);
  }
  return out;
}
