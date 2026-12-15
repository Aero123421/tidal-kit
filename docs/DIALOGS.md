# Return to the control that opened a dialog

[日本語](DIALOGS.ja.md) · [Edit a real profile](PREFERENCES.md) · [Keyboard navigation](NAVIGATION.md) · [Anchored popovers](POPOVERS.md) · [Input during resize](TERMINAL.md)

Open **Review** from an editor. Tab to **Help** and open it. The first Escape should return to **Help** inside Review. The next should return to **Review** in the editor. In a confirmation flow, putting the cursor back on the first button can turn the next Enter into an unintended action.

A control ID identifies a button or field. A dialog ID identifies the instance that owns it. Keep both stable while repainting. Use a new dialog ID when a different record replaces the current one, even if every button is in the same place.

## Test it without a terminal

This test uses Zig 0.14.1 and a source checkout. Pass all open dialogs to `drawDialogs`, outermost first. The test uses `tryDrawDialogs` to expose layout errors to the test runner.

```zig
const std = @import("std");
const ui = @import("tidal");
const View = ui.view.UI(enum { edit, review, cancel, help, back });

test "Help returns to the control that opened it" {
    var grid = try ui.Grid.init(std.testing.allocator, 60, 18);
    defer grid.deinit();
    const c = grid.canvas();
    var model = struct {}{};
    var view = View{};
    const home = View.column(.{}, &.{
        View.button(.edit, "Edit"), View.button(.review, "Review"),
    });
    const dialogs = [_]View.Dialog{
        .{
            .scope_id = 7,
            .title = "Review changes",
            .body = View.row(.{}, &.{
                View.button(.cancel, "Cancel"), View.button(.help, "Help"),
            }),
        },
        .{
            .scope_id = 9,
            .title = "Help",
            .height = 5,
            .body = View.column(.{}, &.{
                View.text("Cancel keeps the draft."), View.button(.back, "Back"),
            }),
        },
    };
    try view.tryDrawDialogs(&model, c, home, &.{});
    try std.testing.expect(view.focus(.review));
    _ = view.invalidate();
    try view.tryDrawDialogs(&model, c, home, dialogs[0..1]);
    try std.testing.expect(view.focus(.help));

    _ = view.invalidate();
    const early = view.handle(&model, .{ .key = .{ .code = .enter } });
    try std.testing.expect(early.activated == null);
    try view.tryDrawDialogs(&model, c, home, &dialogs);
    try std.testing.expect(view.focused() == .back);
    try std.testing.expect(view.bounds(.cancel) == null);

    _ = view.invalidate();
    try view.tryDrawDialogs(&model, c, home, dialogs[0..1]);
    try std.testing.expect(view.focused() == .help);
    _ = view.invalidate();
    try view.tryDrawDialogs(&model, c, home, &.{});
    try std.testing.expect(view.focused() == .review);
}
```

In a running app, update the open path and return `view.invalidate()` from the event handler. This requests a redraw and prevents a second event in the same batch from pressing a button on the previous screen. Handle `result.cancelled` by closing the top layer. Use `modalId()`, `modalDepth()` and `modalBounds()` to inspect the last layout. A dialog can have no visible bounds and still block input to the screen behind it.

## Choose the API for your host

| Host | Open Help on Review | Close Help |
| --- | --- | --- |
| [Zig typed view](../src/view.zig) | `view.drawDialogs(&model, c, home, &dialogs)` | Pass `dialogs[0..1]` |
| [Zig scene](../src/scene.zig) | `try scene.beginScopedFrame(&.{ 7, 9 })` | Pass `&.{7}` |
| [C](../tests/native_focus.c) and [Zig 0.17](../bindings/zig17/README.md#restore-focus-after-a-nested-dialog) | `tidal_focus_sync_path` with IDs 7, 9 and depth 2 | Supply ID 7 and depth 1 |
| [Rust](../bindings/rust/README.md#open-help-over-review) | `router.sync_path(&ui, &regions, &[7, 9])?` | Pass `&[7]` |
| [Go](../bindings/go/README.md#open-help-over-review) | `router.SyncPath(screen, regions, []uint32{7, 9})` | Pass `[]uint32{7}` |
| [Python](../bindings/python/README.md#restore-focus-through-nested-dialogs) | `focus.sync_path(ui, regions, [7, 9])` | Pass `[7]` |
| [JS and TS](../bindings/js/README.md#return-to-the-same-button-after-help), React and Solid | Nest Help in Review with stable modal IDs | Remove Help and keep Review mounted |

The Zig typed view and native path API in this checkout allow up to 16 open dialogs with distinct nonzero IDs. The original native boolean API still supports one dialog with the implicit ID 1. Use matching headers, bindings and libraries for the new calls. A low-level Zig scene uses the caller's scope storage. After `beginScopedFrame`, register the regions and finish with `endFrame`. The returned boolean tells you whether the path changed.

- **Registration.** Keep control IDs unique in one frame. With the native bindings, mark only the top dialog's regions as modal. Supply the full path even when there is no room to draw its controls. In JS, two independent siblings keep separate identities. Nest a dependent overlay or include its parent's instance in its key.
- **Return.** A control clipped to zero cells suspends focus until it fits or the user navigates. Removing or disabling that control can move focus to another eligible one. Put a safe choice such as Cancel first. Check the active record and [button caption](NAVIGATION.md) before committing an action.
- **Interrupted input.** When a path changes, discard any preview tied to a held pointer. If a manually routed input received the start of a paste, cancel the edit on that input as well. [The C queue](../examples/queue.c) shows how to abandon a partial paste. Recheck keyboard, pointer and paste behavior when an ancestor changes while the top dialog looks identical.
