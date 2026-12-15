//! Compare screenshots in the terminal, in CI, or as an exported difference mask.
const std = @import("std");
const ui = @import("tidal");
const ImageMode = @import("image_mode.zig");
const Viewer = @import("inspect_view.zig");
const map = @import("inspect_map.zig");
const eq = std.mem.eql;
const allocator = std.heap.page_allocator;

const help =
    \\usage: inspect [options] [--] [BEFORE.png AFTER.png]
    \\
    \\Compare two RGB images on a white matte, or open the sample trail map.
    \\Use left/right to slide the divider, d for changes, ? for keys and q to quit.
    \\Adjust the threshold with , and . by 1 or < and > by 10. Help shows the CI flags.
    \\
    \\  --check                 Write JSON and exit 1 on differences, 2 on error
    \\  --diff-png              Write a full-size difference mask to redirected stdout
    \\  --threshold N           Allow channel differences up to N (0..255, default 0)
    \\  --mode MODE             Start in wipe, difference, before or after
    \\  --images=auto|cells|kitty|sixel|sixel:12x24
    \\                          Select terminal image transport (default auto)
    \\  --hover                 Follow the pointer without pressing a button
    \\  --mono                  Use monochrome text only
    \\  --snapshot | --svg      Export one portable terminal frame
    \\  --width N --height N    Grid size for exports (default 96 by 24)
    \\  --help                  Show this help
    \\
    \\Without a terminal, the default output is JSON with status 0 on success.
    \\Pixels missing from either image always count as changes.
    \\PNG limits per input: 16 MiB, 8192 per axis, 8388608 pixels, 8-bit, static.
    \\
;

const Config = struct {
    paths: [2][]const u8 = .{ "", "" },
    sample: bool = true,
    images: ImageMode = .{},
    mono: bool = false,
    hover: bool = false,
    output: enum { auto, check, diff_png, snapshot, svg, help } = .auto,
    mode: ui.compare.Mode = .wipe,
    threshold: u8 = 0,
    w: usize = 96,
    h: usize = 24,

    fn parse(args: []const [:0]u8) !Config {
        var result = Config{};
        var paths: usize = 0;
        var end = false;
        var sized = false;
        var i: usize = 0;
        while (i < args.len) : (i += 1) {
            const arg = args[i];
            if (end or !std.mem.startsWith(u8, arg, "-")) {
                if (paths == 2) return error.Usage;
                result.paths[paths] = arg;
                paths += 1;
            } else if (eq(u8, arg, "--")) {
                end = true;
            } else if (eq(u8, arg, "--help") or eq(u8, arg, "-h")) {
                return .{ .output = .help };
            } else if (eq(u8, arg, "--hover") and !result.hover) {
                result.hover = true;
            } else if (eq(u8, arg, "--mono")) {
                result.mono = true;
            } else if (std.mem.startsWith(u8, arg, "--images=")) {
                result.images = ImageMode.parse(arg[9..]) orelse return error.Usage;
            } else if (eq(u8, arg, "--threshold") or eq(u8, arg, "--mode") or eq(u8, arg, "--width") or eq(u8, arg, "--height")) {
                i += 1;
                if (i == args.len) return error.Usage;
                const value = args[i];
                if (eq(u8, arg, "--mode")) {
                    result.mode = std.meta.stringToEnum(ui.compare.Mode, value) orelse return error.Usage;
                    continue;
                }
                if (value.len == 0 or std.mem.indexOfNone(u8, value, "0123456789") != null) return error.Usage;
                const n = std.fmt.parseInt(usize, value, 10) catch return error.Usage;
                if (eq(u8, arg, "--threshold")) {
                    result.threshold = std.math.cast(u8, n) orelse return error.Usage;
                } else {
                    if (n == 0 or n > ui.Grid.max_axis) return error.Usage;
                    if (eq(u8, arg, "--width")) result.w = n else result.h = n;
                    sized = true;
                }
            } else if (result.output == .auto) {
                if (eq(u8, arg, "--check")) result.output = .check else if (eq(u8, arg, "--diff-png")) result.output = .diff_png else if (eq(u8, arg, "--snapshot")) result.output = .snapshot else if (eq(u8, arg, "--svg")) result.output = .svg else return error.Usage;
            } else return error.Usage;
        }
        if (paths == 1 or result.w > ui.Grid.max_cells / result.h) return error.Usage;
        if (sized and result.output != .snapshot and result.output != .svg) return error.Usage;
        result.sample = paths == 0;
        return result;
    }
};

const Input = struct {
    path: ?[]const u8,
    result: anyerror!ui.png.Bitmap = error.NotLoaded,

    fn load(self: *Input) void {
        self.result = self.decode();
    }

    fn decode(self: Input) !ui.png.Bitmap {
        const path = self.path orelse return .{
            .width = map.width,
            .height = map.height,
            .rgb = try allocator.alloc(u8, map.width * map.height * 3),
        };
        const bytes = try std.fs.cwd().readFileAlloc(allocator, path, 16 * 1024 * 1024);
        defer allocator.free(bytes);
        return ui.png.decodeExact(allocator, bytes, 0xffffff);
    }

    fn deinit(self: *Input) void {
        if (self.result) |*bitmap| bitmap.deinit(allocator) else |_| {}
    }
};

fn overlap(paths: [2][]const u8) bool {
    // Avoid thread setup for icons and holding two large compressed files
    // at once. Pipes and other special inputs must be read in argument order.
    for (paths) |path| {
        const stat = std.fs.cwd().statFile(path) catch return false;
        if (stat.kind != .file or stat.size < 64 * 1024 or stat.size > 1024 * 1024) return false;
    }
    return (std.Thread.getCpuCount() catch 1) > 1;
}

fn report(writer: anytype, pair: ui.compare.Pair, threshold: u8) !bool {
    const stats = pair.measure(threshold);
    try std.json.stringify(.{
        .before = .{ .width = pair.before.w, .height = pair.before.h },
        .after = .{ .width = pair.after.w, .height = pair.after.h },
        .threshold = threshold,
        .pixels = stats.pixels,
        .changed = stats.changed,
        .unpaired = stats.unpaired,
        .max_delta = stats.max_delta,
        .bounds = stats.bounds,
    }, .{}, writer);
    try writer.writeByte('\n');
    return stats.changed != 0;
}

fn mask(writer: anytype, pair: ui.compare.Pair, threshold: u8) !void {
    const size = pair.size();
    var encoder = try ui.png.Encoder.init(writer, size.w, size.h);
    var buffer: [8192 * 3]u8 = undefined;
    const row = buffer[0 .. size.w * 3];
    for (0..size.h) |y| {
        try pair.differenceRow(y, threshold, .{}, row);
        try encoder.writeRow(writer, row);
    }
    try encoder.finish(writer);
}

fn run(config: Config) !u8 {
    const stdout = std.io.getStdOut();
    if (config.output == .help) {
        try stdout.writeAll(help);
        return 0;
    }
    if (config.output == .diff_png and stdout.isTty()) return error.RedirectPng;
    var first = Input{ .path = if (config.sample) null else config.paths[0] };
    var second = Input{ .path = if (config.sample) null else config.paths[1] };
    defer first.deinit();
    defer second.deinit();
    const worker = if (!@import("builtin").single_threaded and !config.sample and overlap(config.paths))
        std.Thread.spawn(.{ .stack_size = 1024 * 1024 }, Input.load, .{&second}) catch null
    else
        null;
    first.load();
    if (worker) |thread| thread.join();
    // Always report the first failing input, regardless of completion order.
    const before = first.result catch |err| return failure("A (before): ", err);
    if (worker == null) second.load();
    const after = second.result catch |err| return failure("B (after): ", err);
    const options = ui.app.Options{
        .mode = if (config.mono) .mono else null,
        .focused_input = true,
        .terminal = .{
            .mouse = true,
            .hover = config.hover,
            .mouse_pixels = .auto,
            .focus = true,
            .standalone = true,
            .quit_during_output = true,
        },
        .max_redraw_fps = 60,
    };
    const interactive = config.output == .auto and stdout.isTty() and std.io.getStdIn().isTty();
    const portable = config.output == .snapshot or config.output == .svg or
        (interactive and !try ui.panes.enabled(config.images.protocol, options.terminal, options.mode orelse ui.app.Capabilities.detect().mode));
    if (config.sample) {
        map.draw(
            try ui.raster.Surface.init(map.width, map.height, before.rgb),
            try ui.raster.Surface.init(map.width, map.height, after.rgb),
            !portable,
        );
    }
    const pair = ui.compare.Pair{ .before = before.image(), .after = after.image() };
    var out = std.io.bufferedWriter(stdout.writer());
    const writer = out.writer();
    if (config.output == .check or (config.output == .auto and !interactive)) {
        const changed = try report(writer, pair, config.threshold);
        try out.flush();
        return @intFromBool(changed and config.output == .check);
    }
    if (config.output == .diff_png) {
        try mask(writer, pair, config.threshold);
        try out.flush();
        return 0;
    }
    var view = try Viewer.init(allocator, pair, config.mode, config.threshold);
    view.hover = config.hover;
    defer view.deinit();
    view.map_legend = config.sample and portable;
    var names = if (config.sample) null else try @import("inspect_names.zig").init(allocator, config.paths);
    defer if (names) |*pair_names| pair_names.deinit();
    if (names) |*pair_names| view.names = pair_names;
    if (config.output == .auto) {
        try ui.panes.run(allocator, &view, .{ .protocol = config.images.protocol, .sixel_cell = config.images.cell, .app = options });
    } else {
        var screen = try ui.testing.init(allocator, &view, config.w, config.h, options);
        defer screen.deinit();
        _ = screen.step(0);
        if (config.output == .svg) {
            try screen.writeSvg(writer);
            try out.flush();
        } else {
            const text = try screen.text(allocator);
            defer allocator.free(text);
            try ui.terminal.writeUtf8(stdout, text);
        }
    }
    return 0;
}

fn start() !u8 {
    const args = try std.process.argsAlloc(allocator);
    defer std.process.argsFree(allocator, args);
    return run(try Config.parse(args[1..]));
}

fn failure(input: []const u8, err: anyerror) u8 {
    const message = switch (err) {
        error.Usage => "expected two PNG paths or the sample, see --help",
        error.RedirectPng => "redirect --diff-png to a file",
        error.FileTooBig, error.StreamTooLong => "PNG file exceeds 16 MiB",
        error.ImageTooLarge => "full-resolution input exceeds 8192 per axis or 8388608 pixels",
        error.InvalidPng => "invalid PNG data",
        error.UnsupportedPng, error.AnimatedPng => "expected a static non-interlaced 8-bit PNG",
        else => @errorName(err),
    };
    std.debug.print("inspect: {s}{s}\n", .{ input, message });
    return 2;
}

pub fn main() u8 {
    return start() catch |err| failure("", err);
}

test {
    _ = Viewer;
}
