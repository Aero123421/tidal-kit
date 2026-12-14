//! Design a terminal theme and export its six resolved colors.
const std = @import("std");
const ui = @import("tidal");
const ImageMode = @import("image_mode.zig");
const Model = @import("palette_model.zig");
const Value = @import("palette_value.zig");
const Export = @import("palette_export.zig");
const Text = []const u8;

const help =
    \\palette [--bg HEX] [--fg HEX] [--accent HEX] [--high] [--format FORMAT]
    \\
    \\Drag a color, press x to type hex, Enter to export or q to leave.
    \\When input or output is redirected, write the theme directly.
    \\
    \\  --bg HEX             Fixed background (default #171A20)
    \\  --fg HEX             Preferred foreground (#F5F1E7)
    \\  --accent HEX         Preferred accent (#FF9364)
    \\                       Use RGB or RRGGBB, with or without a leading #
    \\  --high               Require 7:1 text contrast instead of 4.5:1
    \\  --format FORMAT      json (default), css, zig, c, rust, go, python, js, ts
    \\  --print              Print a theme and exit
    \\  --tty                Edit on the controlling terminal, even in a pipeline
    \\  --snapshot | --svg   Print the portable terminal frame instead
    \\  --width W --height H Set snapshot dimensions (default 96 by 24)
    \\  --images=MODE        auto, cells, kitty, sixel or sixel:12x24
    \\  --mono               Use monochrome cells
    \\  -h, --help           Show this text
    \\
;

const Config = struct {
    mode: enum { auto, usage, print, tty, snapshot, svg } = .auto,
    colors: [3]ui.Color = Value.defaults,
    high: bool = false,
    format: Export.Format = .json,
    width: u32 = 96,
    height: u32 = 24,
    mono: bool = false,
    images: ImageMode = .{},

    fn parse(args: []const Text) !Config {
        var options = Config{};
        var sized = false;
        const eq = std.mem.eql;
        var i: usize = 0;
        while (i < args.len) : (i += 1) {
            const flag = args[i];
            if (eq(u8, flag, "--help") or eq(u8, flag, "-h")) return .{ .mode = .usage };
            if (eq(u8, flag, "--mono")) {
                options.mono = true;
            } else if (eq(u8, flag, "--high")) {
                options.high = true;
            } else if (std.mem.startsWith(u8, flag, "--images=")) {
                options.images = ImageMode.parse(flag["--images=".len..]) orelse return error.InvalidProtocol;
            } else if (eq(u8, flag, "--print") or eq(u8, flag, "--tty") or eq(u8, flag, "--snapshot") or eq(u8, flag, "--svg")) {
                if (options.mode != .auto) return error.ConflictingModes;
                options.mode = std.meta.stringToEnum(@TypeOf(options.mode), flag[2..]).?;
            } else {
                i += 1;
                if (i == args.len) return error.ExpectedOptionValue;
                const value = args[i];
                if (eq(u8, flag, "--bg")) {
                    options.colors[0] = try Value.parse(value);
                } else if (eq(u8, flag, "--fg")) {
                    options.colors[1] = try Value.parse(value);
                } else if (eq(u8, flag, "--accent")) {
                    options.colors[2] = try Value.parse(value);
                } else if (eq(u8, flag, "--format")) {
                    options.format = std.meta.stringToEnum(Export.Format, value) orelse return error.UnknownFormat;
                } else if (eq(u8, flag, "--width") or eq(u8, flag, "--height")) {
                    for (value) |digit| if (!std.ascii.isDigit(digit)) return error.InvalidSize;
                    const n = std.fmt.parseInt(u32, value, 10) catch return error.InvalidSize;
                    if (n == 0 or n > ui.Grid.max_axis) return error.InvalidSize;
                    sized = true;
                    if (eq(u8, flag, "--width")) options.width = n else options.height = n;
                } else return error.UnknownOption;
            }
        }
        if (sized and options.mode != .snapshot and options.mode != .svg) return error.ExpectedSnapshot;
        if (options.width * options.height > ui.Grid.max_cells) return error.InvalidSize;
        return options;
    }
};

fn run(a: std.mem.Allocator, options: Config) !void {
    const out = std.io.getStdOut();
    if (options.mode == .usage) return out.writeAll(help);
    const initial = Value.Settings.init(options.colors, options.high);
    if (options.mode == .print or (options.mode == .auto and (!std.io.getStdIn().isTty() or !out.isTty())))
        return Export.write(out.writer(), options.format, try initial.theme());

    var model = Model.init(a, initial, options.format);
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
                .controlling_tty = options.mode == .tty,
            },
            .max_redraw_fps = 60,
            .mode = mode,
        },
    });
    if (model.accepted) try Export.write(out.writer(), model.format, model.theme.?);
}

pub fn main() !u8 {
    const a = std.heap.page_allocator;
    const args = try std.process.argsAlloc(a);
    defer std.process.argsFree(a, args);
    const writer = std.io.getStdErr().writer();
    const config = Config.parse(args[1..]) catch |err| {
        try writer.print("palette: {s}\n{s}", .{ @errorName(err), help });
        return 2;
    };
    run(a, config) catch |err| {
        if (err == error.InsufficientContrast) {
            try writer.writeAll("palette: cannot meet theme contrast requirements in both RGB and 256 colors. Choose a lighter or darker --bg.\n");
        } else try writer.print("palette: {s}\n", .{@errorName(err)});
        return 1;
    };
    return 0;
}

test {
    _ = Value;
    _ = Model;
    _ = Export;
    _ = @import("palette_tests.zig");
}
