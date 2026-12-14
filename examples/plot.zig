//! A pipeable explorer for one x column and up to four measured quantities.
const std = @import("std");
const ui = @import("tidal");
const Data = @import("plot_data.zig");
const Axes = @import("plot_axes.zig");
const Model = @import("plot_model.zig");
const Spectrum = @import("plot_spectrum.zig");
const ImageMode = @import("image_mode.zig");
const Text = []const u8;
const usage =
    \\plot [options] [--] [file | -]
    \\  Read CSV or TSV. No file opens blackbody spectra. Use - for stdin.
    \\  First column: finite x values in ascending order, ties allowed.
    \\  Next 1 to 4 columns: y values, leave missing readings blank.
    \\  --tsv | --csv            Default CSV, or tab for a .tsv file
    \\  --no-header              The first record is data
    \\  --log-x | --linear-x     Linear for files. Log requires all x > 0
    \\  --log-y                  Omit nonpositive readings from the plot
    \\  --tty                    Use the controlling terminal, pipe selected rows
    \\  --print                  Write all rows to a pipe, including any header
    \\  --summary                Describe input without a UI (default in pipes)
    \\  --snapshot | --svg       Draw a cell frame (may show file contents)
    \\  --width N --height N     Export dimensions, default 96 by 24
    \\  --mono                   Use monochrome cells
    \\  --images=auto|cells|kitty|sixel|sixel:12x24
    \\  Drag to zoom, arrows to inspect, ? for keys, q to quit.
    \\  Enter selects visible rows. e selects one row. Redirect for raw output.
    \\  Input limits: 16 MiB, 1M records including header, 64 KiB per field.
    \\
;

const Config = struct {
    mode: enum { auto, tty, summary, print, snapshot, svg, help } = .auto,
    path: ?Text = null,
    header: bool = true,
    delimiter: ?u8 = null,
    x: ?ui.Scale.Kind = null,
    y: ui.Scale.Kind = .linear,
    images: ImageMode = .{},
    mono: bool = false,
    width: usize = 96,
    height: usize = 24,

    fn parse(args: []const Text) !Config {
        const eq = std.mem.eql;
        var config = Config{};
        var positional = false;
        var sized = false;
        var i: usize = 0;
        while (i < args.len) : (i += 1) {
            const arg = args[i];
            if (positional or arg.len <= 1 or arg[0] != '-') {
                if (config.path != null) return error.ExpectedOneFile;
                config.path = arg;
            } else if (eq(u8, arg, "--")) {
                positional = true;
            } else if (eq(u8, arg, "--help") or eq(u8, arg, "-h")) {
                return .{ .mode = .help };
            } else if (eq(u8, arg, "--no-header")) {
                config.header = false;
            } else if (eq(u8, arg, "--mono")) {
                config.mono = true;
            } else if (eq(u8, arg, "--csv") or eq(u8, arg, "--tsv")) {
                if (config.delimiter != null) return error.ConflictingOptions;
                config.delimiter = if (eq(u8, arg, "--tsv")) '\t' else ',';
            } else if (eq(u8, arg, "--log-x") or eq(u8, arg, "--linear-x")) {
                if (config.x != null) return error.ConflictingOptions;
                config.x = if (eq(u8, arg, "--log-x")) .log else .linear;
            } else if (eq(u8, arg, "--log-y")) {
                config.y = .log;
            } else if (std.mem.startsWith(u8, arg, "--images=")) {
                config.images = ImageMode.parse(arg["--images=".len..]) orelse return error.UnknownProtocol;
            } else if (eq(u8, arg, "--width") or eq(u8, arg, "--height")) {
                i += 1;
                if (i == args.len) return error.MissingSize;
                const n = std.fmt.parseUnsigned(usize, args[i], 10) catch return error.InvalidSize;
                if (n == 0 or n > ui.Grid.max_axis) return error.InvalidSize;
                if (eq(u8, arg, "--width")) config.width = n else config.height = n;
                sized = true;
            } else {
                if (config.mode != .auto) return error.ConflictingOptions;
                if (eq(u8, arg, "--tty")) {
                    config.mode = .tty;
                } else if (eq(u8, arg, "--summary")) {
                    config.mode = .summary;
                } else if (eq(u8, arg, "--print")) {
                    config.mode = .print;
                } else if (eq(u8, arg, "--snapshot")) {
                    config.mode = .snapshot;
                } else if (eq(u8, arg, "--svg")) {
                    config.mode = .svg;
                } else return error.UnknownOption;
            }
        }
        if (config.width > ui.Grid.max_cells / config.height) return error.InvalidSize;
        if (sized and config.mode != .snapshot and config.mode != .svg) return error.ExpectedExport;
        if (config.path != null and std.ascii.eqlIgnoreCase(std.fs.path.extension(config.path.?), ".tsv")) {
            if (config.delimiter == null) config.delimiter = '\t';
        }
        return config;
    }
};

fn read(a: std.mem.Allocator, path: Text) ![]u8 {
    const pipe = std.mem.eql(u8, path, "-");
    const file = if (pipe) std.io.getStdIn() else try std.fs.cwd().openFile(path, .{});
    defer if (!pipe) file.close();
    if (pipe and file.isTty()) return error.PipeInputExpected;
    if (!pipe and (try file.stat()).kind != .file) return error.ExpectedRegularFile;
    return file.readToEndAlloc(a, Data.max_bytes);
}

fn summary(out: std.fs.File, src: Axes.Source, rows: Axes.Range) !void {
    return out.writer().print("rows={d} series={d} first={d} last={d} x_min={e} x_max={e}\n", .{
        rows.end - rows.first, src.count, rows.first + 1, rows.end, src.xs[rows.first], src.xs[rows.end - 1],
    });
}

fn output(out: std.fs.File, src: Axes.Source, data: ?*const Data, rows: Axes.Range, config: Config) !void {
    if (out.isTty()) return summary(out, src, rows);
    var buffered = std.io.bufferedWriter(out.writer());
    const writer = buffered.writer();
    if (data) |table| {
        try table.write(rows.first, rows.end, writer);
    } else {
        const delimiter = config.delimiter orelse ',';
        if (config.header) {
            for (Spectrum.names, 0..) |name, i| {
                if (i > 0) try writer.writeByte(delimiter);
                try writer.writeAll(name);
            }
            try writer.writeByte('\n');
        }
        for (rows.first..rows.end) |i| {
            try writer.print("{d:.0}", .{src.xs[i]});
            for (0..src.count) |j| try writer.print("{c}{d}", .{ delimiter, src.ys[j][i] });
            try writer.writeByte('\n');
        }
    }
    return buffered.flush();
}

fn run(a: std.mem.Allocator, config: Config) !void {
    const out = std.io.getStdOut();
    if (config.mode == .help) return out.writeAll(usage);
    if (config.mode == .print and out.isTty()) return error.PipeOutputExpected;
    const bytes = if (config.path) |path| try read(a, path) else null;
    defer if (bytes) |b| a.free(b);
    var data = if (bytes) |b| try Data.init(a, b, config.delimiter orelse ',', config.header) else null;
    defer if (data) |*d| d.deinit();
    const spectrum = if (data == null) Spectrum.init() else undefined;
    const src = if (data) |*d| Axes.Source.file(d) else Axes.Source.planck(&spectrum);
    const x = config.x orelse if (src.spectrum) ui.Scale.Kind.log else .linear;
    if (x == .log and src.xs[0] <= 0) return error.LogXRequiresPositiveValues;
    if (config.mode == .summary or (config.mode == .auto and (!std.io.getStdIn().isTty() or !out.isTty()))) {
        return summary(out, src, src.full());
    }
    const table: ?*const Data = if (data) |*d| d else null;
    if (config.mode == .print) return output(out, src, table, src.full(), config);
    var model = try Model.init(a, src, x, config.y);
    defer model.deinit();
    const mode: ?ui.renderer.Mode = if (config.mono) .mono else null;
    if (config.mode == .snapshot or config.mode == .svg) {
        return @import("frame_export.zig").write(a, &model, config.width, config.height, mode, out, if (config.mode == .svg) .svg else .snapshot);
    }
    try ui.panes.run(a, &model, .{
        .protocol = config.images.protocol,
        .sixel_cell = config.images.cell,
        .app = .{
            .terminal = .{
                .standalone = true,
                .focus = true,
                .mouse = true,
                .hover = true,
                .mouse_pixels = .auto,
                .quit_during_output = true,
                .controlling_tty = config.mode == .tty,
            },
            .max_redraw_fps = 60,
            .mode = mode,
        },
    });
    if (model.accepted) |rows| try output(out, src, table, rows, config);
}

pub fn main() !u8 {
    const a = std.heap.page_allocator;
    const args = try std.process.argsAlloc(a);
    defer std.process.argsFree(a, args);
    const stderr = std.io.getStdErr().writer();
    const config = Config.parse(args[1..]) catch |err| {
        try stderr.print("plot: {s}\n{s}", .{ @errorName(err), usage });
        return 2;
    };
    run(a, config) catch |err| {
        try stderr.print("plot: {s}\n", .{@errorName(err)});
        return 1;
    };
    return 0;
}

test {
    _ = Data;
    _ = Spectrum;
    _ = Axes;
    _ = @import("plot_tests.zig");
}
