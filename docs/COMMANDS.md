# Add a command palette

Start here for Zig. For the same selection and dispatch rules in another language, see [Rust](../bindings/rust/README.md#add-commands-to-a-patch-review-screen) or [Go](../bindings/go/README.md#choose-a-command-and-review-a-patch). The [three small test clients](../tests/review_widgets) show what happens to a search when an action is disabled, a paste is rejected or the screen changes size.

`ui.CommandPalette` searches a registry of actions. Your app decides when to open the palette and what to do with a chosen ID. The [dashboard example](../examples/commands.zig) changes only local view state.

From the repository root with Zig 0.14.1, run `zig build commands`. For a reproducible 60 × 12 preview without a terminal, run `zig build commands -- --snapshot`.

- Press Ctrl+P, type `show log`, then press Enter. Activity shows the sample build and test events. The word `show` matches the title and `log` matches an alias.
- Open it again and search for `export`. The selected row explains why export is disabled. Enter keeps the palette open.
- Press Ctrl+U to clear the query. Search for `theme` and press Enter. The header shows the high contrast setting even with `NO_COLOR=1`.
- With the palette closed, press **o** for the Overview or **a** for Activity. Esc dismisses an open palette or quits from the dashboard.

Try 40 × 10 cells. The [keyboard hints](HINTS.md) show the shortcut for the other page alongside Ctrl+P and Esc. In a narrower window, the page shortcut still works when its hint disappears. The activity list keeps the newest events visible and omits timestamps when space is tight.

## Register commands

Give each action a nonblank title and a unique, stable `usize` ID. The palette skips leading spaces when displaying a title. Duplicate titles are allowed. The ID can come from `@intFromEnum` on an application enum. Shortcut text is a display hint. Register the corresponding keys in the host.

```zig
const Palette = ui.CommandPalette;
const commands = [_]Palette.Command{
    .{ .id = 30, .title = "Show activity", .aliases = &.{ "log", "history" }, .shortcut = "a" },
    .{ .id = 10, .title = "Show overview", .aliases = &.{"home"}, .shortcut = "o" },
    .{ .id = 40, .title = "Export report", .disabled = "Connect a workspace to export" },
};
```

In `main`, declare `var storage: Palette.Storage(commands.len, 96) = undefined;` and initialize the model's palette with `try storage.init(&commands)`. This reserves 96 UTF-8 bytes for the query and another 96 for paste. Keep the storage at a stable address and all commands, strings and alias slices alive and immutable until the palette is retired. Reinitialize it when command availability changes.

For a runtime-sized registry, call `Palette.init(commands, indices, scores, scratch)` with separate writable slices. Both `[]usize` slices need one entry per command. The query capacity is half the byte slice length, rounded down, with a minimum of one byte. Insufficient storage returns `error.InsufficientStorage`. Filtering, navigation and painting do not allocate.

## Route input and paint

Call `palette.reset()` when opening. Route events to `palette.handle(ev)` while it is open, including all paste bytes. Keep the modal state in the model so a second key received before the next draw reaches the correct control.

| Result | Host response |
| --- | --- |
| `.ignored` | Keep the modal open. Avoid forwarding the event to background shortcuts. |
| `.changed` | Redraw the query and results. |
| `.rejected` | Redraw the warning. The previous query and selection are still previews. |
| `.disabled` | Keep the palette open. The payload is the borrowed reason. |
| `.cancelled` | Dismiss and restore focus. |
| `.chosen` | Dismiss and dispatch the returned ID after checking current application state. |

Draw the page header first, then call `palette.draw(body, theme)` on a clipped canvas while the palette is open. Use `ui.widgets.panel` for a border or pass a small canvas directly. The first line is the query. Three lines allow a query, a result and a footer with a disabled reason or keyboard help. Shortcut hints disappear below 24 available result columns. A one-line view has room only for the query. Use `palette.selected()` for a preview, `palette.query()` for the current borrowed text and `palette.count()` for the number of matches.

When space is tight, the palette drops the selection marker and keeps the highlight in reverse video. Two columns can show a whole wide glyph. If even the first glyph cannot fit, `↔` asks for more space and Enter waits for a visible result. In a single result column, repaint after moving or filtering before confirming. Before the first draw, keyboard-only callers can still submit a selection.

Up, Down, Page Up and Page Down move the result selection. The wheel moves three entries over the results or scrollbar. Click above or below the thumb to page, or drag the thumb to keep the highlighted row in the same position in the window. A left press on a result selects that row. Only Enter can yield `.chosen`.

Home and End move the query cursor. Use Ctrl or Alt with ← or → to move by word. Shift extends the selection. Enable `.terminal.mouse` and forward absolute pointer events through release to edit the query by dragging. A drag that starts on the query stays there even if it ends on a result. Only an edit changes the ranking.

The palette rejects invalid UTF-8, controls, multiline input and over-capacity pastes as a whole. Enter stays blocked until a successful edit, Ctrl+U, list navigation or reset.

## Search order

Each space-separated token must occur in the title or an alias. Order is irrelevant. Matching uses Unicode default simple case folding without normalization or multi-character expansions. For each token, the first title occurrence scores zero at the start, one after ASCII punctuation or whitespace and two elsewhere. An alias-only match scores three. Lower totals appear first. Ties and empty queries preserve registry order. Each edit ranks matching indices. Navigation reuses those indices and drawing visits only visible rows.

The [manual-clock test](../examples/commands.zig) drives the same event and drawing methods through [ui.testing](TEST-SCREEN.md), including batched events, cancellation, disabled commands, rejected paste and a narrow resize.
