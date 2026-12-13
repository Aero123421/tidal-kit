//! Opt-in cell measurement and pixel input for hosts without TIOCGWINSZ.
//! The host owns the clock and serialized output. Never write in a decoder
//! callback, or interpret a stale coordinate in a newly resized layout.
const std = @import("std");
const input = @import("input.zig");
const pointer = @import("pointer.zig");

const ms = std.time.ns_per_ms;
const never = std.math.maxInt(u64);
const query = "\x1b[16t";
// A cold emulator may process input after setting up its render context.
// Continue drawing while a late reply is still useful.
const measure_timeout = 1000 * ms;

pub const Result = union(enum) {
    event: input.Event,
    // Tell the host to poll after processing the current packet.
    changed,
};

pub const Update = struct {
    cell: input.CellSize = .{ .w = 0, .h = 0 },
    delay_ms: u32 = 0,
    touched: bool = false,
    used: usize = 0,
    bytes: [44]u8 = undefined,

    fn send(self: *Update, data: []const u8) void {
        @memcpy(self.bytes[self.used..][0..data.len], data);
        self.used += data.len;
    }

    fn wire(self: *const Update) []const u8 {
        return self.bytes[0..self.used];
    }
};

pub const Host = struct {
    parser: input.Parser = .{ .buf = @splat(0) },
    tracker: pointer.Tracker = .{},
    cols: u16 = 0,
    rows: u16 = 0,
    grid: ?pointer.Geometry = null,
    // CSI 16 t has no serial number. Only one request may be on the
    // wire. A resize while waiting marks its eventual reply obsolete.
    requested: bool = false,
    deadline: u64 = never,
    origin: ?u1 = null,

    pub fn resize(self: *Host, cols: u16, rows: u16) void {
        self.grid = null;
        self.cols = cols;
        self.rows = rows;
        self.requested = true;
    }

    fn measure(self: *Host, cell: input.CellSize) ?Result {
        if (self.deadline == never) return null;
        self.deadline = never;
        if (!self.requested and self.cols != 0 and self.rows != 0) {
            const w = @as(u32, cell.w) * self.cols;
            const h = @as(u32, cell.h) * self.rows;
            if (w <= 65535 and h <= 65535) self.grid = pointer.Geometry.init(
                self.cols,
                self.rows,
                @intCast(w),
                @intCast(h),
            );
        }
        return .changed;
    }

    fn mouse(self: *Host, raw: input.SgrMouse) ?input.Event {
        // Keep a drag that started in cell mode in that coordinate system.
        if (raw.kind == .press and (raw.button == .left or raw.button == .middle or raw.button == .right))
            self.origin = null;
        if (self.grid == null and self.tracker.needsGeometry()) {
            // Suppress clicks until the next measurement. An unpositioned
            // release still allows the host to cancel an active capture.
            return if (raw.kind == .release) raw.at(65535, 65535, null) else null;
        }
        return self.tracker.event(raw, self.grid);
    }

    pub fn step(self: *Host, action: u32) ?Result {
        var report: ?input.Report = null;
        var cell: ?input.CellSize = null;
        const event = switch (action) {
            0...255 => self.parser.feedMeasured(@intCast(action), &report, &cell),
            256 => self.parser.drain(),
            257 => self.parser.timeout(),
            else => return null,
        };
        if (cell) |size| return self.measure(size);
        if (report) |reply| switch (reply) {
            .mode_1016 => |status| {
                if (!self.tracker.listening()) return null;
                self.tracker.response(status);
                return .changed;
            },
            .pointer => |raw| return .{ .event = self.mouse(raw) orelse return null },
        };
        return .{ .event = event orelse return null };
    }

    pub fn poll(self: *Host, now: u64) Update {
        var out = Update{};
        if (now >= self.deadline) self.deadline = never;
        if (self.requested and self.deadline == never and !self.parser.inPaste()) {
            self.requested = false;
            if (self.cols != 0 and self.rows != 0) {
                out.send(query);
                self.deadline = now +| measure_timeout;
            }
        }
        if (self.grid) |g| {
            out.cell = .{ .w = g.w, .h = g.h };
            if (self.origin) |origin| {
                if (!self.parser.inPaste()) {
                    self.tracker = pointer.Tracker.start(origin, now);
                    self.origin = null;
                    out.send(pointer.query);
                }
            }
        } else if (self.deadline == never and !self.requested) {
            self.tracker.geometryLost();
        }
        out.send(self.tracker.output(now, self.grid != null and !self.parser.inPaste()));
        out.touched = self.tracker.touched;
        const deadline = @min(self.tracker.deadline, self.deadline);
        if (deadline != never) out.delay_ms = @intCast(@min(65535, 1 + (deadline -| now -| 1) / ms));
        return out;
    }
};

const t = std.testing;

fn packet(host: *Host, bytes: []const u8) !?Result {
    for (bytes, 0..) |b, i| {
        const reply = host.step(b);
        if (i + 1 == bytes.len) return reply;
        try t.expect(reply == null and host.step(256) == null);
    }
    return null;
}

const reply_size = "\x1b[6;21;10t";
const reset = "\x1b[?1016;2$y";
const enabled = "\x1b[?1016;1$y";
const click = "\x1b[<0;10;21M";
const release = "\x1b[<0;10;21m";

fn start(origin: ?u1) !Host {
    var host = Host{ .origin = origin };
    host.resize(96, 24);
    const first = host.poll(0);
    try t.expectEqualStrings(query, first.wire());
    try t.expectEqual(1000, first.delay_ms);
    try t.expectEqual(0, first.cell.w);
    try t.expectEqual(0, host.poll(200 * ms).used);
    try t.expect((try packet(&host, reply_size)).? == .changed);
    const measured = host.poll(201 * ms);
    try t.expectEqual(10, measured.cell.w);
    try t.expectEqual(21, measured.cell.h);
    try t.expectEqualStrings(if (origin == null) "" else pointer.query, measured.wire());
    try t.expect(!measured.touched);
    return host;
}

fn switchUnits(host: *Host) !void {
    try t.expect((try packet(host, reset)).? == .changed);
    const activate = host.poll(202 * ms);
    try t.expectEqualStrings("\x1b[?1016h" ++ pointer.query, activate.wire());
    try t.expect(activate.touched);
    try t.expectEqual(250, activate.delay_ms);
    try t.expect(try packet(host, click) == null);
    try t.expect((try packet(host, enabled)).? == .changed);
    try t.expectEqual(0, host.poll(204 * ms).delay_ms);
}

test "measured hosts stay in cell units unless confirmed, and preserve the wire origin" {
    for ([_]?u1{ null, 0, 1 }) |origin| {
        var host = try start(origin);
        if (origin != null) try switchUnits(&host);
        const m = (try packet(&host, click)).?.event.mouse;
        if (origin) |base| {
            try t.expectEqual(@as(u16, 10) - base, m.pixel.?.x);
            try t.expectEqual(@as(u16, 21) - base, m.pixel.?.y);
            try t.expectEqual(10, m.pixel.?.cell_w);
            try t.expectEqual(21, m.pixel.?.cell_h);
            try t.expectEqual(1 - base, m.x);
            try t.expectEqual(1 - base, m.y);
        } else {
            try t.expect(m.pixel == null and m.x == 9 and m.y == 20);
        }
        const idle = host.poll(2000 * ms);
        try t.expect(idle.used == 0 and idle.delay_ms == 0 and idle.touched == (origin != null));
    }
}

test "one outstanding size request discards a pre-resize reply and waits for the new font" {
    var host = try start(0);
    try switchUnits(&host);
    host.resize(78, 21);
    try t.expectEqualStrings(query, host.poll(300 * ms).wire());
    host.resize(57, 16);
    host.resize(57, 16);
    try t.expectEqual(0, host.poll(301 * ms).used);
    try t.expect(try packet(&host, click) == null);
    const stale = (try packet(&host, release)).?.event.mouse;
    try t.expect(stale.pixel == null and stale.x == 65535);
    _ = try packet(&host, reply_size);
    const again = host.poll(302 * ms);
    try t.expect(again.cell.w == 0 and again.delay_ms == 1000);
    try t.expectEqualStrings(query, again.wire());
    _ = try packet(&host, "\x1b[6;22;11t");
    const resized = host.poll(303 * ms);
    try t.expect(resized.delay_ms == 0 and resized.cell.w == 11 and resized.cell.h == 22 and resized.touched);
    const valid = (try packet(&host, click)).?.event.mouse;
    try t.expect(valid.pixel.?.cell_h == 22 and valid.x == 0 and valid.y == 0);
    try t.expect(try packet(&host, reply_size) == null);
    try t.expectEqual(11, host.poll(404 * ms).cell.w);
}

test "timeout restores cell reporting once and a late measurement cannot re-enable pixels" {
    var host = try start(0);
    try switchUnits(&host);
    host.resize(120, 40);
    _ = host.poll(300 * ms);
    const waiting = host.poll(1300 * ms - 1);
    try t.expect(waiting.delay_ms == 1 and waiting.used == 0);
    const rollback = host.poll(1300 * ms);
    try t.expectEqualStrings(pointer.reset ++ "\x1b[?1006h" ++ pointer.query, rollback.wire());
    try t.expect(rollback.cell.w == 0 and rollback.touched);
    try t.expect(try packet(&host, click) == null);
    try t.expect(try packet(&host, reply_size) == null);
    _ = try packet(&host, reset);
    const done = host.poll(1345 * ms);
    try t.expect(done.used == 0 and done.delay_ms == 0);
    try t.expect((try packet(&host, click)).?.event.mouse.pixel == null);
    host.resize(0, 0);
    try t.expectEqual(0, host.poll(1350 * ms).used);
    host.resize(120, 40);
    try t.expectEqualStrings(query, host.poll(1400 * ms).wire());
    _ = try packet(&host, reply_size);
    const measured = host.poll(1401 * ms);
    try t.expect(measured.cell.h == 21 and measured.used == 0);
}

test "malformed, oversized, wrong and unsolicited reports never arm mouse tracking" {
    var host = Host{ .origin = 0 };
    try t.expect(try packet(&host, reply_size) == null);
    host.resize(96, 24);
    _ = host.poll(0);
    for ([_][]const u8{
        "\x1b[6;0;10t", "\x1b[6;10;0t", "\x1b[6;10;65536t", "\x1b[6;10;-1t",
        "\x1b[6;;20t",  "\x1b[6;10t",   "\x1b[6;1;2;3t",    "\x1b[4;504;960t",
        enabled,
    }) |bad| try t.expect(try packet(&host, bad) == null);
    try t.expect((try packet(&host, "\x1b[6;21;65535t")).? == .changed);
    const large = host.poll(ms);
    try t.expect(large.cell.w == 0 and large.delay_ms == 0 and !large.touched and large.used == 0);
    try t.expect((try packet(&host, "q")).?.event.key.cp == 'q');
    try t.expect(host.step(27) == null);
    try t.expect(host.step(257).?.event.key.code == .escape);
}

test "bracketed paste is literal and press before the size reply locks in cell coordinates" {
    var host = Host{ .origin = 0 };
    try t.expect((try packet(&host, "\x1b[200~")).?.event == .paste_begin);
    host.resize(90, 29);
    try t.expectEqual(0, host.poll(ms).used);
    const body = reply_size ++ click ++ enabled;
    var i: usize = 0;
    for (body ++ "\x1b[201~") |b| {
        var result = host.step(b);
        while (result) |res| : (result = host.step(256)) {
            switch (res.event) {
                .paste_byte => |value| {
                    try t.expectEqual(body[i], value);
                    i += 1;
                },
                .paste_end => try t.expectEqual(body.len, i),
                else => return error.UnexpectedEvent,
            }
        }
    }
    try t.expectEqualStrings(query, host.poll(2 * ms).wire());
    try t.expect((try packet(&host, click)).?.event.mouse.pixel == null);
    _ = try packet(&host, reply_size);
    const update = host.poll(3 * ms);
    try t.expect(update.cell.w == 10 and update.used == 0);
}
