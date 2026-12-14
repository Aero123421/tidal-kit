# Keep a form usable on a short screen

Run `zig build scroll-form` from a checkout with Zig 0.14.1. The [notification preferences example](../examples/scroll_form.zig) has six settings, a Save button and a Cancel button. Make the terminal three rows high, press Tab five times and press Space. Weekly digest comes into view and toggles. The action row stays put.

Press Ctrl+S to save. The program prints one JSON object after closing the terminal. Esc leaves without writing a result. In this checkout, Save and Cancel also wait for a mouse release on the same button. Drag off the button to abandon a click.

When stdin or stdout is redirected, the example sets `.controlling_tty = true`. The interface uses `/dev/tty` in a foreground Linux or macOS terminal, or `CONIN$` and `CONOUT$` in an attached Windows console. This leaves stdout available for the result. In a POSIX shell, collect the output before opening your settings file. Cancelling or a build failure then leaves an existing file untouched.

```sh
if settings=$(zig build scroll-form) && [ -n "$settings" ]; then
    printf '%s\n' "$settings" > preferences.json
fi
```

For a preview without a terminal, run `zig build scroll-form -- --snapshot`. The 44 × 5 frame starts like this, with the range of visible settings on the left of the footer.

```text
Notifications   Tab move   Space toggle
[x] Direct mentions
[x] New assignments
[ ] Review requests
1-3/6    Save  Ctrl+S        Cancel  Esc
```

## Put the controls in a scrolling column

Keep a separate `ui.view.Scroll` value for each column in your model. Give each control a stable ID as in [the form guide](COMPONENTS.md#start-with-a-form). Here `V` is your `ui.view.UI` type. The model fields `window`, `name`, `city` and `alerts` have types `ui.view.Scroll`, `ui.view.Field`, `ui.view.Field` and `bool`.

```zig
const fields = V.scrollColumn(&self.window, .{ .gap = 1 }, &.{
    V.field(.name, "Name"),
    V.field(.city, "City").shortcut('c'),
    V.checkbox(.alerts, "Send alerts"),
});
const actions = V.row(.{ .gap = 1, .tracks = &.{ .{ .min = 4 }, .{ .min = 6 } } }, &.{
    V.button(.save, "Save").onRelease(),
    V.button(.cancel, "Cancel").onRelease(),
});
self.screen.draw(self, canvas, V.column(.{}, &.{
    fields,
    actions.fixed(@intFromBool(canvas.h >= 2)),
}));
```

Initialize `window` with `.{}`. The view borrows it during draw. The outer column reserves one row for the actions when there are at least two rows. The [track minima](ARRANGE.md) keep both labels readable down to ten columns. At smaller widths or with only one row, the example hides both buttons and keeps Ctrl+S and Esc in its event handler.

After each draw, `window.first` is the first direct child in the window and `window.end` is one past the last. These are child indices, including labels and spacers. Moving between two fields inside a single group can change what you see without changing these indices. The example paints the range in a `V.custom` footer **after** the column. Reading the range before `screen.draw` would give the previous frame.

## Input and focus

| Input | Effect |
| --- | --- |
| Tab or Shift+Tab | Move through enabled controls in declaration order, including controls outside the window. Traversal can leave the column and continues within the active modal scope. |
| Enter or Space on a button | If focus moved to an offscreen button, the view reports its ID in `rejected` and requests a redraw. Press again once the button is visible. |
| Alt + shortcut | Focus the target. Buttons activate and checkboxes toggle. A visible `.pointerOnly()` action keeps the current keyboard focus. The terminal must report Alt. Try Alt+D for Weekly digest. |
| `screen.focus(.city)` | After an initial draw, returns true for a reachable field even outside the window. Request a redraw to reveal it. |
| Wheel over a field, checkbox or button | In an overflowing column, move focus by one eligible control without wrapping or activating it. The pointer must be over a control. Lists, pickers, tabs, text areas and custom controls keep their own wheel handling. |
| Click | Hit only painted controls at their absolute terminal positions. |

A Tab followed by typing in one batch edits the newly focused field immediately. A checkbox can also toggle before its next paint. A field’s `screen.bounds(id)` stays null until it is drawn. A custom control receiving keyboard input before it becomes visible gets empty routed bounds. In a [headless test](TEST-SCREEN.md#zig), call `step` after Tab before using `clickId`. Reveal a control before anchoring a popup to it.

When a resize or a new focus moves the selection outside the window, the view scrolls just far enough to reveal the direct child containing it. Growing the viewport or removing rows can bring earlier items back into view. Keep IDs attached to the same logical controls when reordering. If you remove or replace controls between draws, return `screen.invalidate()` to block events against the old layout. A removed or disabled focus falls back to the first eligible control. No control is reachable inside a zero-width or zero-height viewport.

If the focused control is still in the tree but clips to zero cells, keyboard focus pauses. A pinned **Save** button cannot inherit Enter from a field when the viewport collapses. Expand to restore focus, or choose another action explicitly with Tab, a click or a shortcut.

## Size a row

- Single-line controls default to one row. A positive flexible track starts with one row. When everything fits, flexible children divide the spare rows by weight. Give a list or text area `.fixed(4)` if it should stay taller as the form scrolls.
- Fixed heights are capped at the viewport height. A positive percentage requests that share of the viewport, rounded down with a minimum of one row. Zero-sized tracks remain empty. Preferred gaps shrink before the form starts scrolling.
- Scrolling advances by **whole direct children**. Put a label and its field in one `V.row` to keep them together. Inside a scrolling column, a group that needs more height than it has can reveal its own children. A panel keeps its border in place. A wrapped `V.flow` bar advances one line of buttons at a time. Outside a scrolling column, the same groups clip normally.
- The column keeps one nested position for the most recently revealed branch. For two independent windows, use sibling columns with separate `Scroll` values. Nesting one `scrollColumn` inside another returns `error.NestedScroll` from `tryDraw`. For a long document or dataset, use a text area or a list. Decorative rows alone do not create Tab stops.
- If a panel border or padding leaves no interior cells, Tab skips the contents. Remove the border or reduce padding at small sizes. Vertical scrolling cannot expose a zero-height field or a control clipped horizontally. Use `stack_below` to keep a narrow pair of fields accessible.

The view measures the bounded tree using the existing canvas. It never allocates a document-sized grid. Hidden controls still participate in validation, including duplicate ID and shortcut checks. Custom painters run only for visible controls, once per draw. The usual view limits of 64 children per group, 24 levels and 1,024 nodes apply.

## Fit a row that stacks

Use `.fit()` on a group when its height should follow its contents. In the example above, you can replace the first two fields with this single child of `V.scrollColumn`.

```zig
V.row(.{ .stack_below = 24 }, &.{
    V.field(.name, "Name"),
    V.field(.city, "City").shortcut('c'),
}).fit(),
```

At 24 columns the fields share one row. At 23 they stack and the group requests two rows. The breakpoint uses the group's available width after layout and padding. When only one row fits, Tab reveals City in place of Name. Type immediately to edit City, then press Shift+Tab to return to Name. Widen the terminal again and both fields reappear with the same values and focus.

- A fitted row uses the tallest side-by-side child, measuring paragraphs at the width each child receives. A fitted column or stacked row adds its child tracks and preferred gaps. Panel borders and group padding count toward the height.
- Fit each nested group that should measure its contents, for example `V.panel("Contact", &.{ pair }).fit()` with a fitted row named `pair`. Groups without `.fit()` keep their normal flexible sizing. In a column use `.fit()` on a paragraph to reserve its wrapped height.
- Explicit track sizes take precedence. Use `.width(.{ .fixed = 10 })` for a label that should take ten columns beside a field and one row when stacked. In a fitted group, each positive percentage or flex track contributes one row to the height estimate. Normal splitting still determines its actual share. Give controls that need several rows an explicit height.
