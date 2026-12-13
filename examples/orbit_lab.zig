//! Orthographic trefoil. A four-dot scan band keeps the depth buffer small.
const std = @import("std");
const ui = @import("tidal");
const chrome = @import("review/chrome.zig");
const bg = chrome.theme.bg;
const Point = struct { x: f32, y: f32, z: f32 };
pub const Axis = struct {
    turn: f32 = 0,
    tilt: f32 = 0,

    // Apply a manual offset to the animated view. Resuming the clock keeps
    // the current pose, and a reset leaves the time and palette untouched.
    pub fn rotate(a: *Axis, yaw: f32, pitch: f32) void {
        a.turn = @rem(a.turn + yaw, std.math.tau);
        a.tilt = @rem(a.tilt + pitch, std.math.tau);
    }

    pub fn key(a: *Axis, cp: u21) bool {
        const step = std.math.tau / 36.0;
        switch (cp) {
            'a', 'A' => a.rotate(-step, 0),
            'd', 'D' => a.rotate(step, 0),
            'w', 'W' => a.rotate(0, step),
            's', 'S' => a.rotate(0, -step),
            'r', 'R' => a.* = .{},
            else => return false,
        }
        return true;
    }

    fn project(a: Axis, x: f32, y: f32, z: f32) Point {
        const v = x * @sin(a.turn) + y * @cos(a.turn);
        return .{
            .x = x * @cos(a.turn) - y * @sin(a.turn),
            .y = v * @cos(a.tilt) - z * @sin(a.tilt),
            .z = v * @sin(a.tilt) + z * @cos(a.tilt),
        };
    }
};

fn f(i: anytype) f32 {
    return @floatFromInt(i);
}

const Sphere = struct { point: Point, color: u32 };
const Hit = struct {
    z: f32 = -std.math.inf(f32),
    color: u32 = 0,
    index: u16 = 0,
    rim_index: u16 = 0,
    rim_z: f32 = -std.math.inf(f32),

    fn visible(self: Hit) bool {
        if (self.color == 0) return false;
        // Only a different arc can obscure the tube. Adjacent samples
        // must never cut into their own silhouette on steep slopes.
        const gap = @max(self.index, self.rim_index) - @min(self.index, self.rim_index);
        return self.rim_z <= self.z or @min(gap, count - gap) < count / 10;
    }
};
const count = 480;

fn surface(c: ui.Canvas, axis: Axis, t: f32, palette: [3]u32) void {
    const width = c.w * 2;
    const height = c.h * 4;
    // Project a necklace of overlapping spheres. Fit the tube's full
    // silhouette, including its rim, before converting to Braille dots.
    var path: [count]Sphere = undefined;
    var left: f32 = 4;
    var right: f32 = -4;
    var top: f32 = 4;
    var bottom: f32 = -4;
    for (&path, 0..) |*s, i| {
        const u = f(i) * (std.math.tau / f(count));
        const p = axis.project(@sin(u) + 2 * @sin(2 * u), @cos(u) - 2 * @cos(2 * u), -@sin(3 * u));
        left = @min(left, p.x);
        right = @max(right, p.x);
        top = @min(top, p.y);
        bottom = @max(bottom, p.y);
        s.* = .{ .point = p, .color = ui.graphics.ramp(&palette, 0.5 + 0.5 * @sin(u + 0.42 * t + 0.3)) };
    }
    const tube = 0.34;
    const scale = @min(f(width - 6) / (right - left + 2 * tube), f(height - 4) / (bottom - top + 2 * tube));
    const radius = tube * scale;
    const outer = radius + @max(1.1, radius * 0.23);
    for (&path) |*s| {
        const p = &s.point;
        p.x = f(width - 1) * 0.5 + (p.x - (left + right) * 0.5) * scale;
        p.y = f(height - 1) * 0.5 + (p.y - (top + bottom) * 0.5) * scale;
        p.z *= scale;
    }

    var band: [132 * 2 * 4]Hit = undefined;
    for (0..c.h) |row| {
        @memset(band[0 .. width * 4], .{});
        const y0 = f(row * 4);
        for (&path, 0..) |*s, index| {
            const p = s.point;
            if (p.y + outer < y0 or p.y - outer > y0 + 3) continue;
            const start: usize = @intFromFloat(@max(0, @ceil(p.x - outer)));
            const end: usize = @intFromFloat(@min(f(width), @floor(p.x + outer) + 1));
            for (0..4) |dy| {
                const y = y0 + f(dy) - p.y;
                for (start..end) |col| {
                    const x = f(col) - p.x;
                    const rr = x * x + y * y;
                    if (rr > outer * outer) continue;
                    const hit = &band[dy * width + col];
                    // A narrow unlit margin separates the overpass from
                    // the underpass, even when color is disabled.
                    if (rr >= radius * radius) {
                        if (p.z > hit.rim_z) {
                            hit.rim_z = p.z;
                            hit.rim_index = @intCast(index);
                        }
                        continue;
                    }
                    const z = @sqrt(radius * radius - rr);
                    if (p.z + z <= hit.z) continue;
                    hit.z = p.z + z;
                    hit.index = @intCast(index);
                    const light = (-0.38 * x - 0.56 * y + 0.73 * z) / radius;
                    const lit = ui.mix(bg, s.color, 0.72 + 0.30 * light + 0.085 * p.z / scale);
                    hit.color = ui.mix(lit, 0xffffff, (light - 0.78) * 3.5);
                }
            }
        }
        const bits = [4][2]u8{ .{ 1, 8 }, .{ 2, 16 }, .{ 4, 32 }, .{ 64, 128 } };
        for (0..c.w) |col| {
            var mask: u8 = 0;
            var near: Hit = .{};
            for (bits, 0..) |line, dy| for (line, 0..) |bit, dx| {
                const hit = band[dy * width + col * 2 + dx];
                if (!hit.visible()) continue;
                mask |= bit;
                if (hit.z > near.z) near = hit;
            };
            if (mask != 0) c.put(col, row, 0x2800 + @as(u21, mask), chrome.ink(near.color, bg));
        }
    }
}

fn degrees(angle: f32) u32 {
    return @as(u32, @intFromFloat(@round(@mod(angle / std.math.tau, 1) * 360))) % 360;
}

fn axes(c: ui.Canvas, axis: Axis, palette: [3]u32) void {
    const p = ui.graphics.Pixels.braille(c);
    const cx: i32 = @intCast(c.w);
    const cy: i32 = @intCast(c.h * 2);
    const radius = f(@min(cx - 2, cy - 1));
    const vectors = [_]Point{ axis.project(1, 0, 0), axis.project(0, 1, 0), axis.project(0, 0, 1) };
    for (vectors, 0..) |v, i| {
        const dx: i32 = @intFromFloat(@round(v.x * radius));
        const dy: i32 = @intFromFloat(@round(v.y * radius));
        p.line(cx - dx, cy - dy, cx, cy, chrome.theme.edge);
        p.line(cx, cy, cx + dx, cy + dy, palette[i]);
    }
    for (vectors, 0..) |v, i| {
        const dx: i32 = @intFromFloat(@round(v.x * radius));
        const dy: i32 = @intFromFloat(@round(v.y * radius));
        // Two axes can share a projected tip when the viewer looks between
        // them. Reserve the nearest free cell for each label.
        const x: usize = @intCast(@divFloor(cx + dx, 2));
        const y: usize = @intCast(@divFloor(cy + dy, 4));
        for ([_]usize{ x, x + 1, x - 1 }) |col| {
            const cp = c.get(col, y).cp;
            if (cp >= 'X' and cp <= 'Z') continue;
            c.put(col, y, "XYZ"[i], chrome.bold(palette[i], bg));
            break;
        }
    }
}

pub fn draw(c: ui.Canvas, t: f32, palette: [3]u32, offset: Axis) void {
    if (c.w < 36 or c.h < 10 or c.w > 132 or c.h > 40) return;
    const axis = Axis{ .turn = 0.24 + t * 0.35 + offset.turn, .tilt = 0.23 + 0.21 * @sin(t * 0.47) + offset.tilt };
    if (c.w < 50 or c.h < 11) {
        _ = c.text(1, 0, "Trefoil knot", chrome.bold(chrome.theme.fg, bg));
        _ = c.print(c.w - 21, 0, "Turn {d: >3}°  Tilt {d: >3}°", .{ degrees(axis.turn), degrees(axis.tilt) }, chrome.ink(palette[0], bg));
        surface(c.view(.{ .y = 1, .w = c.w, .h = c.h - 1 }), axis, t, palette);
        return;
    }
    const side: usize = if (c.w >= 74) 23 else 17;
    const view = c.view(.{ .w = c.w - side, .h = c.h });
    surface(view, axis, t, palette);
    const info = c.view(.{ .x = view.w + 1, .w = side - 2, .h = c.h });
    const h = @min(10, c.h - 6);
    const y = (info.h - h - 6) / 2;
    _ = info.text(0, y, "Trefoil knot", chrome.bold(chrome.theme.fg, bg));
    _ = info.text(0, y + 1, "Torus (2, 3)", chrome.ink(chrome.theme.muted, bg));
    axes(info.view(.{ .y = y + 2, .w = info.w, .h = h }), axis, palette);
    for ([_][]const u8{ "Turn", "Tilt" }, [_]f32{ axis.turn, axis.tilt }, 0..) |label, angle, i| {
        _ = info.text(0, y + h + 3 + i, label, chrome.ink(chrome.theme.muted, bg));
        _ = info.print(8, y + h + 3 + i, "{d: >3}°", .{degrees(angle)}, chrome.ink(palette[i], bg));
    }
}

test "only nearer nonadjacent arcs cut a gap at a crossing" {
    var hit = Hit{ .color = 0xffffff, .z = 3, .rim_z = 4, .index = 1, .rim_index = 240 };
    try std.testing.expect(!hit.visible());
    hit.rim_index = count - 1;
    try std.testing.expect(hit.visible());
    hit.rim_index = 240;
    hit.rim_z = 2;
    try std.testing.expect(hit.visible());
}

test "orbit fits its silhouette and axis labels while scrubbing in both directions" {
    for ([_][2]usize{ .{ 50, 11 }, .{ 76, 18 }, .{ 132, 40 } }) |size| {
        var grid = try ui.Grid.init(std.testing.allocator, size[0], size[1]);
        defer grid.deinit();
        const c = grid.canvas();
        for ([_]f32{ -2.5, 0, 3, 10 }) |time| {
            c.clear(.{ .bg = bg });
            draw(c, time, .{ 0x68e0df, 0xb192ff, 0xff886f }, .{});
            var labels: usize = 0;
            var dots: usize = 0;
            for (grid.cells) |cell| switch (cell.cp) {
                'X', 'Y', 'Z' => labels += 1,
                0x2801...0x28ff => dots += @popCount(cell.cp & 255),
                else => {},
            };
            try std.testing.expectEqual(3, labels);
            try std.testing.expect(dots > 300);
            for (0..c.h) |y| try std.testing.expect(c.get(0, y).cp == ' ');
            for (0..c.w / 2) |x| {
                try std.testing.expect(c.get(x, 0).cp & 0x09 == 0);
                try std.testing.expect(c.get(x, c.h - 1).cp & 0xc0 == 0);
            }
        }
    }
}

test "all three axis labels survive edge-on projections" {
    var grid = try ui.Grid.init(std.testing.allocator, 15, 5);
    defer grid.deinit();
    const c = grid.canvas();
    for (0..24) |turn| for (0..24) |tilt| {
        c.clear(.{ .bg = bg });
        axes(c, .{ .turn = std.math.tau * f(turn) / 24, .tilt = std.math.tau * f(tilt) / 24 }, .{ 0x68e0df, 0xb192ff, 0xff886f });
        var labels: usize = 0;
        for (grid.cells) |cell| {
            if (cell.cp >= 'X' and cell.cp <= 'Z') labels += 1;
        }
        try std.testing.expectEqual(3, labels);
    };
}
