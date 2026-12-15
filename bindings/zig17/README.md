# Tidal Kit for Zig 0.17.1

Use the packaged SDK for your target to build an app with Zig 0.17.1 alone.
The build translates `include/tidal.h` in Zig's cache and links the terminal
code from `lib/libtidal_static.a` or `lib/tidal_static.lib` on Windows.
Linux and macOS use the system C runtime. No target needs a Tidal shared
library or Zig compiler at runtime.

This adapter covers native ABI 1. It provides a Zig event loop, canvas,
searchable picker, multiline editor, virtual list, headless app tests and
raw access to the C API. The full source framework, including its Zig-only
widgets and templates, still uses Zig 0.14.1. Run the commands below
from this binding or your own app directory. The root build targets the
source framework.

## Run the counter example

Run these commands from the extracted release with Zig 0.17.1 on PATH.

```sh
cd bindings/zig17
zig build test
zig build run -- --snapshot
zig build run
```

Press **+** to increment and **q** to quit. The tests run without a terminal.
Ctrl+C also quits by default. To use it for copy or cancel, pass
`.quit_on_ctrl_c = false` to `App.run` or `App.open` and set
`screen.quit_on_ctrl_c = false` on the test screen. Keep another exit key.

All four example programs use `.standalone = true`. Use this option only
in a foreground CLI that owns its process signals. On Linux and macOS,
SIGINT, SIGTERM and SIGHUP request a normal exit, and SIGWINCH requests
a repaint. Keep these signals unblocked. Return from callbacks promptly
so the loop can restore terminal settings and signal handlers. If you use
`App.open`, always call `close` once after a successful open. Embedded
hosts should leave `standalone` off (the default). The Ctrl+C key option
above is independent of signal handling.

For a standalone project, copy this directory, edit [main.zig](main.zig)
and run `zig build -Dsdk=/absolute/path/to/dist/linux-x64` on Linux x86-64.
The examples in `zig-out/bin/` are `counter`, `projects`, `compose` and `jobs`.
In a copied project, pass `-Dsdk` to **every** build command, including tests
and individual examples. Place it before `--` so the build receives the path.

```sh
zig build test -Dsdk=/absolute/path/to/dist/linux-x64
zig build projects -Dsdk=/absolute/path/to/dist/linux-x64 -- --snapshot
```

## Select a target SDK

The default is the build host. Set `-Dtarget` to cross-compile. The build
selects the matching directory in the extracted release. The header and
archive must be from the same release and match the target.

| Target | SDK directory | Verification |
| --- | --- | --- |
| `x86_64-linux-gnu` | `dist/linux-x64` | Native Linux tests and terminal sessions |
| `aarch64-linux-gnu` | `dist/linux-arm64` | Linked on Linux x86-64, executed under QEMU |
| `x86_64-windows` | `dist/windows-x64` | Cross-linked on Linux x86-64, headless snapshots under Wine |
| `aarch64-macos` | `dist/macos-arm64` | Cross-linked ARM64 Mach-O executables only |

From `bindings/zig17`, build all four examples into separate directories.

```sh
zig build -Dtarget=aarch64-linux-gnu -Doptimize=ReleaseSmall --prefix zig-out/linux-arm64
zig build -Dtarget=aarch64-macos -Doptimize=ReleaseSmall --prefix zig-out/macos-arm64
zig build -Dtarget=x86_64-windows -Doptimize=ReleaseSmall --prefix zig-out/windows-x64
```

Use `zig build test` and `zig build run` on a compatible host. The
[detached SDK tests](../../tests/zig17.py) on Linux x86-64 cross-link
each ARM64 SDK when its static archive is present. To exercise the Linux
ARM64 binaries as well, set `QEMU_AARCH64` to the path to `qemu-aarch64`
and `QEMU_LD_PREFIX` to a sysroot containing `lib/ld-linux-aarch64.so.1`.
The macOS check inspects executable headers without running the binaries.

### Windows x64 preview

Use this checkout's adapter with a matching Windows header and static
library. The v2.0.0 SDK files also work with this adapter. For a source
build, run `zig build native-static -Dtarget=x86_64-windows -Doptimize=ReleaseSafe`
at the repository root with Zig 0.14.1. Then switch to Zig 0.17.1 and run
`zig build -Dtarget=x86_64-windows -Doptimize=ReleaseSmall -Dsdk=../../zig-out` in `bindings/zig17`.
The adapter uses `zig ar` to extract `tidal_static.lib.obj` from
`tidal_static.lib` into its cache. It depends on this archive member name
and skips the older compiler runtime bundled for C clients. The four
ReleaseSmall examples import only Kernel32 and Ntdll.

On Windows, try `.\zig-out\bin\projects.exe --snapshot` in PowerShell.
For interactive use, choose an attached Windows console with VT output.
Windows uses full-screen mode only. The standalone option installs no
POSIX signal handlers. The Linux cross-build and Wine checks cover
redirected UTF-8 snapshots. Native Windows console input, display and
restoration have not been tested with this adapter.

On Linux x86-64, set `ZIG17` to the Zig 0.17.1 executable and run
`python3 tests/zig17.py Zig17.test_windows_sdk` from the repository root.
Set `ZIG17_WINDOWS_SDK` to a build prefix to override `dist/windows-x64`.
Set `WINE64` to a Wine launcher to run the snapshots too.

## Write progress to stderr

Use `Canvas.renderLive` for output-only progress. Try this as `main.zig`
in a copy of the adapter. Run the counter executable directly on a terminal
to update one row in place, then use `./zig-out/bin/counter 2> progress.txt`
for a plain log and final row. A window narrower than 13 columns also gets
plain text.

```zig
const std = @import("std");
const t = @import("tidal");

pub fn main(init: std.process.Init) !void {
    const out = std.Io.File.stderr();
    const canvas = try t.Canvas.init(12, 1);
    defer canvas.deinit();
    try canvas.setMode(.auto);
    const size = t.liveSize(.stderr);
    const fits = if (size) |s| s.width >= canvas.w and s.height >= canvas.h else false;
    const mode: t.LiveOutput = if (fits) .tty else .plain;
    _ = try canvas.text(0, 0, "Copy 1/2", .{});
    try out.writeStreamingAll(init.io, try canvas.renderLive(.update, mode));
    try out.writeStreamingAll(init.io, try canvas.renderLive(.{ .log = "Saved a.txt" }, mode));
    _ = try canvas.text(0, 0, "Copy 2/2", .{});
    try out.writeStreamingAll(init.io, try canvas.renderLive(.finish, mode));
}
```

Use `t.liveSize(.stderr)` or `t.liveSize(.stdout)` to check the destination
before each refresh, even when stdin is piped. The width already reserves
one column for wrapping. Redirected output, `TERM=dumb` and unavailable
sizes give `null`. Clear an active block before switching to plain output.

Start at column one on a fresh line and reserve the rows below. Write each
borrowed slice in order before the next render, resize or deinit. Supply
separate log text of up to 1 MiB. The renderer replaces embedded controls
and writes a single line above the active block. Use `.finish` to keep the
latest grid or `.clear` to erase it before switching renderers. After a
partial write, reestablish a fresh line and call `canvas.invalidate()`.

In `.plain` mode, only logs and the final grid produce output. Each row
ends in LF, including blank rows. The final grid omits trailing ASCII
spaces. Plain output leaves the terminal diff unchanged.

## Search and pan a styled log line

Use `t.IndexedAnsiLine` for a long ANSI record you will draw repeatedly.
Build the index once, search when the query changes, and change `scroll`
on each draw. This example shows the first six cells, then moves to 東京
even though the two characters have different colors.

```zig
const line = try t.IndexedAnsiLine.init("build\t東\x1b[32m京\x1b[0m OK", 4);
defer line.deinit();
const hit = (try line.find("東京")) orelse return error.MissingMatch;
const canvas = try t.Canvas.init(6, 1);
defer canvas.deinit();
for ([_]u32{ 0, hit.start }) |scroll| {
    canvas.clear(0);
    _ = try line.draw(canvas, 0, 0, canvas.w, .{
        .scroll = scroll,
        .ellipsis = true,
        .highlight = .{ .match = hit, .style = .{ .bg = 0x345678 } },
    });
}
```

`init` accepts up to 1 MiB of bytes and copies the first line, excluding
LF. The second argument sets the tab stop. Only the owner calls `deinit`.
`try line.width()`, `scroll` and the half-open match range count display
columns. `find` uses Unicode simple case folding on visible text. A miss
or empty query returns `null`. Invalid UTF-8 or more than 512 query bytes
returns `error.InvalidQuery`. Choose `.colors = .foreground` to protect the
base background or `.plain` to ignore SGR. Both keep the highlight.

Use a matching current header and library. With the v2.0.0 SDK,
`t.IndexedAnsiLine.available` is false and `init` returns
`error.IndexedAnsiUnavailable`. For one draw, use `t.c.tidal_ansi_line`.

### 色付きログの検索と横スクロール

上の例では、タブ幅を 4 にして行を一度だけ読み込み、文字色の切り替えを
またいで「東京」を検索します。最初に行頭を描き、次に `hit.start` まで
スクロールすると、6 列の画面に「東京 …」と表示されます。検索結果の
範囲 `[start, end)` と `scroll` は元の行の表示列です。

入力は全体で 1 MiB までです。最初の LF の手前までを複製し、所有者が
最後に一度だけ `deinit` を呼びます。検索語は UTF-8 で 512 バイトまでです。
空の検索語や一致なしの場合は `null` が返ります。v2.0.0 SDK では
`t.IndexedAnsiLine.available` が偽になるため、1 回の描画には
`t.c.tidal_ansi_line` を使えます。

## Search projects and pipe a choice

[Projects](projects.zig) filters UTF-8 labels with the native picker. From
`bindings/zig17`, run any of the following commands with the packaged SDK.

```sh
zig build projects -- --snapshot
zig build projects
zig build projects -- --inline
zig build
./zig-out/bin/projects > chosen-project.txt
```

The snapshot prints a 60×8 grid without opening a terminal. Interactive
sessions require a foreground controlling terminal. Type or paste a filter,
move with the arrow keys and press Enter. The app restores the terminal,
then writes the original label and a newline to stdout. Esc or Ctrl+C
cancels with empty stdout. The full-screen example enables the mouse.
On Linux and macOS the inline example reserves up to eight rows below the prompt.

- Set `.controlling_tty = true` in `t.App.run` to use `/dev/tty` or the attached
  Windows console and leave stdin and stdout free. On Linux and macOS,
  combine this with `.inline_rows = 1` through
  `8192` for an inline session. Zero selects the alternate screen.
  Inline mode requires `.mouse = false`. Invalid combinations return
  `error.InvalidOptions` before opening the terminal.
- `try t.Picker.init(allocator, labels)` uses the allocator for temporary
  packing. The native handle owns a copy of up to 131,072 UTF-8 labels
  without embedded NUL, totaling at most 16 MiB including a separator per
  label. Defer `picker.deinit()` once. Keep the original records for lookup.
- Route all focused events to `try picker.update(event)`, including paste
  boundaries. Redraw on `.changed` and `.rejected`. The query holds 1,024
  bytes. A rejected paste blocks Enter until an edit, navigation or reset.
  `.chosen` carries the original zero-based index. Handle `.cancelled`
  separately from `.ignored`. Use `count()` and `selected()` for previews.
  With a current SDK, call `picker.confirmation()` after drawing to
  [check the Enter action](../../docs/CHOOSE.md#explain-why-enter-is-unavailable)
  without consuming input. The optional result is `null` for an older SDK
  such as v2.0.0 or an unknown status. The example keeps the Enter key
  active but omits the print hint when the status is unknown.
  The last `draw` determines mouse hit testing. Pass `null` for the default
  theme. For other native widgets, `event.words()` encodes the six
  little-endian words expected by the SDK.

## Restore focus after a nested dialog

The `drawDialogs` example and test in [projects.zig](projects.zig) use
the translated C API through `t.c`. Tab selects Review (11) at home and
Help (21) inside Review. Enter opens each dialog. Closing Help (30)
restores 21, then closing Review restores 11 without another Tab.

On every draw, pass `tidal_focus_sync_path` the canvas handle `canvas.ctx`,
the painted regions and the full dialog path. The example uses `[]`,
`[7]` and `[7, 9]`. Keep dialog IDs stable through repaints and choose a
fresh ID for a replacement. Only the top dialog's buttons have
`TIDAL_FOCUS_MODAL`. On open or close, call `tidal_focus_invalidate`
immediately and redraw before accepting another command.

The example returns `error.NestedFocusUnavailable` when
`@hasDecl(t.c, "tidal_focus_sync_path")` is false. The v2.0.0 SDK still
supports one dialog through `tidal_focus_sync`. To test nesting from
source, run `zig build native-static -Doptimize=ReleaseSafe` at the root
with Zig 0.14.1. Then run `zig build test -Dsdk=../../zig-out` from
`bindings/zig17` with Zig 0.17.1 to use that header and archive together.

## Edit a multiline draft

[Compose](compose.zig) starts with an empty draft and uses the controlling
terminal for all interaction. Try it in a foreground shell.

```sh
zig build compose -- --snapshot
zig build compose
zig build
./zig-out/bin/compose | wc -c
```

The snapshot draws a sample draft into a 60×8 grid. In the interactive app,
type or paste text, press Enter for a new line and use Ctrl+Z or Ctrl+Y for
undo or redo. Ctrl+S closes the session and writes the exact document to
stdout without adding a newline. Esc or Ctrl+C cancels with empty stdout.
The pipeline counts the saved UTF-8 bytes. The example limits drafts to
64 KiB. After rejection, edit the draft or press plain F2 to keep it
unchanged. Then press Ctrl+S to save. Moving the caret leaves saving
blocked. F2 and Ctrl+S have no effect during a paste.

To embed the editor in another model, follow these steps.

1. Create `const draft = try t.TextArea.init(initial, max_bytes);` and
   defer `draft.deinit();` once. The handle copies plain UTF-8 and accepts
   tabs, LF and CRLF. The capacity is 1 to 1,048,576 bytes. Copies of the
   Zig value borrow the same handle. Use one thread.
2. Send events to `try draft.update(event)` in order, including focus
   changes, paste boundaries and every paste byte. Match host shortcuts
   only on key events. A complete bracketed paste is one undoable edit.
   Redraw on `.edited`, `.moved` or `.rejected`. Rejection leaves the
   document intact. Native failures and malformed events return errors.
   The app loop handles Ctrl+C before calling the model.
3. Clear the canvas and call `try draft.draw(canvas, area, focused, null)`
   with an absolute `t.c.tidal_rect` and the default theme. A focused,
   visible caret positions the hidden full-screen terminal cursor for input
   methods. The terminal and input method handle composition. Mouse hits
   use the last draw. Drawing unfocused cancels a partial paste.
4. Read `try draft.state()` for the zero-based `row`, display-cell `column`,
   `line_count` and half-open UTF-8 byte offsets `selection.start` and
   `selection.end`. For journaling at any time, allocate `try draft.textLen()`
   bytes and call `try draft.text(buf)`. For explicit submission, use the
   guarded read below. Both reads borrow your buffer. A short buffer stays
   untouched and returns `error.BufferTooSmall` for a readable document.

```zig
const bytes = try draft.submission(buf) orelse return .redraw;
try save(bytes); // An empty slice is a valid submission.
```

With a current SDK, `draft.submissionState()` reports `.ready`,
`.pending_paste` or `.rejected` even before drawing. A blocked submission
returns `null` without writing to the buffer. A successful edit or `set`
restores readiness. Bind `_ = try draft.acknowledgeRejection();` to an
explicit Keep command. It returns true only when it clears a rejection
and never submits or edits the draft.

With older SDKs, `submissionState()` returns `null` and the guarded read
and acknowledgement return `error.SubmissionUnavailable`. The compose
example tracks paste boundaries and edit results itself on those SDKs.

Use `try draft.insert(value)` to replace a selection and `try draft.set(value)`
to load a new document at its end with empty history. Programmatic
`try draft.undo()` and `try draft.redo()` return whether the document changed.

## Browse a large collection

[Jobs](jobs.zig) generates labels for visible records in a 100,000-item queue.
Run `zig build jobs` or pipe `./zig-out/bin/jobs` to another program. Press
End and Enter to emit `#100000` followed by a newline. Esc cancels.

- Initialize `var list = t.VirtualList.init(count);`. The list owns no
  records and allocates no storage per item. `list.selected()` returns a
  zero-based index or `null`. Use `list.setLen(count)` after a resize or
  reorder of the collection, then `list.select(index)` to restore by ID.
- Clear the canvas and call `try list.draw(canvas, area, context, paint)`.
  The callback `paint(context, row, index, selected) !void` receives a
  borrowed `t.VirtualList.Row` for each visible index. Use
  `try row.text(label, style)` to paint within the clipped width. Keep the
  list and canvas size stable during the callback. A paint error stops
  drawing and disables mouse hits until a successful draw.
- `list.update(event)` returns true on movement. Route unmodified Up/Down,
  Page Up/Down, Home/End, wheel and left clicks to the focused list. Your
  model handles activation. `list.visible()` returns the current half-open
  range for the last viewport. Clicks use the records actually drawn, even
  if keyboard input has already moved the selection.

### Show a preview when the terminal is wide enough

The optional `--workspace` mode in [Jobs](jobs.zig) uses the current
checkout. At the repository root, run
`zig build native-static -Doptimize=ReleaseSafe` with Zig 0.14.1.
Then switch to Zig 0.17.1 and run the following commands.

```sh
cd bindings/zig17
zig build test -Dsdk=../../zig-out
zig build jobs -Dsdk=../../zig-out -- --workspace --snapshot
zig build jobs -Dsdk=../../zig-out -- --workspace
```

The snapshot prints an 80×6 preview without opening a terminal. In the
interactive app, select a file with the arrow keys. At 79 columns the list fills the
screen. At 80 the list takes 32 columns, followed by a four-cell gap and
a 44-column preview. Shrink to 13 columns to see the highlighted `京デ`
stay visible while the filename is clipped.

`drawWorkspace` passes the Paper theme and spacing to
`t.c.tidal_workspace_split` on each draw. The same `VirtualList` handles
clicks within the returned list bounds. `paintJob` gives
`tidal_workspace_row` a half-open range of UTF-8 bytes. The match ends
before the combining mark on `テ`, but the painter highlights the whole
grapheme. The test reads the two Unicode scalars and cell width back
with `tidal_cell_at`.

The v2.0.0 SDK supports plain `jobs`. If its translated header lacks
`tidal_workspace_split`, `--workspace` reports the missing feature before
entering terminal mode.

## Test an app without a terminal

See the executable tests in [projects.zig](projects.zig),
[compose.zig](compose.zig) and [jobs.zig](jobs.zig). Initialize
`var screen = try t.TestScreen(Model).init(&model, 60, 8);` and defer
`screen.deinit();`. The screen borrows the model and owns the canvas and
parser. Use one thread and keep the model alive for the entire test.

1. Call `try screen.step()` to draw the initial frame. The result is
   true when a draw ran, even when the ANSI diff was empty.
2. Call `try screen.feed(bytes)` once per simulated terminal read. UTF-8
   and escape sequences can span reads. Use `try screen.timeout()` to
   resolve a lone Esc.
   To bypass decoding, dispatch a normalized event or an explicit
   `try screen.dispatch(.tick)`. The screen uses no clock or automatic ticks.
3. Call `try screen.resize(w, h)` as needed, then `try screen.step()` for
   at most one pending draw. With the current SDK, a size or window
   focus change discards a partial mouse press or move from the old layout.
   Split UTF-8 continues across resizes. Inspect `try screen.snapshot(&buf)`
   and `screen.finished`. Ctrl+C ends the test before app dispatch. The
   screen stops on quit and on callback errors.

To test a prompt with the same `t.App.Options` you pass to `t.App.run`,
give `initWithOptions` and `resize` the physical terminal dimensions.

```zig
const options = t.App.Options{ .inline_rows = 2 };
var screen = try t.TestScreen(Model).initWithOptions(&model, 60, 24, options);
defer screen.deinit();
try std.testing.expect(try screen.step());
try std.testing.expectEqual(2, screen.canvas.h);
try screen.resize(60, 20);
try std.testing.expect(try screen.step()); // The prompt may have moved.
```

The canvas shrinks when the terminal is shorter than the row limit.
Inline screens commit relative output and ignore both raw and dispatched
mouse events. Enabling the mouse with a row limit returns `error.InvalidOptions`.
Headless tests can simulate a prompt on Windows too. They honor
`quit_on_ctrl_c` and explicit color modes. Auto uses RGB.

Set `.focused_input = true` in `App.run` or `TestScreen.initWithOptions`
to ignore keys, mouse and paste while the window reports focus loss.
Focus notifications and built-in Ctrl+C exit still work. Cancel local
previews on blur. Drags and pastes need a fresh start after focus returns.
For split paste openers and adjacent Enter in the closing read, use a
matching SDK with `TIDAL_RETIRE_FOCUS`. The default is false. Live sessions
return `error.FocusedInputUnavailable` if the header lacks `TIDAL_FOCUSED_INPUT`.

If your model calls `tidal_focus_sync` during draw, a paste that starts
before a resize can continue when the same control keeps focus. If focus
changes while the opening escape sequence is incomplete, the screen
discards the paste and any adjacent Enter in the same read. A Tab before
the opener in that read sends the paste to the newly focused control.
A split mouse press cannot confirm a replacement control after
`tidal_focus_invalidate` and redraw. These checks require both
`tidal_parser_begin_read` and `tidal_parser_end_read`. The v2.0.0 SDK
lacks both and ignores action 258 (`TIDAL_RETIRE_POINTER`).

With the current SDK, a full-screen left press split across a resize
cannot submit a new selection. Plain Enter keys immediately after the
discarded press or its release in the same read are ignored. Ctrl+Enter
and Enter in a later read still reach the model. Inline screens use
`TIDAL_INLINE_INPUT` to ignore mouse reports without losing adjacent keys.

Headless tests exercise the model, parser and native canvas. Terminal mode
changes, stream redirection and restoration require a real terminal or PTY.

## Add the module to an app

For an empty project, run `zig init --minimal`. Copy this binding directory
to `vendor/tidal`. Copy the matching header to `vendor/sdk/include/tidal.h`
and the static archive to `vendor/sdk/lib/libtidal_static.a` (Windows x64
uses `vendor/sdk/lib/tidal_static.lib`).
Keep the release's LICENSE and NOTICE with redistributed copies.

Add this field inside the top-level object in `build.zig.zon`. If a
dependencies object already exists, add only the tidal entry.

```zig
.dependencies = .{ .tidal = .{ .path = "vendor/tidal" } },
```

Use this `build.zig` or add the dependency and import to an existing module.

```zig
const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const tidal = b.dependency("tidal", .{
        .target = target,
        .optimize = optimize,
        .sdk = b.path("vendor/sdk"),
    }).module("tidal");
    const app = b.createModule(.{
        .root_source_file = b.path("main.zig"),
        .target = target,
        .optimize = optimize,
    });
    app.addImport("tidal", tidal);
    b.installArtifact(b.addExecutable(.{ .name = "hello", .root_module = app }));
}
```

This `main.zig` draws offscreen and checks the exact UTF-8 result. Run
`zig build` and then `./zig-out/bin/hello`. A successful check exits silently.

```zig
const t = @import("tidal");

pub fn main() !void {
    const canvas = try t.Canvas.init(6, 1);
    defer canvas.deinit();
    _ = try canvas.text(0, 0, "海 OK", .{ .fg = 0x80ffff });
    var buf: [7]u8 = undefined;
    try @import("std").testing.expectEqualStrings("海 OK ", try canvas.snapshot(&buf));
}
```

## Export a frame as SVG

Both `Canvas` and `TestScreen` write SVG into caller storage. Given a drawn
`canvas` and a `std.mem.Allocator` named `allocator`, query the byte count
and copy before changing the grid.

```zig
const options: t.SvgOptions = .{ .vector_dots = true };
const n = try canvas.snapshotSvgSize(options);
const buf = try allocator.alloc(u8, n);
defer allocator.free(buf);
const svg = try canvas.snapshotSvg(buf, options);
try std.testing.expectEqual(n, svg.len);
```

The UTF-8 SVG uses the current color mode and 10 × 20 units per cell. The
viewer supplies text fonts. Use `.{}` for Braille text or `.vector_dots = true`
for charts drawn with circles. Plain and SVG snapshots preview image panes
as cells and leave queued graphics and ANSI output pending. A short buffer
stays untouched and returns `error.BufferTooSmall`. SVG output is limited
to 64 MiB. Use matching SDK headers and libraries.

## Draw and handle events

See [the counter](main.zig) for a complete model and [the adapter](tidal.zig)
for the public types. Replace the offscreen example with the counter to run
a terminal app through the same dependency.

- `try t.App.run(.{}, &model)` owns stdin and stdout until quit, Ctrl+C,
  EOF or an error. It resizes and presents frames and closes the session
  before returning. Use a real terminal. Options include `.mouse = true`
  and `.tick_ms = 100` for periodic updates while focused.
- `App.run` uses `.mode = .auto`. A nonempty `NO_COLOR` or `TERM=dumb`
  selects monochrome. Truecolor hints or Windows Terminal select RGB,
  then a `-256color` terminal selects indexed color. The fallback is RGB.
  Set `.mode` to `.rgb`, `.indexed` or `.mono` for an explicit preference.
  Manual loops and offscreen canvases start in RGB. Call
  `try canvas.setMode(.auto)` to read the same hints.
- Implement public `update(self: *Model, input: t.App.Input) !t.App.Action`
  and `draw(self: Model, canvas: t.Canvas) !void`. Handle `.tick` or
  `.event` and return `.keep`, `.redraw` or `.quit`. Use `event.plainChar()`
  for shortcuts so pasted bytes cannot trigger them.
- Draw a complete frame. The canvas in `draw` is borrowed for the callback.
  Use zero-based cell coordinates and RGB colors. `text` accepts a UTF-8
  line up to 1 MiB and returns the cell count. For C widgets, pass
  `canvas.ctx` to functions such as `t.c.tidal_button` from `tidal.h`.
- For offscreen use, own a canvas with `init` and `deinit` on one thread.
  `snapshot` writes plain UTF-8 into caller storage, preserving spaces and
  separating rows with LF. Allow extra bytes for multibyte characters.
  `render` returns a borrowed ANSI diff. Call `invalidate` after dropped output.
