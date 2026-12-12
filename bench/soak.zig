//! Deterministic render/resize workload. Optional argument is real elapsed seconds.
const std = @import("std");
const ui = @import("tidal");
pub fn main() !void {
    var args = try std.process.argsWithAllocator(std.heap.page_allocator);
    defer args.deinit();
    _ = args.next();
    const arg = args.next() orelse "60";
    const volume = std.mem.eql(u8, arg, "--volume");
    const seconds = if (volume) @as(u32, 3600) else try std.fmt.parseInt(u32, arg, 10);
    const limit = if (volume) @as(u64, 15552000) else std.math.maxInt(u64);
    if (seconds == 0 or seconds > 86400 * 14) return error.InvalidDuration;
    var mem: [768 * 1024]u8 = undefined;
    var fixed = std.heap.FixedBufferAllocator.init(&mem);
    var timer = try std.time.Timer.start();
    const out = std.io.getStdOut().writer();
    const duration = @as(u64, seconds) * std.time.ns_per_s;
    var frames: u64 = 0;
    var bytes: u64 = 0;
    var high: usize = 0;
    var batches: usize = 0;
    var log_at: u64 = 0;
    while (frames < limit and timer.read() < duration) {
        fixed.reset();
        const w: usize = if (batches % 2 == 0) 120 else 80;
        const h: usize = if (w == 120) 40 else 24;
        var r = try ui.Renderer.init(fixed.allocator(), w, h);
        defer r.deinit();
        try r.resize(w + 1, h);
        try r.resize(w, h);
        const used = fixed.end_index;
        high = @max(high, used);
        const c = r.canvas();
        const sink = std.io.null_writer;
        var n: u32 = 0;
        while (n < 1024 and frames < limit and timer.read() < duration) : (n += 1) {
            const x = n % (w - 4);
            const y = n % h;
            const style = ui.Style{ .fg = 0x6699ee, .bg = 0x121825 };
            if (n % 16 == 0) c.clear(style);
            _ = c.text(x, y, if (n % 2 == 0) "海e\u{301}猫" else "👩‍💻 Zig", style);
            ui.graphics.Pixels.braille(c).line(0, 0, @intCast(x * 2), @intCast(y * 4), 0x67defc);
            var s = try r.present(sink);
            std.mem.doNotOptimizeAway(&s);
            if ((try r.present(sink)).bytes != 0 or fixed.end_index != used) return error.InvariantViolation;
            bytes += s.bytes;
            frames += 1;
            if (!volume and frames % 128 == 0) std.time.sleep(5 * std.time.ns_per_ms);
        }
        batches += 1;
        const now = timer.read();
        if (now >= log_at or now >= duration or frames == limit) {
            try out.print("elapsed_ms={d} frames={d} bytes={d} epochs={d} peak_arena={d}\n", .{ now / 1000000, frames, bytes, batches, high });
            log_at = now + 60 * std.time.ns_per_s;
        }
    }
    if (volume) {
        if (frames != limit) return error.Incomplete;
        try out.print("PASS volume_only frames={d}\n", .{frames});
        return;
    }
    try out.print("PASS requested_seconds={d}\n", .{seconds});
}
