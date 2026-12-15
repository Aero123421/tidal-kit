# Bind shortcuts to the active screen

[日本語](SHORTCUTS.ja.md) · [Shortcut bars and Help](HINT_BARS.md) · [Screen tests](TEST-SCREEN.md) · [Examples in each language](../tests/shortcuts_parity.py)

**Esc** quits a list. Open Help and the same key should close Help, leaving the list intact. Give each screen or dialog its own set of commands, called a *scope*. Use the active set for both the footer and key lookup. Your app decides when to act on the returned ID.

These APIs need matching sources and libraries from this checkout. The v2.0.0 download predates them.

## Switch commands while a button is held

Press **Quit**, open Help with **F1**, then release the mouse over **Close**. Neither command should run. In Zig, keep one `Bindings` value in the model. The first argument to `draw` identifies the screen or record the actions apply to. Keep it stable across redraws. Call `invalidate()` immediately on a switch, even if the next frame will have a different ID. This also covers keys arriving before that frame.

Save as `shortcuts.zig` in the checkout. Run `zig test -j1 --dep tidal -Mroot=shortcuts.zig -Mtidal=src/root.zig` with Zig 0.14.1.

```zig
const std = @import("std");
const ui = @import("tidal");
const expect = std.testing.expect;
const Keys = ui.hints.Bindings(enum { quit, help, close });

test "Esc closes Help without quitting the list" {
    var grid = try ui.Grid.init(std.testing.allocator, 32, 1);
    defer grid.deinit();
    const row = grid.canvas();
    var keys = Keys{};
    const list = [_]Keys.Entry{
        .{ .id = .quit, .key = .{ .code = .escape }, .label = "Quit" },
        .{ .id = .help, .key = .{ .code = .f1 }, .label = "Help" },
        .{ .caption = "↑↓", .label = "Move" },
    };
    const help = [_]Keys.Entry{
        .{ .id = .close, .key = .{ .code = .escape }, .label = "Close" },
    };
    const esc = ui.input.Event{ .key = .{ .code = .escape } };
    const f1 = ui.input.Event{ .key = .{ .code = .f1 } };

    _ = try keys.draw(1, row, &list, .{});
    try expect(keys.matchUnhandled(esc) == .quit);
    const quit = keys.bar.bounds(.quit).?;
    const down = keys.bar.handle(.{ .mouse = .{
        .kind = .press,
        .button = .left,
        .x = quit.x,
        .y = quit.y,
    } });
    try expect(down.consumed and down.activated == null);

    _ = keys.bar.handle(f1);
    try expect(keys.matchUnhandled(f1) == .help);
    keys.invalidate();
    try expect(keys.matchUnhandled(esc) == null);

    _ = try keys.draw(2, row, &help, .{});
    const up = keys.bar.handle(.{ .mouse = .{
        .kind = .release,
        .button = .none,
        .x = quit.x,
        .y = quit.y,
    } });
    try expect(up.activated == null);
    try expect(keys.matchUnhandled(esc) == .close);

    keys.invalidate();
    _ = try keys.draw(1, row, &list, .{});
    try expect(keys.matchUnhandled(esc) == .quit);
}
```

The test probes the current binding with `matchUnhandled(esc)`. In the event loop, pass **every event** to `keys.bar.handle`, including focus changes and paste. Honor `redraw`, dispatch `activated` once and stop routing consumed events. Offer keys to the focused editor first. Call `keys.matchUnhandled(event)` only for keys the editor declined. Keep input inside the topmost dialog.

## Keep a hidden command available

A seven-column footer fits **F1 Help**. **Ctrl+s** still saves even though its label has disappeared. Delete stays disabled at either width. The arrow caption describes navigation handled by the list.

Save as `shortcuts.py`. With a local build in `zig-out`, run `PYTHONPATH=bindings/python python3 shortcuts.py` from the checkout.

```python
from tidal import KeyEvent, Shortcut, Shortcuts, Tidal

save = KeyEvent("char", "s", ctrl=True)
keys = Shortcuts([
    Shortcut("save", save, "Save", pointer=False),
    Shortcut("help", KeyEvent("f1"), "Help", priority=2),
    Shortcut("delete", KeyEvent("delete"), "Delete", disabled=True),
    Shortcut(caption="↑↓", label="Move"),
])

with Tidal(40, 1) as ui:
    bar = keys.draw(ui, 0, 0, 40, 1)
    x, y, _, _ = bar.slots[1].key
    assert keys.action_at(bar.hit(x, y)) == "help"
    assert keys.action_at(0) is None
    assert keys.match_unhandled(KeyEvent("delete")) is None
    narrow = keys.draw(ui, 0, 0, 7, 1)
    assert narrow.shown == 1 and narrow.slots[0].bounds.width == 0
    assert keys.match_unhandled(save) == "save"
    assert keys.match_unhandled(KeyEvent("char", "S", ctrl=True)) is None
```

## Map a key or click to an ID

Use 1–64 entries for a portable scope. Choose one exact key per action entry. Duplicate keys are rejected even when one is disabled. Use a caption alone for a reminder. Custom captions must be visible, single-line UTF-8. Translating a caption never changes the binding.

| Host | Declare and draw | Unhandled key | Completed click |
| --- | --- | --- | --- |
| Zig | `ui.hints.Bindings(Id)`, `keys.draw(scope, row, &entries, options)` | `keys.matchUnhandled(event)` | `keys.bar.handle(event).activated` |
| Rust | `Shortcuts::new(&entries)?`, pass `&keys.hints()` and `disabled: keys.disabled()` to `hint_bar` | `keys.match_unhandled(event)` | `keys.action_at(i)` if `bar.hit(x, y)` returns `Some(i)` |
| Go | `NewShortcuts(entries)`, `keys.Draw(surface, area, opts)` | `keys.MatchUnhandled(event)` | `keys.ActionAt(i)` if `bar.Hit(x, y)` succeeds |
| Python | `Shortcuts(entries)`, `keys.draw(ui, x, y, w, h)` | `keys.match_unhandled(event)` | `keys.action_at(bar.hit(x, y))` |
| JavaScript / TypeScript | `ui.shortcuts(entries)`, `bar = keys.draw(ui, options)` | `keys.matchUnhandled(event)` | `bar.actionAt(bar.hit(x, y))` |
| C / C++ | `tidal_key_caption`, `tidal_caption_valid`, `tidal_hint_bar` | Compare code, character and modifiers in the app | Resolve enabled slots in the app |

In [C and C++](../include/tidal.h), pass a 24-byte buffer to `tidal_key_caption`. The result is a UTF-8 byte count without a terminating NUL. Zero signals an invalid key. A short buffer stays untouched. Use the returned length with `tidal_hint.key_len`.

- **Keys.** Match the event exactly. Uppercase **Y** can arrive without Shift. **Ctrl+s** and **Ctrl+S** are distinct. Never turn pasted text into key events. Suspend command lookup while the terminal is unfocused.
- **Clicks.** Outside Zig's controller, track press and release yourself. Use coordinates relative to the bar. Require the same visible, enabled item in the same scope and layout at both ends. Cancel on blur, resize or a change of record. An index alone can outlive its target.
- **Availability.** Set disabled state on each entry. For keyboard-only commands use `pointer = false`, Rust's `.keyboard_only()` or Go's `KeyboardOnly: true`. Give frequent actions high priority and a short compact label. Reuse the full labels and disabled indices in [Help](HINT_BARS.md#give-omitted-actions-a-place-in-help).
