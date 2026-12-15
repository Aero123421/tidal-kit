# Reproduce the terminal screenshots

The PNGs below are **window captures of running programs**. Each program draws its own contents. The small windows show what a user sees after resizing. No borders, titles, shading or labels were added to the images.

## Run the programs

From a checkout, run the manual and Quiet hours with Node.js 20+. For [Label proof](LABELS.md), use Python 3.9+ and the five-station atlas command in that guide. Build the native libraries and examples with Zig 0.14.1. For RGB, run the programs in a local Kitty terminal with normal stdin and stdout. Use the default font size in your own terminal if you just want to try the interface.

```sh
node tools/help.mjs python pick_many
node examples/quiet-hours.mjs
zig build apps -Doptimize=ReleaseSafe
zig-out/bin/inspect
zig-out/bin/projects
zig-out/bin/sheet
zig-out/bin/logs
zig-out/bin/palette
zig-out/bin/easing
zig-out/bin/timings
zig-out/bin/plot
zig-out/bin/contact-sheet docs/inspect.png docs/easing.png docs/palette.png \
  docs/timings.png docs/sheet.png docs/logs.png docs/inspect-help.png \
  docs/inspect-difference.png
```

| Program and options | What to do at 96 × 24 | What to check at 57 × 16 |
| --- | --- | --- |
| [SDK manual](MANUAL.md) | Check the [results and Python excerpt](manual.png). Press **n** to see the next match. | The [article fills the pane](manual-narrow.png). The selected match stays visible. Restore the width, then press **q**. |
| [Quiet hours](QUIET-HOURS.md) | Compare [Kitty](quiet-hours.png), [`--images=cells`](quiet-hours-cells.png) and [`--images=sixel:12x24` in xterm](quiet-hours-sixel.png). Press **Tab**, then **Down**. | The [compact clock](quiet-hours-narrow.png) shows 06:15 the next day. Restore the width and check both times. |
| [Label proof](LABELS.md) | The 760 px boundary clips 78 px of the first label in [Kitty](labels.png), [cells](labels-cells.png) and [xterm](labels-sixel.png). Press **f**. | All five labels [fit at 1,016 px](labels-narrow.png) and the selected row stays visible. |
| [Plot](PLOT.md) | Compare [Kitty](plot.png), [`--images=cells`](plot-cells.png) and [`--images=sixel:12x24` in xterm](plot-sixel.png). Press **+** at 502 nm. | The [narrow window](plot-narrow.png) keeps the 502 nm reading and all three series. Returning to 96 × 24 restores the zoomed image exactly. |
| [Inspect](INSPECT.md) | [Wipe centered](inspect.png) at 50%. Press **d** for [Changes](inspect-difference.png), then **w**. | [The map fits](inspect-narrow.png), with the same point on the divider. |
| Inspect with help | Press **h** at the initial position for [the keyboard panel](inspect-help.png). | Leave the panel open and resize back. Check that the map outside the panel matches the original. |
| `inspect --images=cells` | [Portable map](inspect-cells.png) with terminal lettering | Zoom, then use **0** to fit. |
| [Easing](MOTION.md) | Compare the [curve](easing.png) with [`--images=cells`](easing-cells.png). Press **b**, then **Left**. | [Point B](easing-narrow.png) moves to 0.660. Press **Enter** to print the CSS value on exit. |
| [Timings](TRACE.md) | In the [recorded session](timings.png), press **2** to jump to frame 129, then **+** three times. | The [55-frame window](timings-narrow.png) still shows the selected peak at 75.16 ms. |
| [Contact sheet](TILES.md) | Run the eight-file command above. Press **Right**, **Space**, **Right**. Check the [six previews](contact-sheet.png). | [Palette](contact-sheet-narrow.png) moves to the lower left. Easing keeps its plus sign. |
| Contact sheet with `--images=cells` or `--mono` | Use the same keys. Compare the [cell previews](contact-sheet-cells.png) with RGB. | In [monochrome](contact-sheet-mono.png), the marker and selected filename remain legible. |
| [Sheet](SHEET.md) | The [initial selection](sheet.png) is Reykjavík in April. Move Right to May. | [Month and hours](sheet-narrow.png) move to the top line. The frozen city and May stay in view. |
| [Palette](PALETTE.md) | Open [the editor](palette.png) and press **h** to raise the minimum to 7∶1. | The [accent in the preview](palette-narrow.png) changes to `#FFBB9D`. The input remains `#FF9364`. |
| `palette --images=cells --bg f0f1ef --fg 18231f --accent 09634a --format rust` | Start with [a green accent](palette-cells.png), then press **v**. | Check [the xterm index](palette-indexed.png) for the accent, 23. |
| `palette --mono --format python` | [Braille wheel](palette-mono.png) with a reversed cursor. Press **x**. | The three controls for input, cancel and apply remain available. |
| `sheet --images=cells` | Compare the [cell chart](sheet-cells.png) with the pixel view. Press **g**, type `E3:F4`, then **Enter** for [statistics over four values](sheet-range.png). | The range and active cell survive. |
| `sheet --mono` | Press Right. At 56 × 16, use **g** and enter `E3:F4` for [selection without color](sheet-mono.png). | The cursor and selection remain distinct. |
| Sheet with [stops.csv](SHEET.md#find-a-note-without-losing-a-selection) | Run `zig-out/bin/sheet --range B1:C4 stops.csv` at 96 × 14. Type `/entrance` and press **Enter**. At 56 × 10, [D5 and source record 6](sheet-find.png) identify the same note. | Resize to [36 × 8](sheet-find-narrow.png), then 24 × 6. Open [result controls](sheet-find-help.png) with **?**, press **Esc** and read the [full note](sheet-find-detail.png) with **Space**. Press **Esc**, resize back to 96 × 14, then press **Esc** to recover `B1:C4`. |
| [Projects](STARTERS.md) | Start at 80 × 18 with the [review list, details and chart](projects.png). Keep **Release notes** selected. | At 56 × 16 the details move below the list. At [36 × 8](projects-compact.png), check the reviewer, 85% progress and next task. |
| [Files](FILES.md) | Run `files src` at 116 × 24. Move down past `design.zig`, then back up to put it [near the middle](files.png). Repeat with [`--theme paper --density spacious`](files-paper.png) before `src`. | At 56 × 12, press Tab to switch between the [same entry](files-list.png) and its [source](files-preview.png). |
| [Frozen layout](LAYOUT-INSPECTION.md) | Run `files --inspect-layout 38 14 reports`. Press Esc, move down to `interactive-target25-2.0.0.json` and press F12. Resize to 96 × 19 for the [captured frame and its measurements](layout-viewer.png). | At 36 × 8, press Tab and End for the style and both contrast estimates. At 24 × 6, press Up once to see both ratios together. |
| [Logs](LOGS.md) | Press Ctrl+F, type `S19` and press Enter. The [second of six matches](logs.png) is the error on line 20. | [The log fills the width](logs-narrow.png) at 56 × 16. Press Tab to see the files. Returning keeps the selection. |
| [Go chart](PANES.md) | Run [the Go example](../bindings/go/cmd/pixels/main.go) with pixel support. Press Right to select 10:00. | [The point stays round](go-chart.png) as the scale changes. |

The sample inputs are deterministic. [Inspect](../examples/inspect_map.zig) uses two generated maps, [Sheet](../examples/sheet_sun.zig) uses a solar model and [Logs](../examples/log_source.zig) reads its own fixtures when given no files. [Timings](../examples/timings.zig) reads a [bundled recording](../examples/session.ms). All four examples run offline.

At 96 × 24, the help panel covered 40 × 19 cells starting at column 28, row 2 (zero-based). The last row changed to **Esc Close** and **q Quit**. In Kitty, every pixel outside those two regions matched the initial frame. The initial view and the help screen each matched pixel for pixel after resizing to 57 × 16 and back. Clicking **d Changes** in the last row produced the same image as pressing **d**.

## Check resize and exit

For these captures, Kitty 0.41.1 ran under X11 with Xvfb and Mesa software rendering on Linux x86-64. The terminal used DejaVu Sans Mono at 13 points with 10 × 21 pixel cells. A different DPI or font changes window sizes and text. CJK glyphs depend on font fallback. To match the terminal settings, run from a local desktop session.

```sh
kitty -c NONE -o remember_window_size=no \
  -o initial_window_width=96c -o initial_window_height=24c \
  -o 'font_family=DejaVu Sans Mono' -o font_size=13 \
  -o shell_integration=disabled -o enable_audio_bell=no \
  -o 'background=#10151f' -o 'foreground=#e4ebff'
```

1. Capture the application after a key changes the view. Wait for any search or image update to finish.
2. Resize to 57 × 16, then back to 96 × 24. Capture again without touching the keyboard. Compare against the **changed** view from step 1.
3. Exit with **q**. In Palette, press Esc to close the hex editor first. In the Go chart use Esc. In Logs press Esc twice after the search. Compare `stty -g` before launch and after exit. Type a line into the shell to check input.

The captures used ImageMagick's `import -window`. In the recorded runs, `compare -metric AE changed.png restored.png null:` reported zero differing pixels after resizing back. Terminal flags matched and the shell accepted a line. This check covers one X11 configuration. Compare [cell snapshots](TEST-SCREEN.md) for repeatable layout assertions across machines. A snapshot omits terminal font rendering and resolves pending image panes to cells.

## xterm with SIXEL

[Inspect with keyboard help](inspect-sixel.png) ran on Linux with Xvfb and xterm 398 built with SIXEL support. Its text area was 1,152 × 576 pixels at 96 columns and 24 rows. The default two-pixel borders brought the reported window size to 1,156 × 580. For that font and DPI the following command supplies the measured cell dimensions. Adjust the numbers for your font.

```sh
xterm -ti vt340 -xrm '*maxGraphicSize: 2000x1280' -u8 \
  -fa 'DejaVu Sans Mono' -fs 14 -bg '#10151f' -fg '#e4ebff' \
  -geometry 96x24 -e zig-out/bin/inspect --images=sixel:12x24
```

Press **?** or **h** for the guide. Every pixel outside the 480 × 456 pixel panel and the last text row matched the initial frame. Shrinking to 57 × 16 and restoring the original size with the guide open reproduced the entire window exactly. Exiting restored the original terminal flags. A separate run of [Contact sheet](TILES.md) compared `-b 0` with measured cell dimensions against the bordered window with explicit dimensions. Excluding the borders, the initial view, selection change, narrow view and restored view all matched. See [SIXEL image panes](SIXEL-PANES.md) for requirements and fallback behavior.
