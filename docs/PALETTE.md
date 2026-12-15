# Design a theme for RGB and 256-color terminals

[日本語](PALETTE.ja.md) · [Editor](../examples/palette.zig) · [Draw the preview](../examples/palette_paint.zig) · [Try the color API](../tests/color_parity.py) · [Contrast rules](ACCESSIBILITY.md)

![Palette in Kitty. The accent is #FF9364. Its contrast drops from 6.21 in RGB to 5.58 in 256 colors.](palette.png)

An SSH session can make a readable local theme hard to read. Here the accent survives the switch to 256 colors, but the muted text drops to 4.92∶1. Press **h** to raise the minimum to 7∶1. The original three swatches stay in place. The preview shows which colors the app will actually use.

## Start with your own colors

```sh
zig build apps -Doptimize=ReleaseSafe
zig-out/bin/palette
zig-out/bin/palette --bg f0f1ef --fg 18231f --accent 09634a --format rust --print
zig-out/bin/palette --bg 000 --accent 444 --high --format css --print
```

The third command produces a Rust value expression. Add `let theme = ` before it and a semicolon after it. For CSS, the last command defines six custom properties under `:root`. Colors accept three or six hexadecimal digits. Quote a leading `#` in a shell.

| Action | Keyboard | Pointer |
| --- | --- | --- |
| Choose background, text or accent | `1`, `2`, `3` or Tab and Shift+Tab | Click one of the three swatches |
| Set hue and chroma | Left / Right for one degree, Down / Up for one percent of the radius. Hold Shift for ten steps. | Click or drag on the wheel |
| Adjust lightness | `-` or `+` by 1%, Page Down or Page Up by 10% | Drag the vertical rail or scroll over it or the wheel |
| Type a color | `x` or paste, then Enter to apply | Click the current hex value in the heading |
| Change the preview | `v` cycles through available output modes | Click the mode above the preview |
| Change the contrast target | `h` toggles 4.5∶1 and 7∶1 | Click the ratio above the preview |
| Recover an infeasible theme | `g` tries nearby lighter and darker backgrounds | Click **Adjust base** |
| Undo, redo or reset | `u`, `U`, `r` | Click the corresponding visible hint |
| Choose an export | `f` cycles formats | Click the format in the heading |
| Finish | Enter exports, `q` leaves without output | Press and release on the same action |

Press **?** to review the controls. Esc cancels a drag, dismisses a dialog or exits the editor. A completed drag counts as one edit. Losing focus or resizing the captured area restores the starting color. Below 40 columns or 11 rows the editor waits for more space before exporting.

<p>
  <img src="palette-narrow.png" width="48%" alt="After pressing h and resizing to 57 columns the input remains #FF9364 while the preview accent changes to #FFBB9D">
  <img src="palette-indexed.png" width="48%" alt="The light theme in 57 columns shows xterm indices for text, muted text and the accent">
</p>

## Export for a real application

With redirected stdin or stdout, `palette` writes a single result without entering the terminal. `--print` forces this behavior. Use `--tty` to open the controlling terminal when capturing an interactive choice. This POSIX shell example leaves an existing file untouched on cancellation or failure.

```sh
value=$(zig-out/bin/palette --tty --format css) &&
  [ -n "$value" ] && printf '%s\n' "$value" > theme.css
```

The default `--format json` uses `#rrggbb` strings for `bg`, `fg`, `muted`, `edge`, `accent` and `selected`. Source formats export one expression. Import `ui` for Zig, include `tidal.h` for C, use the `tidal_kit` crate in Rust, import the Go package as `tidal` and import `Theme` in Python. JavaScript and TypeScript use `surface` as the name for the selected background. See [the seven client programs](../tests/palette_clients.py) for the surrounding code.

The background stays fixed until you edit it or explicitly request a repair. The other two inputs are preferences. The contrast table shows the **lower** ratio for each text color on the base and selected backgrounds. Each bar uses the lower of the RGB and indexed readings, on a scale ending at 21. High contrast also requires 3∶1 between the edge and the base, and between the edge and the progress fill. If no solution is found, interactive export is disabled. Batch mode exits with status 1 and a diagnostic on stderr. Invalid flags or hex values return 2.

The indexed calculation uses the [renderer's xterm palette](../src/renderer.zig). Custom terminal palettes, font rendering and user settings can change the result. Monochrome uses shapes and emphasis. The ratios still describe the exported colors.

<p>
  <img src="palette-cells.png" width="49%" alt="A light theme with a green accent, using only block characters">
  <img src="palette-mono.png" width="49%" alt="The monochrome wheel uses Braille and a reversed plus for the current color">
</p>

Use `--images=cells` to try the block renderer, `--mono` for monochrome, `--snapshot` for plain text or `--svg --width 96 --height 24` for a portable cell frame. [How to reproduce these captures](TERMINAL-CAPTURES.md).

## Reuse the controls

```zig
const ui = @import("tidal");
const t = @import("std").testing;

test "commit a hue adjustment and check both terminal palettes" {
    const Oklch = ui.color.Oklch;
    const original: ui.Color = 0xff9364;
    var color = Oklch.fromRgb(original);
    color.h += 30;
    const warm = color.toRgb();

    var history = ui.History(ui.Color, 16){};
    try t.expect(history.commit(original, warm));
    try t.expectEqual(original, history.undo(warm).?);
    const chosen = history.redo(original).?;
    const theme = try ui.widgets.Theme.fromColors(0x171a20, 0xf5f1e7, chosen, .high);
    for ([_]ui.renderer.Mode{ .rgb, .indexed }) |mode| {
        for ([_]ui.Color{ theme.bg, theme.selected }) |paper| {
            try t.expect(ui.color.contrastRatio(theme.accent, paper, mode).? >= 7);
        }
    }
}
```

[History](../src/history.zig) stores up to 16 prior or future values here, with no heap allocation. Keep the current value in your model. Commit once on release, after comparing the start and end. Use a value type with no owned resources. A slice copies its pointer and length, so its backing data must remain live and unchanged.

The [wheel](../examples/palette_wheel.zig) uses `image.PaneMap` to transform both directions between terminal input and the raster. An immutable [cell layer](LAYERS.md) or a cached RGB surface holds the wheel at the current lightness. The [vertical slider](SLIDER.md) supplies the same thumb position for paint and pointer input. A [field](FORM-ROWS.md) handles paste and selection.

| Binding | From `0xRRGGBB` | Back to RGB | Xterm index and color |
| --- | --- | --- | --- |
| Zig | `ui.color.Oklch.fromRgb(rgb)` | `value.toRgb()` | `ui.renderer.indexedColor(rgb)` |
| C | `tidal_oklch_from_rgb(rgb, lch)` | `tidal_oklch_to_rgb(l, c, h)` | `tidal_indexed_color(rgb, pair)` |
| Rust | `Oklch::from_rgb(rgb)?` | `value.to_rgb()` | `indexed_color(rgb)?` |
| Go | `tidal.OKLCHFromRGB(rgb)` | `value.RGB()` | `tidal.IndexedColor(rgb)` |
| Python | `Oklch.from_rgb(rgb)` | `value.to_rgb()` | `indexed_color(rgb)` |
| JS / TS | `ui.oklchFromRGB(rgb)` | `ui.oklchToRGB(value)` | `ui.indexedColor(rgb)` |

In C, provide `double lch[3]` and `uint32_t pair[2]`. Check the return value before reading either array. OKLCH uses lightness from 0 to 1, nonnegative chroma and hue in degrees. `Oklch.maxChroma(l, h)` returns the first boundary from neutral. A small region near pure blue leaves and re-enters the sRGB gamut. Use `inGamut()` to test an arbitrary color and `toRgb()` to map it back with hue preserved. The [boundary tests](../src/color.zig) cover this case.
