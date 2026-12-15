//! Read-only triage of local logs. Only the caller owns the terminal.
const std = @import("std");
const ui = @import("tidal");
const data = @import("log_source.zig");
const View = @import("log_view.zig");
const Text = []const u8;
const usage =
    \\logs [--once | --tty | --pick | --snapshot | --svg] [--mono] [--ansi] [--] [path ...]
    \\  Inspect up to 64 regular files of 4 MiB each. Omit paths for a sample (except --pick).
    \\  Counts visible lines containing ERROR and WARN, ignoring case.
    \\  --once      Print all numeric summaries. Automatic when redirected.
    \\  --tty       Open the controlling terminal and pipe the chosen summary.
    \\  --pick      Pick a line on the controlling terminal (24 × 4 or larger).
    \\              Pass at least one UTF-8 path. Enter in Lines prints JSON with
    \\              file, path and line. No log text. Cancel for empty output.
    \\  --snapshot  Export the first view as plain text, including file contents.
    \\  --svg       Export the first view as SVG, including file contents.
    \\  --ansi      Trust SGR foreground colors in ordinary lines.
    \\  --width N --height N   Grid size for exports (default 96 by 24).
    \\  Tab switches panes. Ctrl+F finds text. F1 lists keys. Esc cancels.
    \\
;

const Config = struct {
    mode: enum { auto, once, tty, pick, snapshot, svg, help } = .auto,
    mono: bool = false,
    ansi: bool = false,
    width: usize = 96,
    height: usize = 24,
    names: [data.limit]Text = undefined,
    count: usize = 0,

    fn parse(args: []const Text) !Config {
        var result = Config{};
        const eq = std.mem.eql;
        var literal = false;
        var sized = false;
        var i: usize = 0;
        while (i < args.len) : (i += 1) {
            const arg = args[i];
            if (literal or !std.mem.startsWith(u8, arg, "-")) {
                if (result.count == data.limit) return error.TooManyFiles;
                result.names[result.count] = arg;
                result.count += 1;
            } else if (eq(u8, arg, "--")) {
                literal = true;
            } else if (eq(u8, arg, "--help") or eq(u8, arg, "-h")) {
                return .{ .mode = .help };
            } else if (eq(u8, arg, "--mono")) {
                result.mono = true;
            } else if (eq(u8, arg, "--ansi")) {
                result.ansi = true;
            } else if (eq(u8, arg, "--width") or eq(u8, arg, "--height")) {
                i += 1;
                if (i == args.len) return error.MissingSize;
                const size = std.fmt.parseUnsigned(usize, args[i], 10) catch return error.InvalidSize;
                if (size == 0 or size > ui.Grid.max_axis) return error.InvalidSize;
                if (eq(u8, arg, "--width")) result.width = size else result.height = size;
                sized = true;
            } else {
                if (result.mode != .auto) return error.ConflictingOptions;
                result.mode = if (eq(u8, arg, "--once"))
                    .once
                else if (eq(u8, arg, "--tty"))
                    .tty
                else if (eq(u8, arg, "--pick"))
                    .pick
                else if (eq(u8, arg, "--snapshot"))
                    .snapshot
                else if (eq(u8, arg, "--svg"))
                    .svg
                else
                    return error.UnknownOption;
            }
        }
        if (result.width > ui.Grid.max_cells / result.height) return error.InvalidSize;
        if (sized and result.mode != .snapshot and result.mode != .svg) return error.ExpectedExport;
        if (result.mode == .pick) {
            if (result.count == 0) return error.ExpectedPath;
            for (result.names[0..result.count]) |path| {
                if (path.len == 0) return error.ExpectedPath;
                if (!std.unicode.utf8ValidateSlice(path)) return error.InvalidUtf8;
            }
        }
        return result;
    }
};

fn run(a: std.mem.Allocator, config: *const Config) !void {
    const out = std.io.getStdOut();
    const source = if (config.count == 0) data.Source.demo else data.Source{ .names = config.names[0..config.count] };
    if (config.mode == .help) return out.writeAll(usage);
    if (config.mode == .once or (config.mode == .auto and (!out.isTty() or !std.io.getStdIn().isTty()))) {
        for (0..source.names.len) |i| try source.report(a, i).write(i, out.writer());
        return;
    }
    var storage = View.Storage{};
    const mono: ?ui.renderer.Mode = if (config.mono) .mono else null;
    if (config.mode == .snapshot or config.mode == .svg) {
        var view = try View.init(&storage, source, null);
        defer view.deinit();
        view.ansi = config.ansi;
        view.receive(source.load(a, .{ .index = 0, .generation = view.generation }));
        for (1..source.names.len) |i| view.receive(.{ .index = i, .report = source.report(a, i) });
        var screen = try ui.testing.init(a, &view, config.width, config.height, .{ .mode = mono });
        defer screen.deinit();
        _ = screen.step(0);
        if (config.mode == .svg) {
            var buffered = std.io.bufferedWriter(out.writer());
            try screen.writeSvg(buffered.writer());
            return buffered.flush();
        }
        const text = try screen.text(a);
        defer a.free(text);
        return ui.terminal.writeUtf8(out, text);
    }
    var waker = try ui.Waker.init();
    defer waker.deinit();
    var reader = data.Reader.init(a, source, &waker);
    defer reader.deinit();
    var view = try View.init(&storage, source, &reader);
    defer view.deinit();
    view.ansi = config.ansi;
    const picking = config.mode == .pick;
    if (picking) {
        view.pick = .{};
        view.focus = .lines;
    }
    try reader.start();
    try ui.run(a, &view, .{
        .terminal = .{ .standalone = true, .focus = true, .mouse = true, .controlling_tty = picking or config.mode == .tty },
        .focused_input = picking,
        .waker = &waker,
        .mode = mono,
        .max_redraw_fps = 60,
    });
    if (view.choice) |i| {
        const pick = view.pick orelse return view.reports[i].?.write(i, out.writer());
        var buf = std.io.bufferedWriter(out.writer());
        try std.json.stringify(.{
            .file = i + 1,
            .path = source.names[i],
            .line = pick.accepted.? + 1,
        }, .{ .escape_unicode = true }, buf.writer());
        try buf.writer().writeByte('\n');
        try buf.flush();
    }
}

pub fn main() !u8 {
    const allocator = std.heap.page_allocator;
    const args = try std.process.argsAlloc(allocator);
    defer std.process.argsFree(allocator, args);
    const config = Config.parse(args[1..]) catch |err| {
        try std.io.getStdErr().writer().print("logs: {s}\n{s}", .{ @errorName(err), usage });
        return 2;
    };
    run(allocator, &config) catch |err| {
        try std.io.getStdErr().writer().print("logs: {s}\n", .{@errorName(err)});
        return 2;
    };
    return 0;
}

test {
    _ = data;
    _ = View;
    _ = @import("log_tests.zig");
}
