# Fit a label or keep a search hit visible

[日本語](READABLE-LABELS.ja.md) · [Wrap controls](FLOW.md) · [Sheet search](../examples/sheet_find_paint.zig) · [Measure pixels](LABELS.md)

With five terminal cells, a label showing the start of `aa東京bb` can read **aa東…**. A search result for `東京` should show **…東京** instead. Use **fit** for the first case, **excerpt** for the second. Keep the full text in your model so a wider view can reveal it again.

## Try different widths

Run this example with the [Python binding](../bindings/python/README.md) and a matching native library. From a built checkout, save it as `labels.py` and run `PYTHONPATH=bindings/python python3 labels.py`.

```python
from tidal import Tidal, excerpt, find

with Tidal(6, 1) as ui:
    label = ui.fit_text("A海B", 3, ellipsis=True)
    assert (label.prefix, label.cells, label.clipped) == ("A", 1, True)
    text = "aa東京bb"
    hit = find(text, "東京")
    assert hit == (2, 8)
    for width in (6, 5, 4, 3, 2, 1, 0):
        part = excerpt(text, hit, width)
        print(width, repr(part.text), part.highlight_start, part.highlight_end)
    row = ui.draw_excerpt(0, 0, text, hit)
    assert ui.snapshot() == "…東京…"
    assert (row.highlight_start, row.highlight_end) == (1, 5)
```

The match occupies UTF-8 bytes `[2, 8)` of the source. The highlight uses cells counted from the start of the painted row. The first number is included and the last is excluded.

| Cell limit | Display | Highlight cells | `full_hit` |
| ---: | --- | --- | --- |
| 6 | `…東京…` | `[1, 5)` | `true` |
| 5 | `…東京` | `[1, 5)` | `true` |
| 4 | `東京` | `[0, 4)` | `true` |
| 3 | `東…` | `[0, 2)` | `false` |
| 2 | `東` | `[0, 2)` | `false` |
| 1 | `…` | `[0, 1)` | `false` |
| 0 | `""` | `[0, 0)` | `false` |

## Fit the beginning of a label

Pass a single line and a nonnegative cell limit. The longest fitting prefix must end on **both an editing grapheme and a display glyph boundary**. This keeps a base with its marks, a flag pair or a joined emoji together, even when a cluster occupies several renderer glyphs.

- Set the ellipsis option to reserve one cell **only on overflow**. An exact fit keeps every character. The returned prefix and `cells` exclude the marker. Paint `…` at column `cells` only if you reserved it, text was clipped and the limit is positive. A wide next glyph can leave spare cells, as in `A海B` at width 3.
- At zero width, both counts are zero. The empty string fits. Zig and C return `bytes` and `cells`. Compare `bytes` with the source byte length to detect clipping. Rust, Python and JS/TS give `prefix`, `cells` and `clipped`. Go uses `Prefix`, `Cells` and `Clipped`. Python preserves `str` or `bytes`.
- Zig takes a `usize` limit and a byte slice. C and its bindings accept up to 1 MiB of source and a limit from 0 through 2³²−1. In raw byte inputs each malformed byte stands alone. JS/TS require a string without lone surrogates. Use an excerpt for a one-row preview of multiline text.

## Keep the hit on screen

Pass the **original source** and a **nonempty UTF-8 byte range** from a search such as `find`. Keep both ends on scalar boundaries. Python string indices and JS UTF-16 indices can differ from byte offsets. The source must be valid UTF-8 up to 1 MiB. The excerpt budget is 0–8192 cells. Skip the call on a miss.

1. The layout expands the hit to whole graphemes and display glyphs. It fits the beginning of that expanded hit first. If even the first unit cannot fit, a positive budget shows one highlighted ellipsis. Zero cells give an empty result.
2. When the full hit fits, the two sides share the remaining space. The left gets an odd spare cell first. Context can give back space to the other side. Draw ellipses only where `leading` or `trailing` is set. An omitted edge may have no marker. `cells` includes markers. `full_hit` reports whether the expanded hit fits.
3. `start..end` and `hit_start..hit_end` are the visible source and visible expanded hit, in absolute source bytes. `highlight_start..highlight_end` is relative to the painted row, including the offset for any leading marker. Add the drawing origin to get screen columns. Rust groups these as `source`, `hit` and `highlight`. Go uses `HitStart` and `FullHit`, JS/TS use `hitStart` and `fullHit`, and the other fields follow the same conventions.

The painter uses the first clipped row and returns its layout. An empty view has zero budget. Clear reused space before painting because the painter adds no padding. CRLF, CR and LF each take one `↵` cell, and tab takes one `⇥` cell. Python and JS/TS also offer the original `before`, `match` and `after` substrings and a `text` preview. For exact placement, use the painter. It draws substitutions separately so an orphan combining mark cannot attach to a marker or arrow.

## API map

`n` is the cell limit. `a` and `b` are source byte offsets. `hit` carries `start` and `end`. `base` and `mark` are the normal and highlight styles.

| Client | Fit and reserve a marker | Measure an excerpt | Paint and return the layout |
| --- | --- | --- | --- |
| Zig | `ui.grapheme.fit(text, n, true)` | `try ui.search.excerpt(text, hit, n)` | `try ui.widgets.excerpt(canvas, text, hit, base, mark)` |
| C / C++ | `tidal_fit_text(s, len, n, 1, &fit)` | `tidal_excerpt(data, len, a, b, n, &out)` | `tidal_draw_excerpt(ctx, &area, data, len, a, b, &base, &mark, &out)` |
| Rust | `fit_text(text, n, true)?` | `excerpt(text, a..b, n)?` | `ui.draw_excerpt(area, text, a..b, base, mark)?` |
| Go | `ui.FitText(text, n, true)` | `ui.Excerpt(text, a, b, n)` | `screen.DrawExcerpt(area, text, a, b, base, mark)` |
| Python | `ui.fit_text(text, n, ellipsis=True)` | `excerpt(text, (a, b), n)` | `ui.draw_excerpt(x, y, text, (a, b), max_width=n, highlight_style=mark)` |
| JS / TS | `ui.fitText(text, n, {ellipsis: true})` | `ui.excerpt(text, hit, n)` | `ui.drawExcerpt(text, hit, {x, y, width: n, highlight: mark})` |

In [C](../include/tidal.h), `s` is `const char *`, `data` is `const uint8_t *` and `len` counts bytes. Use `tidal_text_fit` and `tidal_excerpt_result` for the outputs. Success returns 1. Invalid arguments return 0 without writing or drawing. Go returns a result and an error. JS/TS default the measurement limit to the current width. Python and JS/TS reserve no ellipsis unless requested.

## Draw both rows in Zig

Save as `labels.zig` and run `zig test --dep tidal -Mroot=labels.zig -Mtidal=src/root.zig` in a checkout.

```zig
const std = @import("std");
const ui = @import("tidal");

test "a whole label prefix and a visible hit" {
    const text = "aa東京bb";
    const budget = 5;
    const fit = ui.grapheme.fit(text, budget, true);
    try std.testing.expectEqualStrings("aa東", text[0..fit.bytes]);
    try std.testing.expectEqual(4, fit.cells);
    var grid = try ui.Grid.init(std.testing.allocator, budget, 2);
    defer grid.deinit();
    const c = grid.canvas();
    _ = c.text(0, 0, text[0..fit.bytes], .{});
    if (fit.bytes < text.len and budget > 0) c.put(fit.cells, 0, '…', .{});

    const query = try ui.search.Pattern.init("東京");
    const hit = query.find(text) orelse return error.MissingHit;
    const part = try ui.widgets.excerpt(c.view(.{ .y = 1, .w = budget, .h = 1 }),
        text, hit, .{}, .{ .fg = 0xffffff, .bg = 0x275691 });
    try std.testing.expect(part.full_hit and part.leading and !part.trailing);
    try std.testing.expectEqual(1, part.highlight_start);
    try std.testing.expectEqual(5, part.highlight_end);
}
```

## JavaScript and TypeScript

With the matching [package and Wasm](../bindings/js/README.md), this module prints `aa東…` followed by `…東京… 1 5`.

```js
import { Tidal } from "tidal-kit";

const ui = await Tidal.create(6, 1);
try {
  const text = "aa東京bb";
  const fit = ui.fitText(text, 5, { ellipsis: true });
  console.log(fit.prefix + (fit.clipped ? "…" : ""));
  const hit = ui.find(text, "東京");
  if (hit) {
    const row = ui.drawExcerpt(text, hit, { highlight: { bg: 0x275691, fg: 0xffffff } });
    console.log(ui.snapshot(), row.highlightStart, row.highlightEnd);
  }
} finally {
  ui.destroy();
}
```

See the shared tests for [prefixes](../tests/fit_parity.py) and [excerpts and painted cells](../tests/excerpt_parity.py), including combining marks, Indic conjuncts, CRLF and narrow views.
