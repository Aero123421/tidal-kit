//! Browse PNG files and return paths to a shell pipeline.
const std = @import("std");
const ui = @import("tidal");
const ImageMode = @import("image_mode.zig");
const View = @import("contact_view.zig");
const Loader = @import("contact_load.zig");
const eq = std.mem.eql;
const Text = []const u8;
const Allocator = std.mem.Allocator;

const help =
    \\Usage: contact-sheet [options] [--] IMAGE.png ...
    \\       contact-sheet --read0 [options]
    \\
    \\Browse PNGs in argument order. Arrows move, Tab changes the view and
    \\Space marks files. Enter prints the marked paths or the current file.
    \\q cancels. The default output is one escaped display path per line.
    \\
    \\  --tty                 Use the controlling terminal for redirected output
    \\  --read0               Read NUL-delimited paths from stdin (implies --tty)
    \\  --print0              Print original paths to redirected stdout with NULs
    \\  --start N             Select image N, starting at 1
    \\  --preview             Open a single large thumbnail
    \\  --images=auto|cells|kitty|sixel|sixel:12x24
    \\                        Use cell images with --tty or --read0
    \\  --mono                Use monochrome text and images
    \\  --snapshot COLS ROWS  Print a cell preview without opening a terminal
    \\  --help                Show this text
    \\
    \\Up to 4096 paths, 4096 bytes each, 256 KiB total. Static PNG, up to
    \\16 MiB and 16,777,216 pixels each. Unsupported files show an error.
    \\
;

fn positive(s: Text) !usize {
    if (s.len == 0 or std.mem.indexOfNone(u8, s, "0123456789") != null) return error.Usage;
    const result = std.fmt.parseInt(usize, s, 10) catch return error.Usage;
    return if (result == 0) error.Usage else result;
}

const Config = struct {
    paths: []const Text = &.{},
    images: ImageMode = .{},
    read0: bool = false,
    print0: bool = false,
    tty: bool = false,
    mono: bool = false,
    preview: bool = false,
    start: usize = 0,
    snapshot: ?ui.terminal.Size = null,

    fn parse(args: []const Text) !Config {
        var c = Config{};
        var i: usize = 0;
        while (i < args.len) : (i += 1) {
            const arg = args[i];
            if (eq(u8, arg, "--")) {
                i += 1;
                break;
            }
            if (!std.mem.startsWith(u8, arg, "-")) break;
            if (eq(u8, arg, "--tty")) {
                c.tty = true;
            } else if (eq(u8, arg, "--read0")) {
                c.read0 = true;
            } else if (eq(u8, arg, "--print0")) {
                c.print0 = true;
            } else if (eq(u8, arg, "--mono")) {
                c.mono = true;
            } else if (eq(u8, arg, "--preview")) {
                c.preview = true;
            } else if (std.mem.startsWith(u8, arg, "--images=")) {
                c.images = ImageMode.parse(arg[9..]) orelse return error.Usage;
            } else if (eq(u8, arg, "--start") and i + 1 < args.len) {
                c.start = try positive(args[i + 1]) - 1;
                i += 1;
            } else if (eq(u8, arg, "--snapshot") and i + 2 < args.len) {
                const w = try positive(args[i + 1]);
                const h = try positive(args[i + 2]);
                if (w > ui.Grid.max_axis or h > ui.Grid.max_axis or w > ui.Grid.max_cells / h) return error.Usage;
                c.snapshot = .{ .w = @intCast(w), .h = @intCast(h) };
                i += 2;
            } else return error.Usage;
        }
        c.paths = args[i..];
        if (c.read0 != (c.paths.len == 0)) return error.Usage;
        if (c.snapshot != null and (c.tty or c.print0 or c.images.protocol == .kitty or c.images.protocol == .sixel)) return error.Usage;
        if (c.read0 and c.snapshot == null) c.tty = true;
        if ((c.images.protocol == .kitty or c.images.protocol == .sixel) and (c.tty or c.mono)) return error.Usage;
        return c;
    }

    fn pathsInto(c: Config, bytes: []u8) !Text {
        if (c.read0) {
            const f = std.io.getStdIn();
            if (f.isTty()) return error.PipeOrRedirectInput;
            const size = try f.readAll(bytes);
            return bytes[0..size];
        }
        var out = std.io.fixedBufferStream(bytes);
        for (c.paths, 0..) |path, i| {
            if (path.len == 0) return error.EmptyPath;
            if (i != 0) out.writer().writeByte(0) catch return error.InvalidInputSize;
            out.writer().writeAll(path) catch return error.InvalidInputSize;
        }
        return bytes[0..out.pos];
    }
};

fn run(a: Allocator, c: Config) !void {
    const stdout = std.io.getStdOut();
    var out = try ui.records.Output.init(stdout, if (c.print0) .nul else .lines);
    const bytes = try a.alloc(u8, ui.records.max_bytes + 1);
    defer a.free(bytes);
    var list = try ui.records.parse(a, try c.pathsInto(bytes), .nul);
    defer list.deinit();
    if (c.start >= list.values.len) return error.InvalidStart;
    var view = try View.init(a, &list, null, c.start, c.preview);
    defer view.deinit();
    if (c.snapshot) |size| {
        var screen = try ui.testing.init(a, &view, size.w, size.h, .{ .mode = if (c.mono) .mono else .rgb });
        defer screen.deinit();
        _ = screen.step(0);
        const text = try screen.text(a);
        defer a.free(text);
        return ui.terminal.writeUtf8(stdout, text);
    }

    var wake = try ui.Waker.init();
    defer wake.deinit();
    var loader = Loader.init(a, list.values, &wake);
    try loader.start();
    defer loader.deinit();
    view.worker = &loader;
    try ui.panes.run(a, &view, .{
        .protocol = c.images.protocol,
        .sixel_cell = c.images.cell,
        .app = .{
            .terminal = .{ .standalone = true, .mouse = true, .focus = true, .controlling_tty = c.tty },
            .mode = if (c.mono) .mono else null,
            .max_redraw_fps = 60,
            .waker = &wake,
        },
    });
    if (!view.accepted) return;
    for (list.values, list.labels, 0..) |path, label, i| {
        if (if (view.marks == 0) i == view.index else view.marked[i])
            try out.write(if (c.print0) path else label);
    }
    try out.flush();
}

pub fn main() !u8 {
    const a = std.heap.page_allocator;
    const args = try std.process.argsAlloc(a);
    defer std.process.argsFree(a, args);
    if (args.len == 2 and (eq(u8, args[1], "--help") or eq(u8, args[1], "-h"))) {
        try ui.terminal.writeUtf8(std.io.getStdOut(), help);
        return 0;
    }
    const config = Config.parse(args[1..]) catch |err| {
        try std.io.getStdErr().writer().print("contact-sheet: {s}\n{s}", .{ @errorName(err), help });
        return 2;
    };
    run(a, config) catch |err| {
        try std.io.getStdErr().writer().print("contact-sheet: {s}\n", .{@errorName(err)});
        return 2;
    };
    return 0;
}

test {
    _ = Loader;
    _ = View;
    _ = @import("contact_tests.zig");
}
