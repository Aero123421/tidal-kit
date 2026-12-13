# Draw inside a row

[日本語](CANVAS.ja.md) · [Virtual lists](JOBS.md) · [Focus and color](ACCESSIBILITY.md) · [Drawing in a browser](../bindings/js/README.md)

A filename, its date and the next column share one screen. Give the filename painter a view of its own rectangle. Local (0, 0) is the corner of that view. Even if a nested painter requests 20 columns, it gets only the cells left inside its parent.

```zig
const std = @import("std");
const ui = @import("tidal");

test "select a result without hiding its neighbor" {
    const t = std.testing;
    var grid = try ui.Grid.init(t.allocator, 12, 4);
    defer grid.deinit();
    const screen = grid.canvas();
    const normal = ui.Style{ .fg = 0xcde0ee, .bg = 0x101820 };
    screen.clear(normal);
    _ = screen.text(8, 2, "NEXT", normal);

    const list = screen.view(.{ .x = 1, .y = 1, .w = 7, .h = 3 });
    const row = list.view(.{ .x = 1, .y = 1, .w = 20, .h = 1 });
    const used = row.text(0, 0, "A海e\u{301}B🌊", normal);
    row.restyle(.{ .bg = 0x407080, .opacity = 0.5, .add = .{ .underline = true } });

    try t.expectEqual(6, row.w);
    try t.expectEqual(5, used);
    try t.expect(row.get(1, 0).style.attrs.underline);
    try t.expect(screen.get(8, 2).cp == 'N');
    try t.expect(screen.get(8, 2).style.eql(normal));
}
```

`A海éB` occupies five cells. One remains. The wave needs two, so the painter stops before it. For a tight hit target, use the returned width. For a full-row selection, use the entire clipped row. Use absolute screen rectangles when registering targets with the focus router.

## Highlight what is already there

Draw the row first. Then apply a style patch for search results, hover or selection. This preserves the original characters, their widths and the text cursor. A patch that starts in the second cell of `海` skips that character. Pixel placements also stay untouched. Replacing the *text* in half an existing glyph clears its other half to a space, even across a view boundary. Start with a clean frame or give each glyph a single owner.

| Language | Create a child | Change the style |
| --- | --- | --- |
| [Zig](../tests/interaction_parity/main.zig) | `parent.view(rect)` | `row.restyle(patch)` on the whole view. Use a smaller view for a range. |
| [C and C++](../tests/interaction_parity/main.c) | `tidal_subrect(parent, local)` or `tidal_inset(parent, dx, dy)` | `tidal_restyle(ctx, &row, fg, bg, opacity, add, remove)` |
| [Rust](../tests/interaction_parity/main.rs) | `parent.view(rect)` | `row.restyle(local, patch)?` |
| [Go](../tests/interaction_parity/main.go) | `row, err := parent.View(rect)` | `err = row.Restyle(local, patch)` |
| [Python](../tests/interaction_parity.py) | `parent.view(x, y, w, h)` | `row.restyle(x, y, w, h, bg=0x407080, opacity=128)` |
| [JS and TS](../tests/interaction_parity/main.mts) | `parent.region(rect)` | `row.restyle({ ...local, bg: 0x407080, opacity: 128 })` |

- C returns an absolute rectangle. Use `tidal_text_in` to write from a local origin. Pass `TIDAL_KEEP_COLOR` to leave a color alone.
- Opacity affects colors only. Zig takes 0–1 and the bindings take 0–255. Go's zero-value patch keeps both colors. Set `Opacity: 255` to replace a color. Attributes are removed first and added second.
- A translucent patch blends with the current cell. Draw the base again each frame to avoid accumulating the tint. Underline or reverse also works when the terminal disables color.
- Keep the model between frames. Rebuild views in the draw callback so resizes and scrolling update both painting and hit targets. A zero-width or zero-height view is valid and draws nothing.

For a full example, [the print queue](../examples/queue.c) dims the jobs behind a confirmation dialog. The [same clipping test](../tests/interaction_parity.py) compares snapshots and terminal bytes from every language above.
