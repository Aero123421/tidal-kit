# Pick a window of measurements

[日本語](PLOT.ja.md) · [Scale and Series API](SCALES.md) · [Source](../examples/plot.zig) · [Reproduce the screenshots](TERMINAL-CAPTURES.md)

```sh
zig build plot
```

![Three curves of relative spectral radiance, with the cursor on the green curve at 502 nanometres](plot.png)

Hover or use **← →** to inspect a sample. Drag across the graph to zoom into a range. Press **u** to go back. Click a legend entry or press its number to follow just that line. **q** exits without selecting anything.

The [built-in data](../examples/plot_spectrum.zig) comes from Planck’s law at 2,856, 5,772 and 9,000 K. Each line shows radiance per unit wavelength as a percentage of its own theoretical maximum. At 5,772 K the peak falls near 502 nm. The colored band is an approximate rendering of visible light on an sRGB display. Comparing heights tells you about the shapes of the spectra. It does not give the ratio of emitted powers.

## Use your own data

For readings of 3.300 to 3.304 volts, the cursor can show `3.302` in five columns. On the time axis, long labels such as `1700000002000` skip neighbors that would overlap. A readout prefixed with `≈` has been rounded to fit. A blank field reads `gap`, and `?` means even a shorter value would not fit.

Two records can land on the same point. The top line shows the source record beside the x value, even at 28 × 9. If your file starts with `1,6` followed by `1,6.0`, press **Home** then **→** to move from `Row 1` to `Row 2`. **e** returns the second record with its trailing zero intact when stdout is redirected. **Enter** returns the whole visible range. Both include the original header if present.

The example below feeds five measurements into Plot. A blank reading at 4 seconds creates a gap. To keep the range you see, press **Enter**. To keep one row, press **e**. Then inspect the result with the last command.

```sh
zig build apps -Doptimize=ReleaseSafe
printf 'seconds,ms\n0,6\n1,9\n4,\n10,85\n16,8\n' | zig-out/bin/plot --tty - > selection.csv
zig-out/bin/plot --summary selection.csv
```

`--tty` opens the controlling terminal for the interface. Standard input can carry the source and standard output can carry the selected rows. Run this in an interactive shell. Redirect to a new file because the shell opens it before launching the app. In a pipeline without `--tty`, Plot prints a one-line summary. With stdout attached to the terminal, selection also prints only a summary. Row numbers start at 1 after any header.

- Use CSV with a header or pass `--no-header`. A `.tsv` extension selects tabs. Force a delimiter with `--csv` or `--tsv`. Use `--` before a filename beginning with a dash.
- Supply one x column in ascending order, ties allowed, and one to four y columns. Use finite decimal numbers. Blank or missing y fields create gaps. At least one y must be present. Log X requires positive x values. Log Y treats nonpositive measurements as gaps.
- File input is bounded to 16 MiB, 1,000,000 records including any header and 64 KiB per field. Plot holds the input, parsed index and numeric columns in memory. The [reduced paths](../examples/plot_graph.zig) are cached across cursor movements.
- Selection always includes every column, even while viewing one series. The header, if present, and original field bytes are preserved. A leading UTF-8 BOM is omitted and record separators become LF. Treat exported data as raw input. Only on-screen headings are sanitized and shortened.
- `--print` writes all rows to a pipe or file. Running it with no file exports the built-in spectra. `--snapshot` and `--svg` produce cell views. Add `--width 80 --height 20` to choose dimensions.

## Navigate

| Input | Result |
| --- | --- |
| **← →**, **Shift** plus an arrow | Move one or ten records |
| **Home** / **End** | First or last visible row |
| **+** / **−**, wheel | Zoom around cursor or pointer |
| Double click, drag | Zoom in, or frame a range |
| **PgUp** / **PgDn** | Pan by half a page of records |
| **x** / **y** | Toggle log scale for an axis |
| **1** to **4**, **a** | Toggle one series, show all |
| **u**, **r**, **0** | Undo, redo, fit the full x range |
| **?**, **Esc** | Open controls, cancel a drag or close controls |
| **Enter**, **e**, **q** | Select window, select row, quit |

![A 57 by 16 terminal after zooming around the 502 nm peak](plot-narrow.png)

## Choose a rendering path

The same pointer mapping works in [Kitty](plot.png), [SIXEL](plot-sixel.png) and [Braille cells](plot-cells.png). Labels stay in native terminal text. Try `--images=cells` for a portable view, `--mono` for numeric markers, or [configure SIXEL](SIXEL-PANES.md) on a compatible terminal. Below 28 columns or 9 rows, the graph and selection are suspended until the view fits.

To embed a chart in your own app, start with [Scale and Series](SCALES.md). The [model](../examples/plot_model.zig) keeps history and drag state. The [axes](../examples/plot_axes.zig) convert index windows to screen positions. The [painter](../examples/plot_paint.zig) registers only the controls visible in the current frame. The [PTY tests](../tests/plot.py) check that the exported row matches the readout after a resize.
