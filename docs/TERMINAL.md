# Interactive commands in a pipeline

A command can read candidates from a pipe, draw a picker on the user's terminal and return selected records to its caller. The defaults require both stdin and stdout to be terminals.

For a command that only reports progress, use [live output on stderr](LIVE.md). It leaves stdin and stdout free for data and never changes terminal modes.

## Try a six-row picker

From the project root in a foreground Linux or macOS terminal, build the [Zig](../examples/choose.zig), [Rust](../bindings/rust/examples/choose.rs) and [Go](../bindings/go/cmd/choose/main.go) examples. The Rust and Go commands use the matching shared library.

```sh
zig build native apps
export TIDAL_LIB_DIR="$PWD/zig-out/lib"
export LD_LIBRARY_PATH="$TIDAL_LIB_DIR${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
export DYLD_LIBRARY_PATH="$TIDAL_LIB_DIR${DYLD_LIBRARY_PATH:+:$DYLD_LIBRARY_PATH}"
cargo build --offline --manifest-path bindings/rust/Cargo.toml --example choose --target-dir zig-out/rust
(cd bindings/go && go build -o ../../zig-out/bin/go-choose ./cmd/choose)
```

Run any one of these commands. Type a substring to filter, move with the arrow keys and press Enter to accept. Escape or Ctrl+C cancels.

```sh
printf '%s\n' London 東京 Lima | zig-out/bin/choose
printf '%s\n' London 東京 Lima | zig-out/rust/debug/examples/choose
printf '%s\n' London 東京 Lima | zig-out/bin/go-choose
```

Each `choose` example accepts [`--multi`](CHOOSE.md#collect-files-across-several-searches). Tab toggles and advances, Ctrl+T toggles all matches and Enter accepts checks across filters. Only the Zig example also accepts raw filename and noninteractive filter flags.

On Windows, build with `zig build apps` and use an attached console. This **cmd.exe** example opens a full-screen picker, including when both standard streams are redirected. Enter writes the selected line to the file. Use a fresh destination because the shell opens it before launching the picker.

```bat
(echo London&echo Tokyo&echo Lima) | zig-out\bin\choose.exe > city.txt
type city.txt
```

The following POSIX shell example captures only the result. The shell removes the trailing newline.

```sh
if city=$(printf '%s\n' London 東京 Lima | zig-out/bin/choose); then
    if [ -n "$city" ]; then printf 'Selected %s\n' "$city"; fi
fi
```

All three commands read a complete pipe or file before opening the UI. Supply 1 to 4,096 nonempty UTF-8 lines, up to 4,096 bytes per label and 256 KiB total including separators. LF and CRLF are accepted and the final newline is optional. Spaces and duplicates are preserved. Control characters (C0, DEL and C1, including tabs and embedded escapes) are rejected, since the selected text may be printed directly to a terminal. The Go example rejects character devices as input.

To filter by a whole label, copy a single line and paste it into the prompt. All three prompts accept a 4,096-byte query and strip one trailing CR, LF or CRLF from a bracketed paste. Embedded line breaks, invalid UTF-8, control characters and overflow reject the whole edit. The picker shows a warning and blocks Enter so a failed filter cannot confirm an old selection. Type a valid edit, clear with Ctrl+U or move through the list to continue. Esc still cancels. This only works when the terminal sends bracketed paste boundaries.

In Zig, `Picker.initLinePrompt` takes a caller-owned `Picker.LineBuffer` and an index per label. The ordinary `Picker.init` has a caller-sized query buffer and rejects every pasted line ending. Both support the same recovery behavior.

Selection writes the exact label followed by LF. Cancellation writes nothing. Both exit successfully. Invalid input or a missing foreground terminal produces a diagnostic on stderr and a nonzero status.

## Choose the device and the drawing area separately

| Zig terminal option | Default | When enabled |
| --- | --- | --- |
| `controlling_tty` | `false` | Read keys, query size and send all terminal output, including setup and cleanup, through `/dev/tty` or the attached Windows console. |
| `inline_rows` | `0` | Linux and macOS only. Use at most the requested number of rows on the main screen. Valid heights are 1 through 8192. |
| `standalone` | `false` | In a foreground Zig program, handle SIGWINCH for repaint and SIGINT, SIGTERM and SIGHUP for shutdown. |

For example, a Zig model can keep its existing event and drawing methods.

```zig
try ui.run(allocator, &model, .{
    .terminal = .{
        .controlling_tty = true,
        .inline_rows = if (@import("builtin").os.tag == .windows) 0 else 6,
        .focus = true,
    },
});
if (model.chosen) |index| {
    try std.io.getStdOut().writer().print("{d}\n", .{index});
}
```

Read candidates before the call or arrange a separate producer for streaming input. Write the selected result **after** the session ends. In particular, stderr can point to the same terminal even when stdout is captured. Logging there during a frame can move the cursor.

Use `try ui.terminal.writeUtf8(std.io.getStdOut(), value)` after cleanup for a plain UTF-8 result. The function checks the entire slice first. Attached Win32 consoles receive UTF-16 through `WriteConsoleW`, even if the restored console code page is 437. Files, pipes and POSIX terminals receive exactly the original bytes. It does not add a newline or escape terminal control characters. Validate the content for its destination.

With `controlling_tty`, the driver leaves standard streams alone and never falls back to sending terminal traffic down a pipe. Give the UI exclusive access to the device until it has closed. Modes such as echo are shared with other processes attached to it.

- On **Linux and macOS**, open `/dev/tty` from a process in the foreground job. Detached processes and background jobs fail before changing terminal modes.
- On **Windows**, use an attached console with VT output. The driver opens separate handles to `CONIN$` and `CONOUT$` and closes them on exit. A detached command fails without creating a window. Private sessions read one console record at a time so keystrokes queued after an accepted choice remain available to the next reader. Use `inline_rows = 0`. A positive height is rejected at startup.
- In **WebAssembly**, the host owns the terminal and its streams.

## Pointer precision

For a custom control, use [Gesture](GESTURES.md) to distinguish primary clicks, multiple clicks and drags. A buttonless move cancels a stuck drag after the terminal loses a release. An actual release with no button name can still complete the drag.

Use integer cells to hit-test controls. For a crosshair, zoom anchor or drawing surface, use the center of the reported pixel when available. [Inspect](INSPECT.md) demonstrates both in one screen. Run `zig build inspect -- --hover` and move over the map. Its redraw limit is 60 frames per second. Input can arrive much faster.

```zig
const ui = @import("tidal");
const std = @import("std");

test "measure a point inside a pane at column 10" {
    const options: ui.terminal.Options = .{
        .mouse = true, .hover = true, .mouse_pixels = .auto,
    };
    const m: ui.input.Mouse = .{
        .x = 12, .y = 3, .kind = .move, .button = .none,
        .pixel = .{ .x = 96, .y = 57, .cell_w = 8, .cell_h = 16 },
    };
    try std.testing.expect(options.hover);
    try std.testing.expectEqual(2.0625, m.position().x - 10);
    var ordinary = m;
    ordinary.pixel = null;
    try std.testing.expectEqual(2.5, ordinary.position().x - 10);
}
```

Pass these settings under `ui.app.Options.terminal` in a full-screen app. All three are off by default. Set `mouse` to receive buttons, drags and wheel events. Add `hover` to receive unpressed motion as `.move` with `.none`. Hover works independently of pixel precision. Request it only on screens that use motion.

- `m.x` and `m.y` are zero-based cells. `m.pixel` is optional and contains zero-based absolute pixels. `m.position()` returns fractional cells. Subtract the pane's origin to get a local point. Hit-test the pane before using that point as an index.
- `.auto` probes only in a local full-screen Kitty session with `TERM=xterm-kitty` and `KITTY_WINDOW_ID` set. A controlling TTY, SSH or a multiplexer disables this probe. Windows uses console cell events. Node uses cells and supports hover through `runApp`.
- For a terminal with a known origin, `.zero_based` (Kitty 0.41.1) or `.one_based` (xterm 398) can request mode 1016 on POSIX. Both need an exact cell grid from the window size ioctl. An xterm border can prevent this. Selecting the wrong origin shifts the pointer by one pixel.
- Startup never waits for a reply. An unsupported mode, a missing initial reply or a drag already in progress keeps cell input. When switching units, the driver waits for confirmation before delivering positions. It suppresses ambiguous moves and clicks and requests cell mode again if confirmation times out or geometry is lost.
- Always clear a drag on release or focus loss. A release outside the viewport can have coordinates beyond the last cell, with no pixel sample. Use keyboard alternatives for every precision action.

The image protocol and the mouse protocol are independent. The native event words still carry cells. For higher precision see the [C runner](C.md#track-hover-and-precise-pointer-positions), [Rust](../bindings/rust/README.md#track-hover-and-subcell-motion), [Go](../bindings/go/README.md#track-hover-and-subcell-positions) and [Python](../bindings/python/README.md#track-hover-and-subcell-positions).

## Inline drawing

Start at column one on a **fresh line**, with the space below it available to the UI. The first frame expands downward and scrolls naturally if needed. Each completed frame returns to the first UI row. A text field on that row can [position the input cursor](IME.md) horizontally. A full repaint and normal cleanup erase from that row through the bottom of the screen. Earlier output stays above the block or in scrollback. There is no alternate-screen switch, absolute cursor positioning or cursor-position query. A terminal may still reflow its own scrollback during a resize.

- A positive height overrides `alt_screen`. Setting only `alt_screen = false` retains the existing full-window coordinate system.
- The canvas height follows the smaller of the requested and physical heights. The built-in loops use at least one cell per axis for an uninitialized PTY size. On one row the picker shares the line between the query and a preview. If space runs out, expand the terminal to regain the list and enable confirmation.
- Inline mode rejects mouse tracking because mouse coordinates are window-relative. Hybrid auto mode uses cells. Explicit pixel output requires the full window.
- For a manual Zig loop, call `ui.terminal.viewport(&tty)` each turn. Resize your renderer to the returned `size`, handle zero dimensions, and call `renderer.invalidate()` if `invalidate` is true. Present with `ui.terminal.present(&tty, &renderer)`. Direct `renderer.present(writer)` uses absolute coordinates. Use a finite timeout on `tty.next` to notice resizes while idle. A partial write may leave the physical cursor below the first row. The renderer marks the next frame for a full repaint, but it cannot infer the lost starting row. Close the inline session or restore that row before retrying.

For [Node.js](../bindings/js/README.md#pick-a-file-below-the-previous-command), pass `inlineRows: 4` to `runApp` on Linux or macOS. `terminal: "stderr"` keeps stdout available for a selected value. `images: "auto"` uses cells. Pass neither an overlay nor mouse tracking. An inherited mouse report from another application cannot identify a row in this prompt, so inline sessions discard it. On Windows use the full screen with `inlineRows: 0`.

If your host already controls raw mode and output, the following calls produce the same relative VT bytes. An unchanged frame produces no bytes. Switching between absolute and relative rendering repaints once. The host must disable wrapping, own the space from the first row down and restore terminal modes on exit. Keep log output off that terminal between frames. To move the block, erase it from the first row, write your text on complete lines, invalidate and repaint at the new row.

| Host | Render for a custom destination |
| --- | --- |
| Zig | `renderer.presentInline(writer)` |
| C | `tidal_render_inline(ctx)` and `tidal_output(ctx)` |
| Rust | `ui.render_inline()?` or `ui.present_inline(&mut writer)?` |
| Go | `s.RenderInline()` or `s.PresentInline(w)` |
| Python | `ui.render_inline()` |
| JavaScript and TypeScript | `ui.renderInline()` |
| Zig 0.17.1 adapter | `canvas.renderInline()` |

## Native hosts

In [Python](PYTHON.md), use `App(controlling_tty=True)` for a full-screen app. Rust and Go expose the same options on their event loops and pickers. Both picker wrappers return **zero-based** indices into the original list. Set the height in these Linux and macOS examples to `0` for a full-screen picker on any of the three platforms.

| Binding | Picker call | Cancellation |
| --- | --- | --- |
| [Rust](../bindings/rust/src/app.rs) | `pick_with_options(&labels, TerminalOptions { controlling_tty: true, inline_rows: 6 })` | `Ok(None)` |
| [Go](../bindings/go/app.go) | `tidal.PickWithOptions(labels, tidal.TerminalOptions{ControllingTTY: true, InlineRows: 6})` | `ok == false` with a nil error |

Pass the same options to Rust `pick_many_with_options` or Go `PickManyWithOptions` for all checked indices in source order. Cancellation returns `Ok(None)` in Rust and `nil, nil` in Go. The C function `tidal_pick_many` accepts one output slot per label and returns a count. Cancellation returns zero and failure returns `UINT32_MAX`. Either leaves the destination untouched.

The [C API](../include/tidal.h) adds `tidal_app_open_ex(mouse, tick_ms, flags, inline_rows)` and `tidal_pick_ex(labels, length, mode, flags, inline_rows)`. Pass `TIDAL_CONTROLLING_TTY` for private terminal I/O. Passing zero for both new arguments preserves the original behavior. Inline apps must pass zero for mouse. Inline pickers disable tracking automatically.

```c
#include "tidal.h"
#include <stdio.h>

int main(void) {
    static const uint8_t labels[] = "dev\0staging\0production";
    uint32_t choice = tidal_pick_ex(labels, sizeof labels, 0,
                                    TIDAL_CONTROLLING_TTY, 0);
    if (choice == UINT32_MAX) return 2;
    if (choice == 0) return 1;
    return printf("%u\n", (unsigned)choice) < 0;
}
```

Each label ends in a NUL, including the implicit terminator of the C string. The picker returns the original one-based index after filtering. Cancellation produces no stdout in this example. A pull-loop host must call `tidal_app_close` exactly once for every successful open, including after a failed frame.

## Ignore input while the terminal is unfocused

If your app saves a file, submits a form or changes a queue, decide what happens when the user switches windows. The following options are available in this checkout after v2.0.0. Build the bindings and native library from the same source.

| Host | Enable the policy |
| --- | --- |
| Zig | Pass `.focused_input = true` to `ui.run` or `ui.testing.init`. For hybrid and pane apps the option belongs in `.app`. |
| [Zig 0.17.1 adapter](../bindings/zig17/README.md) | Set `.focused_input = true` in `App.Options` for both interactive and test screens. |
| C | Include `TIDAL_FOCUSED_INPUT` in the flags of `tidal_program`, `tidal_app_open_ex` or `tidal_app_open_into`. |
| [Rust](../bindings/rust/README.md) | Implement `fn focused_input(&self) -> bool { true }` in `App`. |
| [Go](../bindings/go/README.md) | Implement `func (*model) FocusedInput() bool { return true }`. |
| [Python](../bindings/python/README.md) | Pass `focused_input=True` to `App`, `run_async` or `TestScreen`. |
| [JavaScript and TypeScript](../bindings/js/README.md) | Set `focusedInput: true` in `runApp` or `TestScreen.create`. |

The event loop asks for focus reports and starts focused. From focus loss to regain it discards keys, pointer input and pastes, even if both reports arrive in a single read. It still delivers focus events and worker notifications. The built-in Ctrl+C exit stays available. When your program handles Ctrl+C itself, the same filtering applies to that key.

Forward **both** focus events to controls. On focus loss cancel any local press or partial paste. A release without a new press cannot finish an old action. A terminal that sends no focus reports cannot provide this protection. Keep confirmation dialogs and checks on the data being saved. A byte sequence that resembles a focus event inside bracketed paste remains part of the pasted text.

On Windows a native focus record can arrive midway through a bracketed paste, even before the opening sequence is complete. With this policy the interrupted paste cannot continue into the new window or submit the old selection. A queued Enter is discarded with the paste. A fresh Enter still works. [Replay this in a test screen](TEST-SCREEN.md#split-a-paste-across-a-focus-change).

Raw host callbacks keep their original behavior unless you opt in. The standalone single and multiple selection prompts in C, Go, Rust and Python already apply this policy. Drawing a picker by hand leaves input routing to your app.

## Keyboard input across reads

When the native loop detects a resize, it discards presses already buffered
for the previous layout and the matching moves and releases. A drag that
started earlier can still deliver its release. If the tracked keyboard owner
changes during layout, the loop discards a buffered bracketed paste that has
yet to start, including its contents through the closing delimiter. A split
opener also belongs to the owner that received its prefix.

When the app has already received `paste_begin`, it still receives the
matching end. A native focus router returns no target for the remaining
paste if the owner disappears. An app that consumes raw events should
cancel its pending edit on a change of owner.

For a discarded paste, the loop ignores immediately following unmodified
Enter events (including CR and LF) only in the same read as the closing
delimiter. A private Windows console reads one record at a time to preserve
typeahead for the next process. There, the read includes the records already
queued at the delimiter. An intervening event or a fresh read ends that rule.
A paste sent to the same owner survives a resize. Tab followed by paste
after the layout update can still select the next field. In a typed Zig view, a Tab or click can
also select a field in the same read as the start of a paste. A repaint
between the first and last byte of that opener keeps the new field as its
owner. The loop can only check input it has read and targets that the view
or focus router tracks. See [the two-field test](TEST-SCREEN.md#split-a-paste-across-a-focus-change).

The native terminal loops decode UTF-8, CSI and SS3 keys across reads,
including the Linux console's F1–F5 sequences. In application keypad mode,
`ESC O M` produces the same Enter key as Return. Tidal does not switch
keypad modes. In Zig, `.terminal.escape_ms`
defaults to 35 ms and `.terminal.unicode_ms` defaults to 500 ms. The latter
also applies to split UTF-16 surrogate pairs on Windows.

When a host callback runs past a deadline, the next input call checks once
for a queued continuation before discarding an incomplete key sequence or
replacing an incomplete character with U+FFFD. The terminal cannot tell
when those bytes arrived. A lone Escape still becomes a separate key at its
deadline. Once a bracketed paste begins, its bytes have no idle timeout.
On a slow link, increase `escape_ms` if split sequences expire while the UI
is waiting for input. This also delays standalone Escape.

On Windows a native Escape key with scan code 1 arrives immediately and
retains its modifiers. A forwarded ESC without a scan code still uses the
short deadline. In a redirected console session this distinction lets a
physical Escape cancel a picker without consuming the next typed character.

If a bracketed paste stalls in a standalone Zig app, wait at least 500 ms
and press **Ctrl+C** by itself. This cancels the partial paste. The editor
keeps the previous draft and ignores further input until the end marker.
If the transfer has stopped and no marker arrives, wait another 500 ms
and press Ctrl+C again. Apps without a `pasteRecovery` callback exit on the
first gesture. Windows requires a native Ctrl+C key record. A forwarded
packet containing byte 3 stays paste data. An idle interval alone never
turns pasted text into commands.

Hosts that manage their own signals can opt into that same gesture. Use
`.interrupt_paste = true` in Zig, `TIDAL_INTERRUPT_PASTE` for a C session
or picker, and `interruptPaste: true` in Node. The C session returns
`TIDAL_DONE`. The form of Ctrl+C outside a paste is independent. Go
`RunCLI`, `PickCLI`, `PickManyCLI` and Python `handle_signals="cli"`
include recovery. Leave recovery
off to accept every byte of a slow, arbitrarily chunked paste as data.

## Rapid resizes

A window can shrink and grow back between size queries. The final dimensions may match the previous frame even though the terminal discarded some of its contents.

- **Windows console** sessions remember resize records until the next successful viewport query. A burst that restores the original dimensions still requests a repaint. The drawing area follows the visible window, even when the backing buffer is larger.
- **Standalone Zig and C on POSIX** temporarily handle SIGWINCH. The handler sets an atomic flag. A finite input wait can return early with `null`, and `viewport` takes the pending request on the next turn. The built-in loop repaints even at the same dimensions. Multiple notifications can share a repaint. Idle sessions do not periodically retransmit frames. Closing the session restores the previous handlers.
- **Node** listens for both stream resize events and SIGWINCH on POSIX. A shrink and restore while JavaScript is busy can leave the final dimensions unchanged. The signal still requests a repaint.
- **Python** uses size polling by default. For a standalone session on the POSIX main thread, `App(handle_signals="cli")` additionally requests a full repaint on SIGWINCH.
- **Embedded Zig, C, Rust and Go on POSIX** keep the host’s signal policy. Size polling alone can miss an entire shrink-and-restore cycle. Hosts that already receive resize notifications can mark a pending repaint and act on it from a normal event or tick. Request a redraw and invalidate the previous frame with Zig `renderer.invalidate()`, C `tidal_invalidate(ctx)`, Rust `ui.invalidate()` or Go `ui.Invalidate()`. Keep terminal I/O and rendering out of signal handlers. The blocking native picker has no host callback, so a missed resize can leave stale contents until another resize or a focus refresh.

If the terminal reports more than 8,192 cells on either axis or more than 1,048,576 cells in total, the Zig `ui.run` and hybrid loops keep the application running in the upper left, using at most 240 columns and 80 rows. The full layout returns when the window fits again. Manual viewport queries and native pull loops still report the requested size. Explicit renderer allocations outside the limits still fail.

## Cleanup and failure

The default native and Zig loops leave process signal handlers alone. Raw Ctrl+C is an input key and normally ends the loop. An externally delivered signal follows the host's own policy. When using `Terminal.init` directly, immediately pair it with `defer tty.deinit();` and call `try tty.restore();` on normal exit to check for cleanup errors.

For a foreground program that owns its POSIX signals, choose [Zig standalone mode](PLATFORMS.md) or the [C `TIDAL_STANDALONE` flag](C.md). Both restore input settings during a cooperative exit on SIGINT, SIGTERM or SIGHUP. Keep the C library loaded for the life of the process. A [Python standalone app](../bindings/python/README.md) can opt in to SIGTERM and SIGHUP with `handle_signals="cli"` outside a running asyncio loop. Check `app.termination_signal` after the context exits to choose your exit status. Python leaves SIGINT to the host. A blocked callback can delay shutdown. No cleanup code runs on SIGKILL.

If Ctrl+C should copy a selection, dismiss a search or cancel a task, opt in when starting the app. Provide another exit key. Bracketed paste delivers byte 3 as data except for the isolated recovery gesture above.

| Host | Receive Ctrl+C in the application |
| --- | --- |
| Zig | `.quit_on_ctrl_c = false` |
| C | [`TIDAL_HANDLE_CTRL_C`](C.md#let-the-app-handle-ctrlc) in the app flags |
| Rust | Return `false` from `App::quit_on_ctrl_c` |
| Go | Implement `QuitOnCtrlC() bool` returning `false` |
| Python | `quit_on_ctrl_c=False` on `App` and `TestScreen` |
| JavaScript / TypeScript | `quitOnCtrlC: false` on the app |

### When a terminal stops reading

On Linux and macOS the built-in loops use a private nonblocking file description for the controlling terminal. For attached stdio they try to reopen the **same** output terminal, without changing the host's blocking flags. If the path cannot be reopened, embedded stdio falls back to the host's writer, which can block. These guarantees also exclude a raw `tty.writer()` and synchronous Windows console writes.

- If the initial VT setup write makes no progress for about two seconds, opening fails and restores the input settings. While waiting, built-in loops honor their Ctrl+C policy, standalone shutdown signals and dedicated picker cancellation. Other input waits for the first frame.
- On a managed descriptor an embedded frame write fails after about two seconds **without progress**. A slow terminal that still accepts bytes can take longer. Standalone sessions can be stopped by signal while waiting. Cancellation of a pull session via `tidal_app_request_stop`, or a picker via its dedicated cancel waker, interrupts a blocked write independently of the timeout.
- If Ctrl+C always exits, the loop checks for that key during sustained output stalls. A paste or an app handling its own Ctrl+C keeps the normal input semantics. Up to 128 events can wait for dispatch. When the queue fills, input pauses until output resumes.
- A viewer where Q and Ctrl+C always quit can opt into `quit_during_output`. Only in this mode and only when all 128 slots fill, consecutive moves with the same button and modifiers share the latest position. Keep this off for drawing tools that need every sample. A pasted Q stays literal.
- Cleanup allows up to 80 ms of extra waiting for display resets before prioritizing input settings. An embedded session can report a cleanup error after restoring input. The Zig app and hybrid loops treat a standalone stop during VT setup as a normal shutdown.

An interrupted frame, a disconnect, a panic or a killed process can leave visual state behind. Once back at a shell, `stty sane` and `reset` can help recover.

## Check the integration

```sh
zig build native
python3 tests/terminal_io.py --prefix zig-out -v
zig build apps
python3 tests/choose.py --prefix zig-out -v
```

The tests attach child sessions to private pseudo-terminals. They check redirected input and output, exact cancellation behavior, caller-owned signal handling, resizing, repeated opens and cleanup paths. They never take control of the invoking shell's terminal.
