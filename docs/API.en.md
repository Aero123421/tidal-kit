# Find the same operation in another language

[日本語](API.md) · [Start a project](STARTERS.md) · [Who owns the terminal?](ARCHITECTURE.en.md) · [Platform limits](TERMINAL.md)

For an existing app, start in the language that already owns your data. An image comparison, for instance, needs the original RGB bytes, the rectangle where the image fits and a way to map a click back to the source. Those operations are available in all seven languages. [Inspect](INSPECT.md) shows how the three fit together in Zig.

## Pick an entry point

Use the first column of APIs to let Tidal manage terminal setup, events and cleanup. Use the second to draw into memory or to supply your own I/O. [Test screens](TEST-SCREEN.md) run app logic with controlled input.

| Host | Run an app | Draw in memory | Check a frame |
| --- | --- | --- | --- |
| [Zig 0.14.1](EMBED.md) | `ui.run` | `ui.Grid` or `ui.Renderer` | `ui.testing.init` |
| [Rust](../bindings/rust/README.md) | `run` | `Tidal` | `TestScreen` |
| [Go](../bindings/go/README.md) | `Run` | `Surface` | `NewTestScreen` |
| [C11](C.md) | `tidal_run` in [tidal_app.h](../include/tidal_app.h) | `tidal_create` | [`tidal_test_screen`](C.md#test-the-counter) |
| [Python](../bindings/python/README.md) | `App.run` or `run_async` | `Tidal` | `TestScreen` |
| [JavaScript and TypeScript](../bindings/js/README.md) | `runApp` in Node.js | `Tidal` | `TestScreen` from `tidal-kit/testing` |

The [Zig 0.17.1 adapter](../bindings/zig17/README.md) links a native archive. Its `App.run`, `Canvas` and `TestScreen` support the counter, picker, draft editor and jobs examples. Use Zig 0.14.1 for the full source framework, including [typed views](COMPONENTS.md). TypeScript uses the JavaScript runtime and the package's declarations.

The [design system](DESIGN.md) and list/detail layout are shared by Zig, C, Rust, Go, Python, JavaScript and TypeScript in this checkout. [Files](FILES.md) demonstrates focus and selection across panes. Zig 0.14.1 also has typed view modifiers. These additions require a build after v2.0.0.

## Port a screen

Each row links to the operation and a runnable client or comparison. For background work, use the [worker guide](WORKERS.md) to return results to the UI thread.

| Task | Shared behavior | Code to compare |
| --- | --- | --- |
| [Select records](CHOOSE.md#embed-a-picker) | Keep original indices through filtering and multiple selection | [Picker clients](../tests/picker_parity.py) |
| [Test a program](TEST-SCREEN.md#split-a-click-across-a-resize) | Replay a click interrupted by a resize and compare the selected file format in full-screen and inline sessions | [Test screens](../tests/screen_parity.py) |
| [Search a log](LOGS.md#build-a-search-preview) | Skip color codes and hidden titles, then highlight the match in terminal columns | [ANSI clients](../tests/ansi_parity.py) |
| [Review a patch](DIFF.md#attach-a-comment-to-a-source-line) | Select a side and read the original path label, line number and text | [Diff clients](../tests/diff_parity.py) |
| [Edit a draft](TEXTAREA.md) | Preserve line breaks, query selection, undo a paste and wrap to the available width | [Editor clients](../tests/editor_parity.py) |
| [Open a dialog over another](DIALOGS.md) | Restore the previous control and cancel stale presses when a dialog is replaced | [Nested focus tests](../tests/native_focus.c) |
| [Fit a layout](ARRANGE.md) | Distribute space by weights, bounds and priority | [17 layouts](../tests/arrange_parity.py) |
| [Wrap controls](FLOW.md) | Lay out buttons at their measured widths and use the same rectangles for clicks | [Flow clients](../tests/flow_parity.py) |
| [Fit a label](READABLE-LABELS.md) | Keep whole glyphs when cutting a path or highlighting a search hit | [Prefix and suffix](../tests/fit_parity.py) · [Search context](../tests/excerpt_parity.py) |
| [Keep a status line readable](DESIGN.md#keep-status-phrases-whole) | Reserve the end for a position and shorten lower-priority phrases first | [Workspace clients](../tests/workspace_parity.py) |
| [Bind shortcuts](SHORTCUTS.md) | Choose captions for the active screen, route unhandled keys and look up click targets | [Shortcut clients](../tests/shortcuts_parity.py) |
| [Browse a table](DATA-GRID.md) | Paint visible rows, scroll to a cell and retain a selection | [Grid clients](../tests/grid_parity.py) |
| [Track a drag](GESTURES.md) | Capture the press and map movement through the active rectangle | [Gesture clients](../tests/gesture_parity.py) |
| [Draw gradients](PAINTS.md) | Sample color stops, fill paths and stroke curves | [Pixel clients](../tests/image_parity.py) |
| [Probe a chart](SCALES.md) | Project values, keep gaps and find original observations | [Scale and series clients](../tests/scale_parity.py) |
| [Report progress](LIVE.md) | Update a bounded block, write a log above it and finish on a clean line | [Live output clients](../tests/live_parity.py) |
| [Export an SVG](SNAPSHOTS.md) | Capture the grid without committing the pending terminal frame | [SVG clients](../tests/svg_parity.py) |

For example, compare the same [editing sequence in Zig](../tests/editor_parity/main.zig), [Rust](../tests/editor_parity/main.rs), [Go](../tests/editor_parity/main.go), [C](../tests/editor_parity/main.c), [Python](../tests/editor_parity.py) and [TypeScript](../tests/editor_parity/main.mts). The test drives real clients through the public API. A mismatch identifies the client, operation, record and byte offset.

See [shortcut bars](HINT_BARS.md) for the same footer in all seven languages. Compare [live terminal clients](../tests/bar_terminal) for cell and image rendering.

## What changes when you switch hosts?

- **Pipelines.** In a POSIX shell, the [native picker](CHOOSE.md) can use the controlling terminal while stdin supplies records. For a Node.js [CLI prompt](../bindings/js/README.md#add-a-prompt-to-a-typescript-cli), reserve stdin for keys and stderr for the UI. Supply the choices separately. Let one component read terminal input.
- **Pictures.** To display RGB bytes you already own, use [image panes](PANES.md). To paint or encode them, use Zig's `raster.Surface`, the [C pixel API](../include/tidal_pixels.h) or `PixelSurface`. Enable the Rust `pixels` feature or the Go `tidal_pixels` build tag for that library. The [cell preview](inspect-cells.png) works when the terminal cannot display graphics.
- **Coordinates.** Count terminal columns, source pixels and UTF-8 bytes separately. A wide character occupies two columns. Measure the text you actually paint. Convert positions through the [fitted image](PANES.md), especially after resizing. See [Unicode limits](TEXT-WIDTH.md).
- **Memory.** C and Rust borrow the rendered ANSI buffer. Copy it before the next render if the writer retains it. Go, Python and JavaScript return an owned copy. A successful render advances the diff state. If the writer loses a frame, invalidate before drawing again.
- **Native and browser APIs.** Rust, Go, Python and C use native libraries. JavaScript and TypeScript load WebAssembly. In a browser, the host supplies input and displays the [Canvas view](../bindings/js/README.md). The [ABI checks](../tests/compat.c) mark shared calls with `API`, native-only calls with `NATIVE_API` and header helpers with `INLINE_API`. Use libraries, headers and bindings from one build.

## Verify a port

From the repository root on Linux x86-64, with the [contributor toolchains](../CONTRIBUTING.md) installed, run one comparison first. Set `TSC` to the path to `tsc` if it is outside your `PATH`.

```sh
zig build native native-static pixels wasm -Doptimize=ReleaseSafe
python3 -I tests/cross_language.py --list
python3 -I tests/cross_language.py --only editor --link shared
```

The [runner](../tests/cross_language.py) prints the individual command on failure. Omit both selectors to compare all cases with shared and static clients. Python always loads the shared library. Node.js runs the Wasm supplied to each client. For a layout regression, keep the failing grid size, event sequence and [first mismatching frame](SNAPSHOTS.md) together.
