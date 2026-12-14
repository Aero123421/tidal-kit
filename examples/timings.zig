//! Find a slow interval in a sequence of frame or request durations.
const std = @import("std");
const ui = @import("tidal");
const ImageMode = @import("image_mode.zig");
const Data = @import("timing_data.zig");
const View = @import("timing_view.zig");
const Allocator = std.mem.Allocator;
const Text = []const u8;

const help =
    \\timings [options] [--] [FILE | -]
    \\  One duration in milliseconds per line. Use - for a missing measurement.
    \\  Without a file, inspect a recorded 15-second run of the session example.
    \\
    \\  --budget MS           Count measurements above MS (default 1000/30)
    \\  --range FIRST:LAST    Select an inclusive range of frame numbers, starting at 1
    \\  --summary             Print JSON, also the default with redirected I/O
    \\  --tty                 Use the controlling terminal. Enter returns JSON
    \\  --snapshot | --svg    Write a portable terminal frame instead of opening a UI
    \\  --width N --height N  Export dimensions, default 96 by 24
    \\  --linear              Use a linear axis instead of log2(1 + milliseconds)
    \\  --images=auto|cells|kitty|sixel|sixel:12x24
    \\  --mono                Use monochrome cells
    \\
    \\  Drag or Shift+arrows to select. z zooms, 0 resets, ? shows keys, q cancels.
    \\  Input limits are 16 MiB and 1,048,576 frames. Durations must fit in one day.
    \\
;

const Config = struct {
    mode: enum { auto, tty, summary, snapshot, svg, usage } = .auto,
    path: ?Text = null,
    budget: f32 = Data.default_budget,
    range: ?ui.trace.Range = null,
    images: ImageMode = .{},
    scale: Data.Scale = .log,
    mono: bool = false,
    width: usize = 96,
    height: usize = 24,

    fn parse(args: []const Text) !Config {
        const eq = std.mem.eql;
        var o = Config{};
        var literal = false;
        var sized = false;
        var index: usize = 0;
        while (index < args.len) : (index += 1) {
            const arg = args[index];
            if (literal or arg.len <= 1 or arg[0] != '-') {
                if (o.path != null) return error.ExpectedOneFile;
                o.path = arg;
            } else if (eq(u8, arg, "--")) {
                literal = true;
            } else if (eq(u8, arg, "--help") or eq(u8, arg, "-h")) {
                return .{ .mode = .usage };
            } else if (eq(u8, arg, "--mono")) {
                o.mono = true;
            } else if (eq(u8, arg, "--linear")) {
                o.scale = .linear;
            } else if (std.mem.startsWith(u8, arg, "--images=")) {
                o.images = ImageMode.parse(arg["--images=".len..]) orelse return error.UnknownProtocol;
            } else if (eq(u8, arg, "--range") or eq(u8, arg, "--budget")) {
                index += 1;
                if (index == args.len) return error.MissingValue;
                if (eq(u8, arg, "--range")) {
                    o.range = try Data.parseRange(args[index]);
                } else {
                    o.budget = try Data.milliseconds(args[index]);
                    if (o.budget <= 0) return error.InvalidBudget;
                }
            } else if (eq(u8, arg, "--width") or eq(u8, arg, "--height")) {
                index += 1;
                if (index == args.len) return error.MissingSize;
                const n = std.fmt.parseUnsigned(usize, args[index], 10) catch return error.InvalidSize;
                if (n == 0 or n > ui.Grid.max_axis) return error.InvalidSize;
                if (eq(u8, arg, "--width")) o.width = n else o.height = n;
                sized = true;
            } else {
                if (o.mode != .auto) return error.ConflictingOptions;
                if (eq(u8, arg, "--tty")) {
                    o.mode = .tty;
                } else if (eq(u8, arg, "--summary")) {
                    o.mode = .summary;
                } else if (eq(u8, arg, "--snapshot")) {
                    o.mode = .snapshot;
                } else if (eq(u8, arg, "--svg")) {
                    o.mode = .svg;
                } else return error.UnknownOption;
            }
        }
        if (o.width > ui.Grid.max_cells / o.height) return error.InvalidSize;
        if (sized and o.mode != .snapshot and o.mode != .svg) return error.ExpectedExport;
        return o;
    }

    fn source(self: Config) Text {
        const path = self.path orelse return "Session replay";
        return if (std.mem.eql(u8, path, "-")) "stdin" else std.fs.path.basename(path);
    }

    fn read(self: Config, a: Allocator, line: *usize) !Data {
        const path = self.path orelse return Data.parse(a, @embedFile("session.ms"), self.budget, line);
        const pipe = std.mem.eql(u8, path, "-");
        const file = if (pipe) std.io.getStdIn() else try std.fs.cwd().openFile(path, .{});
        defer if (!pipe) file.close();
        if (pipe and file.isTty()) return error.PipeInputExpected;
        if (!pipe and (try file.stat()).kind != .file) return error.ExpectedRegularFile;
        const bytes = try file.readToEndAlloc(a, Data.max_bytes);
        defer a.free(bytes);
        return Data.parse(a, bytes, self.budget, line);
    }
};

fn run(a: Allocator, config: Config, line: *usize) !void {
    const out = std.io.getStdOut();
    if (config.mode == .usage) return out.writeAll(help);
    var data = try config.read(a, line);
    defer data.deinit(a);
    if (config.range) |area| {
        if (area.end > data.values.len) return error.RangeOutsideInput;
    }
    if (config.mode == .summary or (config.mode == .auto and (!out.isTty() or !std.io.getStdIn().isTty()))) {
        return data.summarize(config.range orelse data.full(), true).write(out.writer());
    }
    var view = View.init(a, data, config.scale, config.range, config.source());
    defer view.deinit();
    const mode: ?ui.renderer.Mode = if (config.mono) .mono else null;
    if (config.mode == .snapshot or config.mode == .svg) {
        var screen = try ui.testing.init(a, &view, config.width, config.height, .{ .mode = mode });
        defer screen.deinit();
        _ = screen.step(0);
        if (config.mode == .svg) {
            var buffered = std.io.bufferedWriter(out.writer());
            try ui.snapshot.writeSvgWithOptions(&screen.renderer.grid, buffered.writer(), .{
                .mode = screen.renderer.mode,
                .vector_dots = true,
            });
            return buffered.flush();
        }
        const text = try screen.text(a);
        defer a.free(text);
        return ui.terminal.writeUtf8(out, text);
    }

    try ui.panes.run(a, &view, .{
        .protocol = config.images.protocol,
        .sixel_cell = config.images.cell,
        .app = .{
            .terminal = .{
                .standalone = true,
                .focus = true,
                .mouse = true,
                .mouse_pixels = .auto,
                .quit_during_output = true,
                .controlling_tty = config.mode == .tty,
            },
            .mode = mode,
            .max_redraw_fps = 60,
        },
    });
    if (view.accepted) try data.summarize(view.selection(), true).write(out.writer());
}

pub fn main() !u8 {
    const a = std.heap.page_allocator;
    const args = try std.process.argsAlloc(a);
    defer std.process.argsFree(a, args);
    const err_out = std.io.getStdErr().writer();
    const config = Config.parse(args[1..]) catch |err| {
        try err_out.print("timings: {s}\n{s}", .{ @errorName(err), help });
        return 2;
    };
    var line: usize = 0;
    run(a, config, &line) catch |err| {
        if (line != 0)
            try err_out.print("timings: line {d}: expected a duration in ms or - for a gap\n", .{line})
        else
            try err_out.print("timings: {s}\n", .{@errorName(err)});
        return 2;
    };
    return 0;
}

test {
    _ = Data;
    _ = View;
    _ = @import("timing_tests.zig");
}

test "modes, dimensions and numeric options are checked before reading input" {
    const t = std.testing;
    try t.expectError(error.InvalidSize, Config.parse(&.{ "--svg", "--height", "2048", "--width", "2048" }));
    try t.expectError(error.ExpectedExport, Config.parse(&.{ "--width", "90" }));
    try t.expectError(error.ConflictingOptions, Config.parse(&.{ "--tty", "--summary" }));
    try t.expectError(error.InvalidBudget, Config.parse(&.{ "--budget", "0" }));
    try t.expectError(error.InvalidMilliseconds, Config.parse(&.{ "--budget", "nan" }));
    const options = try Config.parse(&.{ "--linear", "--tty", "--range", "3:40", "--", "--data" });
    try t.expectEqualStrings("--data", options.path.?);
    try t.expectEqual(@as(usize, 2), options.range.?.first);
    try t.expect(options.mode == .tty and options.scale == .linear);
}
