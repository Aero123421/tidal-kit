# Tidal Kit for Python

Draw a terminal grid, capture plain text for tests, or send ANSI updates through your own output loop. The `tidal` module uses standard-library `ctypes`. Your application controls terminal modes, input and output.

## Install offline

Use 64-bit Python 3.9 or later with `ctypes`. The full SDK ZIP includes wheels for Linux x86-64 and arm64, macOS 13+ on Apple silicon, and Windows x64. Each wheel bundles its native library. You can use it without Zig.

From the extracted SDK root, run the following on Linux or macOS.

```sh
python3 -m venv .venv
.venv/bin/python -m pip install --no-index --no-deps --find-links dist/wheels tidal-kit==2.0.0
```

On Windows, use `py -3 -m venv .venv` and replace `.venv/bin/python` with `.venv\Scripts\python.exe`. If you have a single wheel, pass its path to `pip install --no-index --no-deps`.

## Render a status line

Save this as `status.py` and run `.venv/bin/python status.py`. It prints a plain snapshot and checks that rendering an unchanged grid produces no extra output. It works without a terminal.

```python
from tidal import Attr, Tidal

with Tidal(26, 2) as ui:
    label = "東京 → 서울"
    ui.text(0, 0, label, attrs=Attr.BOLD)
    ui.text(ui.measure(label) + 1, 0, "75%")
    ui.progress(0, 1, ui.width, 0.75)

    preview = ui.snapshot()
    assert preview.startswith("東京 → 서울 75%")
    print(preview)

    frame = ui.render()
    assert frame
    assert ui.render() == b""
```

`measure()` counts terminal columns. The label takes 11 columns. Coordinates start at zero. [Text width](../../docs/TEXT-WIDTH.md) describes combining marks, emoji and terminal differences.

`snapshot()` preserves spaces and separates rows with LF. It leaves the next frame pending. `render()` commits the frame and returns an independent copy of the ANSI and UTF-8 bytes. For live output, write each frame in order to a terminal you control and flush it. Call `ui.invalidate()` after a dropped frame to force a full repaint.

## Build from a source checkout

From the repository root with Zig 0.14.1, build the shared library and run the [demo](demo.py).

```sh
zig build native -Doptimize=ReleaseSafe
python3 bindings/python/demo.py
```

The demo runs for five seconds in a terminal. Redirecting stdout captures one ANSI frame. To run `status.py` from the checkout without a wheel, use `PYTHONPATH=bindings/python python3 status.py` on Linux or macOS. The source module looks for the library beside `tidal.py`, then in `zig-out`, then in the matching `dist` directory.

## Practical limits

- Use each screen and `Decoder` on its creating thread. Close screens with `with` or `close()`.
- Each grid dimension is 1–8,192 cells, with at most 1,048,576 cells total. Resizing to different dimensions clears the grid.
- `text()` draws one line of `str` or UTF-8 `bytes`, up to 1 MiB. It returns the number of columns drawn. Pass `max_width` to clip the line.
- `Decoder.feed()` accepts up to 65,536 bytes per call. It recognizes bracketed paste when the terminal supplies the delimiters. Check `PasteEvent.truncated` before accepting a paste. Keep pasted data separate from keyboard shortcuts.

[日本語ガイド](../../docs/PYTHON.md) · [Python tests](test_tidal.py)
