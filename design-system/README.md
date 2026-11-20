# Factory UI

The design system for Better Git: a native macOS client that reviews, runs and ships work done by people and agents. It borrows the structure of shadcn/ui (semantic token pairs, one radius that derives the rest, a small set of variants per component) and keeps a dense, near-black, Mac-native look.

## Principles

1. **Two accents, two meanings.** Blue (`primary`) is what you do: the one main action, the selected state. Orange (`agent`) is what the factory is doing right now: a running slot, a live timer, an Agent chip. They never trade jobs. Everything else is neutral.
2. **Every surface has a foreground.** A fill token always ships with the token for text on it: `card` / `card-foreground`, `primary` / `primary-foreground`. A component takes both or neither, so contrast is decided once, in the token.
3. **One radius.** `--radius` is 10px. Chips are 0.6 of it, controls 0.8, cards 1.4. Change one number and the whole interface changes shape.
4. **Borders, not shadows.** Cards are flat with a 1px `border`. Only things that float (menus, the command palette, toasts, sheets) get a shadow.
5. **State is a chip.** In a card or table, status is a tinted chip: 12% fill, 28% border, text in the status colour. Inline, it is a dot and a word. Never a filled status badge.
6. **Numbers are data.** Tabular figures, one big number per card, ids and costs in mono. Group labels are the only small caps in the interface.
7. **The focus ring is part of the control.** 3px, `ring` at 50%, outside the border. Every focusable control has it; none removes it.

## Content fundamentals

- Sentence case everywhere. Buttons say what happens: "Approve and run", "Fix with agent", "Post comment". The toast after says the same verb in the past tense: "Comment posted".
- Name things by what a person recognises: "Needs you", "Running", "Queue". Not "pending approvals" or "worker pool".
- Errors say what happened and what to do: "Today's budget of $40 is spent. Raise daily_usd in .factory/budgets.yml to run more." No apology, no "oops".
- Empty states point at the next action: "No wiki yet. Write the wiki so Plan and Implement runs can read it."
- Times are short: "now", "5m", "3h", "2d". Durations are clocks: `1:20`. Costs are `$0.31`.

## Visual foundations

- **Surfaces.** `background` is the canvas, `card` the first raised step, `popover` the second, `muted` and `accent` the quiet fills for wells and hover. Light and dark are both defined; dark is the default.
- **Density.** Default control height is 30px, rows are 40px, card header is 44px. This is a Mac tool for people who scan a lot of rows.
- **Type.** SF Pro through the system stack; SF Mono for data. Weights 400, 500, 600 only.
- **Data.** Spend and activity are drawn as columns of dots (a dot-matrix bar) or 4px bars. Lines are for trends over many points only.
- **Motion.** Only motion that answers an action: a row expanding, a toast arriving, a count changing. Nothing loops except the progress spinner and the live timer.
- **Icons.** SF Symbols at 12 to 14px, `muted-foreground` unless the control is active.

## Reading the previews

Each component page shows its variants and states in both themes. The dark theme is the app; the light theme is there so a future light mode is a token swap and not a redesign.
