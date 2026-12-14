# Move focus with arrow keys

[日本語](NAVIGATION.ja.md) · [Dialog example](../examples/projects.zig) · [Binding tests](../tests/navigation_parity.py)

Run `zig build projects`. Press **Enter** on a project, then **Right** to select Cancel. Press **Right** again. Focus stays on Cancel, so **Enter** still dismisses the dialog. Tab cycles. In the search box, the same arrows move the text cursor.

An app decides which controls accept directional navigation. Use it for buttons in a dialog, cards in a grid or pane switching. Give editors, pickers and sliders their own keys first. Keep Tab and Shift+Tab available to reach controls outside the visible area.

```zig
const ui = @import("tidal");
const t = @import("std").testing;

test "arrow directions follow the layout after a resize" {
    const V = ui.view.UI(enum { apply, cancel });
    var screen = V{};
    var model = struct {}{};
    const buttons = V.row(.{ .gap = 1, .stack_below = 18 }, &.{
        V.button(.apply, "Apply").onRelease(),
        V.button(.cancel, "Cancel").onRelease(),
    });
    var grid = try ui.Grid.init(t.allocator, 24, 3);
    defer grid.deinit();
    const c = grid.canvas();
    screen.draw(&model, c, buttons);
    try t.expect(screen.neighbor(.right) == .cancel);
    try t.expect(screen.focused() == .apply);
    try t.expect(screen.moveFocus(.right));
    try t.expect(!screen.moveFocus(.right));

    screen.draw(&model, c.view(.{ .w = 12, .h = 3 }), buttons);
    try t.expect(screen.focused() == .cancel);
    try t.expect(screen.neighbor(.left) == null);
    try t.expect(screen.moveFocus(.up));
    try t.expect(screen.focused() == .apply);
}
```

## Route an arrow

Use the most recent complete layout. Call the move operation on a plain arrow in the group you want to navigate, then request a redraw if focus changed. A query leaves focus, paste and pointer state alone. A non-arrow has no neighbor.

| Language | Preview the ID | Move |
| --- | --- | --- |
| Zig | `screen.neighbor(.right)` | `screen.moveFocus(.right)` |
| C | `tidal_focus_neighbor(f, TIDAL_KEY_RIGHT)` | `tidal_focus_set(f, id)` |
| Rust | `focus.neighbor(Key::Right)` | `focus.move_focus(Key::Right)` |
| Go | `focus.Neighbor(ui.Right)` | `focus.MoveFocus(ui.Right)` |
| Python | `focus.neighbor("right")` | `focus.move_focus("right")` |
| JS / TS | `focus.neighbor("right")` | `focus.moveFocus("right")` |

In C, pass a nonzero query result to `tidal_focus_set`. Go returns an ID and an error for both operations. Zero with no error means no move. The other move methods return a boolean. Zig supports both `ui.view.UI` and `ui.scene.Scene`. With a standalone `ui.scene.Press`, call `sync` after changing focus.

## Keep actions on the screen that received the press

With the C, Rust, Go and Python routers, resizing or destroying the synchronized surface immediately retires the old hit targets, including keyboard confirmation. A resize back to the starting size still needs a fresh layout. Resizing to the current dimensions is a no-op. When switching surfaces, synchronize before routing any events. A press on the old screen cannot finish on the new one, even if the button IDs and positions match.

A change in meaning can leave the geometry untouched. If a different file now occupies the same row, explicitly invalidate the router, then draw and synchronize again. JavaScript's managed loop also guards resize. In Zig, call `Scene.invalidate()` when replacing a page outside the normal draw cycle.

## How a neighbor wins

1. Use the clipped rectangles of enabled keyboard stops in the active scope. Ignore hidden and fully covered targets. A rightward candidate must start at or beyond the current right edge. The other directions work symmetrically.
2. Prefer a shared row for Left or Right, a shared column for Up or Down. A single shared cell along that axis counts. Touching corners do not.
3. Prefer the shortest distance between the rectangles. Break ties by the smaller perpendicular center offset, then by registration order.

Navigation stops at an edge. A suspended focus, an invalidated frame or an empty scope has no direction to move. [Tab stays available after a resize](ACCESSIBILITY.md#follow-focus-without-a-mouse). In a Zig scene, `.spatial = false` leaves a placeholder in Tab order while excluding it as a spatial source and destination. The view layer does this for offscreen items and unreadable action captions.

## Gate a button on its visible label

A menu can cover **Delete** while the button's padding still accepts clicks. A two-column character can lose one cell to a narrow window. Use the last complete layout to check the centered caption. For an irreversible action, check **both** the confirmed ID and a full caption before changing data. In C, the [queue example](../examples/queue.c) applies this rule to Release and Hold.

| Host | Check for a complete caption |
| --- | --- |
| Zig | `scene.buttonCaption(id, "Delete") == .full` |
| C | `tidal_focus_button_caption(f, id, "Delete", 6) == TIDAL_CAPTION_FULL` |
| Rust | `focus.button_caption(id, "Delete") == Caption::Full` |
| Go | `caption, err := focus.ButtonCaption(id, "Delete")` then `err == nil && caption == ui.CaptionFull` |
| Python | `focus.button_caption(id, "Delete") == "full"` |
| JS and TS | `focus.buttonCaption("delete") === "full"` using the ID of a mounted button |

A **partial** caption still has a complete non-space source glyph. A **hidden** caption has none. Padding and an ellipsis added by truncation cannot identify the action. Register covering regions in paint order, including disabled overlays. Pass the same original text you used for the button. JavaScript reads it from the mounted button. These checks use layout geometry. They cannot see arbitrary text painted over the button outside the router, or tell whether two similar labels mean the same thing.

A resize cancels the active press. It can preserve a bracketed paste if a complete layout restores the same keyboard owner in the same scope before another event arrives. If the target changes, discard the remaining paste bytes.

The native app loops also guard mouse reports and bracketed paste openers split across terminal reads. With Zig typed views or the C, Rust, Go and Python focus routers, a changed hit map cancels an incomplete press. A changed keyboard owner discards a split paste through its end marker. An ordinary redraw preserves both. A resize can still preserve a paste to the same control.

This applies to prefixes the loop has already read. It cannot identify unread terminal bytes or detect a new record behind unchanged control IDs. Invalidate the view or focus router when the meaning changes, then redraw. Manual input loops and custom hit tests must track their own targets.
