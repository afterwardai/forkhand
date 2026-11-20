A card groups one idea. It is flat: `card` fill, 1px `border`, `radius-xl`. No shadow. Compose it from a header, a content area and an optional footer.

Header: a 12px icon in `muted-foreground`, the title in `heading`, a count badge if the card holds a list, and one action on the right (an outline button or a ghost icon button). Height 44px with a hairline under it. Content pads 16px, or 0 when it holds rows that pad themselves. Footer: a hairline above, right-aligned actions.

KPI card: a label with icon in `caption`, one number in `display` with tabular figures, one line of `caption` beneath it, and optionally a thin bar or a dot-matrix chart. One big number per card. When several KPI cards sit in a row they have equal height and wrap by minimum width, never by truncating the label.
