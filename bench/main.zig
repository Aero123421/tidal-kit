//! Measure draw + diff + RGB ANSI encoding into reused memory. There is no
//! terminal, sleep, frame limiter, file access or logging in the timed loops.
//! Run with: zig build bench -Doptimize=ReleaseSafe
const std = @import("std");
const builtin = @import("builtin");
const t = @import("tidal");

const cols = 120;
const rows = 40;
const area = cols * rows;
const warmups = 2;
const samples = 9;
const sink_bytes = 96 * area + 4;
const Work = enum {
    idle,
    one_cell,
    redraw_same,
    change_all,
    waves,

    // Long enough to amortize timer reads, short enough for repeated runs.
    fn frames(self: Work) usize {
        return switch (self) {
            .idle => 200_000,
            .one_cell => 50_000,
            .redraw_same => 256,
            .change_all, .waves => 128,
        };
    }
};

const Report = struct {
    bytes: usize = 0,
    glyphs: usize = 0,
    compared: usize = 0,
    checksum: u64 = 0,

    fn verify(self: Report, work: Work) !void {
        const n = work.frames();
        const valid = switch (work) {
            .idle => self.bytes == 0 and self.compared == 0,
            .one_cell => self.glyphs == n and self.compared == n and self.bytes > n,
            .redraw_same => self.bytes == 0 and self.compared == area * n,
            .change_all => self.glyphs == area * n and self.bytes >= area * n,
            .waves => self.glyphs > n and self.bytes > self.glyphs and self.compared == area * n,
        };
        if (!valid) return error.UnexpectedWorkload;
    }
};

fn asFloat(n: usize) f32 {
    return @floatFromInt(n);
}

const bg = 0x0b0e18;

fn textFrame(c: t.Canvas, alternate: bool) void {
    const text = if (alternate) "abcdefghij" ** 12 else "ABCDEFGHIJ" ** 12;
    comptime std.debug.assert(text.len == cols);
    c.clear(.{ .bg = bg });
    for (0..rows) |y| {
        const fg = t.mix(0x7cffde, 0x986fff, asFloat(y) / (rows - 1));
        _ = c.text(0, y, text, .{ .fg = fg, .bg = bg });
    }
}

// 12 moving, overlapping sine traces, each sampled at 240 Braille subpixels.
// The arithmetic, trigonometry, compositing and differential output are timed.
fn waveFrame(c: t.Canvas, frame: usize) void {
    const pixels = t.graphics.Pixels.braille(c);
    const phase = asFloat(frame) * (std.math.tau / 128.0);
    c.clear(.{ .bg = bg });
    for (0..12) |wave| {
        const z = asFloat(wave) / 11;
        const tint = t.graphics.ramp(&.{ 0xff8070, 0xb38aff, 0x55f0dd }, z);
        for (0..cols * 2) |x| {
            const u = asFloat(x) / (cols * 2);
            const y = 32 + 96 * z + 19 * @sin(11 * u + phase - 3 * z) + 9 * @sin(24 * u - 2 * phase + 6 * z);
            pixels.plot(@intCast(x), @intFromFloat(y), tint);
        }
    }
}

fn batch(r: *t.Renderer, memory: []u8, comptime work: Work, elapsed: *u64) !Report {
    var out = std.io.fixedBufferStream(memory);
    const c = r.canvas();
    // Normalize the previous buffer and pre-touch the output before timing.
    if (work == .waves) waveFrame(c, 0) else textFrame(c, false);
    r.invalidate();
    _ = try r.present(out.writer());
    var result = Report{};
    const n = work.frames();
    var timer = try std.time.Timer.start();
    for (1..n + 1) |frame| {
        out.reset();
        switch (work) {
            .idle => {},
            .one_cell => c.put(60, 20, if (frame % 2 == 1) '+' else '-', .{ .fg = 0x7cffde, .bg = bg }),
            .redraw_same => textFrame(c, false),
            .change_all => textFrame(c, frame % 2 == 1),
            .waves => waveFrame(c, frame),
        }
        const stats = try r.present(out.writer());
        if (stats.bytes != out.pos) return error.ByteCountMismatch;
        result.bytes += stats.bytes;
        result.compared += stats.compared;
        result.glyphs += stats.glyphs;
        // Expose both the encoded bytes and persistent state at every step.
        std.mem.doNotOptimizeAway(out.getWritten());
        std.mem.doNotOptimizeAway(r);
    }
    elapsed.* = timer.read();
    // Hash the final output outside the timed region. All batches of a
    // scenario must produce identical aggregate counters and final bytes.
    result.checksum = std.hash.Wyhash.hash(0, out.getWritten());
    try result.verify(work);
    return result;
}

fn perFrame(total: u64, n: usize) f64 {
    return @as(f64, @floatFromInt(total)) / @as(f64, @floatFromInt(n));
}

pub fn main() !void {
    // Keep the renderer's requested storage independent of the output sink.
    const allocator = std.heap.page_allocator;
    const backing = try allocator.alloc(u8, 2 * area * @sizeOf(t.Cell) + 4096);
    defer allocator.free(backing);
    var fixed = std.heap.FixedBufferAllocator.init(backing);
    var r = try t.Renderer.init(fixed.allocator(), cols, rows);
    defer r.deinit();
    const used = fixed.end_index;
    fixed.buffer = fixed.buffer[0..used]; // no space for extra allocations
    const sink = try allocator.alloc(u8, sink_bytes);
    defer allocator.free(sink);

    const log = std.io.getStdOut().writer();
    try log.print("Tidal | Zig {s} | {s}-{s} | {s} | {d}x{d} RGB, in-memory ANSI\n", .{
        builtin.zig_version_string, @tagName(builtin.cpu.arch), @tagName(builtin.os.tag), @tagName(builtin.mode), cols, rows,
    });
    try log.print("Cell {d} B | renderer heap {d} B (two grids + dirty spans) | separate sink {d} B | stack excluded\n", .{ @sizeOf(t.Cell), used, sink.len });
    try log.print("{d} warm-up batches + {d} measured batches per workload. Times are ns/frame (batch means).\n", .{ warmups, samples });
    try log.writeAll("workload        frames     median         min         max      B/frame  cells checked  glyphs sent    last frame hash\n");
    inline for (comptime std.meta.tags(Work)) |work| {
        var times: [samples]u64 = undefined;
        var reference: Report = undefined;
        for (0..warmups + samples) |round| {
            var elapsed: u64 = undefined;
            const report = try batch(&r, sink, work, &elapsed);
            if (round == 0) reference = report else if (!std.meta.eql(reference, report)) return error.NonRepeatableFrames;
            if (round >= warmups) times[round - warmups] = elapsed;
        }
        if (fixed.end_index != used) return error.UnexpectedAllocation;
        std.mem.sort(u64, &times, {}, std.sort.asc(u64));
        const n = work.frames();
        try log.print("{s: <13} {d: >8} {d: >10.1} {d: >11.1} {d: >11.1} {d: >12.1} {d: >14.1} {d: >12.1}   {x:0>16}\n", .{
            @tagName(work),               n,                               perFrame(times[samples / 2], n), perFrame(times[0], n), perFrame(times[samples - 1], n),
            perFrame(reference.bytes, n), perFrame(reference.compared, n), perFrame(reference.glyphs, n),   reference.checksum,
        });
    }
}
