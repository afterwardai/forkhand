# SwiftUI mapping

How the tokens land in `Theme.swift`, and what changes from today.

| Token | Theme.swift today | Change |
| --- | --- | --- |
| `background` | `Theme.bg` | rename; value 0E0E10 to 0A0A0B |
| `card` | `Theme.panel` | rename |
| `popover` | none (uses panel) | new |
| `muted`, `secondary` | `Theme.raised` | split into two names, same value |
| `accent` | `Theme.rowHover` / `rowSelected` | one fill token for hover and selected |
| `border` | `Theme.line` | keep, 10% white |
| `input` | none | new: 15% white, for field and outline-button borders |
| `ring` | `Theme.focus` | keep, always 50% |
| `primary` | `Theme.accentEmphasis` | keep blue 2563EB |
| `info` | `Theme.accent` | text blue 5B9DFF, for links and info chips |
| `agent` | `Theme.agent` | keep |
| `success`, `warning`, `danger` | `good`, `warn`, `bad` | rename |
| `*-bg`, `*-border` | computed in `Chip` | become tokens |
| `radius-*` | `Theme.Radius` | derive from one base |

## Component map

| Component | SwiftUI today | Target |
| --- | --- | --- |
| Button | `PrimerButtonStyle` | `FButtonStyle(variant:size:)` with default, secondary, outline, ghost, destructive, link, agent |
| Badge | `Chip`, `Pill` | `Badge(variant:)`, one view, dot optional |
| Card | `Box` | `Card { CardHeader CardContent CardFooter }` |
| KPI | `KPITile` | keep, built on Card |
| Sidebar | `SidebarView.navRow` | `SidebarItem(selected:badge:)` |
| Command | none | `CommandPalette` opened with Command-K |
| Kbd | none | `Kbd("K")` |
| Toast | none | `Toaster` with success, info, warning, error, loading |

## Order of work

1. Tokens: add `input`, `popover`, the `*-bg` and `*-border` tokens; rename `good/warn/bad`.
2. Button: variants and sizes, hover, pressed, focus ring, disabled, loading.
3. Card and Badge: replace `Box`, `Chip`, `Pill`.
4. Sidebar, Table, Tabs.
5. Command palette and Toaster: the two components the app does not have yet.

## Patterns (added)

`Patterns.swift` holds the page-level pieces learned from the traces reference: `IdentityHeader`, `IconTabs`, `StatLine`, `StackedBars`, `ChartLegend`, `FilterMenu`, `SortHeader`, `GroupRow`, `VisibilityPill`, `panel()`, `fadeBottom()`, `dotGrid()`. `Chip` gained `capsule`; `Avatar` fills with a gradient; `Theme` gained `series`, `Space`, `radiusPanel`.
