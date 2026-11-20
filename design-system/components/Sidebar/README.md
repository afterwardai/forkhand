The sidebar is the app's spine: 240px wide, `sidebar` fill one step off the canvas, a `sidebar-border` edge. Rows are 32px, `radius-md`, 13px text in `sidebar-foreground`, with a 14px SF Symbol in `muted-foreground`. Selected: `sidebar-accent` fill, text in `foreground`, weight 500, a 1px `border` outline. Hover: `accent`.

Groups are labelled with `group` type: 11px mono, 0.9px tracking, uppercase, `muted-foreground`, 14px above and 5px below. A collapsible group shows a chevron after its label. Badges on rows are count badges; a count that means "needs you" uses `warning`, a count of running work uses `agent`.

Order: Mission Control, Pipeline, Runs, Review, then Repository (History, Changes, PR Stacks, Owners, Agents, Activity), then Insight (Wiki, Readiness, Insights), then branches. Factory and Settings pin to the bottom.
