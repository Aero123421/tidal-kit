//! Tune a CSS cubic timing curve and inspect distances at equal time steps.
const std = @import("std");
const ui = @import("tidal");
const ImageMode = @import("image_mode.zig");
const Curve = @import("ease_curve.zig");
const Model = @import("ease_model.zig");
const Text = []const u8;

const help =
    \\easing [--curve CURVE] [--duration MS] [options]
    \\
    \\Drag A or B to edit. Press Space to preview, Enter to print CSS or q to quit.
    \\With redirected I/O, print the CSS value directly. Use --tty for a prompt.
    \\
    \\  --curve CURVE        x1,y1,x2,y2, a CSS cubic-bezier(...) or a preset
    \\                       linear, ease, ease-in, ease-out, ease-in-out or back
    \\                       Up to three decimals. x in [0,1], y in [-0.5,1.5].
    \\  --duration MS        Preview length from 50 to 2500 ms (default 480)
    \\  --samples N          Print 2 to 10001 rows of CSV, including endpoints
    \\  --css                Print the duration and timing function
    \\  --snapshot | --svg   Print the portable terminal frame instead
    \\  --width W --height H Set export dimensions (default 96 by 24)
    \\  --tty                Open the controlling terminal for captured output
    \\  --images=MODE        auto, cells, kitty, sixel or sixel:12x24
    \\  --mono               Use monochrome cells
    \\  -h, --help           Show this text
    \\
;

const Config = struct {
    mode: enum { auto, usage, css, samples, snapshot, svg, tty } = .auto,
    settings: Curve.Settings = .{},
    samples: usize = 0,
    width: u32 = 96,
    height: u32 = 24,
    mono: bool = false,
    images: ImageMode = .{},

    fn parse(args: []const Text) !Config {
        var config = Config{};
        const eq = std.mem.eql;
        var sized = false;
        var i: usize = 0;
        while (i < args.len) : (i += 1) {
            const flag = args[i];
            if (eq(u8, flag, "--help") or eq(u8, flag, "-h")) return .{ .mode = .usage };
            if (eq(u8, flag, "--mono")) {
                config.mono = true;
            } else if (std.mem.startsWith(u8, flag, "--images=")) {
                config.images = ImageMode.parse(flag["--images=".len..]) orelse return error.InvalidProtocol;
            } else if (eq(u8, flag, "--css") or eq(u8, flag, "--tty") or eq(u8, flag, "--snapshot") or eq(u8, flag, "--svg")) {
                if (config.mode != .auto) return error.ConflictingModes;
                config.mode = std.meta.stringToEnum(@TypeOf(config.mode), flag[2..]).?;
            } else {
                i += 1;
                if (i == args.len) return error.ExpectedOptionValue;
                const value = args[i];
                if (eq(u8, flag, "--curve")) {
                    config.settings.curve = try Curve.parse(value);
                    continue;
                }
                for (value) |digit| if (!std.ascii.isDigit(digit)) return error.InvalidNumber;
                const n = std.fmt.parseInt(u32, value, 10) catch return error.InvalidNumber;
                if (eq(u8, flag, "--duration")) {
                    if (n < 50 or n > 2500) return error.InvalidDuration;
                    config.settings.duration = n;
                } else if (eq(u8, flag, "--samples")) {
                    if (config.mode != .auto) return error.ConflictingModes;
                    if (n < 2 or n > 10001) return error.InvalidSampleCount;
                    config.mode = .samples;
                    config.samples = n;
                } else if (eq(u8, flag, "--width") or eq(u8, flag, "--height")) {
                    if (n == 0 or n > ui.Grid.max_axis) return error.InvalidSize;
                    sized = true;
                    if (eq(u8, flag, "--width")) config.width = n else config.height = n;
                } else return error.UnknownOption;
            }
        }
        if (sized and config.mode != .snapshot and config.mode != .svg) return error.ExpectedExport;
        if (config.width * config.height > ui.Grid.max_cells) return error.InvalidSize;
        return config;
    }
};

fn run(a: std.mem.Allocator, options: Config) !void {
    const out = std.io.getStdOut();
    if (options.mode == .usage) return out.writeAll(help);
    if (options.mode == .css or (options.mode == .auto and (!std.io.getStdIn().isTty() or !out.isTty())))
        return options.settings.write(out.writer());
    if (options.mode == .samples) {
        var buffered = std.io.bufferedWriter(out.writer());
        try options.settings.samples(buffered.writer(), options.samples);
        return buffered.flush();
    }
    var model = Model.init(a, options.settings);
    defer model.deinit();
    const mode: ?ui.renderer.Mode = if (options.mono) .mono else null;
    if (options.mode == .snapshot or options.mode == .svg) {
        var screen = try ui.testing.init(a, &model, options.width, options.height, .{ .mode = mode });
        defer screen.deinit();
        _ = screen.step(0);
        if (options.mode == .svg) {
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
    try ui.panes.run(a, &model, .{
        .protocol = options.images.protocol,
        .sixel_cell = options.images.cell,
        .app = .{
            .terminal = .{
                .standalone = true,
                .focus = true,
                .mouse = true,
                .mouse_pixels = .auto,
                .quit_during_output = true,
                .controlling_tty = options.mode == .tty,
            },
            .max_redraw_fps = 60,
            .mode = mode,
        },
    });
    if (model.accepted) try model.settings().write(out.writer());
}

pub fn main() !u8 {
    const a = std.heap.page_allocator;
    const args = try std.process.argsAlloc(a);
    defer std.process.argsFree(a, args);
    const writer = std.io.getStdErr().writer();
    const config = Config.parse(args[1..]) catch |err| {
        try writer.print("easing: {s}\n{s}", .{ @errorName(err), help });
        return 2;
    };
    run(a, config) catch |err| {
        try writer.print("easing: {s}\n", .{@errorName(err)});
        return 1;
    };
    return 0;
}

test {
    _ = Curve;
    _ = Model;
    _ = @import("ease_tests.zig");
}
