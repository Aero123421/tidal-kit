//! Allocation-free vector paths on a raster canvas. Coordinates are pixels.
//! Each contour starts with moveTo or arc. Curves flatten at construction time, so
//! paths can be built once, then drawn and hit-tested with different transforms.
const std = @import("std");
const raster = @import("raster.zig");
const Gradient = @import("gradient.zig");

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
        return p.project(a, b, T).distance2;
    }

    fn project(p: Point, a: Point, b: Point, comptime T: type) struct { start: T, end: T, distance2: T } {
        const dx = @as(T, b.x) - a.x;
        const dy = @as(T, b.y) - a.y;
        const length2 = dx * dx + dy * dy;
        var px = @as(T, p.x) - a.x;
        var py = @as(T, p.y) - a.y;
        var dot = px * dx + py * dy;
        // For device queries project from the nearer endpoint. A tiny offset
        // from b can vanish in p-a or 1-t. Keep f32 curve flattening unchanged.
        const reverse = T == f64 and dot > length2 * 0.5;
        if (reverse) {
            px = @as(T, b.x) - p.x;
            py = @as(T, b.y) - p.y;
            dot = px * dx + py * dy;
        }
        const t = if (length2 == 0) 0 else std.math.clamp(dot / length2, 0, 1);
        const x = px - t * dx;
        const y = py - t * dy;
        return .{
            .start = if (reverse) t else 1 - t,
            .end = if (reverse) 1 - t else t,
            .distance2 = x * x + y * y,
        };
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

    /// Transform a displacement without translating it. Intermediate products
    /// may exceed f32 even when the result fits, so narrow only the final sum.
    pub fn applyVector(m: Transform, delta: Point) Point {
        return .{
            .x = @floatCast(@as(f64, m.a) * delta.x + @as(f64, m.c) * delta.y),
            .y = @floatCast(@as(f64, m.b) * delta.x + @as(f64, m.d) * delta.y),
        };
    }

    fn determinant(m: Transform) f64 {
        return @as(f64, m.a) * m.d - @as(f64, m.b) * m.c;
    }

    /// Reverse a point or displacement mapping. Reject singular and non-finite
    /// matrices, including inverses that overflow or lose rank rounded to f32.
    /// A nearly singular matrix can still amplify input and rounding errors.
    pub fn inverse(m: Transform) Error!Transform {
        try m.check();
        // A product of two finite f32 values fits exactly in f64. No absolute
        // determinant threshold: even very small uniform scales can be stable.
        const det = m.determinant();
        if (det == 0) return error.InvalidTransform;
        const result = Transform{
            .a = @floatCast(m.d / det),
            .b = @floatCast(-m.b / det),
            .c = @floatCast(-m.c / det),
            .d = @floatCast(m.a / det),
            .tx = @floatCast((@as(f64, m.c) * m.ty - @as(f64, m.d) * m.tx) / det),
            .ty = @floatCast((@as(f64, m.b) * m.tx - @as(f64, m.a) * m.ty) / det),
        };
        try result.check();
        if (result.determinant() == 0) return error.InvalidTransform;
        return result;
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
    /// When present, sample the paint in device space instead of color.
    gradient: ?*const Gradient = null,
    alpha: u8 = 255,
    rule: Rule = .even_odd,
    transform: Transform = .{},
};
pub const Stroke = struct {
    color: u32 = 0xffffff,
    /// When present, sample the paint in device space instead of color.
    gradient: ?*const Gradient = null,
    alpha: u8 = 255,
    /// Width in device pixels. Round joins and caps.
    width: f32 = 1,
    transform: Transform = .{},

    fn checkWidth(self: Stroke) Error!void {
        if (!(self.width > 0 and self.width <= axis_limit * 2)) return error.InvalidWidth;
    }
};

/// Inclusive device-space extents. A point or line may have zero span.
pub const Bounds = struct {
    min_x: f64,
    min_y: f64,
    max_x: f64,
    max_y: f64,

    pub fn contains(self: Bounds, x: f64, y: f64) bool {
        return self.min_x <= x and x <= self.max_x and self.min_y <= y and y <= self.max_y;
    }
};

/// A location on the transformed, flattened centerline.
pub const Nearest = struct {
    point: Point,
    /// Device pixels, computed before rounding the returned point to f32.
    distance: f64,
    /// Zero-based across contours, counting explicit closing segments.
    segment: usize,
    /// Fraction along this segment, zero for a collapsed segment.
    t: f64,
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

    /// Append an axis-aligned elliptical arc. Radians start at the right,
    /// clockwise for a positive sweep. Start a contour when needed or
    /// connect with a straight segment. Use equal radii for a circle.
    pub fn arc(self: *Path, cx: f32, cy: f32, rx: f32, ry: f32, start: f32, sweep: f32) Error!void {
        const center = try Point.checked(cx, cy);
        const radii = try Point.checked(rx, ry);
        if (rx <= 0 or ry <= 0 or !(@abs(start) <= coordinate_limit) or !(@abs(sweep) <= @as(f32, std.math.tau)))
            return error.InvalidPoint;
        _ = try self.threshold();
        const before = self.len;
        errdefer self.len = before;
        const ellipse = Ellipse{ .center = center, .radii = radii };
        var q = @mod(Ellipse.quarters(start), 4.0);
        const span = Ellipse.quarters(sweep);
        const last = q + span;
        const first = try ellipse.point(q);
        if (self.current()) |here| {
            if (here.x != first.x or here.y != first.y) try self.add(.{ .p = first });
        } else |_| try self.add(.{ .p = first, .move = true });

        // For an angle h, linear interpolation differs from the arc by
        // at most max(rx, ry) * h² / 8. Also split at the four extrema so
        // even a coarse full turn has the exact axis-aligned bounds.
        const density = Ellipse.quarter * @sqrt(@as(f64, @max(rx, ry)) / (8 * @as(f64, self.tolerance)));
        while (q != last) {
            const end = if (span > 0) @min(last, @floor(q) + 1) else @max(last, @ceil(q) - 1);
            const n: usize = @intFromFloat(@max(1, @ceil(@abs(end - q) * density)));
            if (n > @min(self.storage.len, max_vertices) - self.len) return error.PathFull;
            const step = (end - q) / @as(f64, @floatFromInt(n));
            for (1..n) |i| {
                try self.add(.{ .p = try ellipse.point(q + step * @as(f64, @floatFromInt(i))) });
            }
            const repeat = end == last and @abs(span) == 4;
            try self.add(.{ .p = if (repeat) first else try ellipse.point(end) });
            q = end;
        }
    }

    /// Join the last vertex back to the first. Begin the next contour with moveTo or arc.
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

    /// Device bounds of flattened segments, independent of clip and alpha.
    /// Isolated moves contribute nothing. No segments returns null.
    pub fn bounds(self: *const Path, matrix: Transform) Error!?Bounds {
        var extents = Extents{};
        try self.edges(matrix, false, &extents);
        if (extents.min.x > extents.max.x) return null;
        return .{
            .min_x = extents.min.x,
            .min_y = extents.min.y,
            .max_x = extents.max.x,
            .max_y = extents.max.y,
        };
    }

    /// Expand the transformed bounds by the round stroke's device radius.
    pub fn strokeBounds(self: *const Path, paint: Stroke) Error!?Bounds {
        try paint.checkWidth();
        const b = try self.bounds(paint.transform) orelse return null;
        const radius = @as(f64, paint.width) * 0.5;
        return .{
            .min_x = b.min_x - radius,
            .min_y = b.min_y - radius,
            .max_x = b.max_x + radius,
            .max_y = b.max_y + radius,
        };
    }

    /// Closest point to (x, y) in device space, ignoring stroke width, clip
    /// and alpha. Follows the same explicit edges as containsStroke. The first
    /// segment wins ties. No segments returns null.
    pub fn nearest(self: *const Path, x: f32, y: f32, matrix: Transform) Error!?Nearest {
        var search = NearestHit{ .query = try Point.checked(x, y) };
        try self.edges(matrix, false, &search);
        if (search.count == 0) return null;
        return .{
            .point = search.point,
            .distance = @sqrt(search.best2),
            .segment = search.segment,
            .t = search.t,
        };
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
        const x0 = @max(clip.x0, index(@floor(list.extents.min.x - radius)));
        const x1 = @min(clip.x1, index(@ceil(list.extents.max.x + radius)));
        const y0 = @max(clip.y0, index(@floor(list.extents.min.y - radius)));
        const y1 = @min(clip.y1, index(@ceil(list.extents.max.y + radius)));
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
                const sample = if (paint.gradient) |g| g.sample(toFloat(x) + 0.5, toFloat(row) + 0.5) else null;
                const opacity = if (sample) |s| s.opacity(paint.alpha) else paint.alpha;
                const alpha: u8 = @intCast(@divTrunc(@min(coverage, total) * opacity + total / 2, total));
                if (alpha != 0) c.pixel(@intCast(x), @intCast(row), if (sample) |s| s.color else paint.color, alpha);
            }
        }
    }
};

const Ellipse = struct {
    center: Point,
    radii: Point,
    const quarter: f64 = std.math.pi / 2.0;

    // Recognize cardinal angles as represented by the f32 API. Tiny
    // nonzero angles still matter for large radii.
    fn quarters(angle: f32) f64 {
        const q = @as(f64, angle) / quarter;
        const nearest = @round(q);
        if (@abs(nearest) <= 4 and angle == @as(f32, @floatCast(nearest * quarter))) return nearest;
        return q;
    }

    fn point(self: Ellipse, q: f64) Error!Point {
        const v: [2]f64 = if (@trunc(q) == q) blk: {
            const axes = [4][2]f64{ .{ 1, 0 }, .{ 0, 1 }, .{ -1, 0 }, .{ 0, -1 } };
            break :blk axes[@intFromFloat(@mod(q, 4.0))];
        } else .{ @cos(q * quarter), @sin(q * quarter) };
        return Point.checked(
            @floatCast(self.center.x + self.radii.x * v[0]),
            @floatCast(self.center.y + self.radii.y * v[1]),
        );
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

const NearestHit = struct {
    query: Point,
    count: usize = 0,
    best2: f64 = std.math.inf(f64),
    point: Point = undefined,
    segment: usize = undefined,
    t: f64 = undefined,

    fn add(self: *NearestHit, a: Point, b: Point) void {
        defer self.count += 1;
        const projection = self.query.project(a, b, f64);
        if (projection.distance2 >= self.best2) return;
        self.best2 = projection.distance2;
        self.segment = self.count;
        self.t = projection.end;
        self.point = .{
            .x = @floatCast(projection.start * a.x + projection.end * b.x),
            .y = @floatCast(projection.start * a.y + projection.end * b.y),
        };
    }
};

const Extents = struct {
    min: Point = .{ .x = coordinate_limit, .y = coordinate_limit },
    max: Point = .{ .x = -coordinate_limit, .y = -coordinate_limit },

    fn add(self: *Extents, a: Point, b: Point) void {
        self.min = .{ .x = @min(self.min.x, a.x, b.x), .y = @min(self.min.y, a.y, b.y) };
        self.max = .{ .x = @max(self.max.x, a.x, b.x), .y = @max(self.max.y, a.y, b.y) };
    }
};

const Edges = struct {
    items: []Edge,
    radius: f32,
    len: usize = 0,
    extents: Extents = .{},

    fn add(self: *Edges, a: Point, b: Point) void {
        var e = Edge.ordered(a, b);
        self.extents.add(a, b);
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

test "inverse round trips positions and displacements under reflection, rotation and scaling" {
    const t = std.testing;
    var prng = std.Random.DefaultPrng.init(73617);
    const rng = prng.random();
    for (0..500) |_| {
        const p = Point{ .x = rng.float(f32) * 40 - 20, .y = rng.float(f32) * 40 - 20 };
        const scale = 0.25 + rng.float(f32) * 4;
        const m = (Transform{}).scaled(if (rng.boolean()) scale else -scale, 1.5)
            .rotated(rng.float(f32) * 6).translated(120, -80);
        const inv = try m.inverse();
        const original = inv.apply(m.apply(p));
        try t.expectApproxEqAbs(p.x, original.x, 0.0002);
        try t.expectApproxEqAbs(p.y, original.y, 0.0002);
        const delta = m.applyVector(p);
        try t.expectApproxEqAbs(delta.x, m.apply(p).x - m.tx, 0.00002);
        try t.expectApproxEqAbs(delta.y, m.apply(p).y - m.ty, 0.00002);
        const restored = inv.applyVector(delta);
        try t.expectApproxEqAbs(p.x, restored.x, 0.00002);
        try t.expectApproxEqAbs(p.y, restored.y, 0.00002);
    }
}

test "inverse uses the full f32 range and rejects singular or unrepresentable results" {
    const t = std.testing;
    const max = std.math.floatMax(f32);
    for ([_]f32{ 1e-30, 1e30, max }) |s| {
        const m = Transform{ .a = -s, .d = s, .tx = s, .ty = -s };
        const inv = try m.inverse();
        try t.expectEqual(@as(f32, 1), inv.tx);
        try t.expectEqual(@as(f32, 1), inv.ty);
        try t.expectApproxEqAbs(@as(f32, 1), inv.d * s, 0.000001);
    }
    const big = Transform{ .a = max, .c = max };
    try t.expectEqual(@as(f32, 0), big.applyVector(.{ .x = 2, .y = -2 }).x);
    for ([_]Transform{
        .{ .a = 2, .b = 4, .c = 3, .d = 6 },
        .{ .b = std.math.nan(f32) },
        .{ .ty = std.math.inf(f32) },
        .{ .a = std.math.floatTrueMin(f32) },
        .{ .d = 0.25, .ty = max },
    }) |m| try t.expectError(error.InvalidTransform, m.inverse());
}

test "nearest follows transformed segments, explicit closes and contour order" {
    const t = std.testing;
    var vertices: [6]Vertex = undefined;
    var path = Path.init(&vertices);
    try path.moveTo(100, 100);
    try path.close();
    try t.expect(try path.nearest(0, 0, .{}) == null);
    try t.expect(try path.bounds(.{}) == null);
    try t.expect(try path.strokeBounds(.{}) == null);
    try path.moveTo(0, 0);
    try path.lineTo(2, 0);
    try path.lineTo(2, 2);
    const m = Transform{ .a = 2, .tx = -1, .ty = 3 };
    const open = (try path.nearest(1, 4, m)).?;
    try t.expectEqual(Nearest{ .point = .{ .x = 1, .y = 3 }, .distance = 1, .segment = 0, .t = 0.5 }, open);
    try path.close();
    const closed = (try path.nearest(1, 4, m)).?;
    try t.expectEqual(Nearest{ .point = .{ .x = 1, .y = 4 }, .distance = 0, .segment = 2, .t = 0.5 }, closed);
    // Projecting in local space would give t=0.75 on the closing edge.
    const off = (try path.nearest(0, 4, m)).?;
    try t.expectApproxEqAbs(@as(f64, 0.7), off.t, 1e-14);
    try t.expectApproxEqAbs(@sqrt(@as(f64, 0.2)), off.distance, 1e-14);
    try t.expectEqual(@as(usize, 0), (try path.nearest(3, 3, m)).?.segment);
    try path.moveTo(4, -1);
    try path.lineTo(4, -1);
    const dot = (try path.nearest(7, 1, m)).?;
    try t.expectEqual(Nearest{ .point = .{ .x = 7, .y = 2 }, .distance = 1, .segment = 3, .t = 0 }, dot);
    try t.expectEqual(Bounds{ .min_x = -1, .min_y = 2, .max_x = 7, .max_y = 5 }, (try path.bounds(m)).?);
    const collapsed = Stroke{ .transform = .{ .a = 0, .d = 0 }, .width = 1.5 };
    const disk = (try path.strokeBounds(collapsed)).?;
    try t.expectEqual(Bounds{ .min_x = -0.75, .min_y = -0.75, .max_x = 0.75, .max_y = 0.75 }, disk);
    try t.expect(disk.contains(0.75, -0.75) and !disk.contains(0.751, 0));
    try t.expectEqual(@as(f64, 5), (try path.nearest(3, 4, collapsed.transform)).?.distance);
}

test "nearest and stroke bounds agree with hits through a flattened curve" {
    const t = std.testing;
    var vertices: [128]Vertex = undefined;
    var path = Path.init(&vertices);
    try path.moveTo(0, 0);
    try path.cubicTo(25, -10, -12, 17, 4, 8);
    var prng = std.Random.DefaultPrng.init(95);
    const rng = prng.random();
    for (0..500) |_| {
        const m = Transform{ .a = -2, .b = rng.float(f32), .c = 0.5 };
        const stroke = Stroke{ .transform = m, .width = 1 + rng.float(f32) * 8, .alpha = 0 };
        const x = rng.float(f32) * 30 - 20;
        const y = rng.float(f32) * 30 - 10;
        const result = (try path.nearest(x, y, m)).?;
        try t.expect(result.segment < path.len - 1 and result.t >= 0 and result.t <= 1);
        const hit = try path.containsStroke(x, y, stroke);
        try t.expectEqual(result.distance <= stroke.width / 2, hit);
        if (hit) try t.expect((try path.strokeBounds(stroke)).?.contains(x, y));
    }
}

test "path queries check all vertices and inputs even after an exact match" {
    const t = std.testing;
    var vertices: [3]Vertex = undefined;
    var path = Path.init(&vertices);
    try t.expectError(error.InvalidWidth, path.strokeBounds(.{ .width = 0 }));
    try t.expectError(error.InvalidTransform, path.bounds(.{ .d = std.math.nan(f32) }));
    try t.expectError(error.InvalidPoint, path.nearest(1, std.math.inf(f32), .{}));
    try path.moveTo(-coordinate_limit, 0);
    try path.lineTo(0, 0);
    const tiny: f32 = 1e-20;
    try t.expectEqual(@as(f64, tiny), (try path.nearest(tiny, 0, .{})).?.distance);
    const on_line = (try path.nearest(-tiny, 0, .{})).?;
    try t.expectEqual(-tiny, on_line.point.x);
    try t.expectEqual(@as(f64, 0), on_line.distance);
    try path.moveTo(coordinate_limit, 0);
    try t.expectError(error.InvalidPoint, path.nearest(1, 0, .{ .tx = 1 }));
    try t.expectError(error.InvalidPoint, path.strokeBounds(.{ .transform = .{ .tx = 1 } }));
    path.len += 1;
    try t.expectError(error.PathFull, path.bounds(.{}));
    try t.expectError(error.PathFull, path.nearest(0, 0, .{}));
}

test "arc starts contours, keeps exact extrema and joins full turns without a gap" {
    const t = std.testing;
    var vertices: [128]Vertex = undefined;
    var path = Path.init(&vertices);
    path.tolerance = 20;
    for ([_]f32{ std.math.tau, -std.math.tau }) |sweep| {
        for ([_]f32{ 0, 1.234, -std.math.pi, -15, 1048576 }) |start| {
            path.reset();
            try path.arc(40, 50, 10, 4, start, sweep);
            try t.expect(vertices[0].move);
            try t.expectEqual(vertices[0].p, vertices[path.len - 1].p);
            try t.expectEqual(Bounds{ .min_x = 30, .max_x = 50, .min_y = 46, .max_y = 54 }, (try path.bounds(.{})).?);
            try t.expect(try path.contains(40, 50, .{}));
            try t.expect(try path.containsStroke(50, 50, .{}));
            try t.expect(!try path.containsStroke(40, 50, .{}));
        }
    }
    try path.close();
    const next = path.len;
    try path.arc(10, 8, 2, 3, std.math.pi / 2.0, -std.math.pi);
    try t.expect(vertices[next].move);
    try t.expectEqual(Point{ .x = 10, .y = 11 }, vertices[next].p);
    try t.expectEqual(Point{ .x = 12, .y = 8 }, vertices[next + 1].p);
    try t.expectEqual(Point{ .x = 10, .y = 5 }, vertices[next + 2].p);
    try path.arc(10, 8, 2, 3, -std.math.pi / 2.0, -std.math.pi);
    try t.expectEqual(next + 5, path.len);
    try t.expectEqual(Point{ .x = 8, .y = 8 }, vertices[next + 3].p);
    try t.expectEqual(Point{ .x = 10, .y = 11 }, vertices[next + 4].p);
}

test "arc at zero sweep positions the pen and connects only to an open path" {
    const t = std.testing;
    var vertices: [4]Vertex = undefined;
    var path = Path.init(&vertices);
    try path.arc(8, 5, 2, 1, 0, 0);
    try t.expectEqual(1, path.len);
    try t.expectEqual(null, try path.bounds(.{}));
    try path.arc(8, 5, 2, 1, std.math.pi, 0);
    try t.expectEqual(2, path.len);
    try t.expect(!vertices[1].move);
    try t.expectEqual(0, (try path.nearest(8, 5, .{})).?.distance);
    try path.close();
    try path.arc(12, 5, 2, 1, 0, 0);
    try t.expectEqual(3, path.len);
    try t.expect(vertices[2].move);
    try t.expectEqual(2, (try path.nearest(12, 5, .{})).?.distance);
}

test "arc rolls back malformed, oversized and over-budget segments" {
    const t = std.testing;
    var vertices: [9]Vertex = undefined;
    var path = Path.init(&vertices);
    try path.moveTo(3, 2);
    const nan = std.math.nan(f32);
    const inf = std.math.inf(f32);
    try t.expectError(error.InvalidPoint, path.arc(0, 0, 0, 2, 0, 1));
    try t.expectError(error.InvalidPoint, path.arc(0, 0, 1, -1, 0, 1));
    try t.expectError(error.InvalidPoint, path.arc(0, nan, 1, 2, 0, 1));
    try t.expectError(error.InvalidPoint, path.arc(0, 0, inf, 2, 0, 1));
    try t.expectError(error.InvalidPoint, path.arc(0, 0, 1, 2, nan, 0));
    try t.expectError(error.InvalidPoint, path.arc(0, 0, 1, 2, 0, inf));
    try t.expectError(error.InvalidPoint, path.arc(0, 0, 1, 2, 0, -6.284));
    try t.expectError(error.InvalidPoint, path.arc(1048575, 0, 3, 3, -std.math.pi / 2.0, std.math.pi));
    try t.expectError(error.PathFull, path.arc(30, 10, 4, 4, 0, std.math.tau));
    path.tolerance = 0;
    try t.expectError(error.InvalidTolerance, path.arc(0, 0, 2, 1, 1, 1));
    try t.expectEqual(1, path.len);
    try t.expectEqual(Point{ .x = 3, .y = 2 }, try path.current());
}

test "arc stroke hits stay within tolerance along tilted and eccentric ellipses" {
    const t = std.testing;
    var storage: [256]Vertex = undefined;
    var prng = std.Random.DefaultPrng.init(820);
    const random = prng.random();
    for (0..256) |_| {
        var path = Path.init(&storage);
        path.tolerance = 0.05 + 2 * random.float(f32);
        const rx = 0.1 + 180 * random.float(f32);
        const ry = 0.1 + 180 * random.float(f32);
        const start = 27 * random.float(f32) - 9;
        const sweep = (2 * random.float(f32) - 1) * std.math.tau;
        const transform = (Transform{}).rotated(random.float(f32) * std.math.tau).translated(32, 20);
        try path.arc(5, 10, rx, ry, start, sweep);
        const width = 2 * (path.tolerance + 0.001);
        const range = (try path.strokeBounds(.{ .width = width, .transform = transform })).?;
        for (0..25) |i| {
            const a = @as(f64, start) + @as(f64, @floatFromInt(i)) * sweep / 24;
            const p = transform.apply(.{ .x = @floatCast(5 + rx * @cos(a)), .y = @floatCast(10 + ry * @sin(a)) });
            try t.expect(range.contains(p.x, p.y));
            try t.expect(try path.containsStroke(p.x, p.y, .{ .width = width, .transform = transform }));
            try t.expect((try path.nearest(p.x, p.y, transform)).?.distance <= width / 2);
        }
    }
}
