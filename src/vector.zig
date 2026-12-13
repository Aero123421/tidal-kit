//! Allocation-free vector paths on a raster canvas. Coordinates are pixels.
//! Each contour starts with moveTo. Curves flatten at construction time, so
//! paths can be built once, then drawn and hit-tested with different transforms.
const std = @import("std");
const raster = @import("raster.zig");

pub const max_vertices = 1024;
pub const coordinate_limit = 1048576;
const max_depth = 12;
const samples = 8;
const precision = 256;
const total = samples * precision;
const axis_limit = 8192;

pub const Error = error{ NoCurrentPoint, PathFull, CurveTooComplex, InvalidTolerance, InvalidPoint, InvalidTransform, InvalidWidth, InvalidCanvas };

pub const Point = struct {
    x: f32,
    y: f32,

    fn checked(x: f32, y: f32) Error!Point {
        if (!(@abs(x) <= coordinate_limit and @abs(y) <= coordinate_limit)) return error.InvalidPoint;
        return .{ .x = x, .y = y };
    }

    fn mid(a: Point, b: Point) Point {
        return .{ .x = (a.x + b.x) * 0.5, .y = (a.y + b.y) * 0.5 };
    }

    // Distance to the finite chord also handles loops and reversals.
    fn distance2(p: Point, a: Point, b: Point, comptime T: type) T {
        const dx = @as(T, b.x) - a.x;
        const dy = @as(T, b.y) - a.y;
        const length2 = dx * dx + dy * dy;
        const px = @as(T, p.x) - a.x;
        const py = @as(T, p.y) - a.y;
        const t = if (length2 == 0) 0 else std.math.clamp((px * dx + py * dy) / length2, 0, 1);
        const x = px - t * dx;
        const y = py - t * dy;
        return x * x + y * y;
    }
};

/// Operations are applied in written order. Angles are radians, positive
/// clockwise on a y-down display. The default transform is the identity.
pub const Transform = struct {
    a: f32 = 1,
    b: f32 = 0,
    c: f32 = 0,
    d: f32 = 1,
    tx: f32 = 0,
    ty: f32 = 0,

    pub fn apply(m: Transform, p: Point) Point {
        return .{ .x = p.x * m.a + p.y * m.c + m.tx, .y = p.x * m.b + p.y * m.d + m.ty };
    }

    pub fn then(m: Transform, next: Transform) Transform {
        const origin = next.apply(.{ .x = m.tx, .y = m.ty });
        return .{
            .a = next.a * m.a + next.c * m.b,
            .b = next.b * m.a + next.d * m.b,
            .c = next.a * m.c + next.c * m.d,
            .d = next.b * m.c + next.d * m.d,
            .tx = origin.x,
            .ty = origin.y,
        };
    }

    pub fn translated(m: Transform, x: f32, y: f32) Transform {
        return m.then(.{ .tx = x, .ty = y });
    }

    pub fn scaled(m: Transform, x: f32, y: f32) Transform {
        return m.then(.{ .a = x, .d = y });
    }

    pub fn rotated(m: Transform, angle: f32) Transform {
        const s = @sin(angle);
        const c = @cos(angle);
        return m.then(.{ .a = c, .b = s, .c = -s, .d = c });
    }

    fn check(m: Transform) Error!void {
        for ([_]f32{ m.a, m.b, m.c, m.d, m.tx, m.ty }) |v| {
            if (!std.math.isFinite(v)) return error.InvalidTransform;
        }
    }
};

/// Storage for one flattened vertex. Keep the buffer alive while using Path.
pub const Vertex = struct {
    p: Point,
    move: bool = false,
    closed: bool = false,
};

pub const Rule = enum { even_odd, non_zero };
pub const Fill = struct {
    color: u32 = 0xffffff,
    alpha: u8 = 255,
    rule: Rule = .even_odd,
    transform: Transform = .{},
};
pub const Stroke = struct {
    color: u32 = 0xffffff,
    alpha: u8 = 255,
    /// Width in device pixels. Round joins and caps.
    width: f32 = 1,
    transform: Transform = .{},

    fn checkWidth(self: Stroke) Error!void {
        if (!(self.width > 0 and self.width <= axis_limit * 2)) return error.InvalidWidth;
    }
};

pub const Path = struct {
    storage: []Vertex,
    len: usize = 0,
    /// Flatness threshold in path units. Lower this for large zoom factors.
    tolerance: f32 = 0.20,

    /// Capacity is bounded by the supplied slice and max_vertices.
    pub fn init(storage: []Vertex) Path {
        return .{ .storage = storage[0..@min(storage.len, max_vertices)] };
    }

    pub fn reset(self: *Path) void {
        self.len = 0;
    }

    fn add(self: *Path, vertex: Vertex) Error!void {
        if (self.len == self.storage.len or self.len == max_vertices) return error.PathFull;
        self.storage[self.len] = vertex;
        self.len += 1;
    }

    pub fn moveTo(self: *Path, x: f32, y: f32) Error!void {
        try self.add(.{ .p = try Point.checked(x, y), .move = true });
    }

    fn current(self: *const Path) Error!Point {
        if (self.len == 0 or self.storage[self.len - 1].closed) return error.NoCurrentPoint;
        return self.storage[self.len - 1].p;
    }

    pub fn lineTo(self: *Path, x: f32, y: f32) Error!void {
        _ = try self.current();
        try self.add(.{ .p = try Point.checked(x, y) });
    }

    fn threshold(self: *const Path) Error!f32 {
        if (!(self.tolerance >= 0.001 and self.tolerance <= 4096)) return error.InvalidTolerance;
        return self.tolerance * self.tolerance;
    }

    pub fn quadraticTo(self: *Path, cx: f32, cy: f32, x: f32, y: f32) Error!void {
        const before = self.len;
        errdefer self.len = before;
        try self.quad(try self.current(), try Point.checked(cx, cy), try Point.checked(x, y), try self.threshold(), 0);
    }

    fn quad(self: *Path, a: Point, c: Point, b: Point, tol2: f32, depth: u8) Error!void {
        if (c.distance2(a, b, f32) <= tol2) return self.add(.{ .p = b });
        if (depth == max_depth) return error.CurveTooComplex;
        const l = a.mid(c);
        const r = c.mid(b);
        const center = l.mid(r);
        try self.quad(a, l, center, tol2, depth + 1);
        try self.quad(center, r, b, tol2, depth + 1);
    }

    pub fn cubicTo(self: *Path, cx: f32, cy: f32, dx: f32, dy: f32, x: f32, y: f32) Error!void {
        const before = self.len;
        errdefer self.len = before;
        try self.cubic(try self.current(), try Point.checked(cx, cy), try Point.checked(dx, dy), try Point.checked(x, y), try self.threshold(), 0);
    }

    fn cubic(self: *Path, a: Point, c: Point, d: Point, b: Point, tol2: f32, depth: u8) Error!void {
        if (c.distance2(a, b, f32) <= tol2 and d.distance2(a, b, f32) <= tol2) return self.add(.{ .p = b });
        if (depth == max_depth) return error.CurveTooComplex;
        const l = a.mid(c);
        const m = c.mid(d);
        const r = d.mid(b);
        const lm = l.mid(m);
        const mr = m.mid(r);
        const center = lm.mid(mr);
        try self.cubic(a, l, lm, center, tol2, depth + 1);
        try self.cubic(center, mr, r, b, tol2, depth + 1);
    }

    /// Join the last vertex back to the first. Begin the next contour with moveTo.
    pub fn close(self: *Path) Error!void {
        _ = try self.current();
        self.storage[self.len - 1].closed = true;
    }

    /// Filling implicitly closes each contour. Multiple contours may form holes.
    pub fn fill(self: *const Path, c: raster.Canvas, paint: Fill) Error!void {
        try self.paintPath(c, paint, 0);
    }

    /// Stroke width stays constant under scaling. Intersecting strokes in a
    /// single call are combined before blending to avoid darker joins.
    pub fn stroke(self: *const Path, c: raster.Canvas, paint: Stroke) Error!void {
        try paint.checkWidth();
        try self.paintPath(c, paint, paint.width * 0.5);
    }

    /// Test a point in device space using the same winding rule as fill.
    /// This is a geometric test and does not apply the canvas clip or alpha.
    pub fn contains(self: *const Path, x: f32, y: f32, paint: Fill) Error!bool {
        _ = try Point.checked(x, y);
        var hit = FillHit{ .x = x, .y = y };
        try self.edges(paint.transform, true, &hit);
        return inside(hit.winding, paint.rule);
    }

    /// Test the round stroke in device pixels, including its boundary.
    /// As with contains, the canvas clip, alpha and antialiasing are ignored.
    /// Only explicitly closed contours have a final segment to their start.
    pub fn containsStroke(self: *const Path, x: f32, y: f32, paint: Stroke) Error!bool {
        try paint.checkWidth();
        const radius = @as(f64, paint.width) * 0.5;
        var hit = StrokeHit{ .point = try Point.checked(x, y), .radius2 = radius * radius };
        try self.edges(paint.transform, false, &hit);
        return hit.found;
    }

    // Stream transformed segments to the painter or hit test. Always check
    // every vertex, including isolated moves and those after a positive hit.
    fn edges(self: *const Path, matrix: Transform, filling: bool, out: anytype) Error!void {
        try matrix.check();
        if (self.len > max_vertices or self.len > self.storage.len) return error.PathFull;
        const v = self.storage[0..self.len];
        var first: Point = undefined;
        var prev: Point = undefined;
        for (v, 0..) |item, i| {
            const p = matrix.apply(item.p);
            _ = try Point.checked(p.x, p.y);
            if (item.move or i == 0) {
                first = p;
            } else {
                out.add(prev, p);
                const last = i + 1 == v.len or v[i + 1].move;
                if (last and (filling or item.closed)) out.add(p, first);
            }
            prev = p;
        }
    }

    fn paintPath(self: *const Path, c: raster.Canvas, paint: anytype, radius: f32) Error!void {
        const filling = @TypeOf(paint) == Fill;
        const clip = c.bounds;
        if (clip.x1 > axis_limit or clip.y1 > axis_limit) return error.InvalidCanvas;
        // Keep the scratch array out of the initializer to avoid copying
        // all 1,024 slots when drawing a small icon.
        var storage: [max_vertices]Edge = undefined;
        var list = Edges{ .items = &storage, .radius = radius };
        try self.edges(paint.transform, filling, &list);
        if (list.len == 0 or clip.empty() or paint.alpha == 0) return;
        const x0 = @max(clip.x0, index(@floor(list.min.x - radius)));
        const x1 = @min(clip.x1, index(@ceil(list.max.x + radius)));
        const y0 = @max(clip.y0, index(@floor(list.min.y - radius)));
        const y1 = @min(clip.y1, index(@ceil(list.max.y + radius)));
        if (x0 >= x1 or y0 >= y1) return;
        var delta: [axis_limit + 2]i16 = undefined;
        var scan: [max_vertices]Span = undefined;
        for (y0..y1) |row| {
            @memset(delta[x0 .. x1 + 2], 0);
            for (0..samples) |step| {
                const y = toFloat(row) + (toFloat(step) + 0.5) / samples;
                var n: usize = 0;
                for (list.items[0..list.len]) |edge| {
                    if (filling) {
                        if (y < edge.a.y or y >= edge.b.y) continue;
                        scan[n] = .{ .x = edge.crossing(y), .value = @floatFromInt(edge.dir) };
                    } else {
                        if (y < edge.a.y - radius or y >= edge.b.y + radius) continue;
                        scan[n] = edge.capsule(y, radius);
                    }
                    n += 1;
                }
                if (n < @as(usize, if (filling) 2 else 1)) continue;
                if (n > 1) std.mem.sortUnstable(Span, scan[0..n], {}, Span.before);
                const hits = scan[0..n];
                if (filling) {
                    var winding: i32 = 0;
                    var start: f32 = 0;
                    for (hits) |hit| {
                        const was_inside = inside(winding, paint.rule);
                        winding += @intFromFloat(hit.value);
                        if (inside(winding, paint.rule)) {
                            if (!was_inside) start = hit.x;
                        } else if (was_inside) spanCoverage(&delta, start, hit.x, x0, x1);
                    }
                } else {
                    var span = hits[0];
                    for (hits[1..]) |hit| {
                        if (hit.x <= span.value) {
                            span.value = @max(span.value, hit.value);
                        } else {
                            spanCoverage(&delta, span.x, span.value, x0, x1);
                            span = hit;
                        }
                    }
                    spanCoverage(&delta, span.x, span.value, x0, x1);
                }
            }
            var coverage: i32 = 0;
            for (x0..x1) |x| {
                coverage += delta[x];
                if (coverage <= 0) continue;
                const alpha: u8 = @intCast(@divTrunc(@min(coverage, total) * paint.alpha + total / 2, total));
                if (alpha != 0) c.pixel(@intCast(x), @intCast(row), paint.color, alpha);
            }
        }
    }
};

fn inside(winding: i32, rule: Rule) bool {
    return switch (rule) {
        .even_odd => winding & 1 != 0,
        .non_zero => winding != 0,
    };
}

fn toFloat(x: usize) f32 {
    return @floatFromInt(x);
}

fn index(x: f32) usize {
    return @intFromFloat(@max(0, x));
}

const Span = struct {
    x: f32,
    /// Right end of a round stroke span, or signed winding for a fill crossing.
    value: f32,
    fn before(_: void, a: Span, b: Span) bool {
        return a.x < b.x;
    }
};

// Each subscanline covers disjoint intervals. Store the change in coverage
// at each endpoint, then integrate once per row. This avoids a temporary
// supersampled surface and blends translucent self-intersections only once.
fn endpoint(delta: []i16, x: f32, sign: i16) void {
    const fixed: usize = @intFromFloat(@round(x * precision));
    const i = fixed / precision;
    const frac: i16 = @intCast(fixed % precision);
    delta[i] += sign * (precision - frac);
    delta[i + 1] += sign * frac;
}

fn spanCoverage(delta: []i16, left: f32, right: f32, x0: usize, x1: usize) void {
    const a = @max(left, toFloat(x0));
    const b = @min(right, toFloat(x1));
    if (a >= b) return;
    endpoint(delta, a, 1);
    endpoint(delta, b, -1);
}

const Edge = struct {
    a: Point,
    b: Point,
    dir: i32,
    offset: Point = .{ .x = 0, .y = 0 },

    fn ordered(a: Point, b: Point) Edge {
        return if (b.y < a.y)
            .{ .a = b, .b = a, .dir = -1 }
        else
            .{ .a = a, .b = b, .dir = 1 };
    }

    fn crossing(e: Edge, y: f32) f32 {
        const t = (y - e.a.y) / (e.b.y - e.a.y);
        return e.a.x + (e.b.x - e.a.x) * t;
    }

    fn halfChord(d: f32, radius: f32) f32 {
        return @sqrt(@max(0, radius * radius - d * d));
    }

    // Intersect the horizontal scanline with the union of the line's swept
    // rectangle and the two circular caps. Select the appropriate tangent
    // or cap for each side. Horizontal and zero-length segments are capsules too.
    fn capsule(e: Edge, y: f32, radius: f32) Span {
        const dy = e.b.y - e.a.y;
        const dx = e.b.x - e.a.x;
        const y0 = y - e.a.y;
        if (dy == 0) {
            const extent = halfChord(y0, radius);
            return .{ .x = @min(e.a.x, e.b.x) - extent, .value = @max(e.a.x, e.b.x) + extent };
        }
        const left = y0 - e.offset.y;
        const right = y0 + e.offset.y;
        const lo = if (left <= 0)
            e.a.x - halfChord(y0, radius)
        else if (left >= dy)
            e.b.x - halfChord(y - e.b.y, radius)
        else
            e.a.x + dx * (left / dy) - e.offset.x;
        const hi = if (right <= 0)
            e.a.x + halfChord(y0, radius)
        else if (right >= dy)
            e.b.x + halfChord(y - e.b.y, radius)
        else
            e.a.x + dx * (right / dy) + e.offset.x;
        return .{ .x = lo, .value = hi };
    }
};

const FillHit = struct {
    x: f32,
    y: f32,
    winding: i32 = 0,

    fn add(self: *FillHit, a: Point, b: Point) void {
        const e = Edge.ordered(a, b);
        if (self.y >= e.a.y and self.y < e.b.y and self.x >= e.crossing(self.y)) self.winding += e.dir;
    }
};

const StrokeHit = struct {
    point: Point,
    radius2: f64,
    found: bool = false,

    fn add(self: *StrokeHit, a: Point, b: Point) void {
        // The union of finite segments swept by a disk includes the round
        // joins, caps and any explicit zero-length lines. Keep subpixel
        // precision even when the segment starts far outside the canvas.
        if (!self.found) self.found = self.point.distance2(a, b, f64) <= self.radius2;
    }
};

const Edges = struct {
    items: []Edge,
    radius: f32,
    len: usize = 0,
    min: Point = .{ .x = coordinate_limit, .y = coordinate_limit },
    max: Point = .{ .x = -coordinate_limit, .y = -coordinate_limit },

    fn add(self: *Edges, a: Point, b: Point) void {
        var e = Edge.ordered(a, b);
        self.min = .{ .x = @min(self.min.x, a.x, b.x), .y = @min(self.min.y, e.a.y) };
        self.max = .{ .x = @max(self.max.x, a.x, b.x), .y = @max(self.max.y, e.b.y) };
        if (self.radius > 0 and e.b.y > e.a.y) {
            const dx = e.b.x - e.a.x;
            const dy = e.b.y - e.a.y;
            const len = @sqrt(dx * dx + dy * dy);
            if (len > 0) e.offset = .{ .x = self.radius * (dy / len), .y = self.radius * (dx / len) };
        }
        self.items[self.len] = e;
        self.len += 1;
    }
};

fn box(p: *Path, x: f32, y: f32, w: f32, h: f32) Error!void {
    try p.moveTo(x, y);
    try p.lineTo(x + w, y);
    try p.lineTo(x + w, y + h);
    try p.lineTo(x, y + h);
    try p.close();
}

test "nested contours, clipping, hit testing, fractional coverage and nonzero winding" {
    const t = std.testing;
    var bytes: [30 * 30 * 3]u8 = @splat(0);
    const s = try raster.Surface.init(30, 30, &bytes);
    var vertices: [8]Vertex = undefined;
    var p = Path.init(&vertices);
    try box(&p, 1.5, 1.25, 20, 20);
    try box(&p, 7, 7, 8, 8);
    try p.fill(s.canvas(), .{});
    try t.expectEqual(0xffffff, s.image().pixel(2, 2));
    try t.expectEqual(0, s.image().pixel(8, 8));
    try t.expectEqual(0, s.image().pixel(22, 2));
    const left = s.image().pixel(1, 2) & 255;
    const top = s.image().pixel(2, 1) & 255;
    try t.expect(left >= 126 and left <= 129 and top >= 189 and top <= 193);
    try t.expect(try p.contains(6, 8, .{}));
    try t.expect(!try p.contains(8, 8, .{}));
    try t.expect(try p.contains(8, 8, .{ .rule = .non_zero }));
    try p.fill(s.canvas().clip(.{ .x = 8, .y = 8, .w = 2, .h = 1 }), .{ .rule = .non_zero, .color = 0x123456 });
    try t.expectEqual(0x123456, s.image().pixel(8, 8));
    try t.expectEqual(0, s.image().pixel(7, 8));
    try t.expectEqual(0, s.image().pixel(8, 9));
}

test "caps, joins and crossing lines blend only once" {
    const t = std.testing;
    var bytes: [32 * 32 * 3]u8 = @splat(0);
    const s = try raster.Surface.init(32, 32, &bytes);
    var vertices: [12]Vertex = undefined;
    var p = Path.init(&vertices);
    try p.moveTo(8, 12);
    try p.lineTo(24, 12);
    try p.lineTo(24, 24);
    try p.moveTo(4, 1);
    try p.lineTo(28, 25);
    try p.moveTo(2, 27);
    try p.lineTo(13, 3);
    try p.moveTo(10, 28);
    try p.lineTo(10, 28);
    try p.stroke(s.canvas(), .{ .width = 6, .alpha = 128 });
    const body = s.image().pixel(20, 12);
    try t.expect((body & 255) >= 126 and (body & 255) <= 129);
    try t.expectEqual(body, s.image().pixel(23, 12));
    try t.expectEqual(body, s.image().pixel(15, 12));
    try t.expectEqual(body, s.image().pixel(10, 28));
    try t.expectEqual(0, s.image().pixel(1, 10));
    const corner = s.image().pixel(26, 9) & 255;
    try t.expect(corner > 0 and corner < 16);
    try t.expectEqual(0, s.image().pixel(27, 9));
    for (bytes) |byte| try t.expect(byte <= 129);
}

test "construction failures roll back curve vertices" {
    const t = std.testing;
    var vertices: [5]Vertex = undefined;
    var p = Path.init(&vertices);
    try t.expectError(error.NoCurrentPoint, p.lineTo(5, 5));
    try t.expectError(error.InvalidPoint, p.moveTo(std.math.nan(f32), 1));
    try p.moveTo(0, 0);
    try t.expectError(error.PathFull, p.quadraticTo(10, 80, 20, 0));
    try t.expectEqual(1, p.len);
    try t.expectError(error.PathFull, p.cubicTo(100, 40, -10, -30, 0, 0));
    try t.expectEqual(1, p.len);
    p.tolerance = 0;
    try t.expectError(error.InvalidTolerance, p.quadraticTo(0, 0, 20, 0));
    try p.lineTo(1, 1);
    try p.close();
    try t.expectError(error.NoCurrentPoint, p.lineTo(0, 0));
    p.reset();
    try t.expectEqual(0, p.len);
}

test "reusable droplet icon from VECTOR.md" {
    const v = @This();
    var bytes: [96 * 96 * 3]u8 = undefined;
    const surface = try raster.Surface.init(96, 96, &bytes);
    const c = surface.canvas();
    c.clear(0x101524);
    var storage: [128]v.Vertex = undefined;
    var path = v.Path.init(&storage);
    try path.moveTo(0, -30);
    try path.cubicTo(7, -17, 22, -5, 22, 7);
    try path.cubicTo(22, 34, -22, 34, -22, 7);
    try path.cubicTo(-22, -5, -7, -17, 0, -30);
    try path.close();

    try path.moveTo(-8, 6);
    try path.quadraticTo(0, -9, 8, 6);
    try path.quadraticTo(0, 21, -8, 6);
    try path.close();

    const transform = (v.Transform{}).scaled(1.2, 1.2).rotated(0.2).translated(48, 48);
    const fill_style = v.Fill{ .transform = transform, .color = 0x53d7c4 };
    try path.fill(c, fill_style);
    try path.stroke(c, .{ .transform = transform, .width = 1.5, .color = 0xe3fff9 });
    const hit = try path.contains(48, 33, fill_style);
    try std.testing.expect(hit);
    try std.testing.expectEqual(0x53d7c4, surface.image().pixel(48, 33));
    try std.testing.expectEqual(0x101524, surface.image().pixel(46, 55));
    try std.testing.expect(!try path.contains(46, 55, fill_style));
}

test "capsule coverage matches geometric distance over several orientations" {
    var bytes: [12 * 12 * 3]u8 = undefined;
    const s = try raster.Surface.init(12, 12, &bytes);
    var v: [2]Vertex = undefined;
    var p = Path.init(&v);
    const a = Point{ .x = 5.2, .y = 4.7 };
    const radius: f32 = 1.7;
    for ([_]Point{
        .{ .x = 0, .y = 2.1 },  .{ .x = 11, .y = 7.2 },
        .{ .x = 0, .y = 10.1 }, .{ .x = 10, .y = 0 },
        .{ .x = 5.2, .y = 13 }, .{ .x = 15, .y = 4.7 },
        a,                      .{ .x = 0.3, .y = 4.701 },
    }) |b| {
        s.canvas().clear(0);
        p.reset();
        try p.moveTo(a.x, a.y);
        try p.lineTo(b.x, b.y);
        try p.stroke(s.canvas(), .{ .width = radius * 2 });
        for (0..12) |y| for (0..12) |x| {
            var n: i32 = 0;
            for (0..samples) |sy| for (0..64) |sx| {
                const sample = Point{
                    .x = toFloat(x) + (toFloat(sx) + 0.5) / 64,
                    .y = toFloat(y) + (toFloat(sy) + 0.5) / samples,
                };
                if (sample.distance2(a, b, f32) <= radius * radius) n += 1;
            };
            const expected = @divTrunc(n * 255 + samples * 32, samples * 64);
            const actual: i32 = @intCast(s.image().pixel(x, y) & 255);
            try std.testing.expect(@abs(expected - actual) <= 5);
        };
    }
}

test "bounds, degenerate contours, invalid styles and transform order" {
    const t = std.testing;
    var bytes: [8192 * 3]u8 = @splat(0);
    const s = try raster.Surface.init(8192, 1, &bytes);
    var v: [max_vertices + 2]Vertex = undefined;
    var p = Path.init(&v);
    try box(&p, 8190.5, -1, 30, 3);
    try p.fill(s.canvas(), .{});
    try t.expectEqual(0xffffff, s.image().pixel(8191, 0));
    const copy = bytes;
    try t.expectError(error.InvalidWidth, p.stroke(s.canvas(), .{ .width = std.math.nan(f32) }));
    try t.expectError(error.InvalidTransform, p.fill(s.canvas(), .{ .transform = .{ .a = std.math.inf(f32) } }));
    try t.expectError(error.InvalidPoint, p.fill(s.canvas(), .{ .transform = .{ .tx = 1048576 } }));
    try t.expectEqualSlices(u8, &copy, &bytes);
    const m = (Transform{}).scaled(4, 2).rotated(std.math.pi * 0.5).translated(3, 5);
    const out = m.apply(.{ .x = 1, .y = 2 });
    try t.expectApproxEqAbs(-1, out.x, 0.0001);
    try t.expectApproxEqAbs(9, out.y, 0.0001);
    p.reset();
    for (0..max_vertices / 2) |_| {
        try p.moveTo(0, 0);
        try p.lineTo(1, 1);
        try p.close();
    }
    try t.expectError(error.PathFull, p.moveTo(1, 1));
    try p.fill(s.canvas(), .{});
    try t.expectEqualSlices(u8, &copy, &bytes);
    try p.stroke(s.canvas(), .{ .alpha = 96, .width = 2 });
    try t.expectEqual(96, s.image().pixel(0, 0) & 255);
}

test "stroke hits follow the painted contour, round caps and joins, and explicit close" {
    const t = std.testing;
    var vertices: [8]Vertex = undefined;
    var path = Path.init(&vertices);
    const style = Stroke{ .width = 4, .alpha = 0 };
    try t.expect(!try path.containsStroke(0, 0, style));
    try path.moveTo(0, 0);
    try path.lineTo(16, 0);
    try path.lineTo(16, 16);
    try t.expect(try path.containsStroke(-2, 0, style));
    try t.expect(!try path.containsStroke(-2, 0.1, style));
    try t.expect(try path.containsStroke(17, -1, style));
    try t.expect(!try path.containsStroke(17.5, -1.5, style));
    try t.expect(try path.contains(8, 7, .{}));
    try t.expect(!try path.containsStroke(8, 7, style));
    try path.close();
    try t.expect(try path.containsStroke(8, 7, style));

    try path.moveTo(40, 16);
    try t.expect(!try path.containsStroke(40, 16, style));
    try path.lineTo(40, 16);
    try t.expect(try path.containsStroke(40, 18, style));
    try t.expect(!try path.containsStroke(40, 18.1, style));
    try t.expect(!try path.containsStroke(28, 16, style));
}

test "scaled and reflected curves keep device stroke width and match solid pixels" {
    const t = std.testing;
    var bytes: [48 * 32 * 3]u8 = @splat(0);
    const s = try raster.Surface.init(48, 32, &bytes);
    var vertices: [64]Vertex = undefined;
    var path = Path.init(&vertices);
    path.tolerance = 0.01;
    try path.moveTo(0, 0);
    try path.quadraticTo(4, -6, 8, 0);
    try path.lineTo(8, 6);
    const style = Stroke{ .transform = (Transform{}).scaled(-5, 2).translated(44, 12), .width = 4 };
    try path.stroke(s.canvas(), style);
    try t.expect(try path.containsStroke(6, 22, style));
    try t.expect(!try path.containsStroke(6.1, 22, style));
    try t.expect(try path.containsStroke(4, 26, style));
    for (0..32) |y| for (0..48) |x| {
        const rgb = s.image().pixel(x, y);
        if (rgb != 0 and rgb != 0xffffff) continue;
        try t.expectEqual(rgb != 0, try path.containsStroke(toFloat(x) + 0.5, toFloat(y) + 0.5, style));
    };
}

test "stroke hit precision with long data lines and collapsed transforms" {
    const t = std.testing;
    var vertices: [2]Vertex = undefined;
    var path = Path.init(&vertices);
    try path.moveTo(-coordinate_limit, 0);
    try path.lineTo(0, 0);
    // Projecting from the far endpoint in f32 would round this to a hit.
    try t.expect(!try path.containsStroke(0.02, 0, .{ .width = 0.02 }));
    try t.expect(try path.containsStroke(0.005, 0, .{ .width = 0.02 }));
    const disk = Stroke{ .width = 2, .transform = .{ .a = 0, .tx = 3 } };
    try t.expect(try path.containsStroke(3, 1, disk));
    try t.expect(!try path.containsStroke(4, 1, disk));
}

test "transparent, clipped and hit-only operations validate all transformed vertices" {
    const t = std.testing;
    var bytes: [4 * 4 * 3]u8 = @splat(7);
    const before = bytes;
    const surface = try raster.Surface.init(4, 4, &bytes);
    const c = surface.canvas();
    const empty = c.clip(.{ .x = 5, .y = 0, .w = 1, .h = 1 });
    var vertices: [6]Vertex = undefined;
    var path = Path.init(&vertices);
    const bad = Transform{ .b = std.math.nan(f32) };
    try t.expectError(error.InvalidTransform, path.fill(c, .{ .transform = bad }));
    try t.expectError(error.InvalidTransform, path.containsStroke(0, 0, .{ .transform = bad }));
    try t.expectError(error.InvalidPoint, path.containsStroke(0, std.math.inf(f32), .{}));
    for ([_]f32{ 0, -1, 16385, std.math.nan(f32) }) |w|
        try t.expectError(error.InvalidWidth, path.containsStroke(0, 0, .{ .width = w }));
    try box(&path, 0, 0, 3, 3);
    try path.fill(c, .{ .alpha = 0 });
    try path.stroke(empty, .{});
    try t.expectError(error.InvalidTransform, path.fill(empty, .{ .transform = bad }));
    try t.expectError(error.InvalidTransform, path.stroke(c, .{ .alpha = 0, .transform = bad }));
    try path.moveTo(coordinate_limit, 0);
    const shifted = Transform{ .tx = 1 };
    try t.expectError(error.InvalidPoint, path.containsStroke(1, 0, .{ .transform = shifted }));
    try t.expectError(error.InvalidPoint, path.contains(2, 2, .{ .transform = shifted }));
    try t.expectError(error.InvalidPoint, path.stroke(empty, .{ .transform = shifted }));
    try t.expectError(error.InvalidPoint, path.fill(c, .{ .alpha = 0, .transform = shifted }));
    try t.expectEqualSlices(u8, &before, &bytes);
}
