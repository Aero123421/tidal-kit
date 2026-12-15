# Explore a CSV file and pipe a range

[日本語](SHEET.ja.md) · [Grid API](DATA-GRID.md) · [Application](../examples/sheet.zig) · [Terminal tests](../tests/sheet.py)

Run `zig build sheet` with Zig 0.14.1, or run `sheet` from the **v2.0.0 SDK**'s `bin` directory. Both support keyboard navigation, sorting, inspection and range export. Build **this checkout** for the [clickable shortcuts](HINT_BARS.md), [cell search](#find-a-note-without-losing-a-selection), revised column widths, empty and missing field markers, and range breakdown shown below.

With no file, the app opens a table of daylight hours. Move between cities and months. The graph follows the active cell. Hold Shift and move to calculate statistics over a rectangle.

<picture>
  <source media="(max-width: 700px)" srcset="sheet-narrow.png">
  <img src="sheet.png" alt="A heatmap of daylight hours by city and month, with Reykjavík selected.">
</picture>

In Reykjavík, daylight increases from 14 h 47 min on April 15 to 18 h 03 min on May 15. Press **Right** once to move from April to May, as in the [narrow capture](sheet-narrow.png). Press **g**, type `E3:F4` and press **Enter** to include both months and Stockholm. The [four selected values](sheet-range.png) average 15.95 hours. Narrow windows show only the statistics that fit. In this checkout, selecting a range replaces the solar chart with the range address and counts. Press **Space** to inspect F4, Stockholm in May (16.7 hours). **Tab** shows the original field `16.7`. Press **Esc** to return to the range, then move without Shift to see a single cell and its chart.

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
| Find a value | **/** or **Ctrl+F**, type a query and press Enter. **n** moves forward and **N** moves back. |
| Inspect the full value | Space. Tab toggles the original field spelling. Scroll with arrows, Page Up / Down or the wheel. Esc returns. |
| Sort | Click a heading or press **s**. Repeat after the marker appears to reverse. **r** restores file order. |
| Resize | Drag the separator in a heading. **+** and **-** adjust the active column by one cell. |
| Pin | **f** toggles the left column. Narrow panes give the active cell priority. |
| Show keys | **?** or F1 |
| Cancel | Esc backs out of an operation. **q** in the grid quits without output. |

Sheet opens the source for reading. The first row supplies the headings. Use `--no-header` to include it in the data. `A1` is always the first **displayed data** cell. `IV` is column 256. Range endpoints are inclusive and can be entered in either direction. The overview shows the corresponding 1-based source record number, including the header, when space permits. A quoted multiline field still belongs to one record. In the grid, **↵** marks a line break and **⇥** marks a tab. These markers have no effect on the exported bytes.

### Check which stops lack a note · current checkout

```sh
cat > gaps.csv <<'CSV'
route,minutes,change,notes,gate
Bay,26,-2,Closed,D5
Hill,18,1,,A2
Harbor,33,0,NULL,B2
East,120,3
North,12,-3,Delayed by construction near the main entrance,D6
CSV
zig-out/bin/sheet --range D2:D4 gaps.csv
```

1. At 56 columns all five headings fit. The selection reads `1 empty   1 missing   1 text`. Hill has an empty field (`""`), East ends before the notes column (`—`), and Harbor contains the literal text `NULL`. Only numeric cells contribute to the sum, mean, minimum and maximum.
2. Press **g**, type `D5` and press **Enter**. North's note ends in an ellipsis in the grid. Press **Space** to read through “main entrance”, then **Esc** to return.
3. Use **g** to select `B1:B4`. The four trips take **197 minutes** in total. **Space** opens the active end, B4. The inspector identifies the `minutes` column and source record 5.

Sheet samples up to 64 data rows for column widths and alignment. It right-aligns numeric columns and keeps identifiers with leading zeros left-aligned. A single long note uses spare space when available. After you drag a separator or adjust a width with **+** or **-**, resizing the window preserves your widths.

## Find a note without losing a selection

Build the current source with `zig build apps -Doptimize=ReleaseSafe` for this example. The v2.0.0 SDK predates cell search.

You’re checking boarding counts for Monday and Tuesday. Find the ramp at North without losing the totals for the first four stops.

```sh
cat > stops.csv <<'CSV'
stop,Mon,Tue,access
Port,10,11,Level access
River,36,15,"Use ""Blue"" gate"
Hill,22,21,Gate closes at 18:00
South,44,40,二丁目の入口
North,8,3,Use the ramp to the right of the main entrance
CSV
zig-out/bin/sheet --range B1:C4 stops.csv
```

1. The eight selected counts add up to **199**. Press **/**, type `entrance` and press **Enter**. The match is in `D5`, even if the end of the note was outside the column.
2. Press **Space** to read the note at the match. **Tab** switches between the value and the original CSV field. **Esc** returns to the result.
3. Press **Esc** again to get `B1:C4` back. To keep `D5` instead, press **Enter** on the result. In a `--tty` pipeline, wait for **Enter Export** on the grid before pressing **Enter** to write the chosen value.

In a long value, press **m** or click **m Match** after scrolling to return to the highlighted text. Subsequent resizes follow the match again. This shortcut applies to the decoded value only.

| 36 columns · matched text below the table | 24 columns · **Space** opens the field |
| --- | --- |
| ![The note is clipped in the table. The line below shows the word entrance in D5.](sheet-find-narrow.png) | ![Full directions to the ramp with entrance underlined.](sheet-find-detail.png) |

Press **?** or **F1** on a result for [the available keys](sheet-find-help.png), even when only **?** and **Esc** fit beside **Enter**. **Esc** closes help and keeps the same match. A question mark typed into the search field stays part of the query.

Try `gate` for two matching cells. **n** and **N** step forward and backward in display order and wrap at the ends. Sort column C in ascending order and search for `entrance` again. The address changes to `D1`. The source record is still 6, counting the header.

Search reads decoded data cells, skipping headings. A literal `"Blue"` matches `"Use ""Blue"" gate"`. ASCII letters ignore case. Other characters, including `入口`, match exactly. A single-line query fits up to 256 UTF-8 bytes. Each matching cell counts once.

### How the example keeps search responsive

The [result row](../examples/sheet_find_paint.zig) gives the matching text priority over the column heading and record number. It passes the decoded field and the query’s UTF-8 byte range to `ui.search.excerpt(text, hit, cells)`. The returned source offsets keep whole graphemes together. The painter shows a line break as ↵ and a tab as ⇥. A CRLF pair occupies one cell. These symbols never enter the exported data.

The [index](../examples/sheet_find.zig) stores one bit per present field and a checkpoint every 128 rows. It borrows the displayed row order. Above 1,024 data rows or 128 KiB of input, a [single worker](../examples/sheet_worker.zig) runs sorts and searches in sequence. **Esc** cancels a pending search. The [view](../examples/sheet_view.zig) discards late results and keeps the original selection until you accept a match or navigate away.

The [field preview](../examples/sheet_preview.zig) uses a `ui.Document` for both wrapping and highlighting. Resize while reading and it follows the match. After you scroll, it follows the text at the top of the pane. A field decoded into temporary memory gets its own copy.

## Use it in a script

```sh
zig-out/bin/sheet --print --sort B --range A1:B2 routes.csv | cat
```

```text
Hill,18
"Bay, north",26
```

`--sort` takes a column letter or pair of letters. Add `--desc` to reverse. Sorting runs before `--range`. Equal keys retain file order. Empty, missing and ASCII-whitespace-only fields come last in both directions. An interactive sort follows the current source record and collapses the selection. Larger sorts run on a [cancellable worker](../examples/sheet_worker.zig).

**Integer sorting in this checkout.** These events are one nanosecond apart. The command returns `1712345678123456788,first`. The v2.0.0 SDK converts both timestamps to the same 64-bit float and keeps the later event first.

```sh
printf 'timestamp,event\n1712345678123456789,later\n1712345678123456788,first\n' |
  zig-out/bin/sheet --print --sort A --range A1:B1 - | cat
```

The interactive and command-line sorts choose one comparison rule for the whole column.

1. If every nonblank field contains only ASCII digits with an optional leading `+` or `-` after trimming ASCII whitespace, Sheet compares integers exactly up to the field size limit. Leading zeros do not change the value. `-0`, `0` and `+00` tie.
2. Otherwise, if every nonblank field is a decimal literal that converts to a finite 64-bit float, the entire column uses 64-bit floating-point comparison. Even one decimal point or exponent, such as `2.0` or `2e0`, can cause distinct large integers to tie.
3. All other columns use decoded UTF-8 byte order, preserving whitespace in nonblank fields.

Range statistics still use 64-bit floating point. Large integers can round, and fields outside the finite range are counted as text. Export the original fields if you need exact totals.

To pick the range interactively, keep both pipeline streams separate from the terminal.

```sh
cat routes.csv | zig-out/bin/sheet --tty - > chosen.csv
```

Press **g**, type `A1:B2`, press Enter to select the range and press Enter again after the view updates to export it. The app restores the terminal before writing. With a terminal on stdout, Enter inspects the cell. With redirected stdout and `--tty`, Enter writes data rows in display order. **Space** always inspects without exporting. In this checkout, you can also press and release on **Enter Export**. Releasing outside the shortcut or dragging a selection over it leaves the app open. A cancelled selection produces no output. Use a foreground controlling terminal on Linux or macOS, or an attached console on Windows.

If you jump beyond the last displayed row and press Enter in the same burst, Sheet shows the new selection first. Check the highlighted cell, then press Enter again to export.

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
