//! Render Studio's pixel path to an RGB24 stream. See docs/FILM.md.
//! The transport and the clock are the only differences from interacting
//! with Studio. Every input uses its live hit regions and event handlers.
const std = @import("std");
const ui = @import("tidal");
const Studio = @import("studio_model.zig").Studio;
const width = 1152;
const height = 720;
const fps = 30;
const frames = 18 * fps;
const cells = ui.terminal.Size{ .w = 128, .h = 40 };
const alloc = std.heap.page_allocator;
const Id = @TypeOf(@as(Studio, undefined).controls.targets[0].id);

const Sample = enum { orbit, silk, alpine, panel, hidden, transition, first };
const Timing = struct {
    ns: [frames]u64 = undefined,
    count: usize = 0,

    fn record(self: *Timing, ns: u64) void {
        self.ns[self.count] = ns;
        self.count += 1;
    }

    fn report(self: *Timing, which: Sample) void {
        const n = self.count;
        if (n == 0) return;
        const values = self.ns[0..n];
        std.mem.sort(u64, values, {}, std.sort.asc(u64));
        const median = (values[(n - 1) / 2] + values[n / 2]) / 2;
        std.debug.print("{s} samples={d} median_us={d} p95_us={d}\n", .{
            @tagName(which), n, median / 1000, values[(n * 95 + 99) / 100 - 1] / 1000,
        });
    }
};

const Ctx = struct {
    model: Studio = .{},
    buffers: ui.hybrid.Buffers = .{},

    fn key(self: *Ctx, ch: u21) !void {
        if (self.model.event(.{ .key = .{ .code = .char, .cp = ch } }) != .redraw) return error.KeyIgnored;
    }

    fn point(self: *Ctx, id: Id, kind: ui.input.MouseKind, fraction: f32) !void {
        const controls = &self.model.controls;
        for (controls.targets[0..controls.len]) |target| {
            if (target.id != id) continue;
            const r = target.r;
            const x = r.x + r.w * fraction;
            const y = r.y + r.h * 0.5;
            _ = self.model.pointer(.{
                .x = x,
                .y = y,
                .mouse = .{
                    .kind = kind,
                    .button = .left,
                    .x = @intFromFloat(x / 9),
                    .y = @intFromFloat(y / 18),
                },
            });
            return;
        }
        return error.MissingControl;
    }

    fn leave(self: *Ctx) void {
        _ = self.model.interact(.move, 0, 0);
    }

    /// Keep the drag in normalized track space even while the panel moves.
    fn drag(self: *Ctx, id: Id, i: usize, first: usize, last: usize, a: f32, b: f32) !void {
        const elapsed: f32 = @floatFromInt(i - first);
        const span: f32 = @floatFromInt(last - first);
        const value = a + (b - a) * ui.graphics.ease(.smooth, elapsed / span);
        try self.point(id, .move, value);
        const actual = switch (id) {
            .energy => self.model.energy,
            .exposure => (self.model.brightness - 0.25) / 0.75,
            .speed => (self.model.speed - 0.25) / 1.75,
            else => return error.NotASlider,
        };
        // The speed knob snaps its value to 0.05 increments.
        if (@abs(value - actual) > (if (id == .speed) @as(f32, 0.015) else 0.001)) return error.DragMissed;
    }

    fn input(self: *Ctx, i: usize) !void {
        const normal: f32 = 0.75 / 1.75;
        const faster: f32 = 1.10 / 1.75;
        switch (i) {
            81 => try self.point(.silk, .move, 0.5),
            87 => try self.point(.silk, .press, 0.5),
            90 => try self.point(.silk, .release, 0.5),
            94 => self.leave(),
            139 => try self.point(.adjust, .move, 0.5),
            145 => try self.point(.adjust, .press, 0.5),
            148 => try self.point(.adjust, .release, 0.5),
            151 => self.leave(),
            169 => try self.point(.energy, .move, self.model.energy),
            174 => try self.point(.energy, .press, self.model.energy),
            175...193 => try self.drag(.energy, i, 174, 193, 0.60, 0.22),
            194...223 => try self.drag(.energy, i, 193, 223, 0.22, 0.86),
            224 => try self.point(.energy, .release, 0.86),
            231 => try self.point(.exposure, .move, 0.999),
            235 => try self.point(.exposure, .press, 0.999),
            236...250 => try self.drag(.exposure, i, 235, 250, 0.999, 0.55),
            251...266 => try self.drag(.exposure, i, 250, 266, 0.55, 1),
            267 => try self.point(.exposure, .release, 1),
            270 => self.leave(),
            282 => try self.key('A'),
            306 => try self.point(.alpine, .move, 0.5),
            312 => try self.point(.alpine, .press, 0.5),
            315 => try self.point(.alpine, .release, 0.5),
            319 => self.leave(),
            334 => try self.point(.speed, .move, normal),
            338 => try self.point(.speed, .press, normal),
            339...358 => try self.drag(.speed, i, 338, 358, normal, faster),
            359 => try self.point(.speed, .release, faster),
            363 => self.leave(),
            375, 441 => try self.key('H'),
            446 => try self.point(.speed, .move, faster),
            449 => try self.point(.speed, .press, faster),
            450...465 => try self.drag(.speed, i, 449, 465, faster, normal),
            466 => try self.point(.speed, .release, normal),
            468 => self.leave(),
            471 => try self.key('1'),
            else => {},
        }
    }

    // Fail loudly if a future UI change alters a landmark in the walkthrough.
    fn check(self: *const Ctx, i: usize) !void {
        const m = &self.model;
        const scene: u8 = if (i < 90 or i >= 471) 0 else if (i < 315) 1 else 2;
        if (m.scene != scene or m.panel != (i >= 148 and i < 282) or m.hidden != (i >= 375 and i < 441)) return error.UnexpectedStudioState;
        if (i == frames - 1 and (m.controls.held != null or m.fade != 1 or m.paused)) return error.IncompletePlayback;
    }

    fn group(self: *const Ctx, i: usize) Sample {
        const m = &self.model;
        if (i == 0) return .first;
        if (m.fade < 1) return .transition;
        if (m.hidden) return .hidden;
        if (m.panel or m.lift.position > 0.005) return .panel;
        return switch (m.scene) {
            0 => .orbit,
            1 => .silk,
            else => .alpine,
        };
    }
};

pub fn main() !void {
    const out = std.io.getStdOut();
    if (out.isTty()) return error.PipeFilmToEncoder;
    var ctx = Ctx{};
    defer ctx.buffers.deinit(alloc);
    _ = try ctx.buffers.resize(alloc, width, height);
    const surface = ctx.buffers.surface();
    var timing = [_]Timing{.{}} ** std.meta.fields(Sample).len;
    var timer = try std.time.Timer.start();
    for (0..frames) |i| {
        try ctx.input(i);
        const seconds = @as(f64, @floatFromInt(i)) / fps;
        const start = timer.read();
        try ctx.model.drawPixels(surface.canvas(), .{
            .clock = .{ .seconds = seconds, .focused = true, .last = .{} },
            .cells = cells,
            .scratch = ctx.buffers.scratch(),
        });
        const elapsed = timer.read() - start;
        try ctx.check(i);
        timing[@intFromEnum(ctx.group(i))].record(elapsed);
        try out.writeAll(surface.bytes);
    }
    std.debug.print("Studio {d}x{d} RGB24 frames={d} fps={d}, drawPixels elapsed only\n", .{ width, height, frames, fps });
    for (&timing, 0..) |*sample, i| sample.report(@enumFromInt(i));
}
