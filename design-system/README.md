# forkhand design system (v2.1: darker)

The design system for forkhand: a native macOS client that reviews, runs and ships work done by people and agents. It is neutral first. Almost every pixel is gray; color is kept for what you can act on and what is alive. The structure comes from IntelliJ's Islands theme: floating panels on a darker canvas, outlined buttons, one accent for selection. Version 2.1 takes the depth from two near-black references (a trace browser and an inference exchange): surfaces only a few points apart, structure carried by hairlines, text that stays bright.

`tokens.json` and `tokens.css` are generated from the Swift palettes (`Sources/ForkhandCore/ForkhandThemes.swift`) by `python3 scripts/design-tokens.py`, so the documented colors are the shipped ones. `Sources/Forkhand/Theme.swift` and `Brand.swift` are the SwiftUI side; `swiftui-mapping.md` says how a token lands there.

## Principles

1. **Neutral first.** Surfaces, lines and text are gray. A screen with no color in it is correct.
2. **Two accents, two meanings.** Lead blue is you: the selected row, the focus ring, the one filled button. Agent orange is your agents: running now, the live timer, an agent chip. They never trade jobs.
3. **Status is a dot and a word.** Green, amber and red appear as a dot and text. A destructive action is outlined red, never a red slab. "Done" (merged) is the one extra hue.
4. **Islands.** The sidebar and the page are panels (`background`) floating on the canvas (`canvas`) with an 8px gap, a 12px radius and a 1px hairline. No heavy divider lines between them.
5. **Outline before fill.** One filled blue button per screen (`cta`). Every other button is outlined or ghost.
6. **Charts use gray, except one.** Runs, days and shares are `bar` gray. Orange means a run is live, red outline means it failed, a white dot means it was posted. The exception is the 30-day activity chart on Mission Control: one bar a day, stacked, one colour per agent from the series palette below. Elsewhere colour is a state; there it is identity, and the legend names it.
7. **One row, one radius.** Controls are 30px high with a 7px radius, cards are 10, islands are 12, chips are 6. One icon size.
8. **The focus ring is part of the control.** 3px, lead blue at 50%, outside the border. Nothing removes it.

## Surfaces

Near-black, with a cool tint of about 3 points of blue so it never reads as flat gray. Each step up is 3 to 5 points of lightness; the hairline does the separating, not the fill.

| Step | Dark value | Used for |
|---|---|---|
| canvas | `#09090B` | Behind the islands |
| background | `#0E0E10` | Panels |
| card | `#131316` | Cards |
| popover | `#17171B` | Menus and toasts |
| secondary | `#1A1A1E` | Raised controls |
| hairline | `#212126`, inside a card `#18181C`, inputs `#2F2F36` | Borders |

Text on every step passes 4.5:1: foreground `#EDEDF0` is 15:1 or better, muted `#A1A1AA` 6.8:1 or better, faint `#8A8A95` 5:1 or better. Lead blue (`#2563EB`) and agent orange (`#FF7A3D`) are unchanged.

| Token | Role |
|---|---|
| `canvas` | The window behind the islands (the palette's `sidebar` slot; `Theme.canvas`) |
| `background` | A panel: the sidebar and the page |
| `inset` | Wells: code, editors, segmented tracks |
| `card` | Cards inside a panel |
| `secondary`, `hover` | Raised controls; selected and hovered rows |
| `popover` | Menus, tooltips, toasts: the only things with a shadow |

Both themes are defined, dark and light. Dark is the default. The GitHub palettes (Dark Default, Dimmed, High Contrast, Colorblind, Light) are still in Settings for people who want them; they use the same slots, so the islands layout works in all of them.

## Series colours

For anything that needs several identities at once (today only the activity chart), in this order: blue `#7AA2FF`, teal `#3FC3C9`, violet `#A78BFA`, amber `#E0A83C`, pink `#F07B96`, green `#8CC152`, orange `#FF8A4C`, gray `#9AA0AE`. More than seven series fold into "Other", drawn in faint gray. A colour is never the only way to tell series apart: the legend and the tooltip carry the name.

## Content

- Sentence case everywhere. Buttons say what happens: "Run a job", "Approve and run". The toast after uses the past tense: "Comment posted".
- Name things by what a person recognises: "Needs you", "Running", "Queue".
- Errors say what happened and what to do: "Today's budget of $40 is spent. Raise daily_usd in .factory/budgets.yml to run more." No apology, no "oops".
- Times are short: "now", "5m", "3h". Durations are clocks: `1:20`. Costs are `$0.31`.

## Type

SF Pro through the system stack; SF Mono for ids, costs, durations and branch names. Three weights: 400, 500, 600. Group labels are the only small caps.

## The mark

Three tines: a blue lead tine (you) and two orange tines (your agents), on a fork, drawn in a 64-unit box. `ForkhandMark` in `Brand.swift` draws it; `scripts/make-icon.swift` renders the app icon from the same geometry. At 16px only the center tine and the blue dot remain.

## Status of the component pages

The pages under `components/` were written for the earlier GitHub-based look. They describe the same components but not yet the v2 values; the tokens above are current.
