//! Native focus routing. The host supplies the whole frame in paint order,
//! then dispatches the original event to the returned target. Only Scene's
//! clipped geometry and stable IDs survive the call.
const std = @import("std");
const builtin = @import("builtin");
const scene = @import("scene.zig");
const native = @import("native_widgets.zig");
const Context = @import("ffi.zig").Context;
const allocator = if (builtin.is_test) std.testing.allocator else std.heap.page_allocator;

const disabled = 1;
const capture = 2;
const dialog = 4;
const Region = extern struct { id: u32, area: native.Rect, flags: u32 };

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
        s.endFrame();
        self.reconcile();
        self.ready = true;
        return true;
    }
};

export fn tidal_focus_create(capacity: u32) ?*Focus {
    if (capacity == 0 or capacity > 1024) return null;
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

export fn tidal_focus_hit(handle: ?*const Focus, x: u32, y: u32) u32 {
    const f = handle orelse return 0;
    if (!f.ready) return 0;
    return @intCast(f.router.hit(x, y) orelse 0);
}

export fn tidal_focus_set(handle: ?*Focus, id: u32) u32 {
    const self = handle orelse return 0;
    if (!self.router.focus(id)) return 0;
    self.reconcile();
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
    result.consumed = @intFromBool(orphan or s.dispatch(event, &result, Result.receive));
    if (event == .paste_end) self.paste_owner = null;
    self.reconcile();
    result.focused = @intCast(s.focused_id orelse 0);
    result.captured = @intCast(s.captured_id orelse 0);
    dest.* = result;
    return 1;
}
