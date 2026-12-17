# Embed Tidal Kit in a Zig application

Use Zig **0.14.1** for the source module. Your executable compiles the
parts it uses. You need no starter, native archive or shared library.
If your project uses Zig 0.17.1, see the [native adapter](../bindings/zig17/README.md).
It links a Linux x86-64, Linux ARM64 or macOS ARM64 static SDK and exposes
the C ABI, an event loop, a canvas, a picker, a multiline editor, a virtual
list and a small test screen. Use
the source module for the full Zig view system and manual clock.

## Add a dependency

Run these commands from your app root. The examples assume the extracted
SDK is in a sibling directory named `tidal-kit`. To try the examples
separately, run `zig init` in an empty app directory first.

Choose one of the following approaches.

### Local source

Extract the package into your app. Zig resolves `.path` relative to
the manifest and picks up edits on the next build.

```sh
mkdir -p vendor
tar -xzf ../tidal-kit/dist/zig/tidal-2.1.0.tar.gz -C vendor
```

Add this entry inside `.dependencies` in `build.zig.zon`.

```zig
.tidal = .{ .path = "vendor/tidal-2.1.0" },
```

You can also point `.path` at a sibling checkout with `"../tidal-kit"`.
For a movable project, keep the vendored directory with your app.
Include it in `.paths` if you package your own source with Zig.

### Cached archive

```sh
zig fetch --save=tidal ../tidal-kit/dist/zig/tidal-2.1.0.tar.gz
```

Zig computes a content hash, populates its global package cache and writes
the dependency entry for you. The saved archive path is local to your
layout. On another machine, supply the same archive and run `zig fetch`
with its local path to populate that machine's cache.

## Import the module

In an existing `build.zig`, use the dependency and `addImport` lines below
on the module that imports Tidal. Pass the same target and optimization
settings as the app. This complete build file also runs your app's tests.

```zig
const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const dep = b.dependency("tidal", .{ .target = target, .optimize = optimize });
    const exe = b.addExecutable(.{
        .name = "status",
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    });
    exe.root_module.addImport("tidal", dep.module("tidal"));
    if (target.result.os.tag == .macos) exe.linkLibC();
    b.installArtifact(exe);

    const tests = b.addTest(.{ .root_module = exe.root_module });
    b.step("test", "Run app tests").dependOn(&b.addRunArtifact(tests).step);
}
```

## Keep your event loop

Use this `src/main.zig` when the host owns input, timing and output.
The program prints a plain snapshot. The test simulates a terminal writer
in memory, so neither path changes terminal settings.

```zig
const std = @import("std");
const ui = @import("tidal");

fn paint(c: ui.Canvas, state: []const u8) void {
    c.clear(.{});
    _ = c.text(0, 0, state, .{ .fg = 0x73ebcf });
}

pub fn main() !void {
    var r = try ui.Renderer.init(std.heap.page_allocator, 5, 1);
    defer r.deinit();
    paint(r.canvas(), "Ready");
    try ui.snapshot.write(&r.grid, std.io.getStdOut().writer());
}

test "snapshot preserves the pending diff and resize starts a new frame" {
    var r = try ui.Renderer.init(std.testing.allocator, 5, 1);
    defer r.deinit();
    paint(r.canvas(), "Ready");

    var bytes: [512]u8 = undefined;
    var out = std.io.fixedBufferStream(&bytes);
    try ui.snapshot.write(&r.grid, out.writer());
    try std.testing.expectEqualStrings("Ready", out.getWritten());

    out.reset();
    const first = try r.present(out.writer());
    try std.testing.expect(first.bytes > 0);
    try std.testing.expectEqual(0, (try r.present(out.writer())).bytes);

    try r.resize(7, 1);
    paint(r.canvas(), "Running");
    try std.testing.expect((try r.present(out.writer())).bytes > 0);
}
```

Run `zig build test install` and `./zig-out/bin/status`. Expect `Ready`
without a final newline. Snapshots keep spaces and separate rows with LF.

For interactive output, draw after each state change and call
`try r.present(writer)` on the same ANSI terminal stream. Consume the
returned statistics or assign them to `_`. Flush buffered writers.
Call `r.invalidate()` if output was lost or another writer changed the
screen. After a size change, call `resize` with nonzero cell dimensions,
obtain a fresh canvas and redraw the entire view. A successful size
change replaces the grid and invalidates old canvases.

## Let Tidal run the terminal

If Tidal can own the terminal for the duration of the UI, replace
`src/main.zig` with this model. Enter toggles the status. Esc exits.

```zig
const std = @import("std");
const ui = @import("tidal");

const Status = struct {
    running: bool = false,

    pub fn event(self: *Status, ev: ui.input.Event) ui.app.Action {
        if (ev != .key) return .ignore;
        switch (ev.key.code) {
            .escape => return .quit,
            .enter => {
                self.running = !self.running;
                return .redraw;
            },
            else => return .ignore,
        }
    }

    pub fn draw(self: *Status, c: ui.Canvas, _: ui.app.Frame) void {
        c.clear(.{});
        _ = c.text(0, 0, if (self.running) "Running" else "Ready", .{});
    }
};

pub fn main() !void {
    var model = Status{};
    try ui.run(std.heap.page_allocator, &model, .{});
}

test "the same handlers run without a terminal" {
    var model = Status{};
    var s = try ui.testing.init(std.testing.allocator, &model, 7, 1, .{});
    defer s.deinit();
    _ = s.step(0);
    try s.expectText("Ready  ");
    _ = s.press(.enter);
    _ = s.step(0);
    try s.expectText("Running");
    _ = s.press(.escape);
    try std.testing.expect(s.finished());
}
```

Run `zig build test install` again. The test is headless. Run
`./zig-out/bin/status` in a terminal for the interactive version.
Keep callbacks short and write ordinary CLI output after `ui.run` returns.
For a foreground Linux or macOS command that pipes stdin or stdout, use
`.{ .terminal = .{ .controlling_tty = true } }` as the third argument.
See [terminal ownership](TERMINAL.md) and [view composition](COMPONENTS.md).
