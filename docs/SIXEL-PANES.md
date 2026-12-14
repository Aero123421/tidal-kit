# Keep images sharp in a SIXEL terminal

[日本語](SIXEL.md) · [Image panes](PANES.md) · [Inspect](INSPECT.md) · [Reproduce this capture](TERMINAL-CAPTURES.md#xterm-with-sixel)

![Inspect in xterm with the keyboard guide open. Contours around the guide and the thin white trail line stay sharp.](inspect-sixel.png)

Press **?** in Inspect. The help box is regular terminal text. Four cropped images surround it. Close the box to restore the map. Both views use the same 256-color palette, including the greens behind the box.

SIXEL is opt-in. Choose a terminal that draws at the cursor, supports private color registers per image and erases graphics when text replaces them. Check its maximum graphic size. Some terminals, multiplexers and remote sessions filter these commands. Tidal never probes for SIXEL or chooses it in `auto`. For an unknown terminal use `--images=cells`.

## Match the terminal font

From a checkout with Zig 0.14.1, start with the terminal's reported size.

```sh
zig build inspect -- --images=sixel
```

If you see large blocks, check the pixel dimensions of a single character. On Linux and macOS the native runtime divides the reported text area from `TIOCGWINSZ` by the number of columns and rows. Missing or fractional results give a cell preview. Borders can affect that measurement, even if the division happens to be exact. For the window above, 96 columns occupied **1,152** pixels inside a 1,156-pixel window. Its 24 rows occupied 576 pixels. Each cell was 12 × 24 pixels.

With **those cell dimensions** you can override the reported size.

```sh
zig build inspect -- --images=sixel:12x24
```

Use the same flag in `contact-sheet`, `palette`, `easing`, `sheet` or `timings`. Change the numbers to match your terminal. Update them after changing the font or zoom. A stale value can push graphics into neighboring controls or scroll the terminal. Changing only the number of rows or columns needs no adjustment.

## Choose the protocol in an app

Start with the [image pane draw calls](PANES.md#pick-a-host). Keep the last row for a label or a shortcut bar. Use full-screen standard input and output. An inline prompt, controlling TTY or redirected CLI result should use cells.

| Host | Use measured dimensions | Use a 12 × 24 cell |
| --- | --- | --- |
| [Zig](../src/panes.zig) | Set `.protocol = .sixel` in `ui.panes.run` | Add `.sixel_cell = .{ .w = 12, .h = 24 }` |
| [C11](../include/tidal_app.h) | Set `.images = TIDAL_IMAGES_SIXEL` on a zero-initialized `tidal_program` | Add `.sixel_cell_width = 12, .sixel_cell_height = 24` |
| [Rust](../bindings/rust/examples/pixels.rs) | Return `ImageProtocol::Sixel` from `App::image_protocol` | Return `Some((12, 24))` from `App::sixel_cell` |
| [Go](../bindings/go/cmd/pixels/main.go) | Return `tidal.ImagesSixel` from `ImageProtocol()` | Add `SixelCell() (width, height int)` returning `12, 24` |
| [Python](../bindings/python/preview.py) | Set `images="sixel"` in `App` or `run_async` | Add `sixel_cell=(12, 24)` |
| [Node.js and TypeScript](../bindings/js/README.md) | Explicit dimensions required | Pass `images: "sixel", sixelCell: { width: 12, height: 24 }` to `runApp` |

A C pull loop can call `tidal_app_prepare_sixel_frame(app, ctx, 12, 24)` in place of `tidal_app_prepare_frame` on each DRAW. The explicit size takes precedence. On Windows you must supply dimensions and check that your terminal supports SIXEL. The screenshot above was taken on Linux.

## Budget for the wire

- Use 1–256 whole pixels per cell on each axis. Keep the screen within 65,535 pixels per axis. Leave at least six pixels between a pane and the bottom of the terminal to accommodate a final SIXEL band.
- Each frame can contain eight pixel panes. A pane can occupy at most 4,096 pixels per side and 1,048,576 pixels in total. A layout outside these bounds uses cells. Monochrome output also uses cells.
- Draw the image on each frame, then paint text above it. The runtime can keep up to 16 disjoint visible rectangles per image. More complex cuts use a cell preview. The terminal receives only visible crops. Changing text inside an unchanged opaque menu normally requires no image transfer.
- Moving, removing or covering a picture can require a full repaint. SIXEL sends the changed picture again. At high frame rates or over a slow connection, reduce the pane size or use cells. Kitty can reuse stored images and update individual tiles.
- The native encoder reuses one workspace of about 775 KiB, allocated on demand. It keeps up to 256 distinct colors at whole-percent RGB precision and reduces larger palettes adaptively. Each crop gets the same palette as the complete pane. For exact color inspection use the source values such as Inspect's A and B readouts.

For a custom output loop, [`ui.sixel.Encoder`](../src/sixel.zig) writes a single crop with `write` or a sequence of positioned crops with `writeRegions`. The latter takes absolute source rectangles in pixels and zero-based destination columns and rows. The caller owns terminal setup, cursor restoration and recovery from partial writes. The managed loops handle those details.

[PTY tests](../tests/native_sixel.py) decode the output, check crop positions and every uncovered pixel, and exercise fallback and terminal restoration. They complement the real xterm capture above.
