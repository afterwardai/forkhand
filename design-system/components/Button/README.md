Buttons trigger an action. Seven variants, five sizes, as in shadcn. There is one `default` button per view: the action you most likely want. Everything else is secondary, outline or ghost.

| Variant | Use |
| --- | --- |
| default | The main action: "Approve and run", "Post comment". |
| secondary | A supporting action beside it. |
| outline | An action on a card or toolbar, where a fill would be loud. |
| ghost | Row actions and icon buttons that appear on hover. |
| destructive | Deletes, declines, stops. Never the default button. |
| agent | Starts or watches an agent: "Fix with agent". Orange, because the factory does the work. |
| link | A button that reads as text. |

Sizes: `xs` 22, `sm` 26, `default` 30, `lg` 36, `icon` 30 square. Icon buttons need a label for assistive tech and a tooltip.

States: hover lightens the fill one step; pressed darkens it; focus draws the 3px ring; disabled drops to 45% opacity and ignores pointer; loading swaps the leading icon for a spinner and keeps the label and width.
