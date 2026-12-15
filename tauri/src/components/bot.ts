// Which little bot an agent is. Worked out from its id, so it is the same everywhere and needs no picture saved or fetched.

export const botParts = { shape: 8, eyes: 4, gaze: 3, beat: 12 } as const;
export type Bot = { [part in keyof typeof botParts]: number };

export function bot(seed: string): Bot {
  // FNV-1a, then one draw for each part.
  let h = 0x811c9dc5;
  for (const c of seed) h = Math.imul(h ^ c.codePointAt(0)!, 0x01000193) >>> 0;
  const draw = (n: number) => {
    h = Math.imul(h ^ (h >>> 15), 0x2c1b3c6d) >>> 0;
    return (h >>> 7) % n;
  };
  return { shape: draw(botParts.shape), eyes: draw(botParts.eyes), gaze: draw(botParts.gaze), beat: draw(botParts.beat) };
}
