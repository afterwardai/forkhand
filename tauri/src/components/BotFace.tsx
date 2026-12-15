// An agent's bot: one solid shape and two eyes. Original artwork, drawn from `bot(seed)`.

import type { CSSProperties } from "react";
import { bot } from "./bot";

/** A stroke in the fill colour rounds the corners of a pointed outline. */
const soft = (width: number) => ({ stroke: "currentColor", strokeWidth: width, strokeLinejoin: "round" as const });

/** Each outline, and the height its eyes sit at. */
const shapes = [
  { eyes: 15, body: <path d="M17 3c8 0 13 6 13 13.5S24 29 15 29 2 24 2 17 9 3 17 3Z" /> },
  { eyes: 15, body: <rect x="3" y="3" width="26" height="26" rx="10" /> },
  { eyes: 15, body: <path d="M16 4 27 10v12l-11 6-11-6V10Z" {...soft(5)} /> },
  { eyes: 15, body: <path d="M4 16C4 8 9.4 3 16 3s12 5 12 13v9c0 2.5-1.5 4-4 4H8c-2.5 0-4-1.5-4-4Z" /> },
  { eyes: 20, body: <path d="M16 6 27.5 26h-23Z" {...soft(7)} /> },
  { eyes: 16, body: <rect x="1" y="7" width="30" height="19" rx="9.5" /> },
  { eyes: 13, body: <rect x="6" y="2" width="20" height="28" rx="10" /> },
  { eyes: 15.5, body: <rect x="6" y="6" width="20" height="20" rx="6" transform="rotate(45 16 16)" /> },
];

const ink = "var(--bot-eye)";
const line = { fill: "none", stroke: ink, strokeWidth: 2.2, strokeLinecap: "round" as const };
const dot = (x: number, y: number) => <circle cx={x} cy={y} r="2.1" fill={ink} />;
const eyes: ((y: number) => React.ReactNode)[] = [
  (y) => <>{dot(12, y)}{dot(20, y)}</>,
  (y) => <><rect x="10.3" y={y - 3} width="3" height="6.4" rx="1.5" fill={ink} /><rect x="18.7" y={y - 3} width="3" height="6.4" rx="1.5" fill={ink} /></>,
  (y) => <path d={`M9.5 ${y + 1}q2.5-3.6 5 0M17.5 ${y + 1}q2.5-3.6 5 0`} {...line} />,
  (y) => <>{dot(12, y)}<path d={`M18 ${y}h4.4`} {...line} /></>,
];

export type BotMood = "idle" | "working" | "still";

/** `seed` picks the shape and eyes, `color` paints the body, `mood` how it moves. */
export function BotFace({ seed, color, size = 26, mood = "idle" }: { seed: string; color: string; size?: number; mood?: BotMood }) {
  const b = bot(seed);
  const shape = shapes[b.shape]!;
  return (
    <svg width={size} height={size} viewBox="0 0 32 32" fill="currentColor" className={`bot ${mood}`} style={{ color, "--bot-delay": `${b.beat * -0.47}s` } as CSSProperties} aria-hidden="true">
      <g className="bot-body">
        {shape.body}
        {/* Looking left, ahead or right. The inner group is the one that blinks. */}
        <g transform={`translate(${b.gaze - 1} 0)`}>
          <g className="bot-eyes">{eyes[b.eyes]!(shape.eyes)}</g>
        </g>
      </g>
    </svg>
  );
}
