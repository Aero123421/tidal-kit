# Keep a menu next to its button

[日本語](POPOVERS.ja.md) · [Forms](COMPONENTS.md) · [Layout code](../src/popup.zig) · [Interaction tests](../src/dialog_test.zig)

A menu at the bottom of a terminal needs to open upward. A tooltip near the right edge needs to slide left. Attach the layer to a control or rectangle and measure it again on each draw. This keeps it next to the right item after a resize, scroll or change of layout.

## A units menu

Save this example as `units.zig` at the repository root. Use Zig 0.14.1. **Enter** opens the menu above the button. **Tab** moves between km and mi. **Enter** applies the choice. **Esc** or a click outside closes the menu without changing the distance. With the menu closed, **Esc** quits.

```zig
const std = @import("std");
const ui = @import("tidal");
const V = ui.view.UI(enum { units, km, mi });

const Route = struct {
    screen: V = .{},
    open: bool = false,
    miles: bool = false,

    pub fn event(self: *Route, ev: ui.input.Event) ui.app.Action {
        const r = self.screen.handle(self, ev);
        if (r.cancelled) {
            if (!self.open) return .quit;
            self.open = false;
        } else if (r.activated) |id| {
            if (id != .units) self.miles = id == .mi;
            self.open = id == .units;
        } else return r.action;
        return self.screen.invalidate();
    }

    pub fn draw(self: *Route, c: ui.Canvas, _: ui.app.Frame) void {
        const root = V.column(.{}, &.{
            V.text(if (self.miles) "Trail   3.1 mi" else "Trail   5.0 km").flex(1),
            V.button(.units, "Units").fixed(1),
        });
        const menu = V.Dialog{
            .anchor = .{ .control = .units },
            .placement = .{ .alignment = .end },
            .width = 14,
            .height = 4,
            .dim = 0,
            .dismiss_outside = true,
            .body = V.column(.{}, &.{ V.button(.km, "km"), V.button(.mi, "mi") }),
        };
        self.screen.drawModal(self, c, root, if (self.open) menu else null);
    }
};

pub fn main() !void {
    var route = Route{};
    try ui.run(std.heap.page_allocator, &route, .{
        .terminal = .{ .mouse = true, .focus = true, .standalone = true },
    });
}

test "changing units, resizing, then cancelling over the button" {
    const t = std.testing;
    var route = Route{};
    var s = try ui.testing.init(t.allocator, &route, 30, 9, .{});
    defer s.deinit();
    _ = s.step(0);
    _ = s.press(.enter);
    _ = s.step(0);
    try t.expectEqualDeep(ui.Rect{ .x = 16, .y = 4, .w = 14, .h = 4 }, route.screen.modalBounds().?);
    _ = s.press(.tab);
    _ = s.press(.enter);
    _ = s.step(0);
    try s.expectContains("3.1 mi");
    try t.expect(route.screen.focused() == .units);

    try s.clickId(&route.screen, .units);
    try s.resize(10, 6);
    _ = s.step(0);
    try t.expectEqualDeep(ui.Rect{ .x = 0, .y = 1, .w = 10, .h = 4 }, route.screen.modalBounds().?);
    try t.expect(route.screen.hit(1, 5) == null);
    s.click(1, 5);
    _ = s.step(0);
    try t.expect(!route.open and route.miles);
}
```

```sh
zig test -j1 --dep tidal -Mroot=units.zig -Mtidal=src/root.zig
zig run -j1 --dep tidal -Mroot=units.zig -Mtidal=src/root.zig
```

Here `.anchor.control` refers to a stable ID. The form measures the root and finds the visible part of the button during the same draw. `.alignment = .end` lines up the right edges. At 30 × 9 cells the menu starts at (16, 4). At 10 × 6 it starts at (0, 1) and shrinks to ten columns.

- Use `.anchor = .{ .point = .{ .x = x, .y = y } }` for a pointer or `.area` for a selection. Both take absolute, zero-based terminal cells, including in a nested view.
- `screen.modalBounds()` gives the outer frame, border included. `screen.hit(x, y)` reports the eligible control under the pointer without changing focus or following a drag.
- Return `screen.invalidate()` when showing, hiding or replacing the menu. This retires the old hit map until the next frame. Outside dismissal consumes the left press and its release. It never activates the button underneath.
- If the anchor becomes hidden, disabled or unavailable, or there is no room, the menu keeps its input scope with no visible panel. Keep an Esc path and close the menu if its item is removed. On tiny views, `.border = false` can leave another two rows for actions.

## Position a tooltip without moving focus

For a passive label, call `ui.layout.placePopup(bounds, anchor, options)` during layout. It returns an optional `.area` and `.side`. Draw inside that rectangle only when present. A nested canvas takes local coordinates in `view`, so subtract the canvas origin before drawing. Placement alone registers no controls.

| Option | How it works |
| --- | --- |
| `width`, `height` | Desired outer size in cells. Zero hides the layer. |
| `side` | Prefer `.below` by default, or choose `.above`, `.right` or `.left`. |
| `alignment` | Align the start, center or end along the other axis. The result stays inside the bounds. |
| `gap` | Reserve this many cells between the anchor and the layer. The default is zero. |
| `policy` | `.flip` also tries the opposite side. `.around` then tries the other axis. `.fixed` considers only the preferred side. |

The candidate with the most visible cells wins. Ties keep the earlier candidate. The layer never overlaps the visible anchor. For example, in bounds (2, 3, 22, 10), a 9 × 4 layer below (20, 11, 3, 1) fits above it at (15, 7, 9, 4). Rectangles here are (x, y, width, height).

## Other languages

[JavaScript and TypeScript](../bindings/js/README.md#attach-a-menu-to-a-control) support `modal({ anchor: "units", dismissOnOutsidePress: true, ... })` and `ui.placePopup`. The [React](../bindings/react/README.md) and [Solid](../bindings/solid/README.md) bindings also accept anchored dialogs.

For a custom layer, pair placement with your existing focus router. See [Rust](../bindings/rust/README.md#anchor-a-popup-to-a-button), [Go](../bindings/go/README.md#anchor-a-popup) and [Python](../bindings/python/README.md#place-a-tooltip). In [C](../include/tidal.h), use `tidal_place_popup` and `tidal_focus_hit`. The options field is `align`. A successful call with no space returns 1 with an empty area. Invalid arguments return 0.
