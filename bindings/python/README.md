# Tidal Kit for Python

Use `App` for interactive terminal input and `Tidal` for a grid you can render or test without a terminal. Both use standard-library `ctypes`.

[Install a wheel](#install-offline) · [Build this checkout](#build-from-a-source-checkout) · [Find a task](#find-a-task)

## Generate a local app

From the **extracted SDK** root, use 64-bit Python 3.9+ and choose a new directory. On Windows x64 use `python` in place of `python3`. The tests and preview need no terminal or pip install.

**Working from source?** [Build both libraries](#build-from-a-source-checkout) first, then append `--prefix zig-out` to both `doctor.py` and `new.py` below.

```sh
python3 tools/doctor.py python --template snippets
python3 tools/new.py python my-notes --template snippets
cd my-notes
python3 -m unittest test_snippets
python3 snippets.py --snapshot
```

The preview shows **SNIPPETS** and **DRAFT**. Run `python3 snippets.py` in a terminal. Type `meeting`, press Enter to insert the notes and edit the draft. If you see **No matches**, Ctrl+U resets the filter. **Clear** asks to erase the draft. Ctrl+S prints the text after the terminal closes. Esc cancels. The app prints a preview when redirected. To edit and pipe the result, use `python3 snippets.py -i > draft.txt` with an attached terminal.

Keep the local `tidal/` package beside the script. It includes both shared libraries for one target and the notices. From the SDK root, `python3 tools/new.py python my-counter` generates the smaller Enter/click counter and `test_counter.py`.

## Find a task

The **v2.0.0 release** includes the counter and snippets examples. Links marked **source** use newer APIs. [Install this checkout](#install-directly-from-a-checkout) to get the matching Python module and native libraries.

| I want to… | Start here |
| --- | --- |
| Integrate Tidal | [Add a local dependency](#add-tidal-to-an-existing-app) · [Install offline](#install-offline) · [Render a status line](#render-a-status-line) |
| Build a CLI | [Progress on stderr](#show-progress-on-stderr) · [Interactive input](#run-an-interactive-app) · [Restore the terminal on exit](#exit-a-standalone-cli-on-posix-signals) |
| Search and select | [Pick rows in a script](#pick-one-or-more-rows-in-a-script) · [Search a changing list](#search-a-changing-list-with-a-single-line-field) · [Check Enter eligibility](#show-what-enter-will-accept) **source** |
| Edit a draft | [Compose from snippets](#filter-records-and-compose-a-draft) · [Unicode editing](#edit-unicode-text) · [Track unsaved edits](#search-a-draft-and-track-unsaved-edits) · [Submit after review](#submit-a-draft-after-review) **source** |
| Style a view | [Widget colors](#choose-a-widget-palette) · [Form layout](#align-labelled-inputs) · [List and preview](#split-a-list-and-preview) **source** |
| Show shortcuts | [Single row](#fit-keyboard-shortcuts-in-one-row) · [Clickable hints](#click-a-hint-without-moving-keyboard-focus) · [Styled and wrapped bars](#style-and-wrap-shortcuts) **source** · [Bind keys to actions](#bind-keys-to-actions) **source** · [Full shortcut guide](#page-through-full-shortcut-labels) **source** |
| Handle background work | [Worker notifications](#wake-the-ui-from-a-worker) · [Asyncio updates](#use-an-asyncio-data-source) · [Test updates in CI](#test-an-asyncio-dashboard-in-ci) · [Discard stale results](#ignore-stale-field-validation) |
| Manage dialogs | [Focus and modal input](#route-focus-and-modal-input) · [Restore nested focus](#restore-focus-through-nested-dialogs) **source** · [Ignore background input](#ignore-input-while-another-window-is-active) **source** |
| Test resizing | [Responsive panes](#keep-the-main-pane-visible-on-resize) · [Simulate a resize](#resize-a-pair-of-panes) · [Test events and snapshots](#test-the-same-callbacks-without-a-terminal) |
| Work with images | [Display images](#draw-images-alongside-text) · [Pick a PNG color](../../docs/VIEWPORT.md) · [Check localized labels](../../docs/LABELS.md) · [Export PNG](#save-a-png) or [SVG](#export-a-frame-as-svg) |
| Draw graphics | [Plot measurements](#plot-irregular-measurements) · [Draw and hit-test paths](#draw-and-hit-test-reusable-paths) |

## Add Tidal to an existing app

Run `python3 tools/new.py python my-deps --library` from the SDK root. For a local build, append `--prefix zig-out`. Copy the entire `my-deps/tidal/` folder so `from tidal import Tidal` works with your launch command.

| How you run the app | Where to put `tidal/` |
| --- | --- |
| `python3 report.py` | Beside `report.py` |
| `python3 -m invoice` from a project root containing `invoice/__main__.py` | In the project root, beside `invoice/` |

For an installed console script, [install the matching wheel](#install-offline) in the same environment as the command.

## Install offline

Use 64-bit Python 3.9 or later with `ctypes`. The full SDK ZIP includes wheels for Linux x86-64 and arm64, macOS 13+ on Apple silicon, and Windows x64. Each wheel bundles both native libraries. The pixel library loads when you first create a `PixelSurface`, `VectorPath` or `ImageViewport`, query a `Transform` or sample a `Gradient`. You can use it without Zig.

From the extracted SDK root, run the following on Linux or macOS.

```sh
python3 -m venv .venv
.venv/bin/python -m pip install --no-index --no-deps --find-links dist/wheels tidal-kit==2.0.0
.venv/bin/python -m tidal.examples.counter --snapshot
.venv/bin/python -m tidal.examples.snippets --snapshot --filter meeting
```

On Windows, use `py -3 -m venv .venv` and replace `.venv/bin/python` with `.venv\Scripts\python.exe`. If you have a single wheel, pass its path to `pip install --no-index --no-deps`.

Both examples ship in the wheel and run outside the SDK. The first preview shows a counter at zero. The second selects **Meeting notes**. In a terminal, omit `--snapshot` to interact. Press Enter or click to increment the counter, or press Enter in the editor to insert the snippet. Esc exits.

With stdin closed, both commands still print a preview. Use `python -m tidal.examples.snippets -i` with an attached terminal to edit while piping the draft to another command. These examples exit with status 1 if stdout is unavailable or a write fails, including a broken pipe. Diagnostics go only to stderr.

To start from a working file, run `.venv/bin/python -c "from tidal.examples import counter; print(counter.__file__)"` and copy the printed file into your project. Use the same Python environment to run your copy.

### Install directly from a checkout

Use a virtual environment with a recent pip that supports `--config-settings`. From the repository root with Zig 0.14.1 on your PATH, build both libraries and point pip at that build.

```sh
zig build native pixels -Doptimize=ReleaseSafe
python -m pip install --no-index --no-deps --config-settings=tidal-prefix=zig-out ./bindings/python
```

The checkout and the released wheel can share the same version number. Add `--force-reinstall` if replacing a copy already installed in this environment.

Keep `bindings/python` inside the source tree during installation. Relative prefixes start at the repository root. Without an explicit prefix the [wheel builder](build_wheels.py) prefers the host libraries in `dist/`, which may belong to an older release. If those are absent it runs Zig from your PATH. For other machines, use `pip wheel` on the matching tree or transfer a matching wheel from the SDK.

Wheels and generated projects include `py.typed`. Type an event handler as `def update(event: Event) -> Optional[Action]` with `Event` and `Action` from `tidal` and `Optional` from `typing`. Narrow with `isinstance(event, KeyEvent)` before reading keyboard fields. See the [external type-checking example](../../tests/python_consumer.py).

## Pick one or more rows in a script

Save this as `choose.py` and run `.venv/bin/python choose.py > job.txt` from a terminal. On Windows use `.venv\Scripts\python.exe choose.py > job.txt`. Type to filter, move with the arrows or click a row, then press Enter. The script prints only the selected job ID.

```python
import sys
from tidal import pick

if sys.stdout is None:
    raise SystemExit("stdout is unavailable")

jobs = [("build", "Build"), ("unit", "Unit tests"), ("smoke", "Smoke tests")]
labels = [label for _, label in jobs]
index = pick(
    labels, controlling_tty=True, handle_signals="cli"
)
if index is not None:
    print(jobs[index][0])
```

For a checklist, press **Tab** to mark each job and **Enter** to confirm. This script prints one job ID per line.

```python
from tidal import pick_many

jobs = [("build", "Build"), ("unit", "Unit tests"), ("smoke", "Smoke tests")]
labels = [label for _, label in jobs]
indices = pick_many(
    labels,
    controlling_tty=True,
    handle_signals="cli",
)
if indices is not None:
    for index in indices:
        print(jobs[index][0])
```

- Results are original zero-based indices, even for duplicate labels. Check `is not None` because zero is a valid answer. Esc in search, Ctrl+C or EOF returns `None` and discards any checks. If a paste stalls in `"cli"` mode, wait at least 500 ms without input, then press Ctrl+C alone to cancel.
- In `pick_many`, Tab toggles and advances, F2 or a click toggles in place, Ctrl+T toggles all matches and Space filters. Enter returns a tuple of checked indices in input order, including hidden checks. With nothing checked in search, Enter selects the current row.
- With this checkout’s native library, press **F3** in `pick_many` to review all checks, including hidden ones, in input order. **F2** removes a row or restores it in place. **Enter** confirms only if a check remains. **Esc** or **F3** returns to the same search and keeps your changes. Press Esc again in search to cancel. Older libraries keep the original prompt.
- Pass 1–131,072 strings, at most 16 MiB of UTF-8 including a separator per label. An empty iterable or embedded NUL raises `ValueError` before terminal entry. The query fits 1,024 UTF-8 bytes. A pasted line may end in CR, LF or CRLF. After rejected input, edit or move before confirming.
- In this checkout, both helpers automatically [ignore background input](#ignore-input-while-another-window-is-active). An Enter sent between focus loss and regain cannot accept the current item. This also works with older native libraries that report focus events.
- Both helpers open and restore their own `App`. By default stdin and stdout must both be terminals. Use `controlling_tty=True` for pipes. A missing or busy terminal or failed restoration raises `OSError`. On Linux and macOS `inline_rows=4` reserves four rows and turns off the mouse.
- Signals belong to the host by default. For a standalone command on the main thread, `handle_signals="cli"` uses [App's signal handling](#exit-a-standalone-cli-on-posix-signals). On handled SIGTERM or SIGHUP the helpers raise `SystemExit(128 + signum)` after cleanup. Windows leaves signals unchanged. Inside an existing app, use [Picker or MultiPicker](#filter-records-and-compose-a-draft) directly.

## Render a status line

Save this as `status.py` and run `.venv/bin/python status.py`. It writes a plain UTF-8 snapshot even when redirected and checks that rendering an unchanged grid produces no extra output.

```python
import sys
from tidal import Attr, Tidal

if sys.stdout is None:
    raise SystemExit("stdout is unavailable")

with Tidal(26, 2) as ui:
    label = "東京 → 서울"
    ui.text(0, 0, label, attrs=Attr.BOLD)
    ui.text(ui.measure(label) + 1, 0, "75%")
    ui.progress(0, 1, ui.width, 0.75)

    preview = ui.snapshot()
    assert preview.startswith("東京 → 서울 75%")
    sys.stdout.buffer.write((preview + "\n").encode("utf-8"))

    frame = ui.render()
    assert frame
    assert ui.render() == b""
```

`measure()` counts terminal columns. The label takes 11 columns. Coordinates start at zero. [Text width](../../docs/TEXT-WIDTH.md) describes combining marks, emoji and terminal differences.

`snapshot()` preserves spaces and separates rows with LF. It leaves the next frame pending. `render()` commits the frame and returns an independent copy of the ANSI and UTF-8 bytes. For live output, write each frame in order to a terminal you control and flush it. Call `ui.invalidate()` after a dropped frame to force a full repaint.

### Export a frame as SVG

Use `snapshot_svg()` on a `Tidal` grid or `TestScreen` to save a standalone SVG without opening a terminal. It returns a Python string in the grid's current color mode. Save it as UTF-8.

```python
from pathlib import Path
from tidal import Tidal

with Tidal(24, 3) as ui:
    ui.clear()
    ui.text(1, 0, "Queue  ⣀⡤⠒⠉")
    ui.progress(1, 1, 22, 0.75)
    svg = ui.snapshot_svg(vector_dots=True)

Path("queue.svg").write_text(svg, encoding="utf-8")
```

Each cell occupies 10 × 20 SVG units. The viewer supplies text fonts. Pass `vector_dots=True` to draw Braille charts with circles, or keep the default for Braille text. Both snapshots preview image panes as cells and leave graphics and ANSI output pending. SVG output is limited to 64 MiB. Older libraries without `tidal_snapshot_svg` raise `NotImplementedError` on this call.

## Show progress on stderr

`render_live()` returns owned bytes. Save this as `progress.py` and run `.venv/bin/python progress.py` on a VT terminal to update one row in place. The example leaves stdin and stdout available for a pipeline. Try `.venv/bin/python progress.py 2> progress.txt` to capture just `Saved a.txt` and `Copy 2/2` on separate lines. A window narrower than 13 columns gets the same plain text.

```python
import sys
from tidal import Mode, Tidal, live_size

err = sys.stderr
out = getattr(err, "buffer", None)
tty = out is not None and err is sys.__stderr__ and not err.closed and err.isatty()
size = live_size() if tty else None
plain = size is None or size[0] < 12 or size[1] < 1

def emit(data):
    if err is None or err.closed:
        return
    if out is None:
        err.write(data.decode("utf-8"))
    else:
        out.write(data)
    err.flush()

with Tidal(12, 1, mode=Mode.detect()) as ui:
    ui.text(0, 0, "Copy 1/2")
    emit(ui.render_live(plain=plain))
    emit(ui.render_live("log", "Saved a.txt", plain=plain))
    ui.text(0, 0, "Copy 2/2")
    emit(ui.render_live("finish", plain=plain))
```

- `live_size()` checks the process's stderr. Use `live_size("stdout")` for stdout. Both work with piped stdin and return usable `(columns, rows)` with one column already reserved for wrapping. Redirected output, `TERM=dumb`, an unknown size, a Windows console without VT processing or an older library without the query give `None`.
- Replacing `sys.stderr` in Python leaves the process descriptor unchanged. The example checks the stream itself and uses plain output for replacements such as `io.StringIO`.
- Start on a fresh line and reserve everything below it. For a long-running job, recheck the size before each refresh. Fit the grid to the available space and grid limits. Clear an active block before switching to plain output.
- `"update"` draws changes and returns `b""` for an unchanged frame. `"log"` writes one line above the block and repaints it. Only a log accepts text, up to 1 MiB of UTF-8. Embedded terminal controls and line breaks become visible replacement characters.
- `"finish"` leaves the latest grid in history and advances to a fresh line. `"clear"` removes the active block. Use either before switching renderers. If a write fails partway through, establish a fresh line and call `ui.invalidate()` before repainting.
- Plain output leaves the terminal diff untouched. Updates and clears return `b""`. Logs end in LF. Finish trims trailing ASCII spaces and adds LF to every row, including empty ones.
- An older native library without `tidal_render_live` raises `NotImplementedError` on this call. You can still use `snapshot()` to print a final result.

## Clip a custom control

Give each control a `Canvas` from `ui.view(x, y, width, height)`. Coordinates inside it start at zero. Views share the grid and clip independently, so the parent and adjacent controls can keep drawing.

```python
from tidal import Attr, Tidal

with Tidal(12, 3) as ui:
    status = ui.view(0, 0, 4, 1)
    ui.text(5, 0, "Preview")
    assert status.text(0, 0, "Ready 🌊") == 4
    assert ui.snapshot().splitlines()[0] == "Read Preview"

    detail = ui.view(0, 1, 12, 2).inset(1, 0)
    row = detail.view(0, 0, 20, 1)
    assert row.bounds == (1, 1, 10, 1)
    row.text(0, 0, "海 Tokyo")
    row.restyle(1, 0, 1, 1, add=Attr.DIM)  # Only half of 海 fits, so skip it.
    lead = row.cell_at(0, 0)
    assert lead is not None and lead.attrs == 0
    row.restyle(0, 0, row.width, 1, bg=0x225588, opacity=128, add=Attr.BOLD)
    tail = row.cell_at(1, 0)
    assert tail is not None and tail.attrs == Attr.BOLD
    assert detail.inset(10, 0).text(0, 0, "hidden") == 0
```

- Use nonnegative cell coordinates. Nested views clip to their parent. `inset(dx, dy)` trims opposite edges equally. Empty views draw nothing. Use `Region(id, *row.bounds)` to pass the absolute rectangle to `Focus`.
- `fill`, `text`, `label`, `button`, `checkbox`, `progress` and `cell_at` use local coordinates. `text` stops before a glyph that cannot fit. `label` reserves room for an ellipsis. Overwriting half of an existing wide glyph clears its other half to keep the row valid.
- On a view or the full screen, `restyle(x, y, width, height, *, fg=None, bg=None, opacity=255, add=0, remove=0)` skips partial glyphs and pending image cells. It preserves the text cursor. Omitted colors stay unchanged. Opacity from 0 to 255 affects colors only. Attributes are removed before adding. Repaint the base before repeating a translucent overlay.
- Recreate views after resizing. A view expires when its screen closes or its `App` or `TestScreen` draw callback returns. Keep the `bounds` tuple if you need coordinates later. Accessing an expired view raises `RuntimeError`.

## Cache a cell background

Capture expensive cell drawing once, then restore it before each overlay. This example reuses a static chart after its source screen closes.

```python
from tidal import Tidal

with Tidal(24, 3) as chart:
    chart.label(0, 0, 24, 1, "Latency")
    chart.progress(0, 1, 24, 0.75)
    base = chart.capture_layer()

with base, Tidal(26, 5) as ui:
    plot = ui.view(1, 1, 24, 3)
    for x in (8, 16):
        plot.draw_layer(base)
        plot.text(x, 1, "│")  # Move the cursor without leaving a trail.
    previous = plot.cell_at(8, 1)
    assert previous is not None and previous.text != "│"
    print(ui.snapshot())
```

- Both screens and canvases support `capture_layer(x=0, y=0, width=None, height=None)`. The immutable copy owns its cells, so it can outlive a draw callback. `layer.bounds` records the clipped absolute source rectangle. `layer.width` and `layer.height` are its dimensions.
- `draw_layer(layer, x=0, y=0, width=None, height=None, *, source_x=0, source_y=0, skip_spaces=False)` draws without scaling. Destination coordinates are local to the screen or canvas. Source offsets start at the layer’s top left. Partial wide glyphs are skipped. `skip_spaces=True` preserves the destination under plain spaces, even colored ones. Spaces with combining marks still draw. The input cursor stays in place.
- Rebuild the layer when the size, content or theme changes. Pending high-resolution image cells cannot be captured. Cache the cell rendering on a separate `Tidal` screen if needed. Use and close each layer on its creating thread with the same native library. In `run_async`, register it with `stack.enter_context(chart.capture_layer())` in the UI factory.

## Fit keyboard shortcuts in one row

```python
from tidal import Hint, Tidal, measure_hints

items = [Hint("Enter", "Open", "", 10), Hint("?", "Help"), Hint("q", "Quit", "")]
with Tidal(10, 1) as ui:
    row = ui.hints(1, 0, 8, items, pressed=2)
    assert row == measure_hints(items, 8)
    assert ui.snapshot() == " Enter  q "
    assert row.hit(7) == 2 and row.hit(5) is None
```

On a screen or canvas, `hints(x, y, width, items)` replaces one row. Higher `priority` (0–255) fits first, with earlier entries winning ties. Visible hints keep their original order. Set `compact` to a shorter label, `""` to allow a bare key or `None` to require the full label. The preferred `gap` defaults to two cells and can shrink to one. Both functions accept `align="left"`, `"center"` or `"right"`. Use up to 64 hints and 1 MiB of UTF-8 text in total.

`row.shown` counts visible hints. `row.width` includes gaps and excludes alignment padding. Each original item has a span with local `x`, `width` (zero when hidden) and `compact`. For clicks, check the screen row and call `row.hit(event.x - origin_x)` using the absolute start of the hints area. This returns an original zero-based index or `None`. Recompute on resize and cancel a pending click if its target moves or changes.

The caller handles input. Pass `pressed=index` for feedback without moving hints. Use `theme=...` or supply `key_fg`, `key_bg`, `key_attrs`, `label_fg`, `label_bg` and `label_attrs` individually.

### Click a hint without moving keyboard focus

Use `pointer_only=True` for a shortcut that already has a keyboard alternative. This example routes both **F1** and a click to Help while the search field keeps keyboard focus.

```python
from tidal import Field, Focus, Hint, KeyEvent, MouseEvent, Region, Tidal, measure_hints

with Field("sea") as search, Focus() as focus, Tidal(16, 2) as ui:
    items = [Hint("F1", "Help")]
    span, = measure_hints(items, ui.width).spans
    hint = Region(2, span.x, 1, span.width, 1, capture=True, pointer_only=True)
    focus.sync(ui, [Region(1, 0, 0, ui.width, 1), hint])
    search.draw(ui)
    ui.hints(0, 1, ui.width, items, pressed=0 if focus.pressed == hint.id else None)

    def wants_help(event):
        route = focus.route(event)
        return focus.confirmed == hint.id or (route.target == 1 and event == KeyEvent("f1"))

    assert wants_help(KeyEvent("f1"))
    assert not wants_help(MouseEvent("left", "press", 0, 1))
    assert wants_help(MouseEvent("left", "release", 0, 1))
    assert focus.current == 1
```

Pointer-only regions participate in `hit()` and `bounds()`. They skip Tab navigation, reject `focus.set()` and never receive keyboard activation. Set `capture=True` for held feedback and release-inside confirmation. A change of keyboard owner, a modal switch or motion with no button down cancels the gesture.

## Split a list and preview

**Source checkout after v2.0.0.** The released wheels lack `DesignSystem`, the workspace controls and `HintBarOptions`. [Build the Python module and native libraries together](#install-directly-from-a-checkout). The example prints two frames without opening a terminal. Hill stays selected when the preview disappears below 80 columns. Save the code as `routes.py` at the repository root. After building, run `PYTHONPATH=bindings/python python3 routes.py` in a POSIX shell. In Windows Command Prompt run `set PYTHONPATH=bindings\python` and then `python routes.py`.

```python
from tidal import Attr, DesignSystem, Hint, HintBarLayout, HintBarOptions, PartPatch, Theme, Tidal

theme = Theme.preset("harbor")
system = DesignSystem(theme=theme, styles=(PartPatch("title", add=Attr.ITALIC),))
items = [Hint("Enter", "Open", "", 10), Hint("?", "Help"), Hint("q", "Quit", "", 9)]
options = HintBarOptions(theme=theme, primary=0, trailing=1, gap=2, keep_gap=True)


def draw(ui: Tidal, selected: int) -> HintBarLayout:
    stops = (("Bay", "D5", 26), ("Hill", "A2", 18), ("Port", "B2", 33))
    ui.clear(theme.bg)
    bottom = ui.height - 1
    panes = system.split((0, 0, ui.width, bottom))
    body = ui.workspace_panel(*panes.list, "Routes", system=system)
    routes = ui.view(*body)
    for y, (name, gate, minutes) in enumerate(stops):
        active = y == selected
        routes.workspace_row(0, y, body.width, 1, name, meta=gate if active else "",
                             selected=active, focused=active, system=system)
    if panes.detail is not None:
        name, gate, minutes = stops[selected]
        preview = ui.workspace_panel(*panes.detail, name, system=system)
        ui.workspace_heading(*preview, f"Gate {gate}", meta=f"{minutes} min", system=system)
    return ui.hint_bar(0, bottom, ui.width, 1, items, options)


for width in (80, 36):
    with Tidal(width, 6) as ui:
        bar = draw(ui, selected=1)
        assert "A2" in ui.snapshot()
        assert ("Gate A2" in ui.snapshot()) == (width >= 80)
        key = bar.slots[0].key
        assert bar.hit(key.x, key.y) == 0
        print(ui.snapshot())
```

`workspace_panel` returns the inner rectangle in screen coordinates. Use `ui.view(*body)` on the root screen, then draw rows with local coordinates. For the opposite narrow view, pass `detail_only=True` to `split` and skip drawing the list when `panes.list.width == 0`. Keep the selection in your app. To focus the preview, clear the selected row's `focused` flag and leave `selected` set.

The shortcuts describe actions. In a live app, route keyboard input and clicks yourself. For a click on the bottom row use `bar.hit(event.x, 0)`. It returns the original item index or `None`. Refresh the layout on resize.

### Keep counts readable on a narrow screen

With this checkout, import `StatusFact` from `tidal` and try `facts = [StatusFact("4 errors", "4 err", part="danger", priority=9), StatusFact("東京 1/4", "1/4", trailing=True, priority=10)]`. At ten columns, `ui.workspace_status(0, 0, 10, 1, facts, system=system)` draws `4 err  1/4`. At three columns only `1/4` remains. Higher priorities fit first. Set `reserve_cells` to keep the next phrase still as a count grows. Reservations apply only when they all fit.

Use `system.measure_status((0, 0, 10, 1), facts)` to plan the same row without drawing. Both calls return a tuple of `StatusSlot` values in input order. Each slot reports its `form` (`"full"`, `"short"` or `"hidden"`) and absolute text `bounds`. Hidden bounds are all zero. Painting clears only the first row, with no inset. Supply up to 64 single-line phrases totaling at most 1 MiB of UTF-8 including short forms.

## Style and wrap shortcuts

These bar APIs require this checkout. With a **v2.0.0 wheel**, use [single-row hints](#fit-keyboard-shortcuts-in-one-row).

```python
from tidal import Hint, HintBarOptions, Theme, Tidal, measure_hint_bar

items = [Hint("↵", "開く", "", 10), Hint("?", "Help"), Hint("q", "Quit", "")]
theme = Theme.preset("harbor")
options = HintBarOptions(variant="floating", primary=0, trailing=2, wrap=True,
                         theme=theme, key=theme.style("keycap"), disabled=(1,))
with Tidal(34, 6) as ui:
    bar = ui.hint_bar(1, 1, 32, 4, items, options)
    assert bar == measure_hint_bar(items, 32, 4, options)
    key = bar.slots[0].key
    assert bar.hit(key.x, key.y) == 0
    print(ui.snapshot())
```

Here `primary=0` accents the first key and label without selecting them. `trailing=2` starts a right-aligned group at Quit, keeping earlier items on the left. It overrides `align`. Both indices are zero-based.

By default the gap can shrink to one cell. Use `HintBarOptions(gap=2, keep_gap=True)` to keep at least two cells between shortcuts on the same line. At three columns, `[Hint("x"), Hint("q", priority=10)]` then shows only `q`. At four columns both fit. Captions may shorten or lower-priority items may disappear. A wider separator can use more space if it fits. A zero gap requests the default two cells. The same options work for cell and pixel bars.

To keep the next shortcut in place as `P Play` changes to `P Pause`, use `HintBarOptions(reserve=(7,))`. Each entry sets a preferred content width in cells before padding, in original item order. Supply at most one integer from 0 to 8192 per item. Zero and omitted entries use the natural width. The extra space is outside the click target. When space is tight, the bar drops all reservations together to keep actions and captions visible.

Choose `minimal`, `keycaps`, `segmented`, `floating` or `toolbar`. The last two need at least three and two rows respectively, falling back to keycaps when short on space. Read `bar.variant`, `bar.gap`, `bar.padding` and `bar.frame` for the actual layout. `bar.background` is the resolved 0xRRGGBB underlay. Padding surrounds the item. Keycaps also pad the key before its label. Set `padding=0` to remove it or `separator=""` to remove dividers. The separator counts toward the shared 1 MiB text limit.

Use `bar.hit(event.x - origin_x, event.y - origin_y)` with the absolute origin of the area passed to `hint_bar`. It skips gaps, hidden items and disabled items. Each slot has local `bounds` for clicks, a `cap` including any key padding, text rectangles `key` and `label`, and a preceding `separator`. Add the origin to visible bounds when building absolute `Region` values. Pass original zero-based indices for `hovered`, `selected`, `focused` and `pressed`. Update options with `dataclasses.replace` to change feedback without moving targets.

`Theme.preset` accepts `default`, `dusk`, `high_contrast_dark`, `high_contrast_light`, `paper` or `harbor`. Use `theme.style("control", focused=True)` for custom controls. Override a bar's `key`, `label`, `surface` or `divider` with a role style or a complete `Style(fg, bg, attrs)`. These helpers and bars require a matching native library. Older builds still support the original one-row API.

### Bind keys to actions

Use one immutable `Shortcuts` object per screen or dialog. This requires the Python module and native library from this checkout. Older libraries raise `NotImplementedError` when you create a scope.

```python
from tidal import KeyEvent, Shortcut, Shortcuts, Tidal

save = KeyEvent("char", "s", ctrl=True)
keys = Shortcuts([
    Shortcut("save", save, "Save", priority=10),
    Shortcut("delete", KeyEvent("delete"), "Delete", disabled=True),
    Shortcut(caption="↑↓", label="Move"),
    Shortcut("quit", KeyEvent("escape"), "Quit", pointer=False),
])

with Tidal(56, 2) as ui:
    bar = keys.draw(ui, 0, 1, ui.width, 1)
    assert keys.match_unhandled(save) == "save"
    assert keys.action_at(bar.hit(0, 0)) == "save"
    print(ui.snapshot())
```

Offer keys to the focused editor first. While the window is focused, pass declined events to the active scope’s `match_unhandled(event)`. It matches code, character, case and modifiers exactly. A `caption` changes only the displayed key. Hidden bindings still work. Set `disabled=True` on a `Shortcut` to disable both keyboard and pointer input. A reminder without a key or action never fires.

For a left click, use `bar.hit` with local coordinates on press and release. Pass the index to `action_at` only if both hits agree. Cancel pending clicks on focus loss, resize or a change of scope. `pointer=False` keeps a command keyboard-only. The [Git hunk review example](../../examples/git_review_stage.py) uses this for confirmation. Reuse `keys.hints` and `disabled=keys.disabled` in a [full guide](#page-through-full-shortcut-labels).

### Page through full shortcut labels

Reuse the footer’s hints to show every full label in input order, including hidden shortcuts. This example shows the second page above the bar. The app handles the keys. With an older native library, guide calls raise `NotImplementedError`.

```python
from tidal import GuidePosition, Hint, HintBarOptions, Tidal, measure_hint_guide

items = [Hint("o", "Open selected file", "Open"), Hint("s", "Save changes", "Save"),
         Hint("?", "Show all shortcuts", "Help"), Hint("q", "Quit editor", "Quit")]
bar = HintBarOptions(disabled=(1,))
with Tidal(28, 3) as ui:
    ui.hint_bar(0, 2, 28, 1, items, bar)
    page = measure_hint_guide(items, 28, 2, first=GuidePosition(), disabled=bar.disabled)
    page = ui.hint_guide(0, 0, 28, 2, items, first=page.page_down, disabled=bar.disabled)
    assert (page.first.item, page.end) == (2, 4)
    print(ui.snapshot())
```

Pass `page.previous`, `page.next`, `page.page_up`, `page.page_down`, `GuidePosition()` or `page.last` as `first` on the next draw. Keep the requested position while resizing. A hidden pane has no visible rows and reports a zero position. Each position is a zero-based `(item, line)` pair. Only a shortcut taller than the viewport scrolls by line. Measure at height zero for `total_rows`.

On a screen or canvas, the guide clears its clipped area. `label_x` is the local label column, or zero for stacked keys and labels. Set `gap` and `min_label` in cells (defaults 2 and 12). Pass `system=DesignSystem(...)` to style keys with `title` and labels with `body`. The limit is 64 hints and 1 MiB of UTF-8 including compact text.

### Present live shortcuts

Keep a dedicated `PixelSurface(1, 1)` open across frames with `App(images="auto")`. In the draw callback, use `bar = pixels.present_hint_bar(ui, 0, 0, ui.width, 3, items, options)`. Pass a screen or a canvas. The call draws ordinary cells first and returns their `HintBarLayout`. Use the same local cell coordinates for clicks on either rendering.

The surface is resized and reused for an optional high-resolution overlay. Cell-only terminals, missing glyphs, an active pixel clip or later edits that conflict with the overlay keep the readable shortcuts. Headless snapshots always contain the text.

### Draw a pixel bar with a cell fallback

This example uses the [shortcut bar APIs](#style-and-wrap-shortcuts) from **this checkout**.

```python
from tidal import Hint, HintBarOptions, PixelSurface, Tidal

items = [Hint("S", "保存"), Hint("Q", "Quit")]
options = HintBarOptions(variant="keycaps")
with PixelSurface(240, 24) as pixels, Tidal(24, 1) as ui:
    bar = pixels.hint_bar(0, 0, 240, 24, items, options)
    if bar is None:
        ui.hint_bar(0, 0, 24, 1, items, options)
        print(ui.snapshot())
    else:
        print(bar.rect(bar.cells.slots[0].bounds))
```

A missing glyph or text too small to draw returns `None` and leaves every pixel intact. Use a list or tuple so you can draw the same shortcuts again. A successful layout with `bar.cells.shown == 0` has no visible shortcuts. For other scales, pass `cell_width` and `cell_height` (defaults 10 and 24) and divide each pixel dimension by its cell size, rounding down for the fallback.

`bar.cells` holds the same local geometry as the cell version. `bar.rect(local)` projects a rectangle into absolute surface pixels before clipping. Use `bar.hit(x, y)` with absolute pixels for input. It respects the clip in effect when you drew the bar, even after you exit `with pixels.clip(...)`.

### Navigate a toolbar with arrow keys

`route()` leaves arrows available to editors, sliders and other controls. Call `move_focus(event.code)` only when the focused control delegates the key to navigation. For example, let two toolbar buttons share unmodified Left and Right.

```python
from tidal import Focus, KeyEvent, Region, Tidal

with Focus() as focus, Tidal(18, 1) as ui:
    focus.sync(ui, [Region(1, 0, 0, 8, 1), Region(2, 10, 0, 8, 1)])

    def navigate(event):
        route = focus.route(event)
        if route.target in (1, 2) and event in (KeyEvent("left"), KeyEvent("right")):
            return focus.move_focus(event.code)
        return False

    assert focus.neighbor("right") == 2 and focus.current == 1
    moved = navigate(KeyEvent("right"))
    assert moved and focus.current == 2
```

`neighbor(code)` previews an eligible ID or `None` within the current scope. It uses the last synced, clipped rectangles and prefers aligned targets beyond the requested edge. Navigation never wraps. Redraw when `move_focus` returns `True`.

## Color a reading and scroll its details

```python
from tidal import Attr, Tidal, color_scale, ink, wrapped_height

scale = color_scale([0x17546B, 0xFFB441], 101)
details = "Drive 2\nBack up data today"
with Tidal(12, 3, mode="indexed") as ui:
    bg = scale[85]
    fg = ink(bg, 0, 0xFFFFFF, ui.mode)
    ui.text(0, 0, "85%", bg=bg, fg=fg, attrs=Attr.BOLD)
    assert wrapped_height(details, ui.width) == 3
    rows = ui.wrapped_text(0, 1, ui.width, 2, details, offset=1)
    assert rows == 2
    print(ui.snapshot())
```

Build the scale once outside the draw loop. It samples 1–256 evenly spaced RGB stops in OKLab and returns a list of 1–65,536 RGB values. `ink(bg, dark, light, mode)` chooses the higher contrast using RGB or the standard xterm palette. Ties and mono use `dark`. Check `contrast_ratio(a, b, mode)` for a threshold. It returns `None` in mono.

Measure with the clipped width (0–8192) and optional `max_rows`. Both calls take up to 1 MiB of plain UTF-8 (`str` or `bytes`) and default to `wrap="word"`. Use `wrap="glyph"` on both to keep indentation. `offset` skips wrapped rows, including blank ones. A glyph too wide for the area becomes `…`. Clear old text before repainting because unused cells stay unchanged.

For mixed East Asian and Latin text, pass `wrap="prose"` to both calls. At six cells wide, `海「空」へ` displays as three rows, `海`, `「空」` and `へ`. This mode keeps common closing punctuation and small kana off the start of a row when possible. It falls back to a hard break when space runs out. Use the same option with `Document`, `Document.reflow()` and [`TextArea`](#wrap-a-draft-to-fit-a-narrow-pane).

### Preview an accent in RGB and indexed mode

```python
from tidal import Oklch, indexed_color

accent = Oklch(l=0.6, c=0.2, h=90)
assert not accent.in_gamut()
rgb = accent.to_rgb()
assert rgb == 0x9D7C00
mapped = indexed_color(rgb)
assert (mapped.index, mapped.color) == (136, 0xAF8700)
```

`Oklch.from_rgb(rgb)` returns lightness from 0 to 1, nonnegative chroma and hue in degrees. Grays have zero chroma and hue. `to_rgb()` wraps hue, clamps lightness and negative chroma, and reduces chroma as needed to fit sRGB. It treats nonfinite components as zero. `in_gamut()` rejects nonfinite components.

For a chroma slider, `Oklch.max_chroma(l, h)` gives the end of the continuous range starting at gray. Near blue, a higher chroma can be in gamut again. Test individual colors with `in_gamut()`. `indexed_color(rgb)` uses the standard xterm palette entries 16–255.

## Display a colored log line and inspect the result

Use `ansi_line()` for a log with ANSI styling. Ordinary `text()` keeps its existing behavior.

```python
from tidal import Attr, Tidal

line = "\x1b[1m海\x1b[0m ok"
with Tidal(12, 1) as ui:
    width = ui.ansi_width(line)
    drawn = ui.ansi_line(0, 0, line, colors="foreground")
    assert drawn == width == 5
    lead, tail = ui.cell_at(0, 0), ui.cell_at(1, 0)
    assert lead is not None and lead.attrs & Attr.BOLD
    assert tail is not None and tail.width == 0
    ui.set_text_cursor(width, 0)
    assert ui.text_cursor == (5, 0)
    ui.clear_text_cursor()
```

Both methods take `str` or UTF-8 `bytes` up to 1 MiB and stop at the first LF. Tabs advance to the next `tab_stop` (default 4, range 0–255, zero means one). `ansi_width()` measures the full line. `ansi_line()` skips `scroll` cells, draws up to `max_width` cells and returns the count drawn. A clipped half of a wide character becomes a styled space.

The parser skips terminal commands and hyperlink URLs, keeping the visible link label. It never forwards escape sequences from the input. **Styles can still hide or disguise text.** The default `colors="all"` accepts supported SGR colors and attributes. `"foreground"` protects the base background and reverse setting. For untrusted logs, use `colors="plain"` with your own `fg`, `bg` and `attrs`.

On both `Tidal` and `TestScreen`, `cell_at(x, y)` and `text_cursor` inspect the grid without committing a frame. A `Cell` is an immutable copy with `text`, `width`, original RGB `fg` and `bg`, and `attrs`. A continuation column has empty text and width zero. Coordinates must be nonnegative. A position beyond the grid or under a pending high-resolution image returns `None`. The requested cursor is an in-grid `(x, y)` or `None`. Both `ui.clear()` and `ui.clear_text_cursor()` hide it.

### Scroll and search a long log line

Use the module and native library from [this checkout](#install-directly-from-a-checkout). With the released v2.0.0 wheel, use `ansi_line()`.

Create an `IndexedLine` once per record and reuse it as you pan. It copies the first line of a string or arbitrary bytes (1 MiB total input limit). You can measure and search it without a screen. Here the match starts after a tab and crosses a color reset.

```python
from tidal import Attr, IndexedLine, Style, Tidal

raw = "trace\t\x1b[31m東京\x1b[0m FAILED retry"
with IndexedLine(raw) as line, Tidal(12, 2) as ui:
    hit = line.find("東京 failed")
    assert hit is not None and line.width == 25
    line.draw(ui, colors="plain", ellipsis=True)
    line.draw(ui.view(0, 1, 12, 1), scroll=hit.start, colors="plain",
              highlight=hit, highlight_style=Style(0, 0xFFCC88, Attr.BOLD), ellipsis=True)
    assert ui.snapshot().splitlines()[1] == "東京 FAILED…"
```

`find()` returns the first visible match using Unicode simple case folding. Use `line.find("FAILED", case_sensitive=True, backward=True)` for the last exact match. Either option works independently and requires the matching native library. A library with only the original index API raises `NotImplementedError` for nondefault searches. Tabs match spaces. Pass up to 512 UTF-8 bytes. An empty query or a miss returns `None`. The `AnsiMatch(start, end)` gives display columns before scrolling, with `end` excluded.

`draw()` returns cells written. Omit `highlight_style` to swap the base colors and clear attributes on a match. `ellipsis=True` marks right clipping with `…`. With this checkout’s module and a native library that lacks indexing, constructing an index raises `NotImplementedError`.

## Review a patch without opening a terminal

Pass a unified UTF-8 patch to `DiffView`. This example searches the supplied text and prints a snapshot. It reads no files and runs no Git commands.

```python
from tidal import DiffView, Theme, Tidal

patch = """--- a/retry.py
+++ b/retry.py
@@ -1,2 +1,2 @@
 def retry():
-    limit = 3
+    limit = 5
"""
theme = Theme.HIGH_CONTRAST_LIGHT
with DiffView(patch, split=True) as review, Tidal(80, 6) as ui:
    ui.markdown(0, 0, ui.width, 1, "# Staged changes", theme=theme)
    found = review.find("limit = 5")
    review.draw(ui.view(0, 1, ui.width, 5), theme=theme)
    assert found and review.info.selected == 3
    assert review.info.additions == review.info.deletions == 1
    print(ui.snapshot())
```

- Keep the view open across paints. `review.info` gives patch counts, the selected unified row and hunk (zero-based, `None` on an empty patch), the horizontal offset in cells and the effective split after drawing. `review.set_split(True)` requests paired lines. Below 72 columns the viewer uses unified rows. `select_row(i)` always addresses the unified patch, including hunk headers and notes.
- `find(query, backward=False)` selects and highlights the next matching context or changed line, using Unicode simple case folding and wrapping once. Redraw even on a miss. A miss and `clear_match()` remove highlighting without moving.
- Call `review.handle(event)` for keyboard navigation and redraw when it returns true. Use arrows, Page Up/Down, Home/End, **n** and **p** for hunks, or **0** for the left edge. On a left press, call `review.select_at(event.x, event.y)` with absolute screen coordinates from the most recent draw. In split mode the right pane selects the added line.
- `review.draw(ui, x, y, width, height)` accepts a screen or a local canvas. Choose `theme=...` for your own palette or `dusk=True` for syntax highlighting, inline changes and a hunk overview. Patches are copied and limited to 8 MiB, 100,000 rows and 10,000 hunks.
- `ui.markdown(x, y, width, height, text, offset=0, theme=None)` clears its area and paints a Markdown subset including headings, lists, quotes and fenced code blocks. It returns visible rows painted. The offset counts wrapped rows at the current width. Input is limited to 1 MiB.

### Attach a comment to a patch row

With a matching build from this checkout, `review.row(index)` returns a frozen `DiffRow` without changing the selection or search highlight. Even in split view, the old and new sides have distinct unified indices. Keep comments keyed by index for the lifetime of this patch.

```python
from tidal import DiffView

patch = "--- a/retry.py\n+++ b/retry.py\n@@ -8 +8 @@\n-limit = 3\n+limit = 5\n"
comments = {}
with DiffView(patch, split=True) as review:
    review.find("limit = 5")
    index = review.info.selected
    row = review.row(index) if index is not None else None
    if row is not None and row.kind == "added":
        comments[row.index] = (row.path, row.new_line, "Why five attempts?")

assert comments[2] == ("b/retry.py", 8, "Why five attempts?")
```

`index` and `hunk` start at zero. `old_line` and `new_line` start at one and are `None` on a missing side. For `context`, `added` and `removed`, `text` omits the leading marker. A `header` or `note` keeps its prefix. Line endings are stripped. The copied strings survive closing the view. Treat `path` as a patch label, such as `a/retry.py` for a deletion or `(patch)` without file headers. Do not open it as a file or write either string directly to a terminal. Both may contain NUL or control characters.

The method returns `None` past the end. Older libraries raise `NotImplementedError` for this method.

## Run an interactive app

Try `python3 bindings/python/preview.py -i` in a terminal. Add a PNG path to view it. Press **f** or click to change the fit, **m** to switch to the mode named in the footer, and **q** to quit. To build your own app, save the following as `counter.py`. Redirecting its output produces a plain snapshot.

```python
import sys
from tidal import Action, App, KeyEvent, MouseEvent, Tidal

count = 0

def draw(ui):
    ui.clear()
    ui.text(0, 0, f"Count {count}   Enter or click   Esc quit")

def on_event(event):
    global count
    if event == KeyEvent("escape"):
        return Action.QUIT
    if (event == KeyEvent("enter") or
            (isinstance(event, MouseEvent) and event.kind == "press" and event.button == "left")):
        count += 1
        return Action.REDRAW

if sys.stdout is None:
    raise SystemExit("stdout is unavailable")
if sys.stdin is not None and sys.stdin.isatty() and sys.stdout.isatty():
    with App(mouse=True, handle_signals="cli") as app:
        app.run(draw, on_event)
    if app.termination_signal is not None:
        raise SystemExit(128 + app.termination_signal)
else:
    with Tidal(40, 1) as ui:
        draw(ui)
        print(ui.snapshot())
```

- `App` reserves the terminal when the context opens and restores it on exit, including callback exceptions. Run once on the entering thread. Keep prints outside the block. An unavailable or busy terminal raises `OSError`.
- `draw(ui)` receives a borrowed, automatically resized screen. Paint a full frame and return `None`. Closing or resizing it in `draw` raises `RuntimeError` in both `App` and `TestScreen`. The loop handles presentation and closes the screen on context exit. If terminal restoration also fails, the original callback exception remains catchable, with the cleanup failure attached as a note or chained exception.
- `on_event` receives a `KeyEvent`, `MouseEvent`, `FocusEvent` or complete `PasteEvent`. It returns `Action.REDRAW`, `Action.QUIT`, `Action.IGNORE` or `None`. The default paste limit is 65,536 bytes. Set `max_paste_bytes` up to 1 MiB, check `event.truncated`, and treat pasted bytes as data. Exit discards an incomplete paste.
- Ticks are off by default. Pair `App(tick_ms=250)` with `app.run(draw, on_event, on_tick=update)` for periodic updates while focused. The first tick runs before the first draw. Losing focus pauses ticks, and regaining it triggers an immediate tick before repainting. `update()` returns the same actions as the event handler.
- Ctrl+C normally exits before `on_event`. To use it for copy, clear or cancel, pass `quit_on_ctrl_c=False` to both `App` and `TestScreen`. Handle `KeyEvent("char", "c", ctrl=True)` and keep another exit key, such as Esc. This works in an asyncio worker too. Pasted Ctrl+C stays in `PasteEvent` except for the [stalled paste gesture](#exit-a-standalone-cli-on-posix-signals) in `"cli"` mode. The option does not intercept process signals or change task cancellation.
- EOF ends the loop. A worker can call `app.stop()` to wake an idle session. By default `App` leaves process signals to the host. The native input wait returns to Python at least every 200 ms when idle.
- `Mode.detect()` reads the default color hints. Nonempty `NO_COLOR` or `TERM=dumb` selects mono. Truecolor `COLORTERM` or nonempty `WT_SESSION` takes precedence over a `-256color` TERM suffix. Otherwise the default is RGB. Pass `mode="mono"`, `"indexed"` or `"rgb"` to override.
- By default `App()` requires interactive stdin and stdout. Use `App(controlling_tty=True)` to keep both streams free for pipes. It opens the foreground `/dev/tty` on Linux and macOS or the process’s existing `CONIN$` and `CONOUT$` on Windows. A detached process gets `OSError`. Tidal never allocates a new console.
- Only Linux and macOS support `inline_rows=1..8192`. This reserves rows below the prompt and requires mouse input off. On Windows, leave `inline_rows=0` for full-screen operation.

### Ignore input while another window is active

With the Python module and native library from **this checkout** (after v2.0.0), pass `focused_input=True` to `App`, `run_async` or `TestScreen`. These default to `False`. The standalone `pick` and `pick_many` helpers always filter in Python and need no extra option. If an older native library rejects the option, opening the session raises `OSError`.

```python
from tidal import Event, FocusEvent, KeyEvent, TestScreen

seen: list[Event] = []
with TestScreen(20, 2, lambda ui: None, seen.append, focused_input=True) as screen:
    screen.send(FocusEvent(False))
    screen.send(KeyEvent("enter"))
    screen.send(FocusEvent(True))
    screen.send(KeyEvent("down"))
    assert seen == [FocusEvent(False), FocusEvent(True), KeyEvent("down")]
```

The loop drops keys, mouse events and pasted input between the terminal's focus reports. Both focus events and worker notifications still arrive. Cancel local drag previews on focus loss. Held motion and releases require a matching button press since the last focus loss or unheld mouse movement. Terminal support for focus reporting varies.

On Windows a console can report focus loss partway through a paste. With `focused_input=True`, a blur after the complete paste opener sets `event.paste_interrupted`. No partial text reaches your handler. Pass the blur to the active picker, field or text area with `control.handle(event)` so a following Enter cannot confirm the previous value. Move to another choice or edit the field to recover. You can reproduce this with `screen.feed(b"\x1b[200~ber")`, `screen.send(FocusEvent(False))`, `screen.send(FocusEvent(True))` and `screen.feed(b"ry\x1b[201~\r")`. An escape sequence inside the text itself stays part of the paste.

The built-in Ctrl+C exit still works. With `quit_on_ctrl_c=False`, Ctrl+C follows the same rule as other keys. The [stalled paste gesture](#exit-a-standalone-cli-on-posix-signals) remains independent. For a change of dialog or document within the same terminal, use [`focus.invalidate()`](#route-focus-and-modal-input).

### Request a frame while a value is changing

Use the same draw callback with `App` or a manual clock. Create each `Transition` on the UI thread. Calling `retarget` with the same target, duration and curve keeps the original timeline. A new target starts at the current interpolated value.

```python
from tidal import Bezier, TestScreen, Tidal, Transition

level = Transition(0)

def draw(ui: Tidal) -> None:
    ui.clear()
    frame = ui.frame_info()
    if frame is None:
        ui.progress(0, 0, ui.width, 1)
        return
    level.retarget(frame.seconds, 1, 0.4, Bezier.LINEAR)
    sample = level.sample(frame.seconds, frame.reduced_motion)
    ui.progress(0, 0, ui.width, sample.value)
    if sample.active:
        ui.request_frame(60)

with TestScreen(20, 1, draw, lambda event: None) as screen:
    screen.advance(0.2)
    assert screen.requested_fps == 60
    screen.advance(0.2)
    assert screen.requested_fps is None
```

`ui.frame_info()` returns monotonic seconds, focus and reduced motion during a draw. It returns `None` on a standalone surface, outside a draw or with an older app runtime. Use `Bezier.EASE` (default), `EASE_IN`, `EASE_OUT`, `EASE_IN_OUT`, `LINEAR` or a custom `Bezier(x1, y1, x2, y2)`. Call `curve.at(progress)` to evaluate it directly.

`ui.request_frame(fps=60)` schedules **one** more draw without enabling ticks. The fastest request in a draw wins (1–240 fps). An earlier redraw replaces it. Requests return `False` while unfocused or when either `TIDAL_REDUCED_MOTION` or `REDUCE_MOTION` is `1`, `yes`, `true` or `on`. Time keeps advancing while unfocused. Sampling with reduced motion settles at the target immediately.

For a busy log or pointer stream, pass `max_redraw_fps=30` to `App`, `run_async` or `TestScreen` with a matching source build. The app still handles each event. When several handlers request a redraw, the next eligible frame shows the latest state. The cap also applies to scheduled frames. Idle apps stay idle. Resize and focus transitions draw immediately. Use 1–240 or leave the default 0 for uncapped input.

In a test, `screen.feed(...)` still reports the requested action. Call `screen.advance(0.034)` to cross a 30 fps deadline before checking the snapshot. A single advance draws at most one frame, even after a long pause. See the [manual clock tests](tidal_tests/app.py).

### Exit a standalone CLI on POSIX signals

On Linux or macOS, opt in on the main thread when your command owns the process. The counter, snippets editor, image preview and color picker use this pattern. The following block uses `App`, `draw` and `on_event` from the [interactive counter](#run-an-interactive-app). They exit with status 143 on SIGTERM or 129 on SIGHUP. Check the reason **after** leaving the block, before printing a result or treating the exit as confirmation.

```python
from typing import Callable, Optional
from tidal import Action, App, Event, Tidal

def run_cli(draw: Callable[[Tidal], None],
            on_event: Callable[[Event], Optional[Action]]) -> None:
    with App(mouse=True, handle_signals="cli") as app:
        app.run(draw, on_event)
    if app.termination_signal is not None:
        raise SystemExit(128 + app.termination_signal)
```

- On all supported platforms, `handle_signals="cli"` requires the matching native library. If a bracketed paste stalls, wait at least 500 ms without input and press Ctrl+C alone. Windows requires a native Ctrl+C key event. Even with `quit_on_ctrl_c=False`, the session ends and discards the unfinished paste. This leaves `app.termination_signal` at `None`. Keep the default if every Ctrl+C during a slow paste must remain data.
- On POSIX, `SIGTERM` and `SIGHUP` request a normal return from `run()`. The first handled signal number remains in `app.termination_signal`, otherwise it is `None`. `SIGWINCH` requests a full repaint even if the terminal returns to its previous size during a callback. The process's `SIGINT` handler is unchanged.
- Use the matching native library for interruption-safe startup. It stores the terminal and wake handles before returning to Python. If `KeyboardInterrupt` arrives at that boundary, `App` can still restore the terminal. Older libraries missing `tidal_app_open_into` have a brief interruption window during entry.
- `"cli"` also reserves Python's signal wakeup fd while the session is open. With a matching library, a private nonblocking pipe lets a blocked terminal write see the signal while Python is outside the interpreter. No helper thread runs. Another owner of the wakeup fd prevents entry. On Windows `"cli"` leaves signals alone.
- The existing `handle_signals=True` on POSIX installs the same handlers without touching the wakeup fd. It processes signals on return to Python, so an ongoing native write may delay exit.
- Both options temporarily replace Python handlers and default or ignored dispositions for these three signals. They restore them on exit, including startup and callback failures. Previous handlers are not chained. Python's `signal.signal()` can reset system call restart settings. An unknown native handler prevents entry.
- Keep the default in embedded applications and asyncio. Opting in on POSIX from a worker thread or a running asyncio loop raises `RuntimeError`. Neither mode manages job control. Allow running callbacks to finish. A forced stop, `SIGKILL` or a disconnected terminal can prevent cleanup.

### Wake the UI from a worker

Start producers **after entering** `with app:`. Only `app.notify()` and `app.stop()` can be called from other threads. Publish a result to a bounded queue first, then call `app.notify()`. In `app.run(draw, on_event, on_wake=receive)`, the synchronous `receive()` runs on the UI thread even when unfocused. It can run before the first draw. Return the same actions as `on_event`.

- Notifications coalesce. Accept an empty queue, drain a bounded batch without waiting and call `app.notify()` again if more work remains.
- `app.stop()` asks the loop to finish even if it is waiting to write a frame on Linux or macOS with a private terminal descriptor. The current callback can finish. A fully blocked terminal might refuse the display reset. Keep the `with` block so the library can restore input settings and report a cleanup failure as `OSError`.
- `True` means the wake was signalled. Exit can still win. `False` means the session has yet to open, was stopped or has finished running. A native notification failure raises `OSError`. Receiving a wake without `on_wake` raises `RuntimeError`.
- Cancel producers, release blocked queue writers and join workers on every exit path. Use a fresh `App` for each session.

### Use an asyncio data source

Run `python3 bindings/python/async_dashboard.py` in a terminal. Press **q** or **Esc** to quit. A pipe gets one disk reading. The [dashboard](async_dashboard.py) calls `await run_async(build, readings, interrupt_paste=True)` from its asyncio loop. Only the standalone entry point installs SIGTERM and SIGHUP handlers on the main loop on Linux and macOS. They cancel the task and wait for terminal restoration before exit. Importing `dashboard(readings)` leaves signal handling to your application.

Use `interrupt_paste=True` on `App` or `run_async` to enable the stalled paste gesture without installing signal handlers. After at least 500 ms of silence during an unfinished paste, Ctrl+C alone exits even with `quit_on_ctrl_c=False`. Keep the default for lossless slow pastes. This option requires the matching native library and is implicit in `handle_signals="cli"`.

- `build(resources)` runs on a dedicated UI thread before terminal entry. Create widgets there with `field = resources.enter_context(Field())`. The supplied `ExitStack` closes them on that thread even if startup fails. Return `AsyncUI(draw, on_event, on_update=receive)`. All callbacks are synchronous. Pass `App` options to `run_async`, pairing `tick_ms` with `AsyncUI(..., on_tick=tick)`. Leave `handle_signals` off.
- In this checkout, the UI and producer start with independent copies of the caller’s `contextvars` bindings. A job ID set before awaiting `run_async` is available to both. Calling `ContextVar.set()` affects only that side, including its cleanup. Copies are shallow. Use immutable values and keep widgets on the UI thread.
- After entry, the caller loop pulls one item from the async iterable and waits for `receive(item)` to return before requesting another. Send immutable values. The callback returns an action like `on_event`. Updates arrive in order, even when unfocused. Paints can coalesce. Exhaustion leaves the UI interactive. Omit both the iterable and `on_update` for a keyboard-only session.
- Exit may discard a pending update. Closing the UI or cancelling `run_async` interrupts the producer and waits for the iterator’s `aclose()` if available. If `aclose()` has already started, it runs to completion. Keep reads cancellation-friendly and give cleanup I/O a timeout. Put essential asynchronous cleanup in the iterator’s `aclose()`. Cancellation can interrupt an `await` inside an async generator’s own `finally` while fetching a row.
- In this checkout a cancelled cleanup task cannot hide an earlier read error. A producer cancellation with an explicit error cause reports that cause. On UI exit an unsuppressed error context also propagates, so leave a handled `except` block before waiting to retry. Cancelling `run_async` externally still cancels an ordinary retry wait.
- Cancelling the task wakes the terminal and waits for restoration before raising `CancelledError`. Startup, callback, source and iterator cleanup errors propagate after shutdown and take precedence over cancellation. A blocked output stream can delay exit.
- In this checkout, if both the UI and the update source (including its cleanup) fail, catch the original UI exception. Python 3.11+ includes the update traceback in an exception note. Python 3.9–3.10 reports the update error to the caller loop’s exception handler after shutdown. Normal producer cancellation on exit produces no extra diagnostic.

### Test an asyncio dashboard in CI

From a [built checkout](#build-from-a-source-checkout), run the first command in CI. Run the second in a terminal to see live disk readings.

```sh
python3 bindings/python/test_tidal.py TestAsyncDashboard
python3 bindings/python/async_dashboard.py
```

Both use the same [`build(resources)`](async_dashboard.py) factory. The [screen test](tidal_tests/dashboard.py) calls it inside an `ExitStack`, passes the returned callbacks to `TestScreen` and uses `on_wake` to deliver one sample to `on_update` per `screen.wake()`. It checks that a reading received at five columns appears in full after widening the screen. No timer, disk usage query or terminal is needed. This tests the dashboard’s responses. Use a real session to check worker cancellation and terminal restoration.

### Track hover and subcell positions

`App(mouse=True)` keeps ordinary clicks, drags and scrolling in cells. Add `hover=True` for unpressed motion (`kind="move"`, `button="none"`). To request finer coordinates independently, add `mouse_pixels="auto"`. Both options require `mouse=True` and default to off. Run this readout in an interactive terminal.

```python
from tidal import Action, App, KeyEvent, MouseEvent

label = "Move the pointer"

def draw(ui):
    ui.clear()
    ui.text(0, 0, f"q quit   {label}")

def on_event(event):
    global label
    if event == KeyEvent("char", "q"):
        return Action.QUIT
    if isinstance(event, MouseEvent):
        x, y = event.position
        source = "pixel" if event.pixel else "cell"
        label = f"{x:.2f}, {y:.2f}  ({source} center)"
        return Action.REDRAW

with App(mouse=True, hover=True, mouse_pixels="auto") as app:
    app.run(draw, on_event)
```

- `MouseEvent.x` and `y` stay zero-based integer cells. Use `event.position` for fractional cells. It returns the center of the reported pixel or, without pixel data, the center of the cell. Releases can be outside the grid. End any drag and check bounds before using a release as a hit.
- When present, `event.pixel` is an immutable `MousePixel(x, y, cell_w, cell_h)` with absolute zero-based pixels and the measured cell dimensions. All four pixel values must fit in 16 unsigned bits, with positive cell dimensions. You can keep the event after the callback. `Decoder` and `TestScreen.feed` have no device geometry and leave `pixel` as `None`. Use `screen.send(MouseEvent("none", "move", 2, 3, pixel=MousePixel(19, 53, 8, 16)))` to test a precise hover.
- `mouse_pixels="off"` sends no query. On Linux and macOS, `"auto"` probes only local Kitty sessions with `TERM=xterm-kitty` and a nonempty `KITTY_WINDOW_ID`, outside SSH, multiplexers and controlling TTY mode. Use `"zero_based"` or `"one_based"` only if you know the terminal’s reporting origin. All three requests require an integral cell grid and terminal confirmation. Otherwise expect cell coordinates. Windows supports hover in cells. Older libraries keep cell input for pixel requests and raise `NotImplementedError` for hover.

### Enable image panes

`App()` uses `images="cells"` by default. For higher resolution on supported terminals, use `with App(images="auto") as app:` and call `image.draw_to(ui, ...)` or `ui.draw_rgb(...)` inside `draw`. The interactive preview opts into auto. With either stream redirected, `preview.py -i` opens the controlling terminal and uses cells. To compare both paths on an interactive terminal, run

```sh
python3 bindings/python/preview.py -i --images=auto
python3 bindings/python/preview.py -i --images=cells
```

- Auto uses local Kitty or Ghostty environment hints without probing. It falls back to cells over SSH, under a multiplexer, with nonempty `NO_COLOR`, in inline or controlling TTY sessions, and on older app libraries without pane support.
- Force `images="kitty"` or `images="sixel"` only on a terminal known to support that protocol. Both require a full-screen session on standard input and output. Monochrome screens and `mode="mono"` images always use cells.
- Auto never selects Sixel. Only opt in if the terminal supports private color registers, cursor-relative graphics and erasing images by writing text. On Linux and macOS, `--images=sixel` uses the pixel dimensions reported by `TIOCGWINSZ` without probing.
- A border can throw off that measurement. If you know the exact cell size, use `App(images="sixel", sixel_cell=(12, 24))` or the same keywords with `run_async`. This overrides the measurement and also works on a compatible Windows terminal. Match the current font and zoom in pixels per cell. Restart with new values if either changes. Try `python3 bindings/python/preview.py -i --images=sixel --sixel-cell 12 24`.
- Sixel needs 1–256 whole pixels per cell on each axis and a terminal grid at most 65,535 pixels per axis. Limit panes to 4096 pixels per axis and 1,048,576 pixels total. Leave at least six pixels below the pane. Tidal uses cells if the size is unknown or the layout exceeds these limits.
- Redraw the full scene each frame. Tidal manages up to eight pixel panes. Extra images use cells.
- Draw menus and labels after the image. A partly covered pane can keep its visible pixels if the runtime can divide the exposed area into at most 16 rectangles. Each cell must span a whole number of pixels on both axes of the transferred bitmap. Otherwise the exposed area uses cells. With Kitty Graphics, moving a menu alone can update placements without uploading cached RGB tiles again.
- The preview labels the target for this frame. On a pixel target **m** switches between graphics and mono shading. On a cell target it cycles through quadrants, half blocks and mono. A monochrome terminal has just one mode, so the viewer hides **m**.
- Tidal captures the source during the draw call and manages cleanup. On the matching native library, `ui.snapshot()` and `ui.snapshot_svg()` read cell previews without consuming queued graphics. Calling `ui.render()` resolves pending panes to cells for that frame. Leave presentation to `App` for live graphics.

### Size a generated image

Call `ui.measure_image(x=0, y=0, width=None, height=None)` just before drawing. It uses the same cell rectangle as `draw_rgb`, clips to the screen and returns `None` for an empty area. It needs only the core library. Reuse a `PixelSurface` across frames and allocate from **raster_width** and **raster_height**.

A local `Canvas` supports `pane.measure_image()`, `pane.draw_rgb(...)` and `image.draw_to(pane)`. Coordinates start at the top left of the view. Tidal clips the destination to the visible canvas **before** fitting the source image. Recreate the view on each draw.

```python
from tidal import PixelSurface, Tidal

with PixelSurface(1, 1) as chart:
    def draw(ui):
        ui.clear()
        ui.text(0, 0, "Backup  67%")
        pane = (0, 1, ui.width, ui.height - 1)
        target = ui.measure_image(*pane)
        if target is None:
            return
        w, h = target.raster_width, target.raster_height
        if (chart.width, chart.height) != (w, h):
            chart.resize(w, h)
        chart.clear(0x10243A)
        chart.rect(0, 0, w * 0.67, h, 0x6BEBD2)
        chart.draw_to(ui, *pane, fit="stretch")

    with Tidal(24, 3, mode="mono") as ui:
        draw(ui)
        print(ui.snapshot())
```

`ImageMetrics.width` and `height` describe the target in pixels. The `kind` string tells you how to interpret them.

- `"measured"` uses the terminal’s reported pixel size or your explicit Sixel cell size.
- `"estimated"` assumes 8 × 16 pixels per cell for a graphics target.
- `"cells"` includes headless and monochrome screens. The nominal target uses 8 × 16 pixels per cell and the suggested bitmap starts at 4 × 8 samples per cell.

The suggested bitmap fits within 4096 pixels per axis and 1,048,576 pixels in total. The target itself can be much larger. Measuring leaves the frame unchanged and reserves no placement. Complex overlays, mono images or memory limits can still cause a cell fallback. Older libraries without this query raise `NotImplementedError`.

### Map a pointer to an image

For an image drawn with `fit="stretch"`, use its final visible cell rectangle and actual raster size. Rebuild the map when either changes. [The PNG color picker](sample_color.py) passes the resulting pixels to `ImageViewport.pixel_at` to account for zoom and margins.

```python
from tidal import MouseEvent, PaneMap

pane = PaneMap((2, 3, 20, 5), 160, 80)
click = MouseEvent("left", "press", 2, 3)
assert pane.pointer(click) == (4.0, 8.0)
assert pane.project(4, 8) == (2.5, 3.5)
```

`pointer(event)` uses the reported device pixel center when available and the cell center otherwise. Its default `mode="inside"` returns `None` outside the pane. `unproject(x, y)` takes absolute fractional cells and defaults to `mode="free"`, extending beyond the pane. Both accept `mode="clamp"` to keep a captured drag within the raster.

### Distinguish clicks from drags

Keep one `Gesture` per target. Each draw, call `sync(*pane.bounds)` with the absolute clipped rectangle. Changed bounds cancel a hold and clear the click count. Sync an empty rectangle to disable the target.

```python
from tidal import Gesture, GestureResult, MouseEvent

row = Gesture(repeat_ms=400, slop_px=3)
row.sync(2, 1, 20, 1)
for time_ms in (100, 320):
    row.handle(MouseEvent("left", "press", 4, 1), time_ms)
    result = row.handle(MouseEvent("left", "release", 4, 1), time_ms + 50)
    assert result is GestureResult.CLICKED
assert row.clicks == 2  # Select on the first click, open on the second.
```

In a live app with mouse input, call `row.handle(event, time.monotonic_ns() // 1_000_000)` for every event, including releases outside. Clicks arrive immediately and group up to three times. Set `repeat_ms=0` to disable grouping.

Save the anchor on `PRESSED`. Moving to another cell or beyond the pixel tolerance on either axis starts a drag. Use the final coordinates on both `CLICKED` and `RELEASED` since a drag can end without a prior move. Call `cancel()` on capture loss. Keep routing keys and pastes even when they return `CANCELLED`.

### Preview and commit a slider

```python
from tidal import MouseEvent, Slider, SliderResult, Tidal

volume = Slider(100, 25, page=5)
with Tidal(20, 3) as ui:
    volume.draw(ui, 4, 1, 11, 1)
    result = volume.handle(MouseEvent("left", "press", 9, 1))
    assert result is SliderResult.PREVIEW
    assert volume.dragging and volume.fraction == 0.5
    result = volume.handle(MouseEvent("left", "release", 14, 1))
    assert result is SliderResult.CHANGED and volume.value == 100
```

Keep one slider per track. Call `draw` each frame or `sync(area)` for custom painting. Choose `axis="rows"` for a vertical track with the maximum at the top. Use `set(value)` to replace the value. Arrows and wheel move one step. Shift+arrows and Page Up/Down move by `page`, which defaults to one tenth of the maximum rounded up.

Forward keys to the focused slider and capture pointer moves and releases, even outside. Redraw on every result except `IGNORED`. Save only on `CHANGED`. Esc, focus loss, changed geometry or pixel scale, and `cancel()` roll back a drag and return `CANCELLED`.

## Filter records and compose a draft

Run [snippets.py](snippets.py) in a terminal. Type to filter the list, use arrows or click to select a snippet, then press **Enter** to insert it at the cursor. **Tab** switches focus. **Ctrl+S** closes the session and prints the draft. **Esc** cancels. Nothing is sent or saved. With either stream redirected, the default is a plain UTF-8 snapshot. Add `-i` to edit on the attached terminal and write only the submitted UTF-8 draft to stdout. Cancellation writes nothing.

In the **v2.0.0 release**, F2 does not clear a rejected edit. Ctrl+S can still print the previous draft. Correct the edit and verify the text before printing.

In **this checkout**, restore the window to at least 48 columns by 6 rows before typing or printing. The resize prompt ignores edits and Ctrl+S. Near the 65,536-byte limit, a multi-character input (including an IME commit) can fit only in part. Check the draft after a warning. Backspace or Delete to correct it, or press **F2** to keep the displayed text. Wait for the warning to clear, then use **Ctrl+S** or **Print**. A bracketed paste still succeeds or fails as a whole.

```sh
python3 bindings/python/snippets.py
python3 bindings/python/snippets.py --theme light
python3 bindings/python/snippets.py --snapshot --filter 日本
python3 bindings/python/snippets.py -i --filter 日本 > draft.txt
```

In Windows Command Prompt, run the following from the SDK root. Press **Enter**, then **Ctrl+S**. The terminal stays interactive and `draft.txt` contains just the Japanese text. Shell redirection creates or truncates the file before the editor starts.

```bat
.venv\Scripts\python.exe bindings\python\snippets.py -i --filter 日本 > draft.txt
```

Use `with` to own a native control. Call `control.draw(ui, x, y, width, height)` with absolute cell coordinates. Omit the rectangle to fill the screen. Pass `theme=Theme(accent=0x66D9CF)` to customize colors. Route input to the focused control with `control.handle(event)`. Keep the control and screen on the same thread and use the same native library.

| Control | How to use it |
| --- | --- |
| `Picker(labels)` | Copies up to 131,072 labels in 16 MiB including separators. `count` is the number of matches. `selected` is the original zero-based index or `None`, even when labels repeat. |
| `MultiPicker(labels)` | The same label limits apply. `selected` tracks the cursor. `checked` returns a tuple of checked original indices, in source order, including hidden rows. |
| `CommandPalette(commands)` | Use `Command("Open", shortcut="Ctrl+O", aliases=("load",))`. A nonempty `disabled` reason keeps a command searchable. The registry holds up to 8,192 commands and 65,536 aliases in 1 MiB. |
| `TextArea(text="", max_bytes=65536, wrap=None)` | A multiline editor with undo and selection. Assign `text` to reset history. `insert(value)` replaces the selection in one undo step. `move_to(row, column, extend=False)` moves by zero-based logical rows and terminal cells. |
| `VirtualList(length)` | A fixed-height list that keeps no records. `rows.draw(ui, lambda i: f"Job {i}")` requests only visible labels. `rows.visible` is a Python range. `rows.handle(event)` returns whether selection moved. Call `set_length(n)` after changing or reordering the records, then redraw. |

Check for `Choice.CHOSEN` before acting on `selected` or, for `MultiPicker`, `checked`. A highlighted, disabled or rejected choice never authorizes an action. Queries are limited to 1,024 UTF-8 bytes. After `Choice.REJECTED`, redraw the control and edit, navigate or reset it before confirming. `TextArea.handle` returns `Edit.EDITED`, `MOVED`, `IGNORED` or `REJECTED`. Truncated pastes and rejected edits leave the document intact. The maximum document size is 1 MiB. Use `focused=False` when drawing an inactive picker or editor.

### Show what Enter will accept

After drawing a `Picker` or `MultiPicker`, use the read-only `can_confirm` to enable an action and `confirmation` to label it. Both require the Python module and native library from **this checkout**. With the v2.0.0 native library, reading either property raises `NotImplementedError`. Existing drawing and input calls still work.

Here the filter shows Kyoto, but Enter accepts Tokyo because its check survives filtering.

```python
from tidal import Choice, KeyEvent, MultiPicker, PasteEvent, PickConfirmation, Tidal

with Tidal(36, 6) as ui, MultiPicker(["Tokyo", "Kyoto"]) as stops:
    stops.set_checked(0)
    stops.handle(PasteEvent(b"Kyoto"))
    stops.draw(ui, height=5)
    assert stops.selected == 1
    state: PickConfirmation = stops.confirmation
    enabled: bool = stops.can_confirm
    label = "Apply checks" if state is PickConfirmation.CHECKED else "Apply row"
    ui.button(0, 5, 18, 1, label, disabled=not enabled)
    if enabled and stops.handle(KeyEvent("enter")) is Choice.CHOSEN:
        assert stops.checked == (0,)
```

Reading either property leaves the picker unchanged. Only two `PickConfirmation` values enable Enter.

- `CURRENT` accepts the highlighted row. With no existing checks, Enter also checks that row in a multi-picker.
- `CHECKED` accepts all checked rows, even when the filter hides every one of them.

For `STALE`, redraw before checking again. For `TOO_SMALL` or `UNREADABLE`, give the picker more room or use a readable label. For `NO_MATCHES`, change the filter or restore a check with F2 in review. Wait for `PENDING_PASTE` to finish. After `REJECTED`, edit the query, move the selection or reset the picker.

These properties describe plain Enter at the time of the read. Your app still controls focus, disabled state and validation. Apply the result only when `handle` returns `Choice.CHOSEN`.

### Share a picker style with a panel

With the Python module and native library from **this checkout** (after v2.0.0), pass the same `system` to the panel and to `Picker.draw` or `MultiPicker.draw`. This example highlights the current row marker and keeps a check on Tokyo while Kyoto has keyboard focus.

```python
from tidal import DesignSystem, KeyEvent, MultiPicker, PartPatch, Tidal

system = DesignSystem(styles=(PartPatch("marker", fg=0xFFCC88),))
with Tidal(36, 7) as ui, MultiPicker(["Tokyo", "Kyoto", "Osaka"]) as places:
    area = ui.workspace_panel(0, 0, 36, 7, "Stops", system=system)
    places.set_checked(0)
    places.draw(ui, *area, system=system)
    places.handle(KeyEvent("down"))
    places.draw(ui, *area, system=system)
    assert places.selected == 1 and places.checked == (0,)
    print(ui.snapshot())
```

Pass either `theme=` or `system=`. Omitting both keeps the classic picker. Use `system=DesignSystem()` for Harbor. Set `focused=False` when another control owns keyboard input. **`disabled=True` affects paint only** and takes precedence over focus. It uses Harbor unless you supply a theme or system. Also disable the corresponding `Region` and skip `handle` for that picker. Older libraries still support classic drawing and raise `NotImplementedError` if you request the new rendering.

In a form, reuse the same system with `query.draw(ui, 0, 0, system=system)` for a `Field` and `notes.draw(ui, 0, 1, system=system, disabled=True)` for a `TextArea`. Both honor `PartPatch("field", ...)`. The field paints only the first row. Skip input to disabled editors just as you would for a disabled picker.

### Edit Unicode text

`Field` and `TextArea` use Unicode 17 extended grapheme clusters for Left, Right, Backspace, Delete and selection. An Indic conjunct such as `क्षि`, a letter with a spacing vowel sign such as `का`, and a base with five combining marks each take one editing step. In `TextArea`, CRLF also counts as one step.

```python
from tidal import Field, KeyEvent, graphemes

assert graphemes("क्षि\r\n海") == ["क्षि", "\r\n", "海"]
with Field("Aक्षि") as field:
    field.handle(KeyEvent("backspace"))
    assert field.text == "A"
```

`graphemes(text)` splits up to 1 MiB of UTF-8 without normalization. Pass a string or bytes. Each malformed byte becomes a separate `�`. Use `ui.measure(text)` for terminal columns. One editing step can span multiple cells or rendered glyphs, and editor selections use UTF-8 byte offsets.

### Wrap a draft to fit a narrow pane

Use `height_for_width` to size the editor before drawing. Here the Down key moves to the start of “blue” on the second visual row. The document still has one line.

```python
from tidal import KeyEvent, TextArea, Tidal

with TextArea("one blue", wrap="word") as editor, Tidal(6, 4) as ui:
    height = editor.height_for_width(ui.width, max_rows=ui.height)
    assert height == 2
    editor.move_to(0, 0)
    editor.draw(ui, height=height)
    editor.handle(KeyEvent("down"))
    assert (editor.state.row, editor.state.column) == (0, 4)
    editor.wrap = None
    assert editor.height_for_width(ui.width) == 1
    assert editor.text == "one blue"
```

- `None` (default) scrolls horizontally. `"glyph"` wraps at grapheme boundaries. `"word"` prefers breaks after ASCII spaces and tabs. `"prose"` also looks for breaks around East Asian characters. All editor modes preserve spaces, tabs and line endings. Changing `editor.wrap` keeps the selection, undo history and revision. Assigning `text` keeps the wrap mode.
- `height_for_width(width, max_rows=None)` measures up to the given limit without moving the viewport. Use 0–8,192 cells. Zero width or a zero limit gives zero rows. Allow a cell for the caret. For example, six ASCII letters at width three need three wrapped rows.
- Redraw after changing mode or width before handling pointer input. Up, Down, Page Up and Page Down use the visual rows from the last draw. Home, End, `move_to` and `state` use logical lines. Selection offsets remain UTF-8 bytes. The `wrap` argument to `find` controls search only.
- These options require a native library with editor wrapping support. Older builds still support the default editor and raise `NotImplementedError` on the new calls.

### Submit a draft after review

With **this checkout**, use `editor.can_submit` to enable a button. Read `editor.submission()` again when the shortcut or button fires, even before repaint. It returns the current string (including `""`) or `None` when blocked. Use `editor.text` for an unconditional snapshot such as a recovery journal.

```python
from tidal import Edit, PasteEvent, SubmissionState, TextArea

with TextArea("draft") as editor:
    assert editor.handle(PasteEvent(b"partial", truncated=True)) is Edit.REJECTED
    assert editor.submission_state is SubmissionState.REJECTED
    assert editor.submission() is None

    # Separate action after reviewing the unchanged document.
    assert editor.acknowledge_rejection()
    assert editor.submission_state is SubmissionState.READY

    # On a later Print command
    text = editor.submission()
    if text is not None:
        print(text)
```

A successful edit or assignment clears a rejection. Moving the caret, changing focus or calling `mark_saved()` keeps it blocked. Acknowledgment returns `True` only when it clears a rejection. It leaves the text, history and revision intact. During `SubmissionState.PENDING_PASTE`, wait for the native paste to finish. Python normally delivers a whole `PasteEvent` at once.

These four submission APIs require the module and native library from **this checkout**. With this checkout’s Python module and the v2.0.0 native library, these calls raise `NotImplementedError`. The current `snippets.py` handles that combination by tracking rejected edits itself.

### Search a draft and track unsaved edits

`editor.find(query)` selects the next exact match after the selection and wraps once. Pass `backward=True` to search before the selection and leave the caret on the left, `wrap=False` to stop at the edge, or `ignore_case=True` for Unicode simple case folding. A match selects whole graphemes, ends a drag and returns `True`. A miss or empty query returns `False` without changing the editor. Queries must be valid UTF-8 up to 512 bytes.

Capture `revision` and `text` together on the UI thread. After a successful write, call `mark_saved(revision)` on that same thread. Later edits stay marked as modified. Undo and redo restore their original revisions.

```python
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from tempfile import TemporaryDirectory
from tidal import KeyEvent, TextArea

with TemporaryDirectory() as folder, TextArea("Ship to 東京") as editor:
    if editor.find("東京"):
        editor.insert("大阪")
    revision, text = editor.revision, editor.text
    with ThreadPoolExecutor(max_workers=1) as writer:
        pending = writer.submit((Path(folder) / "note.txt").write_bytes, text.encode())
        editor.insert("!")
        pending.result()
        editor.mark_saved(revision)
    assert editor.modified
    editor.handle(KeyEvent("char", "z", ctrl=True))
    assert editor.text == "Ship to 大阪" and not editor.modified
```

For a live app, serialize writes and notify the UI when each completes. Call `pending.result()` in `on_wake` once the future is ready. On failure, report the error and leave the saved revision unchanged. Use `mark_saved()` without a token only when saving the current revision synchronously. Tokens belong to one live editor. Assigning `editor.text` starts a clean document and expires previous tokens. Passing an expired token raises `ValueError`.

### Choose several rows across filters

**F2** toggles the current row in place. **Tab** toggles and advances, **Shift+Tab** toggles and moves back. When routing through `Focus`, keep Tab for focus traversal and use F2. A left click toggles a row. Use Shift+Up, Shift+Down or Shift+click to extend a range. Space edits the query. **Ctrl+T** checks all matching rows or clears them if all are already checked.

```python
from tidal import Choice, KeyEvent, MultiPicker, PasteEvent

jobs = ["Build", "Test · Linux", "Deploy", "Test · Linux"]
with MultiPicker(jobs) as picker:
    picker.set_checked(2)
    picker.handle(PasteEvent(b"linux"))
    picker.handle(KeyEvent("char", "t", ctrl=True))
    assert picker.count == 2 and picker.checked_count == 3
    if picker.handle(KeyEvent("enter")) is Choice.CHOSEN:
        assert picker.checked == (1, 2, 3)
```

In search, **Enter** confirms all checks. With no checks, it checks and confirms the current row if available. **Esc** returns `Choice.CANCELLED`. Use `is_checked(i)` for an individual row, `set_checked(i, False)` to uncheck it and `reset()` to clear both checks and query.

An embedded `MultiPicker` leaves F3 to your app by default. To offer the same review as `pick_many`, call `picker.set_review_enabled(True)` before drawing and forward F3 to `handle`. Redraw after entering or leaving review before confirming. While `picker.reviewing` is true, `count` includes rows removed with F2 and `checked_count` is the number Enter would return. Call `picker.set_review_enabled(False)` to return to search and reclaim F3. With older native libraries, `reviewing` is false and the setter raises `NotImplementedError`.

### Search a changing list with a single-line field

Keep records in Python and pack their labels into a `FilterIndex`. Refilter on `FieldResult.EDITED` and translate each visible list position back to the original record. This two-row test keeps one result visible below the search field. The same callbacks work with `App(mouse=True)`.

```python
from tidal import (Action, Field, FieldResult, FilterIndex, Focus, KeyEvent,
                   Region, TestScreen, VirtualList, find)

jobs = [(10, "Build"), (21, "Deploy · 東京"), (32, "Deploy · 大阪")]
index = FilterIndex(label for job_id, label in jobs)
hits = index.filter("")
rows = VirtualList(len(hits))
opened: list[int] = []

with Field() as query, Focus() as focus:
    def draw(ui):
        field = Region(1, 0, 0, ui.width, 1, capture=True)
        results = Region(2, 0, 1, ui.width, ui.height - 1)
        active = focus.sync(ui, [field, results])
        query.draw(ui, *field.area, placeholder="Search jobs", focused=active == 1)
        rows.draw(ui, lambda i: jobs[hits[i]][1], *results.area, focused=active == 2)

    def update(event):
        target = focus.route(event).target
        if target == 1:
            result = query.handle(event)
            if result is FieldResult.EDITED:
                hits[:] = index.filter(query.text)
                rows.set_length(len(hits))
            elif result is FieldResult.IGNORED:
                rows.handle(event)
        elif target == 2:
            rows.handle(event)
        if target in (1, 2) and event == KeyEvent("enter") and query.can_submit:
            i = rows.activation_index
            if i is not None:
                opened.append(jobs[hits[i]][0])
        return Action.REDRAW

    with TestScreen(24, 2, draw, update) as screen:
        screen.feed(b"dep\x1b[B\r")  # filter, Down and Enter in one input burst
        assert opened == [32]
        assert find(jobs[2][1], query.text) == (0, 3)
```

- Use `rows.selected` to inspect the cursor and `rows.activation_index` for Enter or other actions. Check `query.can_submit` at activation time, even after focus moves to the results. Draw the list with zero height when hidden. An empty list, hidden viewport or failed draw gives no activation index. In this checkout a resized or closed surface also retires mouse targets and activation until the next successful draw. Keep label callbacks read-only. Moving the cursor inside one invalidates the frame and recursively drawing the same list raises `RuntimeError`.
- Call `set_length` on every filter or reorder, including same-size changes. Keyboard navigation and Enter still work before repaint in a previously visible list. Forward left presses to `rows.handle` even if the selection stays put. A click inside the list after a data change could target an old row, so it blocks activation until the next successful draw. Request that redraw even when `handle` returns `False`.
- `Field(text="", max_bytes=512)` accepts 1–65,536 bytes of capacity. It draws one row with optional `placeholder` text. Route the entire `PasteEvent` to the focused field. `insert(value)` replaces the selection atomically. Assign `text` to replace the whole value. Read `state.cursor`, `state.selection_start` and `state.selection_end` as UTF-8 byte offsets.
- Both `Field` and `TextArea` expose `selected_text`. To select the first case-insensitive match in a field, use `hit = find(field.text, query)`, then `field.select_bytes(*hit)` only when `hit is not None` and the text has not changed. This expands a match to whole graphemes. A single offset places the caret. Out-of-bounds offsets and offsets inside a UTF-8 code point raise `ValueError` without moving the selection.
- On Enter, submit only on `FieldResult.SUBMITTED`. For a Save button or shortcut, read `value = field.submission()` and proceed only if `value is not None`. An empty string is valid. An unresolved rejection or pending native paste blocks both submission paths. Show a warning while `state.rejected` is true. A successful edit, assignment or Esc (`CANCELLED`) clears rejection. Cursor movement returns `MOVED`. Forward `IGNORED` events such as Up/Down to the list.
- A truncated `PasteEvent`, overflow, malformed UTF-8, terminal control or directional override rejects the entire pasted edit. Failed assignment raises `ValueError`. Unbracketed input, including IME commits, arrives one key at a time. The decoder replaces malformed bytes with `�`. With one byte free, typing `海a` rejects `海` then accepts `a`, clearing the warning. If partial input matters, remember each `REJECTED` result until the user reviews the value.
- `Field.cancel_paste()` and `TextArea.cancel_paste()` reject an unfinished native paste without changing text, history or selection. Both are harmless when idle. Python delivers completed paste events, so these methods cannot cancel bytes still buffering in the decoder. Use `Focus.route` to prevent delivery to another control during a focus change.
- `index.filter(query)` returns an independent `array('I')` of zero-based indices in source order, including duplicates. An empty query matches all rows. `len(index)` counts all labels. `append(label)` returns the new row number. Use `rebuild(labels)` after sorting or replacing records, or `clear()` to release the buffers. Keep the index on its creating thread. It needs no `close()`.
- Both search functions take `str` or `bytes`. Queries must be valid UTF-8 up to 512 bytes. Labels can include NUL and newlines. A malformed byte breaks a match. The limit is 64 MiB per `find` label or per entire index, with up to 1,048,576 rows. `find` returns the first half-open byte range or `None`. Unicode 17.0.0 simple case folding matches `Kſ` with `ks` and `σ` with `ς`. It leaves `ß` distinct from `ss` and performs no normalization.

For large log records, pass the original `str` or UTF-8 `bytes` to the list. `VirtualList.draw` requests only visible rows and previews each on one line. It reads a bounded prefix based on the available columns, even when a row exceeds the 1 MiB limit of a direct `ui.text` call. Invalid bytes and control characters display as replacement characters. `FilterIndex` still searches the entire label, so a match can be beyond the preview. Open the original record for details.

### Ignore stale field validation

Compare `field.revision` only within one live field. Every successful edit or assignment advances the token, even if the value returns to the original text. Selection, cursor movement and rejected edits leave it unchanged. Check `can_submit` too, since an invalid edit can block submission while validation is running.

If the asyncio thread owns the field, await one check at a time and send only the copied string to the worker. Here `None` means to discard the result.

```python
import asyncio
from tidal import Field

async def validate(field, check):
    token, value = field.revision, field.submission()
    if value is None:
        return None
    valid = await asyncio.to_thread(check, value)
    if field.revision == token and field.can_submit:
        return valid
    return None

with Field("project_name") as field:
    valid = asyncio.run(validate(field, str.isidentifier))
    assert valid is True
```

With `run_async`, the UI thread owns the field. Capture the token and string there, and check the returned token and `can_submit` in the synchronous `on_update` callback.

### Filter only new rows in a stream

When the query stays the same, save the row count before each batch and extend the previous hits. `first` includes that row and skips earlier labels and offsets. Use `first=len(index)` for an empty suffix. After changing the query or rebuilding the index, replace the hits with a full `index.filter(term)` search.

```python
from array import array
from tidal import FilterIndex

index = FilterIndex(["Build", "Deploy · 東京"])
term = "deploy"
hits = index.filter(term)

first = len(index)
for label in ["Build", "Deploy · 大阪", "Deploy · 福岡"]:
    index.append(label)
hits.extend(index.filter(term, first=first))
assert list(hits) == [1, 3, 4]

rows = array("I", [0, 0])
total = index.filter_into(term, rows)
assert total == 3 and list(rows) == [1, 3]
```

For a bounded preview, reuse an `array('I')` with `filter_into(term, rows, first=0)`. It returns the total matches in the searched range. Read only `rows[:min(total, len(rows))]`. Unused entries keep their previous values. An empty array counts matches. Older native libraries support full searches and raise `NotImplementedError` for a nonzero `first`.

### Page through a grid of cards

Use `ui.tiles` with `ui.bounds` or a clipped view's absolute bounds. This launcher paints only six jobs, even with a million in the data set.

```python
from tidal import Tidal, Tiles

with Tidal(38, 5) as ui:
    def layout(first: int, selected: int) -> Tiles:
        return ui.tiles(ui.bounds, 1_000_000, min_width=12, min_height=2,
                        gap_x=1, gap_y=1, first=first, reveal=selected)

    selected = 5
    page = layout(0, selected)
    target = page.step(selected, "page_down")
    if target is not None:
        selected = target
        page = layout(page.first, selected)

    for index in range(page.first, page.end):
        card = page.rect(index)
        assert card is not None
        ui.button(*card, f"Job {index + 1}", focused=index == selected)
    assert page.hit(0, 0) == 6 and "Job 12" in ui.snapshot()
```

Keep the immutable page for input. `hit(x, y)` returns an index or `None` in a gap or unused slot. `step(index, event.code)` supports arrows, Page Up/Down, Home and End across the data set. It returns `None` for no move. Check explicitly because zero is a valid index.

On resize, pass the old `first` and optionally `reveal` the selected index. Keep the old anchor while the area is empty. `columns` and `rows` are capacity, independent of item count. Use `max_columns` and `max_rows` to cap them. Both default to zero (uncapped). For layout without a screen, use `Tiles(area, count, min_width=…, min_height=…)` with the same options.

### Draw and select cells in a large table

`DataGrid` keeps column widths, scrolling and selection. Your app owns the records. This example selects the last two columns of the last two jobs. The five-row screen needs one header and **16 calls to `cell`** for a million jobs.

```python
from tidal import Attr, DataGrid, KeyEvent, Tidal

def cell(row, column):
    if column == 0:
        return str(row + 1)
    if column == 1:
        return ("東京", "Paris")[row % 2]
    if column == 2:
        return "Retry" if row % 5 == 0 else "Done"
    return str(row % 60)

with DataGrid(1_000_000, [8, 12, 16, 10], frozen=1) as grid, Tidal(50, 5) as ui:
    grid.select(999998, 2)
    grid.select(999999, 3, extend=True)
    frame = grid.draw(ui, ["Job", "City", "Stage", "Seconds"], cell,
                      alignments=["right", "left", "left", "right"])
    assert frame.rows == range(999996, 1000000)
    assert grid.state.selection == (range(999998, 1000000), range(2, 4))
    active = ui.cell_at(frame.spans[-1].x, 4)
    assert active is not None and active.attrs & Attr.REVERSE
    effect = grid.handle(KeyEvent("enter"))
    assert (effect.kind, effect.row, effect.column) == ("activate", 999999, 3)
    print(ui.snapshot())
```

The snapshot shows plain text. The active cell uses reverse video on a focused grid. Inspect `cell_at()` to test that emphasis.

This example opens job details next to the current cell on **Enter** if that cell is visible. With a matching checkout, `grid.cursor_bounds` returns the current cell’s absolute, clipped `GridRect` in the last committed layout. It checks geometry only, even before terminal output. Older libraries raise `NotImplementedError` on this property.

```python
from tidal import DataGrid, KeyEvent, Tidal, place_popup

jobs = ["Build", "Unit tests", "Smoke tests"]
with DataGrid(len(jobs), [16]) as grid, Tidal(40, 6) as ui:
    grid.draw(ui, ["Job"], lambda row, column: jobs[row])
    effect = grid.handle(KeyEvent("enter"))
    anchor = grid.cursor_bounds
    if effect.kind == "activate" and anchor is not None:
        popup = place_popup(ui.bounds, anchor, 16, 1)
        if popup is not None:
            ui.text(popup.area.x, popup.area.y, "Job details", max_width=popup.area.width)
    print(ui.snapshot())
```

Keyboard navigation and Enter work in one batch, even before the first draw. The bounds are `None` until the cell is visible, including when navigation moves it off screen. After replacing displayed rows with `set_rows`, Enter requires a keyboard move to another cell or a redraw. Once a layout starts, Enter waits for a successful draw or normal exit from `grid.layout` with a visible cell. A failed or hidden frame, resize or closed surface clears the bounds and blocks activation until then.

Use `grid.draw(ui, headers, cell, x, y, width, height)` inside a pane. The rectangle defaults to the whole surface. Provide one header and, optionally, one alignment (`"left"`, `"center"`, `"right"`) per column. The callback gets the current zero-based row and column, once per visible body cell in row order. Use plain `str` or UTF-8 `bytes`. Visible labels including headers share a 16 MiB limit. The grid paints the batch in one native call and retains its largest buffers for reuse until `close()`.

- **Selection.** `grid.state.row` and `column` identify the active cell when `rows` is nonzero. `selection` is a pair of half-open ranges, both empty for an empty grid. Pass keys only to the focused grid and draw inactive grids with `focused=False`. Arrows move, Shift extends, Ctrl+Home and Ctrl+End jump to opposite corners. Esc cancels a drag or collapses the range. Use the original absolute mouse events, including releases outside the pane.
- **Responses.** Inspect `grid.handle(event).kind`. Forward `"ignored"` to other shortcuts. `"handled"` consumes a key at a limit. Redraw on `"changed"` or `"resized"`. The latter reports the new `column` and `width` after Alt+Left/Right or a header separator drag. When Enter activates a cell, `"activate"` includes its row and column.
- **Streaming.** After appending new records, call `grid.append_rows(added_count)` and redraw. This keeps selections and live drags intact. Mouse hits use the last painted rows until the redraw. If any existing record changed position or identity, use `set_rows` instead.
- **Capture.** Register a `Region` with `capture=True`. When `focus.route(event).target == region.id`, pass the original event to `grid.handle(event)` first, including the release that commits a new width. Then, and after each `focus.sync`, check `grid.state.dragging and focus.captured != region.id`. If true, call `grid.cancel_drag()` and redraw to undo the preview. Capture continues outside a region even when `focus.pressed` is `None`.
- **Sorting.** Pressing **s** or clicking a heading returns `"sort"` with `column` and `order` (`"ascending"` or `"descending"`). Apply that order to your records, call `grid.set_rows(len(records))` even if the count stayed the same, then `grid.set_sort(effect.column, effect.order)` and redraw. To follow a record, select its new position by stable ID. `grid.set_sort()` clears the marker. Old mouse targets remain disabled until the next successful frame.
- **Sizing.** Set 0–4,294,967,295 rows and 1–256 columns. `grid.width(i)` and `grid.set_width(i, n)` use widths of 1–8192 terminal cells, excluding separators. `grid.freeze(n)` pins a prefix when space permits. Narrow panes prioritize the active cell. A one-line pane shows the body if there are records.

For custom painting, use `with grid.layout(ui, x, y, width, height) as frame:`. Both layout and draw return the same absolute geometry. Iterate `enumerate(frame.rows, frame.body.y)` for screen rows and source indices. Each item in `frame.spans` gives `column`, `x`, clipped `width` and optional `separator`. The header, body, scrollbar track and thumb are unpackable rectangles. Mouse targets become active only on normal exit. A raised exception can leave custom drawing on screen. Keep the grid and surface on their creating thread. During a frame, leave the grid unchanged and keep the surface open at the same size.

### Choose a widget palette

`Theme()` keeps the standard colors. Use `Theme.DUSK` for peach accents on navy, `Theme.HIGH_CONTRAST_DARK` for cyan focus on black, or `Theme.HIGH_CONTRAST_LIGHT` for blue focus on white. Preview the presets in `snippets.py` with `--theme dusk`, `--theme dark` or `--theme light`. When drawing your own screen, clear it with the same background you pass to controls.

```python
from tidal import Picker, Theme, Tidal

theme = Theme.HIGH_CONTRAST_LIGHT
with Tidal(20, 4, mode="indexed") as ui, Picker(["Build", "Test"]) as jobs:
    ui.clear(theme.bg)
    jobs.draw(ui, 0, 0, 20, 3, focused=False, theme=theme)
    ui.button(0, 3, 20, 1, "Run job", focused=True, theme=theme)
    frame = ui.render()
```

The picker underlines its selection while the button has keyboard focus. In mono, underline and reverse video still distinguish selection from focus. `snapshot()` contains only text. Use `render()` to inspect the styled output. Presets are immutable. To customize one, use `dataclasses.replace(Theme.DUSK, accent=0xFFDB91)`.

For a custom palette, build `theme = Theme.from_colors(0x151924, 0xF8FAFF, 0x6688BB)` once before drawing. Tidal keeps your background, adjusts the foreground and accent as needed, and derives the other colors. It checks RGB and standard xterm indexed colors. Foreground, accent and muted text reach at least 4.5:1 against both the background and selection. The accent reaches 3:1 against the track edge.

Add `high_contrast=True` for 7:1 text and 3:1 between edge and background. If the background cannot meet the targets, the call raises `ValueError`. Try a lighter or darker background, or choose a high-contrast preset.

### Draw a form

```python
from tidal import Attr, Field, Tidal

with Tidal(24, 3) as ui, Field("東京") as city:
    ui.label(0, 0, 8, 1, "City", align="right", attrs=Attr.BOLD)
    city.draw(ui, 9, 0, 15, 1)
    ui.checkbox(0, 1, 24, 1, "Remember city", checked=True)
    ui.button(0, 2, 24, 1, "Save", disabled=not city.can_submit)
    assert ui.fitted_width("A海", 2) == 1
```

`label` aligns text on the first row with `align="left"`, `"center"` or `"right"`. It accepts `fg`, `bg` and `attrs`, and reserves space for an ellipsis when clipped. Use `ui.fitted_width(text, limit)` to measure how many cells `ui.text` can fill without splitting a glyph or adding an ellipsis.

Buttons and checkboxes only paint. Set `disabled` on the matching `Region` too. Disabled takes priority over `pressed`, then `focused`. Pressed adds an underline even in mono. Keep the checkbox value in your model and toggle it when `focus.confirmed` matches its ID.

### Align labelled inputs

Use the same `label_width` across rows to align inputs. It sets a minimum column width. Longer labels can expand it. The label stacks above the input when fewer than `min_input` cells would remain (zero selects 12) and space permits.

```python
from tidal import Field, Focus, MouseEvent, Region, Tidal, measure_form_row

with Tidal(26, 4) as ui, Focus() as focus, Field("東京") as city:
    height = measure_form_row("City", 22, 0, label_width=6, reserve_message=True).height
    row = ui.view(2, 1, 22, height)
    parts = row.form_row(0, 0, row.width, row.height, "City", label_width=6,
                         message="Found", status="valid", reserve_message=True)
    area = row.view(*parts.input).bounds
    focus.sync(ui, [Region(1, *area, capture=True)])
    city.draw(ui, *area, focused=focus.current == 1)
    click = MouseEvent("left", "press", area[0], area[1])
    if focus.route(click).target == 1:
        city.handle(click)
    assert city.state.cursor == 0
```

All four rectangles in `FormLayout` are local to the supplied row. Converting `parts.input` to absolute coordinates once gives the field and focus router the same target. Both `Tidal` and `Canvas` support `form_row`. It paints the surroundings and leaves the control to you. Pass the same `theme` to both.

`height` reports the requested rows even with zero available height. Check `stacked`, `label_clipped` and `message_clipped` for the actual fit. Use `reserve_message=True` to keep geometry stable as validation changes. Status markers are `~` for `"pending"`, `+` for `"valid"` and `!` for `"invalid"` when space allows. The default `"normal"` has no marker. Label and message are single-line literals totalling at most 1 MiB of UTF-8.

### Keep the main pane visible on resize

`arrange` fits 1–64 columns or rows without a screen. Here the editor needs 24 columns. When space is tight, the status pane takes priority over the file list.

```python
from tidal import TrackSpec, arrange

panes = [
    TrackSpec(min=12, max=16, priority=1),
    TrackSpec(min=24),
    TrackSpec(min=10, max=10, priority=2),
]
layout = arrange((2, 1, 35, 8), "columns", 2, panes)
files, editor, status = layout.rects
assert layout.fits and layout.shown == 2 and layout.gap == 1
assert files.width == 0 and editor.width == 24 and status.x == 27
```

Pass `ui.bounds` or a clipped view's bounds on each draw. For vertical stacking use `"rows"`. Priority zero marks required panes. Higher optional priorities fit first, with earlier entries winning ties. The gap shrinks as needed, then `weight` divides extra cells up to each `max` (zero is uncapped). `spare` counts unused trailing cells. Rectangles are absolute and stay in input order. Hidden panes have all-zero rectangles. If nothing fits, `fits` is false and you can draw a compact fallback.

### Resize a pair of panes

Keep one `Split` per divider. Call `layout((x, y, width, height), ...)` on every draw. It returns a `SplitLayout` of three absolute rectangles you can unpack directly into drawing calls. In this example Shift+Right widens the job list by five cells. A narrow window shows just the log. Widen the window again to restore the split.

```python
from tidal import Action, KeyEvent, Picker, Split, TestScreen, TextArea

split = Split()
with Picker(["Build", "Test"]) as jobs, TextArea("Build passed") as log:
    def draw(ui):
        ui.clear()
        panes = split.layout((0, 0, ui.width, ui.height), min_first=8,
                             min_second=12, initial_percent=40, narrow="second")
        jobs.draw(ui, *panes.first, focused=False)
        ui.fill(*panes.divider, "│")
        log.draw(ui, *panes.second, focused=False)

    def update(event):
        was_dragging = split.dragging
        if split.handle(event, focused=True) or (was_dragging and not split.dragging):
            return Action.REDRAW

    with TestScreen(41, 4, draw, update) as screen:
        screen.send(KeyEvent("right", shift=True))
        assert split.position == 5250
        screen.resize(20, 4)
        assert screen.snapshot().startswith("Build passed")
```

- The defaults are `axis="columns"` (left and right), a minimum of one cell per pane, `initial_percent=50` and `narrow="first"`. Use `axis="rows"` for top and bottom. Each minimum is 1–8192 cells, the initial percentage is 1–99, and the area must fit inside 8192 × 8192. A zero-sized area disables input. Changing the area or options cancels a drag.
- Pass `focused=True` to enable arrow keys along the axis, Shift+arrow for five cells, Home/End for the limits, and Enter to reset. In a live `App(mouse=True)`, forward absolute pointer events even outside the divider. Drag with the left button, press Esc to undo a drag, or middle-click to reset.
- `handle` returns `True` for consumed events. Forward focus loss and complete `PasteEvent` objects even without keyboard focus. They roll back a drag and return `False` so other controls can process them. If this ends a drag, request a redraw even when the other control ignores the event.
- Save `split.position` after `split.dragging` becomes false. It is the first pane’s share excluding the divider, in basis points (1–9999, where 5250 means 52.50%). Restore with `Split(position)` or assign `split.position`. Zero follows `initial_percent`. Assignment clears input geometry until the next layout. `Split` needs no `close()`.

### Route focus and modal input

Declare the visible hit areas in Tab and paint order. Use a stable positive integer ID per control. The router clips each rectangle to the screen, keeps focus by ID after a resize, and skips disabled or empty controls. `sync()` returns the focused ID, or `None`. Paint a button with `ui.button(x, y, width, height, label, focused=...)`.

```python
from tidal import Focus, KeyEvent, MouseEvent, Region, Tidal

with Focus(4) as focus, Tidal(40, 8) as ui:
    editor = Region(1, 0, 0, 40, 6, capture=True)
    clear = Region(2, 0, 7, 10, 1, capture=True)
    controls = [editor, clear]
    focus.sync(ui, controls)
    route = focus.route(KeyEvent("tab"))
    assert route.focused == clear.id
    focus.route(MouseEvent("left", "press", 2, 7))
    assert focus.pressed == clear.id and focus.confirmed is None
    label = "Clear"
    ui.button(*clear.area, label, focused=focus.current == clear.id,
              pressed=focus.pressed == clear.id)
    focus.route(MouseEvent("left", "release", 2, 7))
    assert focus.confirmed == clear.id
    assert focus.button_caption(clear.id, label) == "full"

    # Opening a dialog changes the targets. Retire the old layout now.
    focus.invalidate()
    late = focus.route(KeyEvent("enter"))
    assert late.consumed and late.target is None and focus.confirmed is None

    # Sync the new layout when drawing it.
    keep = Region(3, 5, 3, 12, 1, capture=True, modal=True)
    discard = Region(4, 20, 3, 12, 1, capture=True, modal=True)
    focus.sync(ui, [*controls, keep, discard], modal=True)
    assert focus.current == keep.id
    assert focus.bounds(editor.id) is None
    focus.invalidate()  # close the dialog
    focus.sync(ui, controls)
    assert focus.current == clear.id
```

- Call `focus.sync(ui, regions, modal=...)` before painting each frame. `Focus()` fits 64 regions by default, up to 1,024 with `capacity`. A rejected frame clears routing until a valid sync. `focus.set(id)` returns whether the control was eligible.
- When switching records or opening a dialog, call `focus.invalidate()` and return `Action.REDRAW`. For example, retire a **Keep** button before reusing its ID and bounds for **Discard**. A paint-only change to the same button needs just the usual `sync`. Until the next sync, routes consume events without a target. This clears capture, confirmation and any paste in progress. It preserves the preferred focus and modal return target. Before the first valid sync or after a rejected sync, invalidation has no effect and routing still raises `RuntimeError`.
- The guard ends at sync. It cannot discard bytes still buffered in the terminal or protect shortcuts that bypass the router. In this checkout [snippets.py](snippets.py) retires the layout on terminal focus loss and ignores input, including Ctrl+S, until the first draw after focus returns. `App` itself still delivers background events. Verify the record ID before acting.
- Send the **original** event to `route.target` when present, even if `route.consumed` is true. Check `consumed` before running fallback shortcuts. Tab and Shift+Tab traverse the active scope.
- A size change or screen closure retires the old geometry. Until the next successful sync, captions are hidden and events are consumed without a target. A press cannot confirm on a resized or replacement screen, even at identical bounds.
- A bracketed paste can survive a resize if you sync the same owner on the same screen before routing another event. Routing while stale, switching screens or modal scope, losing the control or moving focus discards the paste even if focus returns. The callback still receives the complete event, but `focus.route(event)` returns `target=None, consumed=True`. A manually created `PasteEvent` targets the live focused control.
- Mouse coordinates in the event are absolute. For custom controls, `route.x` and `route.y` are clamped local coordinates and `route.inside` reports a hit. The last overlapping region wins. A disabled region blocks clicks through it. Set `capture=True` for a drag that can leave its original region. Forward `FocusEvent(False)` to an editor losing focus to end a drag.
- For a button, set `capture=True` and call `focus.route(event)` once. Act only if `focus.confirmed == button.id` immediately afterwards, before another event, `sync()` or `set()`. Plain Enter or Space works even without capture. A left click confirms on release over the original topmost button. Editors can also return IDs, so always compare against a specific button.
- For irreversible actions, also require `focus.button_caption(button.id, label) == "full"`. Pass the original centered label used by `ui.button` and register every overlay in paint order. The check uses geometry without reading the screen. Covered padding alone leaves the label full. `"partial"` means at least one whole non-space glyph survives. Padding or an ellipsis alone counts as `"hidden"`. Older libraries without the query raise `NotImplementedError`.
- Redraw when `focus.pressed` changes. It reports the held ID while inside, `None` outside, and the ID again on dragging back. A blur, key, paste, lost capture, change of clipped bounds or overlay covering the press point cancels the click. The snippets app marks a held button with `*` and keyboard focus with `>`.
- `modal=True` restricts input to modal regions until the next non-modal sync. In [snippets.py](snippets.py), choose **Clear** and press Tab to switch between **Keep editing** and **Discard**. Esc returns to Clear without changing the draft.

### Restore focus through nested dialogs

With **this checkout**, use `focus.sync_path(ui, regions, modal_ids)` on every draw. Pass the full sequence of open dialog IDs, outermost first. Use up to 16 distinct integers from 1 through 4,294,967,295. Dialog IDs are independent of control IDs. Keep them stable while a dialog is open and change the ID when replacing it, even if both dialogs use the same buttons.

Mark only the top dialog's controls with `modal=True`. Omit controls from intermediate dialogs. You may include unmarked background regions with unique IDs. Even an empty top dialog blocks the background. The app owns the stack and each dialog's data. The router remembers keyboard focus at each level.

```python
from tidal import Focus, KeyEvent, Region, Tidal

home = [Region(10, 0, 0, 8, 1), Region(11, 8, 0, 8, 1)]
review = [Region(20, 0, 1, 8, 1, modal=True), Region(21, 8, 1, 8, 1, modal=True)]
help_page = [Region(30, 0, 2, 8, 1, modal=True)]

with Focus(2) as focus, Tidal(16, 3) as ui:
    focus.sync_path(ui, home, ())
    focus.route(KeyEvent("tab"))  # Review button
    focus.invalidate()
    focus.sync_path(ui, review, (7,))
    focus.route(KeyEvent("tab"))  # Help button
    focus.invalidate()
    focus.sync_path(ui, help_page, (7, 9))
    focus.invalidate()
    focus.sync_path(ui, review, (7,))
    assert focus.current == 21
    focus.invalidate()
    focus.sync_path(ui, home, ())
    assert focus.current == 11
```

When opening, replacing or closing a dialog, call `focus.invalidate()`, request a redraw and pause app shortcuts until the next sync. Changing any part of the path cancels held presses and unfinished routed pastes. Check `focus.confirmed` against the current dialog's button IDs. A rejected sync clears routing and all return targets.

The original `sync` uses the same root as `()` and maps `modal=True` to `(1,)`. It works on older libraries. An explicit `sync_path` call requires a matching native library and raises `NotImplementedError` when the symbol is missing.

### Place a tooltip

With `App(mouse=True, hover=True)`, save the latest mouse `(x, y)`, request a redraw and clear the pointer on focus loss. Recompute the anchor and hit each frame so resizing can hide or move the hint.

```python
from tidal import Attr, Focus, Region, Tidal, place_popup

def draw(ui, focus, pointer):
    ui.clear()
    help_key = Region(1, max(0, ui.width - 3), ui.height - 1, 3, 1)
    focus.sync(ui, [help_key])
    ui.text(help_key.x, help_key.y, "[?]")
    if pointer and focus.hit(*pointer) == help_key.id:
        hint = "F5 to refresh"
        width = ui.measure(hint)
        tip = place_popup((0, 0, ui.width, ui.height), help_key.area, width, 1)
        if tip and tip.area.width == width:
            ui.wrapped_text(*tip.area, hint, attrs=Attr.REVERSE)

with Focus() as focus, Tidal(16, 2) as ui:
    draw(ui, focus, (14, 1))
    assert "F5 to refresh" in ui.snapshot()
```

`focus.hit(x, y)` returns the topmost eligible ID or `None`. It ignores capture, respects the modal scope and leaves focus unchanged. Disabled controls block hits beneath them.

`place_popup(bounds, anchor, width, height)` takes absolute cell rectangles and returns a `Popup` with the visible `area` and actual `side`, or `None` if hidden. It only computes geometry. Use `side="below"` (default), `"above"`, `"right"` or `"left"`, `align="start"`, `"center"` or `"end"`, and a cell `gap` (default 0). The default `policy="flip"` tries the opposite side too. `"around"` considers all four and `"fixed"` only the requested side. The largest visible area wins, preferring the requested side on ties. Rectangle endpoints, sizes and gap must fit 0–8192.

### Test the same callbacks without a terminal

`TestScreen` draws on creation with a manual clock starting at zero. Pass the same `draw`, `on_event` and optional `on_tick` and `on_wake` callbacks to `app.run` in a live terminal. To test a worker result, enqueue it and call `screen.wake()` on the test thread. It runs `on_wake()` once, applies the action immediately and returns it, even while unfocused.

```python
from tidal import Action, Choice, KeyEvent, Picker, TestScreen

with Picker(["Tokyo", "京都", "大阪"]) as cities:
    def draw(ui):
        cities.draw(ui)

    def on_event(event):
        result = cities.handle(event)
        if result in (Choice.CHOSEN, Choice.CANCELLED):
            return Action.QUIT
        if result is not Choice.IGNORED:
            return Action.REDRAW

    with TestScreen(8, 2, draw, on_event) as scene:
        scene.feed("京".encode())
        scene.assert_snapshot("京      \n> 京都  ")
        assert cities.count == 1
        assert cities.selected == 1
        scene.send(KeyEvent("enter"))
        assert scene.done
```

`feed(bytes)` runs the streaming VT decoder. It preserves split keys and bracketed paste across calls, and coalesces redraws within each input burst. Use `timeout()` to resolve a lone Escape or `send(event)` to inject a typed event.

To test an inline prompt on any platform, pass physical dimensions to `TestScreen(60, 20, draw, on_event, inline_rows=3)` and `resize()`. The grid is 60 × 3. Resizing to 60 × 10 forces a full repaint, and 60 × 2 shrinks the grid. `render()` emits relative ANSI output. Only a first-row text cursor positions the terminal cursor. Inline mode ignores mouse events from both `feed` and `send` and rejects `mouse=True`. Full-screen tests (`inline_rows=0`) accept injected mouse events with either mouse setting.

With this checkout’s Python and native library, each `TestScreen.feed()` simulates one terminal read. A Tab before a split paste opener selects its owner. If the keyboard owner changes while the opener is incomplete, the decoder discards the stale paste and any adjacent Enter in the same read. Resizing with the same owner preserves the paste.

With `focused_input=True`, a window focus change during the opener or paste also discards the paste and any plain Enter keys immediately after its end in that read. This includes a paste started in the background. Ctrl+Enter and Enter in the next read still reach the handler. Use `screen.send(FocusEvent(False))` and `screen.send(FocusEvent(True))` between chunks to simulate separate Windows focus records.

Resizing, changing window focus or invalidating the hit map discards a split mouse press or move, including the drag and release of a discarded press. A release for an earlier valid press still reaches the decoder. In full screen, a discarded left press or its delayed release also suppresses plain Enter keys immediately following it in that read. A separate `feed(b"\r")` still works. Inline prompts ignore mouse reports and keep those Enter keys.

If you drive `Decoder` yourself, call `decoder.retire_pointer()` after input targets change, before feeding more bytes. The standalone decoder keeps Enter keys. Older native libraries may lack these checks.

- `advance(seconds)` moves time forward and draws at most one due frame. It never triggers ticks. Check `requested_fps` for a pending frame or `None` when idle. Pass `reduced_motion=True` to test that preference independently of the environment.
- With `on_tick=update`, the first tick now runs automatically before the first draw. If an existing test calls `tick()` to trigger the first update, remove that call. Each `tick()` simulates one **additional** interval and returns `Action.IGNORE` while unfocused.
- After focus loss, a burst that ends focused triggers one tick after all its events and before the redraw. A repeated focus-in report forces a full repaint without an extra tick. A tick returning `Action.QUIT` sets `done` and skips that draw.
- `resize(width, height)` repaints. `snapshot()` keeps trailing spaces and `assert_snapshot()` shows a line diff on mismatch. `render()` commits the ANSI diff and returns its bytes. It returns `b""` for an unchanged screen unless invalidated, for example by a focus-in report.

## Draw images alongside text

[preview.py](preview.py) draws a sample tide chart or loads a local PNG. The default preview is plain text. Use `--ansi` for a single color frame or redirect `--ppm` to save an uncompressed image. From the SDK root or a built checkout, run

```sh
python3 bindings/python/preview.py
python3 bindings/python/preview.py chart.png --ansi
python3 bindings/python/preview.py --ppm > tide.ppm
```

A `PixelSurface` is an offscreen RGB image. Draw it into ordinary cells before adding labels. It can close before you send the frame.

```python
from tidal import PixelSurface, Tidal

with Tidal(40, 11) as ui:
    with PixelSurface(160, 80) as image:
        image.gradient(0, 0, 160, 80, 0x101935, 0x20658A)
        with image.clip(4, 4, 152, 72):
            image.line(0, 64, 132, 18, 0x7DEFD1, thickness=5)
            image.circle(132, 18, 9, 0xFFCD75)
        image.draw_to(ui, height=10)
    ui.text(0, 10, "Water level")
    frame = ui.render()
    assert frame and ui.render() == b""
```

If you already have packed RGB24 data, use `ui.draw_rgb(data, src_width, src_height, x=0, y=0, width=None, height=None)`. Supply exactly three bytes per pixel in row order. Source axes are 1–8,192 with up to 16,777,216 pixels. This path only loads the cell library. `image.draw_to(ui, ...)` borrows the image during the call. Both routes participate in ordinary frame diffing.

- Placement uses cells. Omitted dimensions extend to the grid edge. Tidal clips the rectangle before fitting. Use `fit="contain"` (default, black padding or set `background`), `"cover"` (crop), or `"stretch"`.
- The default `mode="quadrants"` uses up to four regions per cell. Use `"half"` for upper half blocks or `"mono"` for ASCII shading. Choose the screen's color mode before drawing. A monochrome screen always uses shading.
- Surface dimensions are 1–8,192 with up to 8,388,608 pixels. Drawing coordinates stay absolute inside `clip()`, which intersects up to 32 nested rectangles and restores on exit. Finish clips before `resize()`, `write_rgb()` or `load_png()`.
- Colors are `0xRRGGBB`. Set `alpha` from 0 to 255. Combine `pixel`, `rect`, `border`, `gradient`, `shadow`, `glass`, `circle`, `glow` and `line`. `text` and `measure` return the advance in pixels. Pass up to 4,096 UTF-8 bytes, `size=1..256`, `bold=True` or `False` and `tracking=-64..64`. Use `mask(data, width, height, x, y, color)` with one coverage byte per pixel for externally shaped glyphs.
- `rgb()` returns owned bytes. Reuse a contiguous `bytearray(3 * width * height)` with `copy_rgb(output)` or replace all pixels with `write_rgb(data)`. Scale another surface with `composite(source, x, y, width, height)`, or use `composite_rgb(data, src_width, src_height, x, y, width, height)`.
- `load_png(data, max_width=1280, max_height=960, background=0xFFFFFF)` fits a static 8-bit non-interlaced PNG without enlargement, flattens alpha and updates `width` and `height`. Limit input to 16 MiB and 16,777,216 pixels. Axes are at most 8,192, or up to 32,768 high with `allow_tall=True`. The output bounds must fit the surface limits. Decode failures preserve the image. Catch `PngError` and check its `status` against `PngStatus`.
- For a known Kitty Graphics terminal, `kitty(image_id, cols, rows)` and `remove_kitty(image_id)` return independent command bytes. Use a unique nonzero 32-bit ID you own. The library sends nothing and never probes the terminal.

### Save a PNG

`encode_png()` returns independent `bytes`. This example closes the image before writing the file. Choose a new filename so `"xb"` can create it.

```python
from tidal import PixelSurface

with PixelSurface(144, 32) as image:
    image.clear(0x101935)
    image.text(8, 6, "Backup  72%", 0x69E1E5, bold=True)
    png = image.encode_png()

with open("status.png", "xb") as output:
    output.write(png)
```

The lossless, non-interlaced RGB PNG covers the entire surface even inside `clip()`. Only pixels are saved. Large exports can exceed the 16 MiB input limit of `load_png()` and `load_png_exact()`. Older pixel libraries without the encoder raise `NotImplementedError`.

### Center a pixel label and check glyph coverage

This example centers the ink horizontally with the baseline at pixel 24. It uses the English label when the Japanese glyph is missing. Try it first without an atlas.

```python
from pathlib import Path
from tidal import PixelSurface

with PixelSurface(96, 32) as image:
    atlas = Path("labels.tka")
    if atlas.is_file():
        image.set_atlas(atlas.read_bytes())
    label = "海"
    m = image.metrics(label, size=16)
    if m.missing:
        label = "Sea"
        m = image.metrics(label, size=16)
    x = (image.width - m.left - m.right) / 2
    advance = image.text(x, 24 - m.baseline, label, size=16)
    assert advance == m.advance == image.measure(label, size=16)
```

To add the Japanese glyph, generate an atlas from a font that includes it. Run `python3 src/fonts/coverage.py --font /path/to/font.otf --size 16 --chars "海" --out labels.tka` from the SDK root with Pillow installed. Run the example again from that directory. Check the font license before distributing masks. Only the generator needs Pillow.

- `metrics()` returns immutable `TextMetrics`. The baseline and conservative bounds (`left`, `top`, `right`, `bottom`) are offsets from the drawing origin. Bounds can extend past the advance and are all zero for text without ink. `fallback` counts atlas glyphs and `missing` counts substitutions.
- `set_atlas(data)` copies up to 16 MiB of TKA1 bytes for one surface. The bundled font takes priority. Masks match their exact size and work with either weight. The atlas survives resizing. Invalid data raises `ValueError` and keeps the previous atlas. `clear_atlas()` restores the bundled font alone. Redraw after either change.
- With an older pixel library, `measure()` still measures the bundled font. The new methods raise `NotImplementedError` if the required exports are missing.

### Share a gradient across shapes

The same paint colors a rounded bar and a line. The reflected gradient reverses direction halfway across the image.

```python
from tidal import Gradient, GradientStop, PathCommand as P, PixelSurface, VectorPath

paint = Gradient((0, 0), (32, 0), [
    GradientStop(0, 0x224488), GradientStop(0.5, 0x46DCC9), GradientStop(1, 0xFFF2C2),
], spread="reflect")
with PixelSurface(64, 24) as image, VectorPath([P.move(0, 20), P.line(64, 12)]) as line:
    image.clear(0x101935)
    image.paint_rect(0, 0, 64, 8, paint, radius=4)
    image.stroke_gradient(line, paint, width=3)
    assert image.color_at(12, 4) == paint.sample(12.5, 4.5)[0]
```

- `Gradient(start, end, stops)` copies 2–16 stops in nondecreasing offset order (0–1). Each stop takes an RGB color and optional `alpha=255`. Equal offsets create hard edges, with the last stop winning at the edge. Interpolation uses premultiplied OKLab.
- Choose `kind="linear"` (default), `"radial"` (center to radius) or `"sweep"` (one clockwise turn from the start ray). The two points must differ at float32 precision. Use `spread="pad"` to hold endpoint colors, `"repeat"` to tile or `"reflect"` to alternate directions.
- `sample(x, y)` returns `(color, alpha)` at the exact point. Drawing samples pixel centers and applies coverage and optional global `alpha` (0–255). `fill_gradient(path, paint)` and `stroke_gradient(path, paint)` accept the same options as their solid counterparts. Clips and path transforms leave paint coordinates fixed. Older libraries still support `image.gradient(..., top, bottom)` for two-color vertical fills.

### Plot irregular measurements

Use one `Scale` per axis. Here the horizontal spacing follows elapsed seconds. The vertical axis shows particle counts on a log scale, with larger readings higher on the screen.

```python
import math
from array import array
from tidal import PixelSurface, Scale

time = Scale(0, 60, 8, 248)
counts = Scale(1, 1000, 88, 8, kind="log")
seconds = array("d", [0, 2, 5, 19, 31, 60])
readings = [12, 50, 820, math.nan, 92, 3]
with PixelSurface(256, 96) as image:
    image.clear(0x0B0E18)
    for tick in counts.ticks(4):
        row = counts.project(tick)
        if row is not None:
            image.line(8, row, 248, row, 0x374353)
    previous = None
    for point in time.points(counts, seconds, readings):
        if previous is not None and not point.move:
            image.line(previous.x, previous.y, point.x, point.y, 0x6BEBD2)
        image.circle(point.x, point.y, 3, 0x6BEBD2)
        previous = point
    rgb = image.rgb()
assert time.invert(128) == 30  # Pointer at pixel 128.
assert time.nearest(seconds, 128) == 4  # Source row at 31 seconds.
```

Pass finite, nondecreasing times to `points` and `nearest`. Repeated times are fine. Each call copies and validates up to 1,048,576 rows. `nearest` returns the closest visible x in screen space as a source index, choosing the earliest tie even if its reading is missing. It returns `None` outside the axis or with no visible times.

`points` requires equal lengths. Each rounded x column keeps at most four samples in source order (first, minimum, maximum and last). Use `point.index` to look up a label. Missing, nonfinite or out-of-domain readings break the stroke, so always respect `point.move`. A short run inside a dense column may disappear.

Both intervals need distinct finite endpoints and either may descend. Log domains must be positive. `ticks(capacity=6)` returns up to 256 domain values in axis order. `project` and `invert` return `None` for nonfinite or out-of-bounds input.

`project_many` and `invert_many` return a new `array("d")` with NaN for each nonfinite or out-of-bounds sample. They accept up to 1,048,576 numbers per call. Use `array("d")` or a native one-dimensional float64 memoryview for a bulk copy. The input stays unchanged.

`Scale` needs only the core library and works outside a draw callback. Older libraries without chart scales raise `NotImplementedError` on construction.

### Align a pixel trace with a terminal chart

Draw a Braille overview and a more detailed graph below it. Use the same evenly spaced samples and vertical range for both. Here a missing reading breaks the line, and a circle marks the peak.

```python
from array import array
from tidal import PixelSurface, Tidal

readings = array("f", [19, 37, 84, 53, float("nan"), 41, 62, 40])
with Tidal(32, 8) as ui, PixelSurface(256, 96) as image:
    lane = ui.trace(readings, height=2, extent=(0, 100), highlight=(2, 3))
    image.clear(0x0B0E18)
    assert lane.extent is not None
    plot = image.trace(readings, 0, 0, image.width, image.height,
                       extent=lane.extent, columns=lane.area.width)
    peak = plot.point(2, readings[2])
    if peak is not None:
        image.circle(*peak, 4, 0xFFCD75)
    image.draw_to(ui, 0, 2, 32, 6, fit="stretch")
    frame = ui.render()
```

- `image.trace(values, x, y, width, height, *, extent=(low, high))` strokes existing pixels inside the rectangle and active clip. Use a nonempty integer rectangle within 8,192 pixels on each axis. Bounds must be finite with `low <= high`. Equal bounds center the line. Defaults are `color=0x69E1E5`, `thickness=1.75` (positive, at most 16) and `alpha=255`. Translucent segments blend separately where they overlap.
- `columns=0` draws a standalone trace. For a shared time axis, pass the cell plot's width and allow at least two pixels per column. The immutable `PixelTrace` holds only geometry. Give `point(index, value)` the original reading to get its absolute pixel center before clipping, or `None` for a missing or out-of-range point.
- Both methods accept up to 1,048,576 float32 readings. NaN and infinities mark gaps. Keep `array("f")` values unchanged during drawing so the renderer can borrow them. The pixel method raises `NotImplementedError` on older libraries without trace support.

For a live rolling window, hold the displayed samples steady while `brush.dragging`. Changing the sample count or plot area cancels the preview. When dropping old samples from a fixed-length window, shift the selection too. Preserve its active end so Shift+Arrow keeps extending in the same direction.

```python
from tidal import Brush

def rebase(brush: Brush, dropped: int) -> None:
    selected = brush.range
    if selected is not None:
        brush.set(max(0, selected.first - dropped), max(0, selected.end - dropped),
                  reverse=brush.cursor == selected.first)
```

### Zoom in on an image

Keep an `ImageViewport` between frames. Here the pointer is over destination pixel (48, 42). Subtract the drawing origin and use the pixel center to zoom in on the same spot.

```python
from tidal import ImageViewport, PixelSurface, Sampling

with PixelSurface(160, 80) as source, PixelSurface(96, 84) as canvas:
    source.gradient(0, 0, 160, 80, 0x101935, 0x20658A)
    source.circle(81, 41, 3, 0xFFCD75)
    view = ImageViewport(source.width, source.height, 80, 80)
    x, y = 8, 2
    pointer = (48.5 - x, 42.5 - y)
    assert view.pixel_at(0.5, 0.5) is None  # top margin at fit
    view.zoom_at(4, *pointer)
    assert view.pixel_at(*pointer) == (81, 41)
    canvas.draw_view(source, view, x, y, sampling=Sampling.NEAREST)
```

- `zoom_at(zoom, x, y)` sets magnification relative to fit, clamped to 1–8,192. `drag(dx, dy)` moves the image in display pixels. `move_to(source_x, source_y)` centers a source point where bounds allow. `resize(width, height)` preserves zoom and adjusts the center if needed. `reset()` restores fit.
- `project(x, y)` maps a source point to local display coordinates. `unproject(x, y)` reverses that mapping. Both return continuous coordinates even outside the image. `pixel_at(x, y)` returns source indices or `None` in margins or outside the target. `scale` gives display pixels per source pixel.
- The viewport stores geometry only. Inspect `center_x`, `center_y`, `zoom`, `width` and `height`, or save an independent view with `copy.copy(view)`. Source axes are 1–8,192 and target axes 1–65,535. Coordinates and deltas must be finite with magnitude ≤ 1,048,576.
- Draw between distinct surfaces with a source matching `source_width` and `source_height`. Drawing respects the destination clip, preserves margins and accepts an integer origin and `alpha=0..255`.
- `Sampling.AUTO` (default) averages covered pixels when shrinking and keeps sharp pixel edges when enlarging. Choose `Sampling.NEAREST` or bilinear `Sampling.LINEAR` for a fixed method. Older pixel libraries without this API raise `NotImplementedError` on viewport creation.

### Draw and hit-test reusable paths

Compile the marker once. Each placement uses the same contours and its own transform. Test the pin, its hole and its tip in image pixels.

```python
import math
from tidal import PathCommand as P, PixelSurface, Transform, VectorPath

pin = [
    P.move(0, 12), P.cubic(-2, 9, -6, 5, -6, 0),
    P.quadratic(-6, -6, 0, -6), P.quadratic(6, -6, 6, 0),
    P.cubic(6, 5, 2, 9, 0, 12), P.close(),
    P.arc(0, 0, 2, 2, 0, math.tau), P.close(),
]
with VectorPath(pin) as path, PixelSurface(72, 36) as image:
    image.clear(0x172330)
    for x in (18, 54):
        t = Transform().scale(1.25).translate(x, 15)
        image.fill_path(path, 0x64CED3, transform=t, alpha=210)
        image.stroke_path(path, 0xFFDF97, transform=t, width=2)
        assert path.contains(x, 22, transform=t)
        assert not path.contains(x, 15, transform=t)
        assert path.contains_stroke(x, 30, transform=t, width=2)
    rgb = image.rgb()
```

- Start a path or a new contour after `P.close()` with `P.move` or `P.arc`. Add `line`, `quadratic` or `cubic` segments with control points first and the endpoint last. Fills close open contours. Strokes have round caps and joins. The default `FillRule.EVEN_ODD` makes the inner contour a hole. Use `rule=FillRule.NON_ZERO` for winding-based fills and matching `contains` tests.
- `P.arc(cx, cy, rx, ry, start, sweep)` draws an ellipse segment with positive radii. Angles are radians, starting at the right and increasing clockwise. Sweep up to one turn in either direction. An open contour connects to the arc's start with a straight line. A zero sweep only moves or connects to that point.
- `Transform()` starts at identity. Chain `scale`, `rotate(radians)`, `translate` or `then(other)` in the order to apply them. Stroke width stays in device pixels (0 < width ≤ 16,384). Hit tests ignore the surface clip, antialiasing and opacity.
- `VectorPath(commands, tolerance=0.2)` accepts 1–1,024 commands and up to 1,024 flattened vertices. Reduce tolerance (0.001–4,096 path units) for detail at large scales. Coordinates, transformed points and matrix coefficients must be finite with magnitude ≤ 1,048,576.
- Use the same pixel library and creating thread for paths and surfaces. A path owns its points and survives surface resize or closure. Use `with` or `path.close()` to release it. Older pixel libraries without path support raise `NotImplementedError` on path construction.

### Snap a pointer to a path

Use the stroke bounds to skip distant shapes. For nearby shapes, test the actual distance in pixels and map the snapped point back to local coordinates.

```python
from tidal import PathCommand as P, Transform, VectorPath

t = Transform().scale(2).translate(4, 8)
pointer = (14, 9)
with VectorPath([P.move(0, 0), P.line(10, 0), P.line(10, 10)]) as path:
    box = path.bounds(transform=t, stroke_width=4)
    if box and box.contains(*pointer):
        snap = path.nearest(*pointer, transform=t)
        if snap and snap.distance <= 2:
            local = t.inverse().point(snap.x, snap.y)
            assert local == (5, 0)
            assert snap.segment == 0 and snap.t == 0.5
```

`bounds()` includes the edges of the flattened path. A positive `stroke_width` expands the box by half that width on each side. `nearest()` uses the centerline, including explicit closes. Segments are numbered from zero across contours. The first wins ties and a collapsed segment has `t=0`. Both queries ignore clipping and opacity and return `None` for paths without segments.

Use `t.point(x, y)` for a position and `t.vector(dx, dy)` for a drag delta without translation. `inverse()` raises `ValueError` for singular or out-of-range results. Older pixel libraries without these queries raise `NotImplementedError` when you call them.

## Build from a source checkout

From the repository root with Zig 0.14.1, build the shared libraries and run the [demo](demo.py). To use this build with `tools/new.py`, pass `--prefix zig-out`.

```sh
zig build native pixels -Doptimize=ReleaseSafe
python3 bindings/python/demo.py
```

The demo runs for five seconds in a terminal. Redirecting stdout captures one ANSI frame. To run `status.py` from the checkout without a wheel, use `PYTHONPATH=bindings/python python3 status.py` on Linux or macOS. The source module looks for the library beside `tidal.py`, then in `zig-out`, then in the matching `dist` directory.

## Rebuild the wheels

With all four targets in `dist/`, package their shared libraries. The second command tests the source binding on this host, preferring a local `zig-out` build over `dist/`. Use `--target linux-x64` to package just one target or `--out-dir` to change the default `dist/wheels` output directory.

```sh
python3 bindings/python/build_wheels.py --prefix dist
python3 bindings/python/test_tidal.py
```

The [binding tests](test_tidal.py) are grouped by API in [`tidal_tests/`](tidal_tests/).
Run a single class with `python3 bindings/python/test_tidal.py TestVectorPath`.
Use `python3 -m unittest discover -s bindings/python` to include the counter and snippets starter tests.

## Practical limits

- Use each screen, pixel surface and `Decoder` on its creating thread. Close screens and pixel surfaces with `with` or `close()`.
- Each grid dimension is 1–8,192 cells, with at most 1,048,576 cells total. Resizing to different dimensions clears the grid.
- `text()` draws one line of `str` or UTF-8 `bytes`, up to 1 MiB. It returns the number of columns drawn. Pass `max_width` to clip the line.
- `Decoder.feed()` accepts up to 65,536 bytes per call. It recognizes bracketed paste when the terminal supplies the delimiters. Check `PasteEvent.truncated` before accepting a paste. Keep pasted data separate from keyboard shortcuts.
- For custom loops, route events as you iterate `for event in decoder.iter_feed(data):`. Finish the iterator before using the decoder again. This lets Tab move focus before a paste in the same batch, as in `App` and `TestScreen`. With the eager list from `feed()`, routing Tab after decoding the paste causes the router to discard it.

[日本語ガイド](../../docs/PYTHON.md) · [Python tests](test_tidal.py)
