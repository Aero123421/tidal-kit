# Will the translated label fit?

[日本語](LABELS.ja.md) · [Python source](../bindings/python/proof.py) · [Image panes](PANES.md) · [Font metrics](../src/typeface.zig)

A railway display has room for 760 pixels. “新大阪 Shin-Osaka” needs 838 at this size. The blue line crosses the **k**. The red strip shows the 78 pixels that would be cut off.

![Tidal in Kitty showing the cut inside Shin-Osaka, with three of five labels fitting the display](labels.png)

## Try the proof

Use Python 3.9+ in a full SDK or build from source with Zig 0.14.1 using the first line. The other commands run independently. Choose an unused path for the PNG. Shell redirection opens it even if the label fails.

```sh
zig build native pixels -Doptimize=ReleaseSafe
python3 bindings/python/proof.py
python3 bindings/python/proof.py --images=cells --width 250 'Lyon' 'Zürich Flughafen'
python3 bindings/python/proof.py --check --size 36 --width 256 'Lyon' 'Zürich HB'
python3 bindings/python/proof.py --png --size 36 --width 256 'Zürich HB' > zurich.png
```

- **↑ ↓** or the mouse wheel select a label. **Home**, **End** and **Page Up/Down** work in long lists. Click a table row to select it.
- **← →** adjust the limit one pixel at a time. Hold **Shift** to step by ten. Press and drag across the ruler to set a width. The scale stays fixed during the drag.
- **f** sets the limit to the widest label, capped at 2,048 px. **b** changes the weight of the bundled face. **e** selects a label for editing. Type or paste, then press **Enter** to keep the edit or **Esc** to discard it. The source file stays untouched.
- Outside the editor, **Enter** closes the UI and writes the complete report to stdout. **q** or **Esc** exits silently. With redirected output, the UI needs a controlling terminal.

The graphic magnifies a raster drawn at the requested size. The table always reports source pixels. A long label can continue beyond the zoomed preview. Compare [after fitting all five](labels-narrow.png), the [cell ruler](labels-cells.png) and [xterm with SIXEL](labels-sixel.png). Use `--images=sixel:12x24` only with a [matching terminal](SIXEL-PANES.md) and that exact cell size. `--snapshot 60 16` writes plain text without opening a terminal.

## Add the characters your app needs

The built-in Inter outlines cover 222 shapes per weight. To reproduce the screenshot, install Pillow with FreeType and fontTools in your generation environment. Point `--font` at a local copy of Noto Sans CJK Regular. The font and generated atlas are not included. Check the font's license before distributing masks.

```sh
printf '%s\n' '新大阪 Shin-Osaka' '東京 Tokyo' '京都 Kyoto' '新横浜 Shin-Yokohama' '品川 Shinagawa' > stations.txt
python3 src/fonts/coverage.py --strict --font /usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc \
    --size 96 --file stations.txt --out stations.tka
python3 bindings/python/proof.py --atlas stations.tka --file stations.txt --size 96 --width 760
```

The generator reads up to 4 MiB of UTF-8 and skips characters below U+00A0. `--strict` checks that the selected face maps each requested scalar to a glyph. It cannot judge its appearance. Only this option requires fontTools. Use `--index` for another face in a collection. Repeat `--size` to include several sizes. The generator refuses to overwrite an existing file.

A `.tka` file stores coverage masks. Bundled outlines take precedence. Both weights share a mask, matched at its exact integer size. Runtime loading needs no font engine or Python package. For example, the screenshot uses ten glyphs and 84,960 bytes of masks. Try the same file at size 48 to see the missing count. For contextual shaping or bidirectional layout, shape the run in your host and supply positioned masks. Ordinary terminal labels use the terminal's own font.

## Make it a build check

`--check` emits a single JSON object. Use `--file` with up to 128 nonblank lines of at most 256 UTF-8 bytes each. Spaces and duplicate labels are preserved. Labels must be single lines without control characters.

| Result | Meaning |
| --- | --- |
| Exit 0 | Every label fits and all its glyphs are available. |
| Exit 1 with JSON | At least one label exceeds the limit or used a replacement glyph. Inspect `labels[].overflow` and `labels[].missing` separately. |
| No JSON and a diagnostic on stderr | The command or input failed. Check the exit status before consuming stdout. |

`--png` takes a single fitting label. It writes an opaque RGB PNG with the requested width and the measured height. A rejected label produces no bytes. For example, at size 36, “Lyon” needs 80 × 39 px. Its **y** descends below the 36 px em.

## Measure and export in Zig

`advance` includes trailing spaces. The ink bounds enclose the outline control points and mask rectangles. Include both and round outward. A negative left bearing needs room before the initial pen position. The baseline is measured from the top of the em. Leave a pixel of extra margin when drawing masks at fractional origins.

Save this as `labels.zig` at the repository root. It checks the geometry before drawing and verifies the PNG by decoding it back to the original RGB bytes.

```zig
const std = @import("std");
const ui = @import("tidal");

test "a label fits, including the descender and the trailing space" {
    const w = 192;
    const h = 48;
    var rgb: [w * h * 3]u8 = undefined;
    const surface = try ui.raster.Surface.init(w, h, &rgb);
    const canvas = surface.canvas();
    canvas.clear(0xfaf8f1);

    const style = ui.typeface.Style{ .size = 36, .color = 0x152741 };
    const text = "Nagoya ";
    const m = ui.typeface.metrics(text, style);
    const x = -@floor(@min(0, m.left));
    const y = -@floor(@min(0, m.top));
    try std.testing.expect(m.missing == 0);
    try std.testing.expect(x + @ceil(@max(m.right, m.advance)) <= w);
    try std.testing.expect(y + @ceil(@max(m.bottom, style.size)) <= h);
    _ = ui.typeface.text(canvas, x, y, text, style);

    var storage: [try ui.png.encodedSize(w, h)]u8 = undefined;
    const bytes = try ui.png.encodeBuffer(&storage, surface.image());
    var decoded = try ui.png.decodeExact(std.testing.allocator, bytes, 0xffffff);
    defer decoded.deinit(std.testing.allocator);
    try std.testing.expectEqualSlices(u8, &rgb, decoded.rgb);
}
```

```sh
zig test -j1 --dep tidal -Mroot=labels.zig -Mtidal=src/root.zig
```

`encodedSize` is an upper bound for compressed output. Keep input and output buffers separate and write only the returned slice. For row-by-row writing with bounded storage, use [the streaming encoder](../src/png_encode.zig). Large exports can exceed the thumbnail reader's 16 MiB input limit.

## Use the same masks and pixels from a host

| Host | Install an atlas | Measure on the surface | Save the whole surface |
| --- | --- | --- | --- |
| [Zig](../src/packed_atlas.zig) | `ui.typeface.PackedAtlas.init` and `atlas.fallback()` | `ui.typeface.metrics` | `ui.png.encodeBuffer` |
| [C](../include/tidal_pixels.h) | `tidal_pixels_set_atlas` | `tidal_pixels_metrics` | `tidal_pixels_encode_png` and `tidal_pixels_output` |
| [Rust](../bindings/rust/README.md) | `set_atlas` | `metrics` | `encode_png` |
| [Go](../bindings/go/README.md) | `SetAtlas` | `Metrics` | `EncodePNG` |
| [Python](../bindings/python/README.md) | `set_atlas` | `metrics` | `encode_png` |
| [JS and TS](../bindings/js/README.md) | `setAtlas` | `metrics` | `encodePNG` |

Zig borrows the atlas bytes. Keep them and the atlas alive for the last draw. The other hosts install a copy on one surface. Resizing keeps it, and a failed replacement preserves the old one. C and Rust borrow PNG output. Copy it before reusing the surface. Go, Python, JS and TS return independent bytes. Export includes pixels outside a drawing clip.

[The cross-language test](../tests/image_parity.py) compares measurements, masks, pixels and PNG bytes. [The CLI test](../tests/label_proof.py) also exercises clipped edits, resizing, redirected JSON and terminal restoration.
