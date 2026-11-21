#!/usr/bin/env python3
# Writes design-system/tokens.json and design-system/tokens.css from the forkhand palettes in Sources/ForkhandCore/ForkhandThemes.swift,
# so the documented colours are the shipped ones. Run from the repo root:   python3 scripts/design-tokens.py
# Type, spacing and radius live here (they mirror Theme.swift: Radius, Control, islandGap, Font).
import json, re, pathlib

root = pathlib.Path(__file__).resolve().parent.parent
src = (root / "Sources/ForkhandCore/ForkhandThemes.swift").read_text()

def palette(name):
    start = src.index("static let %s = Palette(" % name)
    end = src.find("static let ", start + 10)
    text = src[start: end if end != -1 else len(src)]
    out = {}
    for key, hexv, alpha in re.findall(r"(\w+): RGBA\(0x([0-9A-Fa-f]{6})(?:, ([0-9.]+))?\)", text):
        h = "#" + hexv.lower()
        if alpha: h += "%02x" % round(float(alpha) * 255)
        out[key] = h
    out["lanes"] = ["#" + h.lower() for h in re.findall(r"RGBA\(0x([0-9A-Fa-f]{6})\)", text.split("lanes:")[1])]
    return out

dark, light = palette("forkhandDark"), palette("forkhandLight")

usage = {
    "sidebar": ("canvas", "The window canvas behind the islands. In Swift: Theme.canvas (the palette's `sidebar` slot)."),
    "background": ("background", "A panel: the sidebar island and the page island. Text on it is foreground."),
    "inset": ("inset", "Wells: code, editors, the track of a segmented control. One step darker than a panel."),
    "card": ("card", "Cards inside a panel. Flat, with a 1px border."),
    "popover": ("popover", "Menus, tooltips, the command palette, toasts. The only things that cast a shadow."),
    "secondary": ("secondary", "Raised controls and neutral fills."),
    "secondaryHover": ("secondary-hover", "Hover on secondary."),
    "hover": ("hover", "Selected and hovered rows."),
    "foreground": ("foreground", "Primary text and icons."),
    "muted": ("muted-foreground", "Secondary text: captions, descriptions."),
    "faint": ("faint", "Placeholders and quiet labels. 4.5:1 on a card, not for anything a person must read."),
    "onEmphasis": ("on-emphasis", "Text on a filled blue or red surface."),
    "border": ("border", "Hairlines around islands and cards."),
    "borderMuted": ("border-muted", "Dividers inside a card or a list."),
    "borderStrong": ("border-strong", "Inputs and outlined buttons, so a field reads as a field."),
    "accent": ("info", "Blue as text: links and the selected label."),
    "accentEmphasis": ("primary", "Lead blue: selection, the focus ring and the one filled button. Means: you."),
    "cta": ("cta", "The one filled button on a screen. Same blue as primary."),
    "ctaHover": ("cta-hover", "Hover on the filled button."),
    "ctaPressed": ("cta-pressed", "Pressed filled button."),
    "ctaText": ("cta-text", "Text on the filled button, 5.2:1."),
    "agent": ("agent", "Agent orange: running now, the live timer, an agent chip. Means: your agents."),
    "success": ("success", "Passed, merged into main, done. A dot and a word, never a fill."),
    "warning": ("warning", "Needs you soon. A dot and a word."),
    "danger": ("danger", "Failed, high risk. A dot and a word; an outlined button for the action."),
    "dangerEmphasis": ("destructive", "The red of a destructive action's outline and text."),
    "done": ("done", "Merged or finished work. The one hue beyond the two accents and the three statuses, kept because purple already means merged."),
    "addRow": ("diff-add-row", "Added line background."), "addGutter": ("diff-add-gutter", "Added line gutter."), "addWord": ("diff-add-word", "Added word highlight."),
    "delRow": ("diff-del-row", "Removed line background."), "delGutter": ("diff-del-gutter", "Removed line gutter."), "delWord": ("diff-del-word", "Removed word highlight."),
    "hunk": ("diff-hunk", "Hunk header background."),
    "synKeyword": ("syn-keyword", "Code: keywords."), "synString": ("syn-string", "Code: strings."), "synConstant": ("syn-constant", "Code: numbers and constants."),
    "synComment": ("syn-comment", "Code: comments."), "synEntity": ("syn-entity", "Code: functions and types."), "synVariable": ("syn-variable", "Code: names."),
}

tokens = []
for key, (name, why) in usage.items():
    tokens.append({"name": name, "value": {"dark": dark[key], "light": light[key]}, "usage": why})
for i, (d, l) in enumerate(zip(dark["lanes"], light["lanes"]), 1):
    tokens.append({"name": "lane-%d" % i, "value": {"dark": d, "light": l},
                   "usage": "One stream of work (a stack, a worktree) in the history graph and the pipeline. Muted on purpose; charts use gray."})

old = json.loads((root / "design-system/tokens.json").read_text())
doc = {
    "name": "forkhand",
    "version": 2,
    "color": {"themes": [{"id": "dark", "name": "Dark"}, {"id": "light", "name": "Light"}], "tokens": tokens},
    "type": old["type"],
    "spacing": {
        "note": "4px grid. Cards pad 16, rows are 32 high, page gutters 24, and 8 between islands.",
        "tokens": [
            {"name": "space-1", "value": "4px", "usage": "Icon to label inside a chip."},
            {"name": "space-2", "value": "8px", "usage": "Gap between islands; between controls in a toolbar."},
            {"name": "space-3", "value": "12px", "usage": "Row padding."},
            {"name": "space-4", "value": "16px", "usage": "Card padding."},
            {"name": "space-6", "value": "24px", "usage": "Page gutter."},
            {"name": "space-8", "value": "32px", "usage": "Between page sections."},
            {"name": "control-xs", "value": "22px", "usage": "Extra-small button and chip."},
            {"name": "control-sm", "value": "26px", "usage": "Small button, icon button."},
            {"name": "control-md", "value": "30px", "usage": "Default button and input."},
            {"name": "control-lg", "value": "36px", "usage": "Large button, command input."},
        ],
    },
    "radius": {
        "note": "Theme.Radius in Swift: one number per kind of thing.",
        "tokens": [
            {"name": "radius-sm", "value": "6px", "usage": "Chips, badges, keyboard caps."},
            {"name": "radius-md", "value": "7px", "usage": "Buttons, inputs, rows, tabs."},
            {"name": "radius-lg", "value": "10px", "usage": "Cards and menus."},
            {"name": "radius-island", "value": "12px", "usage": "Islands (the sidebar and page panels), dialogs and sheets."},
        ],
    },
    "shadow": old["shadow"],
}
(root / "design-system/tokens.json").write_text(json.dumps(doc, indent=1) + "\n")

def css(theme):
    return "\n".join("  --%s: %s;" % (t["name"], t["value"][theme]) for t in tokens)

(root / "design-system/tokens.css").write_text(
    "/* Generated from tokens.json by scripts/design-tokens.py. Do not edit by hand. */\n"
    ":root, [data-theme=\"dark\"] {\n" + css("dark") + "\n  --radius-sm: 6px; --radius-md: 7px; --radius-lg: 10px; --radius-island: 12px;\n"
    "  --font-sans: -apple-system, BlinkMacSystemFont, \"SF Pro Text\", Inter, system-ui, sans-serif;\n  --font-mono: ui-monospace, \"SF Mono\", Menlo, Consolas, monospace;\n}\n"
    "[data-theme=\"light\"] {\n" + css("light") + "\n}\n")
print("wrote design-system/tokens.json (%d colours) and tokens.css" % len(tokens))
