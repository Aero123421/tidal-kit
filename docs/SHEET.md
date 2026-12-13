# Explore a CSV file and pipe a range

[日本語](SHEET.ja.md) · [Grid API](DATA-GRID.md) · [Application](../examples/sheet.zig) · [Terminal tests](../tests/sheet.py)

Run `zig build sheet` with Zig 0.14.1, or run `sheet` from the SDK's `bin` directory. With no file, the app opens a table of daylight hours. Move between cities and months. The graph follows the active cell. Hold Shift and move to calculate statistics over a rectangle.

<picture>
  <source media="(max-width: 700px)" srcset="sheet-narrow.png">
  <img src="sheet.png" alt="A heatmap of daylight hours by city and month, with Reykjavík selected.">
</picture>

In Reykjavík, daylight increases from 14 h 47 min on April 15 to 18 h 03 min on May 15. Press **Right** once to move from April to May, as in the [narrow capture](sheet-narrow.png). Press **g**, type `E3:F4` and press **Enter** to include both months and Stockholm. The four displayed values average 15.95 hours. Narrow windows show only the statistics that fit.

The sample uses the 15th of each month in a non-leap year. The [model](../examples/sheet_sun.zig) approximates solar declination with a sine wave and a 23.44° tilt. The center of the sun crosses a level horizon at the two highlighted points. Times use **local solar noon**, without time zones, terrain or atmospheric refraction. Table cells show hours rounded to one decimal. Range statistics use the displayed data. The chart uses the unrounded model.

On a supported local Kitty terminal the chart uses pixels. Elsewhere, [a cell chart](sheet-cells.png) traces the curve with Braille dots. [Monochrome](sheet-mono.png) keeps the cursor, range and sorted column visible. `--images=cells` forces the cell chart. `--mono` disables color. Use `--images=kitty` only in a compatible, full-screen stdin/stdout session.

## Try a file

After `zig build apps -Doptimize=ReleaseSafe`, run the following in a POSIX shell.

```sh
printf 'route,minutes,change\n"Bay, north",26,-2\nHill,18,1\nPort,33,0\n' > routes.csv
zig-out/bin/sheet routes.csv
```

| Task | Input |
| --- | --- |
| Move | Arrows, wheel, Home, End, Page Up / Down |
| Select | Shift with navigation, drag through cells or press **g**, type `B1:C3` and press Enter |
| Inspect the full value | Space. Tab toggles the original field spelling. Scroll with arrows, Page Up / Down or the wheel. Esc returns. |
| Sort | Click a heading or press **s**. Repeat after the marker appears to reverse. **r** restores file order. |
| Resize | Drag the separator in a heading. **+** and **-** adjust the active column by one cell. |
| Pin | **f** toggles the left column. Narrow panes give the active cell priority. |
| Show keys | **?** or F1 |
| Cancel | Esc backs out of an operation. **q** in the grid quits without output. |

Sheet opens the source for reading. The first row supplies the headings. Use `--no-header` to include it in the data. `A1` is always the first **displayed data** cell. `IV` is column 256. Range endpoints are inclusive and can be entered in either direction. The overview shows the corresponding 1-based source record number, including the header, when space permits. A quoted multiline field still belongs to one record. In the grid, **↵** marks a line break and **⇥** marks a tab. These markers have no effect on the exported bytes.

## Use it in a script

```sh
zig-out/bin/sheet --print --sort B --range A1:B2 routes.csv
```

```text
Hill,18
"Bay, north",26
```

`--sort` takes a column letter or pair of letters. Add `--desc` to reverse. Sorting runs before `--range`. A column sorts numerically when every nonblank value is a finite decimal, parsed as a 64-bit float. Other columns use decoded UTF-8 byte order. Equal keys retain file order. Empty, missing and ASCII-whitespace-only fields come last in both directions. An interactive sort follows the current source record and collapses the selection. Larger sorts run on a [cancellable worker](../examples/sheet_worker.zig).

To pick the range interactively, keep both pipeline streams separate from the terminal.

```sh
cat routes.csv | zig-out/bin/sheet --tty - > chosen.csv
```

Press **g**, type `A1:B2`, press Enter to select the range and press Enter again after the view updates to export it. The app restores the terminal before writing. With a terminal on stdout, Enter inspects the cell. With redirected stdout and `--tty`, Enter writes data rows in display order. A cancelled selection produces no output. Use a foreground controlling terminal on Linux or macOS, or an attached console on Windows.

- `-` reads stdin. Select tab-separated data with `--tsv` or a `.tsv` extension. `--csv` overrides the extension.
- `--print` requires redirected stdout. With no range it writes every data row. Original field bytes, quoting and embedded newlines survive. Record endings become LF. Missing fields are padded with empty cells. The file BOM and headings are omitted.
- Raw exports may contain control bytes or spreadsheet formulas. Send them to a data consumer that treats the fields appropriately. Use `--snapshot` to inspect the text.
- `--once` prints the number of data rows, columns and the header flag. It is the default when either stream is redirected. An input or option error returns 2 with a diagnostic on stderr. Normal completion and cancellation return 0.
- The app accepts UTF-8, LF and CRLF. Limits are 16 MiB of input, 1,000,000 records including the header, 256 columns, 8,000,000 present fields and 64 KiB per decoded field. For interactive statistics it scans at most 4,096 cells and 128 KiB of encoded field data. Larger selections show the cell count and remain exportable.

## Capture the same view for a bug report

```sh
zig-out/bin/sheet --snapshot --width 57 --height 16 --range F3
zig-out/bin/sheet --svg --mono --range E3:F4 > daylight.svg
```

Both exports use the cell renderer and may include the filename and visible contents. SVG uses a 10 × 20 cell viewport, local fonts for text and vector dots for the solar curve. The PNGs on this page are unedited Kitty window captures. [Reproduction notes](TERMINAL-CAPTURES.md)

## Read a field in Zig

`ui.records.Delimited` borrows the input and indexes present fields using four bytes per row and four per field. Lookup is constant time. Only a value containing doubled quotes needs decoding into scratch storage. Keep the original bytes alive until `deinit`.

```zig
const std = @import("std");
const ui = @import("tidal");

test "keep exact CSV spelling alongside a decoded label" {
    const bytes = "city,comment\r\n東京,\"a \"\"quoted\"\" word\"\r\n";
    var data = try ui.records.Delimited.init(std.testing.allocator, bytes, .{});
    defer data.deinit();

    const field = data.cell(1, 1).?;
    var scratch: [64]u8 = undefined;
    try std.testing.expectEqualStrings("a \"quoted\" word", try field.value(&scratch));
    try std.testing.expectEqualStrings("\"a \"\"quoted\"\" word\"", field.raw());
    try std.testing.expect(data.cell(1, 2) == null);
}
```

Set `.delimiter = '\t'` to read TSV and `.ragged = .reject` to require a uniform column count. An absent field returns null. A present empty field returns a zero-length slice. [Parser](../src/delimited.zig) · [Sorting](../examples/sheet_order.zig) · [Formatting and selection](../examples/sheet_table.zig)
