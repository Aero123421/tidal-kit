# Progress on stderr, data on stdout

[日本語](LIVE.ja.md) · [Transfer meter](../examples/meter.zig) · [Interactive prompts](TERMINAL.md) · [Tests](../tests/meter.py)

A command that copies a file needs both data streams. It can still update a chart in the shell, keep completed tasks above it and print one line when stderr goes to a log. The live renderer takes no keyboard input, opens no terminal and leaves the cursor visibility, mouse, line discipline and wrap settings alone.

## Put a meter in a pipeline

Run from the repository root with Zig 0.14.1. In the full SDK use `sh demo.sh meter` in place of `zig-out/bin/meter` and skip the build. The second producer deliberately takes a few seconds.

```sh
zig build apps -Doptimize=ReleaseSafe
printf 'abc' | zig-out/bin/meter --label Index --total 3 | wc -c
python3 -c 'import sys,time
for i in range(80):
    sys.stdout.buffer.write(bytes(65536))
    sys.stdout.flush()
    time.sleep(0.04)' | zig-out/bin/meter --total 5242880 | wc -c
```

`wc` sees 3 bytes and 5,242,880 bytes. Redirect stderr or add `--plain` and the last command leaves just `Transfer  5242880 bytes` on stderr. Use `--label` to identify the stream. Stdin and stdout must both be redirected. A terminal on either data stream gives exit status 2.

With a total, the bar measures bytes written and the small graph tracks recent throughput. Omit `--total` for an unknown length. The first intermediate frame waits for 100 ms of transfer time. The meter samples after successful writes, at most ten times a second, or once per second with reduced motion. No timer thread runs during an idle read. The copy uses a 64 KiB buffer.

`--total` also checks the byte count at EOF. On a mismatch the command exits 1 **after forwarding the entire stream**. I/O failures also return 1. To observe a failure in the middle of a Bash pipeline enable `set -o pipefail`. The meter cannot roll back a downstream write or detect changes that leave the length unchanged.

## Choose what survives in the log

Draw in a normal cell grid. Serialize every status write to the same destination, including logs from other tasks. Flush buffered writers before blocking. The terminal and plain paths can use the same model.

| Operation | VT terminal | Plain file or pipe |
| --- | --- | --- |
| `update` | Paint the first block. Later updates send the changed cells. An unchanged frame emits zero bytes. | No output |
| `log` | Append one permanent line above the block. If a block is visible, redraw it below the message. | The message and LF |
| `finish` | Paint the current grid and advance to a fresh line beneath it. Each call commits another block. | Every row and LF, with trailing spaces trimmed |
| `clear` | Erase the transient block. A second clear is a no-op. | No output |

A log record uses the single-line [cell text policy](TEXT-WIDTH.md). It can wrap naturally at the terminal edge. CR, LF and escape codes become visible replacements. Split multiline messages into records first. Plain output leaves a pending VT diff untouched. Monochrome still uses cursor controls. Select plain output for a pipe, a log reader or a terminal without VT support.

In a live status row, a terminal can split a joined emoji into several wide glyphs. If the sequence could reach the reserved wrap column, the renderer displays `?` in its allotted space. This keeps the next line and the eventual cleanup anchored. Plain output, logs and [snapshots](SNAPSHOTS.md) keep the original text. Leave a little space after an emoji label when you can.

For a binary pipeline on Windows, invoke `meter.exe` directly with file redirection from `cmd.exe`. Older PowerShell versions and script wrappers may convert native output to text before forwarding it.

## Write a status block in Zig

Save as `live.zig` at the repository root. The test checks exactly what CI receives. In a real build, replace the two draws with your task's progress callbacks.

```zig
const std = @import("std");
const ui = @import("tidal");

fn build(r: *ui.Renderer, out: anytype, mode: ui.LiveOutput) !void {
    const c = r.canvas();
    _ = c.text(0, 0, "Build 1/2", .{});
    try r.presentLive(out, .update, mode);
    try r.presentLive(out, .{ .log = "Linked API" }, mode);
    _ = c.text(0, 0, "Build 2/2", .{});
    try r.presentLive(out, .finish, mode);
}

test "a redirected build keeps the log and final result" {
    var r = try ui.Renderer.init(std.testing.allocator, 12, 1);
    defer r.deinit();
    var buf: [128]u8 = undefined;
    var stream = std.io.fixedBufferStream(&buf);
    try build(&r, stream.writer(), .plain);
    try std.testing.expectEqualStrings("Linked API\nBuild 2/2\n", stream.getWritten());
}

pub fn main() !void {
    var r = try ui.Renderer.init(std.heap.page_allocator, 12, 1);
    defer r.deinit();
    r.setMode(ui.app.Capabilities.detect().mode);
    const err = std.io.getStdErr();
    const size = ui.terminal.liveSize(err);
    const mode: ui.LiveOutput = if (size != null and size.?.w >= 12) .tty else .plain;
    try build(&r, err.writer(), mode);
}
```

```sh
zig test -j1 --dep tidal -Mroot=live.zig -Mtidal=src/root.zig
zig run --dep tidal -Mroot=live.zig -Mtidal=src/root.zig
```

On macOS add `-lc` to link the system library. The example writes ASCII. For arbitrary UTF-8 on an attached Windows console, collect each packet and use `ui.terminal.writeUtf8` as the [meter](../examples/meter.zig) does.

## Use the same operations from a host

| Host | Query the usable size | Render a transient update |
| --- | --- | --- |
| [Zig 0.14.1](../src/terminal.zig) | `ui.terminal.liveSize(file)` | `r.presentLive(out, .update, .tty)` |
| [Zig 0.17.1](../bindings/zig17/README.md#write-progress-to-stderr) | `t.liveSize(.stderr)` | `canvas.renderLive(.update, .tty)` |
| [C11](../include/tidal.h) | `tidal_live_size(TIDAL_LIVE_STDERR, wh)` | `tidal_render_live(ctx, TIDAL_LIVE_UPDATE, 0, NULL, 0)` |
| [Rust](../bindings/rust/README.md#show-progress-without-reading-input) | `LiveStream::Stderr.size()` | `ui.render_live(Live::Update, LiveMode::Tty)` |
| [Go](../bindings/go/README.md#show-progress-without-reading-input) | `ui.LiveSize(ui.LiveStderr)` | `s.RenderLive(ui.LiveFrame{})` |
| [Python](../bindings/python/README.md#show-progress-on-stderr) | `live_size("stderr")` | `ui.render_live()` |
| [JS / TS](../bindings/js/README.md#show-progress-without-reading-stdin) | `process.stderr.columns`, `.rows` | `ui.renderLive()` |

The native size helpers reserve one column for wrapping. A missing result means use plain output. On Node, check `isTTY`, `TERM` and the physical size yourself, then subtract one column. Recheck dimensions on a resize. The renderer never sets raw mode. To also edit a prompt, use an [inline session](TERMINAL.md#inline-drawing).

- Start at column one of a fresh line. Reserve everything from that line to the bottom. An initial paint, a log refresh or a clear can erase that area. Keep the grid height within the visible rows. Resize can reflow earlier output in some terminals.
- C returns a length. Check `TIDAL_RENDER_ERROR` before using `tidal_output`. Copy borrowed C, Zig adapter or Rust bytes before the next render, resize or destruction. Go, Python and JS return independent bytes. Native and Wasm calls through the C interface accept at most 1 MiB for `log`.
- Finish or clear a live block before another renderer takes over. After a partial write, restore a fresh starting row and invalidate the renderer before trying again. The application decides whether a partially delivered log record may be repeated.

[Eight clients](../tests/live_parity.py) compare complete byte streams. The [terminal test](VTERM.md) also checks the actual rows and cursor after scrolling, resizing and handing control back to a shell.
