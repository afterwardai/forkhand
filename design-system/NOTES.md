# Factory UI, in this repository

`tokens.json` is the source of truth. `tokens.css` is generated from it so the HTML previews under `components/` open locally (add `<link rel="stylesheet" href="../../tokens.css">` or open them through the published artifact).
`Sources/BetterGit/Theme.swift` is the SwiftUI implementation; `swiftui-mapping.md` says how each token lands there. When a value changes, change `tokens.json` first, then `Theme.swift`.

Published review copy: https://claude.ai/artifact/9Joo15dndWHWSgoB5WM7WD

## Graphite (2026-11)

The dark theme moved from near-black with outlined cards to Graphite:

- Four surface steps of blue-leaning grey (window `#0f1318`, panel `#151a21`, raised `#1b222b`, selected `#232c37`). Depth comes from tone; a card's outline is the faintest line there is.
- Blue (`primary`) is the person and what they can press. Orange (`agent`) only ever means an agent, and an agent's button is tinted, not solid.
- Lanes: six hues (`#35c2cf`, `#5b9dff`, `#a78bfa`, `#e667c2`, `#e5a93c`, `#9bcb52`), one per stream of work (a stack, a worktree, an agent lane), shown as a 2px rail. `Theme.lane(_:)` and `LaneRail` in the app.
- A state is a dot and a word (`Chip(dot: true)`, `Pill`). A filled tag with no outline is kept for risk and for what needs you.
- Labels are sentence case, never tracked capitals.
- Radii: 4 for a tag, 6 for a control or row, 8 for a card, 12 for a sheet.

The light values in `tokens.json` were not revisited; the app is dark only.

## Model marks

Wherever a model is named, its maker's mark sits before the name (`ModelIcon`, `ModelLabel`). The maker is read from the model id by
`ModelMaker.of` in BetterGitCore; an id nobody recognises gets a plain chip symbol. The images are from
[TypingMind/model-icons](https://github.com/TypingMind/model-icons) (MIT License, Copyright (c) 2024 Typing Mind), scaled to 72 px and
embedded in `Sources/BetterGit/ModelIconData.swift`. The marks are trademarks of their owners.

## GitHub Dark Classic

The dark palette is now the one from [primer/github-vscode-theme-dark-classic](https://github.com/primer/github-vscode-theme-dark-classic)
(MIT License), replacing Graphite. Roles stayed; values changed:

| Role | Value | In the theme |
| --- | --- | --- |
| window | `#24292e` | editor.background |
| sidebar, wells | `#1f2428` | sideBar.background |
| card | `#2b3036` | editor.lineHighlightBackground |
| menu, secondary | `#2f363d` | dropdown.background |
| hover, selected | `#39414a` | list.activeSelectionBackground |
| lines | `#1b1f23`, strong `#444d56` | border colours |
| text | `#e1e4e8`, muted `#959da5` | editor.foreground, descriptionForeground |
| links, info | `#79b8ff`; selection `#0366d6` | textLink, progressBar |
| button to press | `#176f2c`, hover `#22863a`, text `#dcffe4` | button.* |
| agent | `#f9826c` | activityBar.activeBorder |
| success, danger, warning, done | `#34d058`, `#ea4a5a`, `#f9c513`, `#b392f0` | git decorations and syntax |

Two values are not in the theme: tertiary text is `#7d858e`, because the theme's comment grey `#6a737d` is too faint for labels on `#24292e`,
and warning is Primer's yellow `#f9c513`, because the theme's own `#ffab70` sits too close to the agent orange. Lines are darker than the
surfaces they divide, as in the theme, where Graphite's were lighter. Diff and syntax colours in `DiffViewer.swift` follow the theme's tokens.
The reports an agent writes (Visualize, Review, Wiki) keep their own light page.
