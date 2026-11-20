# Patterns: identity column, chart panel, roomy table

Learned from a traces-style page: a quiet identity column on the left, and on the right page tabs, one chart panel, a filter row and a feed-style table. Calm, airy, almost no colour except the chart and one tinted pill. SwiftUI lives in `Sources/BetterGit/Patterns.swift`; `PatternsGallery` in `Snapshot.swift` rebuilds the whole page (`--snapshot . out.png 1500 760 patterns`).

## What makes it feel this way

- **Space.** Rows are 54px (`row-roomy`), text 14.5px, panels 16px radius with a hairline border and `card` fill, 20px page padding. Dense is `row-compact` 40px; choose by whether people scan titles (roomy) or compare numbers (compact).
- **Colour is rare.** Text is `foreground` for what you read and `muted-foreground` for everything around it (times, counts, models, column titles). Chart series and the Public pill are the only colour on the page.
- **Hairlines, not boxes.** Rows are separated by `border-muted` lines, not cards. Groups ("Today") are a muted line of text, with no fill.
- **Pills are capsules** (`radius-pill`), 13px medium with a glyph: Public is `info` tinted, Direct and Private are `input`-bordered outlines.
- **Big, light identity.** A 96px bordered tile, a 36px medium name with -0.8 tracking, then handle, kind and a muted two-line blurb.
- **Lists fade out** at the bottom edge instead of stopping on a line.

## Components

| Component | Use |
| --- | --- |
| `IdentityHeader` | Who or what the page is about |
| `IconTabs` | Page tabs: glyph, 15px medium label, 2px `foreground` underline, hairline under the bar |
| `StatLine("**362,269** messages across **9,148** traces")` | A headline where the numbers stand out |
| `StackedBars`, `ChartLegend`, `Theme.series(i)` | A total split by category over time, with period markers |
| `panel()` | The rounded, bordered surface that holds a chart or a table |
| `FilterMenu` | Bordered dropdown (36px, `radius-md`, chevron) for narrowing a list |
| `SortHeader` | Sentence-case muted column title with a small filled caret; the sorted one is `foreground` |
| `GroupRow` | "Today", "Yesterday" between row groups |
| `VisibilityPill` | Public, Direct, Private. `Chip(capsule: true)` for any other label that reads as a word |
| `fadeBottom()`, `dotGrid()` | Faded list end; faint dot backdrop |
| `Avatar` | People now get a two-hue gradient (`Theme.personGradient`) |

## Rules

- A page has one chart panel. Two means one of them is a table.
- Header cells in a roomy table are sentence case and regular weight. The mono, uppercase `group` header stays for compact tables and sidebar group labels.
- Column order: time, title, count, person, agent, model, visibility, updated. Numbers and times right-align; everything else left.
- Bars: 2px apart, 1.5px top corner, stack order fixed so a category keeps its place. Markers are a 1px `border-strong` line and a muted 11.5px label.
- Never use a capsule for a button. Capsules are labels.
