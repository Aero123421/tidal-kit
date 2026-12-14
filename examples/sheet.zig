//! Read-only CSV and TSV selection from a file, a pipeline or a solar model.
const std = @import("std");
const ui = @import("tidal");
const ImageMode = @import("image_mode.zig");
const Table = @import("sheet_table.zig");
const View = @import("sheet_view.zig");
const Worker = @import("sheet_worker.zig");
const sun = @import("sheet_sun.zig");
const Text = []const u8;
const usage =
    \\sheet [options] [--] [file | -]
    \\  No file opens Daylight. Use - to read UTF-8 records from stdin.
    \\  --tsv | --csv           Default CSV, or tab for a .tsv file
    \\  --no-header             Include the first record in the body
    \\  --sort B [--desc]       Order by column letters before selecting
    \\  --range B2:D8           Inclusive range in display order, A1 = first data cell
    \\  --tty                   Use the controlling terminal. Pipe Enter's selection
    \\  --print                 Pipe the range, or all data rows, without a UI
    \\  --once                  Print just a shape summary (automatic in pipelines)
    \\  --snapshot | --svg      Export one frame, including visible file contents
    \\  --width N --height N    Export dimensions, default 96 by 24
    \\  --mono                  Use monochrome cells
    \\  --images=auto|cells|kitty|sixel|sixel:12x24
    \\  Arrows move, Shift extends, g selects an address, s sorts, ? shows keys.
    \\  Input limits: 16 MiB, 1M records, 256 columns, 8M fields, 64 KiB per field.
    \\
;

const Config = struct {
    mode: enum { auto, tty, print, once, snapshot, svg, help } = .auto,
    path: ?Text = null,
    delimiter: ?u8 = null,
    header: bool = true,
    area: ?Table.Area = null,
    sort: ?ui.DataGrid.Sort = null,
    images: ImageMode = .{},
    mono: bool = false,
    width: usize = 96,
    height: usize = 24,

    fn parse(args: []const Text) !Config {
        var o = Config{};
        var literal = false;
        var descending = false;
        var sized = false;
        const eq = std.mem.eql;
        var i: usize = 0;
        while (i < args.len) : (i += 1) {
            const arg = args[i];
            if (literal or arg.len <= 1 or arg[0] != '-') {
                if (o.path != null) return error.ExpectedOneFile;
                o.path = arg;
            } else if (eq(u8, arg, "--")) {
                literal = true;
            } else if (eq(u8, arg, "--help") or eq(u8, arg, "-h")) {
                return .{ .mode = .help };
            } else if (eq(u8, arg, "--no-header")) {
                o.header = false;
            } else if (eq(u8, arg, "--mono")) {
                o.mono = true;
            } else if (eq(u8, arg, "--desc")) {
                descending = true;
            } else if (eq(u8, arg, "--csv") or eq(u8, arg, "--tsv")) {
                if (o.delimiter != null) return error.ConflictingOptions;
                o.delimiter = if (eq(u8, arg, "--csv")) ',' else '\t';
            } else if (eq(u8, arg, "--range") or eq(u8, arg, "--sort")) {
                i += 1;
                if (i == args.len) return error.MissingValue;
                if (eq(u8, arg, "--range")) o.area = try Table.parseArea(args[i]) else o.sort = .{ .column = try Table.parseColumn(args[i]) };
            } else if (eq(u8, arg, "--width") or eq(u8, arg, "--height")) {
                i += 1;
                if (i == args.len) return error.MissingSize;
                const n = std.fmt.parseUnsigned(usize, args[i], 10) catch return error.InvalidSize;
                if (n == 0 or n > ui.Grid.max_axis) return error.InvalidSize;
                if (eq(u8, arg, "--width")) o.width = n else o.height = n;
                sized = true;
            } else if (std.mem.startsWith(u8, arg, "--images=")) {
                o.images = ImageMode.parse(arg["--images=".len..]) orelse return error.UnknownProtocol;
            } else {
                if (o.mode != .auto) return error.ConflictingOptions;
                if (eq(u8, arg, "--tty")) o.mode = .tty else if (eq(u8, arg, "--print")) o.mode = .print else if (eq(u8, arg, "--once")) o.mode = .once else if (eq(u8, arg, "--snapshot")) o.mode = .snapshot else if (eq(u8, arg, "--svg")) o.mode = .svg else return error.UnknownOption;
            }
        }
        if (descending) {
            if (o.sort) |*s| s.descending = true else return error.ExpectedSortColumn;
        }
        if (o.width > ui.Grid.max_cells / o.height) return error.InvalidSize;
        if (sized and o.mode != .snapshot and o.mode != .svg) return error.ExpectedExport;
        if (!o.header and o.path == null) return error.SampleIncludesHeader;
        return o;
    }

    fn separator(self: Config) u8 {
        if (self.delimiter) |ch| return ch;
        if (self.path) |path| {
            if (std.ascii.eqlIgnoreCase(std.fs.path.extension(path), ".tsv")) return '\t';
        }
        return ',';
    }

    fn read(self: Config, a: std.mem.Allocator) ![]u8 {
        const path = self.path orelse return sun.generate(a, self.separator());
        if (std.mem.eql(u8, path, "-")) {
            const input = std.io.getStdIn();
            if (input.isTty()) return error.PipeInputExpected;
            return input.readToEndAlloc(a, Table.max_bytes);
        }
        const file = try std.fs.cwd().openFile(path, .{});
        defer file.close();
        if ((try file.stat()).kind != .file) return error.ExpectedRegularFile;
        return file.readToEndAlloc(a, Table.max_bytes);
    }
};

fn output(out: std.fs.File, table: *const Table, range: ui.DataGrid.Selection) !void {
    if (out.isTty()) return error.PipeOutputExpected;
    var buffered = std.io.bufferedWriter(out.writer());
    try table.write(range, buffered.writer());
    return buffered.flush();
}

fn run(a: std.mem.Allocator, config: Config) !void {
    const out = std.io.getStdOut();
    if (config.mode == .help) return out.writeAll(usage);
    if (config.mode == .print and out.isTty()) return error.PipeOutputExpected;
    const bytes = try config.read(a);
    defer a.free(bytes);
    var table = try Table.init(a, bytes, config.separator(), config.header, config.sort);
    defer table.deinit();
    var storage = View.Storage{};
    const opt = View.Options{
        .sample = config.path == null,
        .name = std.fs.path.basename(config.path orelse ""),
        .emit = config.mode == .tty and !out.isTty(),
        .sort = config.sort,
        .area = config.area,
    };
    var view = try View.init(a, &table, &storage, null, opt);
    defer view.deinit();
    const mode: ?ui.renderer.Mode = if (config.mono) .mono else null;
    if (config.mode == .print) return output(out, &table, if (config.area == null) table.full() else view.grid.selection());
    if (config.mode == .once or (config.mode == .auto and (!out.isTty() or !std.io.getStdIn().isTty()))) {
        return out.writer().print("rows={d} columns={d} header={d}\n", .{ view.grid.rows, view.grid.columns, @intFromBool(table.header) });
    }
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

    // No worker, queue notifications or background threads for small files.
    const background = table.order.len() > 1024 or bytes.len > 128 * 1024;
    var wake: ui.Waker = undefined;
    var worker: Worker = undefined;
    if (background) {
        wake = try ui.Waker.init();
        errdefer wake.deinit();
        worker = Worker.init(a, &table.data, table.header, &wake);
        try worker.start();
        view.worker = &worker;
    }
    defer if (background) {
        worker.deinit();
        wake.deinit();
    };
    try ui.panes.run(a, &view, .{
        .protocol = config.images.protocol,
        .sixel_cell = config.images.cell,
        .app = .{
            .terminal = .{ .standalone = true, .focus = true, .mouse = true, .controlling_tty = config.mode == .tty },
            .mode = mode,
            .waker = if (background) &wake else null,
            .max_redraw_fps = 60,
        },
    });
    if (view.accepted) try output(out, &table, view.grid.selection());
}

pub fn main() !u8 {
    const a = std.heap.page_allocator;
    const args = try std.process.argsAlloc(a);
    defer std.process.argsFree(a, args);
    const config = Config.parse(args[1..]) catch |err| {
        try std.io.getStdErr().writer().print("sheet: {s}\n{s}", .{ @errorName(err), usage });
        return 2;
    };
    run(a, config) catch |err| {
        try std.io.getStdErr().writer().print("sheet: {s}\n", .{@errorName(err)});
        return 2;
    };
    return 0;
}

test {
    _ = Table;
    _ = sun;
    _ = View;
    _ = @import("sheet_tests.zig");
}
