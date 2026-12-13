//! Native focus routing. The host supplies the whole frame in paint order,
//! then dispatches the original event to the returned target. Only Scene's
//! clipped geometry and stable IDs survive the call.
const std = @import("std");
const builtin = @import("builtin");
const scene = @import("scene.zig");
const native = @import("native_widgets.zig");
const Context = @import("ffi.zig").Context;
const allocator = if (builtin.is_test) std.testing.allocator else std.heap.page_allocator;
const max_regions = 1024;
const max_axis = @import("core.zig").Grid.max_axis;

const disabled = 1;
const capture = 2;
const dialog = 4;
const Region = extern struct { id: u32, area: native.Rect, flags: u32 };

const Edge = struct {
    y: u16,
    index: u16,

    fn less(_: void, a: Edge, b: Edge) bool {
        return a.y < b.y;
    }
};

// Only the flat native adapter treats every later rectangle as opaque.
// Scene parents may deliberately share their entire area with children.
// Between two horizontal edges the hit map is constant. Sweep just those
// bands, working front to back with one bit per column, never per cell.
// Returns true if a new foreground layer has covered the drag owner.
fn hideCovered(s: *scene.Scene) bool {
    if (s.len < 2) return false;
    var owner: ?usize = null;
    var storage: [max_regions * 2]Edge = undefined;
    var n: usize = 0;
    var left: usize = max_axis;
    var right: usize = 0;
    for (s.regions[0..s.len], 0..) |*r, index| {
        if (r.scope != s.activeScope() or r.hidden) continue;
        if (r.id == s.captured_id) owner = index;
        const a = r.clip;
        left = @min(left, a.x);
        right = @max(right, a.x + a.w);
        storage[n] = .{ .y = @intCast(a.y), .index = @intCast(index) };
        storage[n + 1] = .{ .y = @intCast(a.y + a.h), .index = @intCast(index) };
        n += 2;
        r.hidden = true; // Re-enable on finding the first exposed cell.
    }
    const edges = storage[0..n];
    std.mem.sortUnstable(Edge, edges, {}, Edge.less);
    var active = std.StaticBitSet(max_regions).initEmpty();
    var bits: [max_axis / 64]u64 = undefined;
    var unseen: usize = 0;
    for (edges, 0..) |edge, i| {
        active.toggle(edge.index);
        // Once an active rectangle has an exposed cell, it only needs to
        // participate in bands with other, still unclassified rectangles.
        if (s.regions[edge.index].hidden)
            unseen = if (active.isSet(edge.index)) unseen + 1 else unseen - 1;
        if (unseen == 0 or i + 1 == n or edges[i + 1].y == edge.y) continue;
        @memset(bits[left / 64 .. (right + 63) / 64], 0);
        var it = active.iterator(.{ .direction = .reverse });
        while (it.next()) |index| {
            const r = &s.regions[index];
            const x = r.clip.x;
            const end = x + r.clip.w;
            const all: u64 = std.math.maxInt(u64);
            for (x / 64..(end + 63) / 64) |word| {
                var mask = all;
                if (word == x / 64) mask <<= @intCast(x % 64);
                if (word == (end - 1) / 64) mask &= all >> @intCast(63 - (end - 1) % 64);
                if (r.hidden and mask & ~bits[word] != 0) {
                    r.hidden = false;
                    unseen -= 1;
                }
                bits[word] |= mask;
            }
            if (unseen == 0 or (x == left and end == right)) break;
        }
    }
    return if (owner) |i| s.regions[i].hidden else false;
}

const Result = extern struct {
    target: u32 = 0,
    focused: u32 = 0,
    captured: u32 = 0,
    consumed: u32 = 0,
    inside: u32 = 0,
    x: u32 = 0,
    y: u32 = 0,

    fn receive(out: *Result, msg: scene.Routed) bool {
        out.target = @intCast(msg.target);
        if (msg.clamped) |p| {
            out.inside = @intFromBool(msg.local != null);
            out.x = @intCast(p.x);
            out.y = @intCast(p.y);
        }
        // Only the host can decide if the child handled the event.
        return false;
    }
};

const Focus = struct {
    router: scene.Scene,
    scopes: [1]scene.Scope = undefined,
    ready: bool = false,
    paste_owner: ?scene.Id = null,
    cancelled_drag: bool = false,
    press: scene.Press = .{},

    // A new layer must not receive the tail of a drag it never started.
    fn stale(self: *Focus, m: @import("input.zig").Mouse) bool {
        if (!self.cancelled_drag) return false;
        if (m.kind == .press and m.button == .left) self.cancelled_drag = false;
        if (m.kind == .move and m.button == .left) return true;
        if (m.kind != .release or (m.button != .left and m.button != .none)) return false;
        self.cancelled_drag = false;
        return true;
    }

    fn reconcile(self: *Focus) void {
        const s = &self.router;
        if (s.captured_id != s.focused_id) s.release();
        if (self.paste_owner != s.focused_id) self.paste_owner = null;
    }

    fn sync(self: *Focus, ctx: ?*Context, raw: ?[*]const Region, count: u32, modal: u32) bool {
        const s = &self.router;
        if (ctx == null or count > s.regions.len or modal > 1) return false;
        const regions: []const Region = if (count == 0) &.{} else (raw orelse return false)[0..count];
        s.beginFrame();
        if (modal != s.depth) {
            if (modal == 1) s.push(1) catch unreachable else _ = s.pop();
            self.paste_owner = null;
        }
        for (regions) |r| {
            if (r.id == 0 or r.flags > (disabled | capture | dialog)) return false;
            const overlay = r.flags & dialog != 0;
            if (overlay and modal == 0) return false;
            const c = native.canvas(ctx, &r.area) orelse return false;
            s.register(r.id, c, .{
                .disabled = r.flags & disabled != 0,
                .capture = r.flags & capture != 0,
                .scope = @intFromBool(overlay),
            }) catch return false;
            if (s.captured_id == r.id and r.flags & capture == 0) s.release();
        }
        if (hideCovered(s)) self.cancelled_drag = true;
        s.endFrame();
        self.reconcile();
        self.press.sync(s);
        self.ready = true;
        return true;
    }
};

export fn tidal_focus_create(capacity: u32) ?*Focus {
    if (capacity == 0 or capacity > max_regions) return null;
    const self = allocator.create(Focus) catch return null;
    const regions = allocator.alloc(scene.Region, capacity) catch {
        allocator.destroy(self);
        return null;
    };
    self.* = .{ .router = scene.Scene.init(regions, &self.scopes) };
    return self;
}

export fn tidal_focus_destroy(handle: ?*Focus) void {
    const self = handle orelse return;
    allocator.free(self.router.regions);
    allocator.destroy(self);
}

export fn tidal_focus_sync(handle: ?*Focus, ctx: ?*Context, raw: ?[*]const Region, count: u32, modal: u32) u32 {
    const self = handle orelse return 0;
    if (self.sync(ctx, raw, count, modal)) return 1;
    // A rejected frame must never leave partial or stale targets active.
    self.* = .{ .router = scene.Scene.init(self.router.regions, &self.scopes) };
    return 0;
}

export fn tidal_focus_current(handle: ?*const Focus) u32 {
    return @intCast((handle orelse return 0).router.focused_id orelse 0);
}

export fn tidal_focus_pressed(handle: ?*const Focus) u32 {
    return @intCast((handle orelse return 0).press.pressed() orelse 0);
}

export fn tidal_focus_confirmed(handle: ?*const Focus) u32 {
    return @intCast((handle orelse return 0).press.confirmed orelse 0);
}

export fn tidal_focus_hit(handle: ?*const Focus, x: u32, y: u32) u32 {
    const f = handle orelse return 0;
    if (!f.ready) return 0;
    return @intCast(f.router.hit(x, y) orelse 0);
}

export fn tidal_focus_set(handle: ?*Focus, id: u32) u32 {
    const self = handle orelse return 0;
    if (!self.router.focus(id)) return 0;
    self.reconcile();
    self.press.sync(&self.router);
    return 1;
}

export fn tidal_focus_bounds(handle: ?*const Focus, id: u32, out: ?*native.Rect) u32 {
    const s = &(handle orelse return 0).router;
    for (s.regions[0..s.len]) |r| {
        if (r.id != id or r.scope != s.activeScope() or r.disabled or r.hidden) continue;
        const b = r.clip;
        (out orelse return 0).* = .{ .x = @intCast(b.x), .y = @intCast(b.y), .w = @intCast(b.w), .h = @intCast(b.h) };
        return 1;
    }
    return 0;
}

export fn tidal_focus_event(handle: ?*Focus, words: ?*const [6]u32, out: ?*Result) u32 {
    const self = handle orelse return 0;
    if (!self.ready) return 0;
    const event = native.eventFromWords(words) orelse return 0;
    const dest = out orelse return 0;
    const s = &self.router;
    if (event == .paste_begin) self.paste_owner = s.focused_id;
    var result = Result{};
    // Discard orphaned tails even if focus later returns to the original ID.
    const orphan = (event == .paste_byte or event == .paste_end) and self.paste_owner == null;
    const stale = event == .mouse and self.stale(event.mouse);
    result.consumed = @intFromBool(orphan or stale or s.dispatch(event, &result, Result.receive));
    // A disabled surface also blocks application-level fallback handlers.
    if (event == .mouse and result.target == 0 and result.consumed == 0) {
        const m = event.mouse;
        for (s.regions[0..s.len]) |r| {
            if (!r.disabled or r.hidden or r.scope != s.activeScope()) continue;
            const a = r.clip;
            if (m.x >= a.x and m.x < a.x + a.w and m.y >= a.y and m.y < a.y + a.h) {
                result.consumed = 1;
                break;
            }
        }
    }
    if (event == .paste_end) self.paste_owner = null;
    self.reconcile();
    self.press.update(s, event, if (result.target == 0) null else result.target);
    result.focused = @intCast(s.focused_id orelse 0);
    result.captured = @intCast(s.captured_id orelse 0);
    dest.* = result;
    return 1;
}

test "native focus eligibility agrees with topmost visible cells" {
    const t = std.testing;
    var ctx = Context{
        .renderer = try @import("renderer.zig").Renderer.init(t.allocator, 132, 9),
        .output = std.ArrayList(u8).init(t.allocator),
    };
    defer ctx.output.deinit();
    defer ctx.renderer.deinit();
    var regions: [40]Region = undefined;
    const f = tidal_focus_create(regions.len).?;
    defer tidal_focus_destroy(f);
    var prng = std.Random.DefaultPrng.init(0xb5407);
    const rand = prng.random();
    for (0..70) |frame| {
        const modal = frame % 2 != 0;
        var top = [_]u32{0} ** (132 * 9);
        for (&regions, 1..) |*r, id| {
            r.* = .{
                .id = @intCast(id),
                .area = .{ .x = rand.int(u7), .y = rand.int(u4), .w = rand.int(u7), .h = rand.int(u4) },
                .flags = rand.int(u2),
            };
            if (modal and rand.boolean()) r.flags |= dialog;
            if ((r.flags & dialog != 0) != modal) continue;
            const clip = ctx.renderer.canvas().view(r.area.area());
            for (clip.oy..clip.oy + clip.h) |y| {
                const start = y * 132 + clip.ox;
                @memset(top[start..][0..clip.w], if (r.flags & disabled == 0) r.id else 0);
            }
        }
        try t.expectEqual(1, tidal_focus_sync(f, &ctx, &regions, regions.len, @intFromBool(modal)));
        var visible = [_]bool{false} ** (regions.len + 1);
        for (top, 0..) |id, cell| {
            try t.expectEqual(id, tidal_focus_hit(f, @intCast(cell % 132), @intCast(cell / 132)));
            visible[id] = true;
        }
        for (regions) |r| {
            var bounds: native.Rect = undefined;
            try t.expectEqual(@as(u32, @intFromBool(visible[r.id])), tidal_focus_bounds(f, r.id, &bounds));
            try t.expectEqual(@as(u32, @intFromBool(visible[r.id])), tidal_focus_set(f, r.id));
        }
    }
}
