# Factory UI, in this repository

`tokens.json` is the source of truth. `tokens.css` is generated from it so the HTML previews under `components/` open locally (add `<link rel="stylesheet" href="../../tokens.css">` or open them through the published artifact).
`Sources/BetterGit/Theme.swift` is the SwiftUI implementation; `swiftui-mapping.md` says how each token lands there. When a value changes, change `tokens.json` first, then `Theme.swift`.

Published review copy: https://claude.ai/artifact/9Joo15dndWHWSgoB5WM7WD
