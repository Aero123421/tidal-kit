# Save a frame for review

[日本語](SNAPSHOTS.ja.md) · [Test screens](TEST-SCREEN.md) · [How image panes work](PANES.md)

A resize bug is easier to reproduce when the report includes the exact grid size, input and screen. These two images show the same overnight interval in [Quiet Hours](QUIET-HOURS.md). At 18 columns the dial disappears. The next-day marker and the duration still fit.

![At 96 columns the dial sits beside the start and end times. The interval runs from 22:30 to 07:15.](quiet-hours.svg)

![At 18 columns both times and the duration of 8 hours 45 minutes fit in five rows.](quiet-hours-compact.svg)

Generate both from a checkout with Node.js 20+. These commands draw into memory and work with redirected input. Only the last prints the text grid to your console.

```sh
node examples/quiet-hours.mjs --svg 96 24 > wide.svg
node examples/quiet-hours.mjs --svg 18 5 > compact.svg
node examples/quiet-hours.mjs --snapshot 18 5
```

The [test](../tests/quiet-hours.test.mjs) compares the SVG bytes against both published files. For a changing screen, use a [test clock](TEST-SCREEN.md), replay the same input and export after the same draw. For most behavior tests, assert the selected value, text or bounds directly. Save SVG when layout or paint is the question.

## Capture your own view

Draw into your usual grid. Export after the last label or menu. These calls turn standalone Braille characters into circles for charts. Keep the default text glyphs for actual Braille writing. Follow the language links for complete test clients, including how to construct the surface.

| Language | Export with vector dots |
| --- | --- |
| [Zig 0.14.1](../tests/svg_parity/main.zig) | `try t.snapshot.writeSvgWithOptions(&ui.grid, out, .{ .mode = ui.mode, .vector_dots = true });` |
| [Rust](../tests/svg_parity/main.rs) | `let svg = ui.snapshot_svg(SvgOptions { vector_dots: true })?;` |
| [Go](../tests/svg_parity/main.go) | `svg, err := ui.SnapshotSVG(t.SVGOptions{VectorDots: true})` |
| [C11](../tests/svg_parity/main.c) | `uint32_t size = tidal_snapshot_svg(ui, 1, NULL, 0);` |
| [Python](../tests/svg_parity.py) | `svg = ui.snapshot_svg(vector_dots=True)` |
| [JavaScript / TypeScript](../tests/svg_parity/main.mts) | `const svg = ui.snapshotSvg({ vectorDots: true });` |

In C, check for `TIDAL_RENDER_ERROR`, allocate `size` bytes, then call `tidal_snapshot_svg(ui, 1, data, size)` with the same grid. Check that the returned length still matches. A short buffer stays untouched. Write exactly `size` bytes in binary mode. There is no trailing NUL.

In Zig, `out` is a writer. Buffer it for file output. A test screen also offers `try screen.writeSvg(out)` with text dots and the current color mode. The [Zig 0.17.1 adapter](../bindings/zig17/README.md) has a caller-owned buffer API.

## What the file records

- Each cell occupies **10 × 20 SVG units**. The viewer supplies the fonts. Wide clusters have separate viewports so their fallback font cannot shift the rest of a row. Borders, meters and half-block images use geometry. Indexed output uses the standard xterm palette. Monochrome starts with white on black.
- The native and Wasm bindings preview graphics queued in `draw` as cells, including labels on top. Capturing either plain text or SVG leaves the next ANSI update and pending graphics intact. After the presenter transfers an image, only its cell underlay remains in the grid. The Zig streaming encoder reads the supplied grid directly. Use [PNG](RASTER.md) for the RGB source and a [terminal capture](TERMINAL-CAPTURES.md) to check how a specific terminal displays it.
- **Capture on demand.** The binding measures the output before copying and rejects an SVG over 64 MiB. Pending images can require a temporary grid. For large exports, Zig can stream the SVG directly. The encoder escapes XML text. Visible content still travels with the file, so use sample data or redact it before drawing.
- For an older ABI 1 library or custom Wasm build, check that `tidal_snapshot_svg` exists. JavaScript exposes `ui.supportsSnapshotSvg`. The [cross-language test](../tests/svg_parity.py) uses matching SDKs and checks four SVG files, their XML contents and the next two ANSI updates.
