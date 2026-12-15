# Compare two PNGs

[日本語](INSPECT.ja.md) · [Image panes](PANES.md) · [Run the example](../examples/inspect.zig) · [Controls and drawing](../examples/inspect_view.zig) · [Comparison API](../src/compare.zig)

A small visual regression can vanish in a thumbnail. Inspect compares the full images first. Switch to **Changes** to find a shifted line, zoom in, then toggle **Before** and **After** without moving the viewport.

![The changed portion of a trail stands out in yellow on the dimmed map](inspect-difference.png)

## Open a pair of screenshots

From a checkout with Zig 0.14.1, run the first command for the included map or the second for two local screenshots.

```sh
zig build inspect -Doptimize=ReleaseSafe
zig build inspect -Doptimize=ReleaseSafe -- before.png after.png
```

With the full SDK, use `sh demo.sh inspect before.png after.png` or call the binary in `dist/<target>/bin` directly. Use `--` before a filename beginning with a dash. The app reads the two files once. The sample draws [two versions of a fictional walking route](../examples/inspect_map.zig) in memory.

| Task | Keys | Pointer |
| --- | --- | --- |
| Compare sides | **W**, then **Left / Right**. Hold **Shift** for a larger step. | Drag the divider or click the picture in Wipe. |
| Highlight changes | **D** | Select Changes in the toolbar. |
| Compare one spot | **A** for Before, **B** for After. **Space** toggles. | Select either tab, then click a pixel. |
| Inspect a source coordinate | **Arrows** outside Wipe. **Shift** moves ten pixels. | Drag to pan outside Wipe. |
| Adjust the threshold in a source build | `,` and `.` change it by 1. `<` and `>` change it by 10. | |
| Find the next or previous changed block | **]** or **[** | |
| Zoom, then return to fit | **+**, **−**, **0** or **Home** | Scroll at the point of interest. Double-click to zoom to 2× or return to fit. |
| Show shortcuts | **?**, then **Esc** to dismiss | Click **? Help**, then **Esc Close**. |
| Quit | **q**, or **Esc** outside help | Click **q Quit**. |

The [bottom row](HINT_BARS.md) in the source build accepts clicks on **d Changes** or **w Wipe**, **Space A/B**, Help and Quit when visible. Press and release on the same command to run it. Drag off to cancel. The arrow, jump, zoom and threshold pairs are keyboard hints.

Try the [57-column view](inspect-narrow.png) in Kitty. Point at **Pine Hill** and scroll up one step to read its elevation (386 m). Press **0** to fit the map again. Zoom still works when its hint is hidden. **?** lists every shortcut.

Add `--hover` to inspect colors without clicking. In a local Kitty session, move slowly within a letter's width. The sample point can change several times in that one cell. On a cell terminal the sample follows the cell center. Use the arrow keys in Before, After or Changes to address individual source pixels on either kind of terminal. [Pointer setup and fallbacks](TERMINAL.md#pointer-precision) apply to dragging and wheel zoom too.

The readout shows zero-based source coordinates, the two RGB values and the largest absolute channel difference. A blank area beyond one image is marked as missing. **1x** means the whole image fits the window. Each zoom step doubles or halves the magnification. At one or more display pixels per source pixel, the preview samples exact colors. Cell previews approximate these colors using terminal glyphs.

The jump keys take you to one changed pixel per 32 × 32 block in reading order, then wrap. A moved line can cross several blocks. Use **D** to see its full shape. The mask uses yellow for changed colors, coral for a pixel only in A and turquoise for a pixel only in B.

Press **H** or **?** for [keyboard help](inspect-help.png). Letter shortcuts accept either case. On a small screen, scroll the list with **↑** and **↓**, Page Up and Page Down, or the wheel. Press **Esc** to return to the same view. The panel uses text cells over the map. [Image panes](PANES.md#text-over-an-image) keep the visible parts sharp on compatible terminals.

### Choose a threshold at a fixed point

In a source build, open the map at the boundary between two results.

```sh
zig build inspect -Doptimize=ReleaseSafe -- --threshold 121
```

At **640, 161**, the largest channel difference is **122**. Press `.` once. The changed count falls from **5,362** to **4,989**. The two colors at the cursor stay the same. A pixel counts only when its difference is *greater than* the threshold, or when only one image has a pixel there. Press `,` to reverse the change. The cursor, zoom, divider and mode stay put. Use `[` or `]` to jump when you are ready.

The title shows the current threshold, abbreviated **T** in a narrow pane. Open **?** for the exact `--check --threshold N` options to use in CI. When the inputs have the same name, such as `before/home.png` and `after/home.png`, the title uses the nearest differing parent names. If the two labels cannot be distinguished in the available space, open the guide to read both in full.

## Use the result in CI

Build the applications once with `zig build apps -Doptimize=ReleaseSafe`. Call the executable directly when its exit status matters.

```sh
zig-out/bin/inspect --check --threshold 2 before.png after.png
```

`--check` prints one JSON object. Status **0** means no differences exceeded the threshold. **1** means at least one change. **2** means an input, usage or output error. Without a TTY the default action also prints JSON and returns **0** for a successful comparison, including a difference. No terminal controls or filenames appear in JSON.

If a file cannot be read or decoded, stderr identifies **A (before)** or **B (after)**. With two invalid inputs, A is reported first. No partial JSON or PNG is written for these errors.

For example, changing only the blue byte of a single black pixel to 3 produces this result at threshold 2.

```json
{"before":{"width":1,"height":1},"after":{"width":1,"height":1},"threshold":2,"pixels":1,"changed":1,"unpaired":0,"max_delta":3,"bounds":{"x":0,"y":0,"w":1,"h":1}}
```

- Align the top-left corners. Count each coordinate present in either image once. Ignore the empty corner if one image is wider and the other taller.
- Compare the three channel bytes independently. A difference strictly greater than the threshold in **any** channel counts once. The default threshold is 0. The largest accepted threshold is 255.
- A pixel in only one image counts as a change at every threshold. `unpaired` counts these pixels. `max_delta` covers common coordinates only, including changes within the threshold.
- `bounds` is the smallest rectangle containing all changes. Right and bottom are exclusive. With no changes it is `null`.

Save a full-resolution difference mask as a CI artifact or capture the cell interface as SVG or text. PNG output requires redirection. Use a binary-safe shell, such as Bash or PowerShell 7.4+.

```sh
zig-out/bin/inspect --diff-png --threshold 2 before.png after.png > difference.png
zig-out/bin/inspect --mode difference --svg --width 80 --height 22 before.png after.png > review.svg
zig-out/bin/inspect --snapshot --mono --width 60 --height 14 before.png after.png
```

## Embed the comparison

```zig
const std = @import("std");
const ui = @import("tidal");

test "tolerate a two-level blue difference" {
    const pair = ui.compare.Pair{
        .before = try ui.image.Image.init(1, 1, &.{ 0, 0, 0 }),
        .after = try ui.image.Image.init(1, 1, &.{ 0, 0, 3 }),
    };
    const stats = pair.measure(2);
    try std.testing.expectEqual(1, stats.changed);
    try std.testing.expectEqual(3, stats.max_delta);
    // A slider or keyboard shortcut can reuse the same scan.
    var thresholds = try ui.compare.Thresholds.init(std.testing.allocator, pair);
    defer thresholds.deinit();
    const first = thresholds.index(2);
    const second = thresholds.index(3);
    try std.testing.expectEqualDeep(stats, first.stats);
    try std.testing.expect(second.stats.bounds == null);
    try std.testing.expect(second.next(null, false) == null);
}
```

`Pair.measure` borrows the RGB bytes and allocates nothing. If the threshold is fixed, `ui.compare.Index.init(pair, threshold)` builds an index with 8 KiB of change flags. For interactive adjustments, `ui.compare.Thresholds` makes a single pass over the inputs. It allocates 3 KiB plus two bytes per 32 × 32 block in the bounding image, up to 131 KiB. Each `index` call visits the blocks without allocating or reading source pixels. Keep both RGB buffers unchanged while using the cache or a returned index. An index may outlive the cache.

Pass a `ui.image.Viewport` and a separate RGB surface to `ui.compare.paint`. A reduced difference view projects isolated changes back onto the preview so that a single changed pixel still has a mark. Color reduction and the final terminal output can make that mark subtle. The JSON and original-size mask remain authoritative.

## Limits

Use static, non-interlaced 8-bit PNGs in gray, gray-alpha, indexed, RGB or RGBA. Each file may be up to 16 MiB, each dimension up to 8,192 and the total up to 8,388,608 decoded pixels per input. Alpha is flattened onto white. The comparison uses stored channel values without applying embedded color profiles, gamma or EXIF rotation. Changes to invisible RGB values may disappear after alpha compositing. Use a dedicated color-managed tool when those details matter.

The mask encoder streams rows with uncompressed DEFLATE blocks. Its maximum dimensions are the largest width and height of the two inputs. Large masks may exceed the input limits above. See [tests](../tests/inspect_cli.py) for independent CRC, decoding, threshold and terminal checks.
