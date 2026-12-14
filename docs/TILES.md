# A contact sheet for the terminal

[日本語](TILES.ja.md) · [Controller](../examples/contact_view.zig) · [Painting](../examples/contact_paint.zig) · [PNG worker](../examples/contact_load.zig) · [Terminal tests](../tests/contact_sheet.py)

<picture>
  <source media="(max-width: 700px)" srcset="contact-sheet-narrow.png">
  <img src="contact-sheet.png" alt="A terminal showing six PNG thumbnails. Easing has a plus sign. The cursor is on Palette.">
</picture>

Pick screenshots for a bug report, check a set of exports or send paths to another program. These pictures are the actual PNG files from this repository. Try the same layout from a checkout.

```sh
zig build contact-sheet -- docs/inspect.png docs/easing.png docs/palette.png \
  docs/timings.png docs/sheet.png docs/logs.png docs/inspect-help.png \
  docs/inspect-difference.png
```

Press **Right**. Once the thumbnail for `easing.png` appears, press **Space** and check for the plus sign. Move to `palette.png` with **Right**. If the grid has two columns, press **Left** and then **Down** instead. Resize the window. The cards wrap to fit, the dimensions follow `palette.png`, and **Enter** still prints only `docs/easing.png`.

You can press an arrow and **Space** together for a thumbnail already on screen. If you move to another page or the image is still loading, look for **Mark skipped** and a card number. **Enter** returns to that card for review before printing anything. Press **Space** when the image appears to mark it.

| Action | Keys | Pointer |
| --- | --- | --- |
| Move | Arrows, Home, End, Page Up, Page Down | Click a thumbnail or its caption. Scroll to move by one row. |
| Inspect one image | Tab toggles Preview. Esc returns to the grid. | Double-click a card or click the Tab hint. |
| Mark or unmark | Space | Click the Space hint. |
| Print marked paths, or the current path if none are marked | Enter | Press and release on the Enter hint. |
| Leave without printing | q, or Esc in the grid | Click the q hint. |

Each card shows an index in input order. Marks survive page changes. Missing files, unsupported PNGs and decoding failures have no Mark action. Wait for the thumbnail before confirming. A window smaller than 20 × 6 suspends selection. Press **q** to cancel at any size.

## Use it in a pipeline

On Linux or macOS with a controlling terminal, pass `--tty` when redirecting output. `--read0` implies it for interactive sessions. To preserve paths with spaces, newlines, backslashes or invalid UTF-8, keep the NUL separators at both ends.

```sh
zig build apps -Doptimize=ReleaseSafe
find docs -name '*.png' -print0 |
  zig-out/bin/contact-sheet --read0 --print0 > selected.paths
```

The output follows input order and keeps duplicates. Without `--print0` you get escaped display labels, one per line. `--print0` requires redirected stdout. Only **Enter** writes the selection. Cancel produces no records. The shell opens the output file before the program runs.

Use `--start 3` to select the third path, `--preview` to start in Preview or `--snapshot 60 16` for a plain-text cell rendering without a terminal. Use `--` before a path beginning with a dash. Put flags before paths.

[Kitty](PANES.md) can display RGB previews. Try [`--images=cells`](contact-sheet-cells.png) or [`--mono`](contact-sheet-mono.png) to compare the fallbacks. A controlling terminal uses cells. Labels, marks and hit areas work in all three modes.

## Virtualize a grid of your own

[Rust](../bindings/rust/README.md#lay-out-a-virtual-card-grid) · [Go](../bindings/go/README.md#show-a-virtual-grid-of-cards) · [Python](../bindings/python/README.md#page-through-a-grid-of-cards) · [JavaScript / TypeScript](../bindings/js/README.md#browse-a-virtual-grid-of-cards) · [C](../include/tidal.h) · [Zig](../src/tiles.zig)

Pass your data length and a rectangle in absolute terminal cells. No item records are copied. The columns and rows are the page capacity. Reserve space for labels in the minimum height. Leftover cells are distributed across the page, so neighboring cards can differ in width by one cell.

```zig
const ui = @import("tidal");
const t = @import("std").testing;

test "keep the same card selected when three columns become one" {
    const Tiles = ui.layout.Tiles;
    const count = 1_000_000;
    var options = Tiles.Options{
        .min_width = 24, .min_height = 7, .gap_x = 2, .gap_y = 1,
        .reveal = 11,
    };
    const page = Tiles.init(.{ .w = 80, .h = 17 }, count, options);
    try t.expect(page.columns == 3 and page.rows == 2);
    try t.expect(page.first == 6 and page.end == 12);
    for (page.first..page.end) |i| {
        const r = page.rect(i).?;
        try t.expect(page.hit(r.x, r.y) == i);
    }

    options.first = page.first;
    options.reveal = page.step(11, .down);
    const small = Tiles.init(.{ .w = 33, .h = 17 }, count, options);
    try t.expect(small.first == 13 and small.end == 15);
    try t.expect(small.rect(14) != null);
}
```

- Draw just `first..end`. Indexes start at zero. Rectangles and hits use the same origin as the input bounds. Subtract a nested canvas's origin before calling `view` on it.
- Keep the painted page for pointer events. A gutter or vacant cell has no target. Discard the hit map when the data set changes, even if its length stays the same.
- `step` works across pages. Left and Right stop at row edges. Vertical motion clamps to the last item in a short row. Pass `first` and the new `reveal` index on redraw. Keep the old anchor while a surface is empty. To navigate a visible group of differently sized buttons, use [directional focus](NAVIGATION.md).
- The C functions are `tidal_tiles_layout`, `tidal_tiles_rect`, `tidal_tiles_hit` and `tidal_tiles_step`. Use `TIDAL_TILE_NONE` for no reveal or no hit. C and Wasm support up to 4,294,967,295 items. [The parity test](../tests/tiles_parity.py) operates at this boundary.

## Resource limits

The example accepts up to 4,096 paths, 4,096 bytes per path and 256 KiB of input. It loads regular files only. One background worker decodes the selected image first. The cache holds up to eight previews at 1,024 × 640 pixels each. The worker can hold one additional decode. Exiting waits for any read or decode in progress. The [snapshot path](../examples/contact.zig) loads just the visible page synchronously.

The [PNG decoder](../src/png.zig) accepts static, non-interlaced 8-bit images up to 16 MiB and 16,777,216 pixels, with maximum dimensions 8,192 × 32,768 in this example. It composites transparency onto white and ignores color profiles and EXIF orientation. The status line reports source dimensions. For a full-resolution comparison, see [Inspect](INSPECT.md).
