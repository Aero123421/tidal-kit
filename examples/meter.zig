//! Copy bytes unchanged. Only stderr receives the progress block.
const std = @import("std");
const ui = @import("tidal");

const usage =
    \\Usage: meter [--label TEXT] [--total BYTES] [--plain] < source > destination
    \\
    \\Copy stdin to stdout and show the byte count on stderr. Both data
    \\streams must be files or pipes. The meter never opens a terminal.
    \\
    \\  --label TEXT    Identify this transfer, up to 128 UTF-8 bytes
    \\  --total BYTES   Show a progress bar and check the exact size at EOF
    \\  --plain         Print only the final line, as for redirected stderr
    \\  -h, --help      Print this help
    \\
    \\Exit 1 on I/O error or size mismatch, 2 for invalid usage.
    \\A size mismatch does not truncate or undo the copy.
    \\
;

const Config = struct {
    label: []const u8 = "Transfer",
    total: ?u64 = null,
    plain: bool = false,
    help: bool = false,

    fn parse(args: []const []const u8) !Config {
        var config = Config{};
        var labeled = false;
        var i: usize = 0;
        while (i < args.len) : (i += 1) {
            const arg = args[i];
            const eq = std.mem.eql;
            if (eq(u8, arg, "--label") and i + 1 < args.len and !labeled) {
                i += 1;
                const s = args[i];
                if (s.len > 128 or !std.unicode.utf8ValidateSlice(s) or std.mem.trim(u8, s, " \t\n\r").len == 0)
                    return error.InvalidLabel;
                config.label = s;
                labeled = true;
            } else if (eq(u8, arg, "--total") and i + 1 < args.len and config.total == null) {
                i += 1;
                for (args[i]) |ch| if (!std.ascii.isDigit(ch)) return error.InvalidTotal;
                config.total = try std.fmt.parseUnsigned(u64, args[i], 10);
            } else if (eq(u8, arg, "--plain")) {
                config.plain = true;
            } else if (eq(u8, arg, "--help") or eq(u8, arg, "-h")) {
                config.help = true;
            } else return error.InvalidOption;
        }
        return config;
    }
};

const Samples = struct {
    rates: [64]u64 = @splat(0),
    last_ns: u64 = 0,
    previous: u64 = 0,

    fn add(self: *Samples, now: u64, bytes: u64) void {
        const delta = now - self.last_ns;
        if (delta == 0) return;
        const value = @as(u128, bytes - self.previous) * std.time.ns_per_s / delta;
        std.mem.copyForwards(u64, self.rates[0..63], self.rates[1..]);
        self.rates[63] = @intCast(@min(std.math.maxInt(u64), value));
        self.previous = bytes;
        self.last_ns = now;
    }

    fn plot(self: *const Samples, c: ui.Canvas, theme: ui.widgets.Theme) void {
        const high: f32 = @floatFromInt(@max(1, std.mem.max(u64, &self.rates)));
        var points: [64]f32 = undefined;
        for (self.rates, &points) |rate, *point| point.* = @as(f32, @floatFromInt(rate)) / high;
        const w = @min(points.len, c.w);
        ui.widgets.sparkline(c.view(.{ .x = c.w - w, .w = w, .h = 1 }), &points, theme);
    }
};

fn progress(c: ui.Canvas, config: Config, samples: *const Samples) !void {
    const theme = ui.widgets.Theme{ .bg = 0x0f2130, .edge = 0x354b60, .accent = 0x69dbbc };
    c.clear(theme.normal());
    const size = std.fmt.fmtIntSizeBin;
    const count = samples.previous;
    const ratio = if (config.total) |total|
        if (total == 0 or count >= total) @as(f32, 1) else @as(f32, @floatFromInt(count)) / @as(f32, @floatFromInt(total))
    else
        null;
    var right: [96]u8 = undefined;
    const value = if (config.total != null and c.w >= 56)
        try std.fmt.bufPrint(&right, "{:.1} / {:.1}    {s}", .{
            size(count), size(config.total.?), progressLabel(count, config.total.?),
        })
    else
        try std.fmt.bufPrint(&right, "{:.1}", .{size(count)});
    var edge = c.w -| (value.len + 1);
    _ = c.text(edge, 0, value, .{ .fg = theme.fg, .bg = theme.bg, .attrs = .{ .bold = true } });
    if (edge >= 31) {
        const speed = try std.fmt.bufPrint(&right, "{:.1}/s", .{size(samples.rates[63])});
        edge -= speed.len + 3;
        _ = c.text(edge, 0, speed, .{ .fg = theme.accent, .bg = theme.bg });
    }
    ui.widgets.label(c.view(.{ .x = 1, .w = edge -| 3, .h = 1 }), config.label, .left, theme.normal());
    if (c.h < 2) return;
    const graph = c.view(.{ .x = 1, .y = 1, .w = c.w -| 2, .h = 1 });
    if (ratio) |fraction| {
        const spark = if (graph.w >= 48) graph.w / 4 else 0;
        const w = graph.w - (if (spark > 0) spark + 2 else 0);
        ui.widgets.progress(graph.view(.{ .w = w, .h = 1 }), fraction, theme);
        if (spark > 0) samples.plot(graph.view(.{ .x = w + 2, .w = spark, .h = 1 }), theme);
    } else samples.plot(graph, theme);
}

fn progressLabel(count: u64, total: u64) [4]u8 {
    if (count > total) return "over".*;
    if (count == total) return "100%".*;
    // A rounded f32 ratio can show 100% with bytes still in flight.
    const percent: u8 = @intCast(@as(u128, count) * 100 / total);
    return .{ ' ', if (percent < 10) ' ' else '0' + percent / 10, '0' + percent % 10, '%' };
}

fn summary(c: ui.Canvas, config: Config, bytes: u64) void {
    c.clear(.{});
    const x = c.text(0, 0, config.label, .{});
    const n = c.print(x, 0, "  {d} bytes", .{bytes}, .{});
    if (config.total) |total| {
        if (total != bytes) _ = c.print(x + n, 0, "  expected {d}", .{total}, .{});
    }
}

fn refresh(file: std.fs.File, r: *ui.Renderer, packet: *std.ArrayList(u8), config: Config, samples: *const Samples) !void {
    const area = ui.terminal.liveSize(file);
    packet.clearRetainingCapacity();
    if (area != null and area.?.w >= 14) {
        try r.resize(@min(area.?.w, 96), @min(area.?.h, 2));
        try progress(r.canvas(), config, samples);
        try r.presentLive(packet.writer(), .update, .tty);
    } else {
        try r.presentLive(packet.writer(), .clear, .tty);
    }
    if (packet.items.len != 0) try ui.terminal.writeUtf8(file, packet.items);
}

fn transfer(config: Config) !u8 {
    const stdin = std.io.getStdIn();
    const stdout = std.io.getStdOut();
    const stderr = std.io.getStdErr();
    if (config.help) {
        try stdout.writeAll(usage);
        return 0;
    }
    if (stdin.isTty() or stdout.isTty()) return error.RedirectBothDataStreams;

    const allocator = std.heap.page_allocator;
    var renderer = try ui.Renderer.init(allocator, 208, 1);
    defer renderer.deinit();
    const host = ui.app.Capabilities.detect();
    renderer.setMode(host.mode);
    var packet = std.ArrayList(u8).init(allocator);
    defer packet.deinit();
    var samples = Samples{};
    // Delay the first frame so short transfers print just one line.
    const live = !config.plain and ui.terminal.liveSize(stderr) != null;
    var status_failed = false;
    const interval = @as(u64, if (host.reduced_motion) 1000 else 100) * std.time.ns_per_ms;
    var clock = try std.time.Timer.start();
    var total: u64 = 0;
    var buffer: [64 * 1024]u8 = undefined;
    errdefer if (renderer.live_active) {
        packet.clearRetainingCapacity();
        renderer.presentLive(packet.writer(), .clear, .tty) catch {};
        ui.terminal.writeUtf8(stderr, packet.items) catch {};
    };
    while (true) {
        const n = try stdin.read(&buffer);
        if (n == 0) break;
        try stdout.writeAll(buffer[0..n]);
        total = try std.math.add(u64, total, n);
        if (!live or status_failed) continue;
        const now = clock.read();
        if (now - samples.last_ns < interval) continue;
        samples.add(now, total);
        // A failed progress write must not truncate a downstream file.
        refresh(stderr, &renderer, &packet, config, &samples) catch {
            status_failed = true;
        };
    }

    packet.clearRetainingCapacity();
    try renderer.presentLive(packet.writer(), .clear, .tty);
    try renderer.resize(208, 1);
    summary(renderer.canvas(), config, total);
    try renderer.presentLive(packet.writer(), .finish, .plain);
    try ui.terminal.writeUtf8(stderr, packet.items);
    return if (status_failed or (config.total != null and total != config.total.?)) 1 else 0;
}

pub fn main() u8 {
    const a = std.heap.page_allocator;
    const args = std.process.argsAlloc(a) catch return 2;
    defer std.process.argsFree(a, args);
    const config = Config.parse(args[1..]) catch {
        std.debug.print("meter: invalid arguments, see --help\n", .{});
        return 2;
    };
    return transfer(config) catch |err| {
        if (err == error.RedirectBothDataStreams) {
            std.debug.print("meter: redirect both stdin and stdout, see --help\n", .{});
            return 2;
        }
        std.debug.print("meter: {s}\n", .{@errorName(err)});
        return 1;
    };
}

test "progress from zero to the last byte uses exact integer percentages" {
    const t = std.testing;
    const max = std.math.maxInt(u64);
    try t.expectEqualStrings("  0%", &progressLabel(0, 1));
    try t.expectEqualStrings("  5%", &progressLabel(1, 20));
    try t.expectEqualStrings("100%", &progressLabel(0, 0));
    try t.expectEqualStrings("over", &progressLabel(1, 0));
    try t.expectEqualStrings(" 99%", &progressLabel(max - 1, max));
    try t.expectEqualStrings("100%", &progressLabel(max, max));
}

test "rate history and labels fit the available rows, including full u64 counts" {
    const t = std.testing;
    var samples = Samples{};
    samples.add(0, 1);
    samples.add(100 * std.time.ns_per_ms, 1024);
    samples.add(600 * std.time.ns_per_ms, 3024);
    try t.expectEqual(10240, samples.rates[62]);
    try t.expectEqual(4000, samples.rates[63]);
    samples.add(std.time.ns_per_s, std.math.maxInt(u64));
    try t.expectEqual(std.math.maxInt(u64), samples.rates[63]);
    for (1..101) |w| {
        var grid = try ui.Grid.init(t.allocator, w, 2);
        defer grid.deinit();
        for ([_]?u64{ null, 0, std.math.maxInt(u64) }) |total| {
            const config = Config{ .total = total, .label = "新大阪 👩‍💻 海辺" ** 4 };
            for (1..3) |h| {
                try progress(grid.canvas().view(.{ .w = w, .h = h }), config, &samples);
            }
        }
    }
}
