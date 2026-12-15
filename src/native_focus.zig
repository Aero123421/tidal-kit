//! Native focus routing. The host supplies the whole frame in paint order,
//! then dispatches the original event to the returned target. Only Scene's
//! clipped geometry, stable IDs and a surface lifetime token survive the call.
const std = @import("std");
const builtin = @import("builtin");
const scene = @import("scene.zig");
const native = @import("native_widgets.zig");
const Context = @import("ffi.zig").Context;
const SurfaceLifetime = @import("ffi.zig").SurfaceLifetime;
const allocator = if (builtin.is_test) std.testing.allocator else std.heap.page_allocator;
const max_regions = 1024;
const max_depth = 16;

const disabled = 1;
const capture = 2;
const dialog = 4;
const pointer_only = 8;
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
    scopes: [max_depth]scene.Scope = undefined,
    surface: ?*SurfaceLifetime = null,
    generation: usize = 0,
    geometry: u64 = 0,
    paste_owner: ?scene.Id = null,
    // Keep the keyboard owner from the start of a grab, even when it
    // was null. The captured region may disappear during a layout pass.
    grab: ?struct { target: scene.Id, owner: ?scene.Id } = null,
    press: scene.Press = .{},

    fn live(self: *const Focus) bool {
        const surface = self.surface orelse return false;
        return self.generation == surface.generation();
    }

    fn detach(self: *Focus) void {
        if (self.surface) |surface| {
            surface.changed(true, true);
            surface.release();
        }
        self.surface = null;
    }

    fn retire(self: *Focus, keep_paste: bool) void {
        self.router.invalidate();
        if (!keep_paste) self.paste_owner = null;
        self.grab = null;
        self.press = .{};
    }

    fn reconcile(self: *Focus) void {
        const s = &self.router;
        if (self.grab) |g| {
            if (s.focused_id != g.owner or s.captured_id != g.target) {
                s.cancelCapture();
                self.grab = null;
            }
        }
        if (self.paste_owner != s.focused_id) self.paste_owner = null;
    }

    fn reject(self: *Focus) u32 {
        // Never leave a partial hit map or a return path into a rejected frame.
        self.detach();
        self.* = .{ .router = scene.Scene.init(self.router.regions, &self.scopes) };
        return 0;
    }

    fn sync(self: *Focus, ctx: ?*Context, raw: ?[*]const Region, count: u32, path: []const u32) bool {
        const s = &self.router;
        if (ctx == null or count > s.regions.len) return false;
        const regions: []const Region = if (count == 0) &.{} else (raw orelse return false)[0..count];
        const surface = &ctx.?.lifetime;
        const previous = s.focused_id;
        // Repainting the same chain keeps the current target. Replacing an
        // ancestor changes the action even if the last ID and geometry match.
        var common: usize = 0;
        while (common < s.depth and common < path.len and self.scopes[common].id == path[common]) common += 1;
        const path_changed = common != s.depth or common != path.len;
        // A press belongs to the painted surface, even when the replacement
        // has identical bounds and IDs or was resized back to the old size.
        if (self.surface != null and (self.surface != surface or !self.live())) {
            // A bracketed paste follows its keyboard owner across a resize
            // if layout was restored before the next event. A stale event,
            // surface change or modal transition always drops the tail.
            self.retire(self.surface == surface);
        }
        s.beginFrame();
        if (path_changed) {
            // During a frame, pop restores the saved ID without resolving it
            // against the temporary empty layout. A sibling inherits that
            // return address, never the old dialog's active control.
            while (s.depth > common) _ = s.pop();
            for (path[common..]) |id| s.push(id) catch return false;
            self.paste_owner = null;
            self.grab = null;
            self.press = .{};
        }
        for (regions) |r| {
            if (r.id == 0 or r.flags > (disabled | capture | dialog | pointer_only)) return false;
            const overlay = r.flags & dialog != 0;
            if (overlay and path.len == 0) return false;
            const c = native.canvas(ctx, &r.area) orelse return false;
            s.register(r.id, c, .{
                .disabled = r.flags & disabled != 0,
                .capture = r.flags & capture != 0,
                .focusable = r.flags & pointer_only == 0,
                .scope = if (overlay) s.activeScope() else scene.root_scope,
            }) catch return false;
            if (self.grab) |g| {
                if (g.target == r.id and (r.flags & capture == 0 or
                    (r.flags & pointer_only == 0) != (r.id == g.owner))) s.cancelCapture();
            }
        }
        s.endFrame();
        self.reconcile();
        self.press.sync(s);
        // Region is six u32 words with no padding. Ignore cell content,
        // including animation, when detecting a new hit map.
        const geometry = std.hash.Wyhash.hash(0, std.mem.sliceAsBytes(regions));
        const owner_changed = self.surface != surface or path_changed or s.focused_id != previous;
        surface.changed(owner_changed or self.geometry != geometry, owner_changed);
        self.geometry = geometry;
        if (self.surface != surface) {
            self.detach();
            surface.retain();
            self.surface = surface;
        }
        self.generation = surface.generation();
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
    self.detach();
    allocator.free(self.router.regions);
    allocator.destroy(self);
}

export fn tidal_focus_invalidate(handle: ?*Focus) void {
    const self = handle orelse return;
    (self.surface orelse return).changed(true, true);
    self.retire(false);
}

export fn tidal_focus_sync(handle: ?*Focus, ctx: ?*Context, raw: ?[*]const Region, count: u32, modal: u32) u32 {
    const self = handle orelse return 0;
    if (modal > 1) return self.reject();
    return if (self.sync(ctx, raw, count, if (modal == 0) &.{} else &.{1})) 1 else self.reject();
}

export fn tidal_focus_sync_path(handle: ?*Focus, ctx: ?*Context, raw: ?[*]const Region, count: u32, ids: ?[*]const u32, depth: u32) u32 {
    const self = handle orelse return 0;
    if (depth > max_depth) return self.reject();
    const path: []const u32 = if (depth == 0) &.{} else (ids orelse return self.reject())[0..depth];
    return if (self.sync(ctx, raw, count, path)) 1 else self.reject();
}

export fn tidal_focus_current(handle: ?*const Focus) u32 {
    const f = handle orelse return 0;
    if (!f.live()) return 0;
    return @intCast(f.router.focused_id orelse 0);
}

export fn tidal_focus_captured(handle: ?*const Focus) u32 {
    const f = handle orelse return 0;
    if (!f.live()) return 0;
    return @intCast(f.router.captured_id orelse 0);
}

export fn tidal_focus_pressed(handle: ?*const Focus) u32 {
    const f = handle orelse return 0;
    if (!f.live()) return 0;
    return @intCast(f.press.pressed() orelse 0);
}

export fn tidal_focus_confirmed(handle: ?*const Focus) u32 {
    const f = handle orelse return 0;
    if (!f.live()) return 0;
    return @intCast(f.press.confirmed orelse 0);
}

export fn tidal_focus_button_caption(handle: ?*const Focus, id: u32, text: ?[*]const u8, len: u32) u32 {
    const f = handle orelse return 0;
    if (!f.live() or id == 0 or len == 0 or len > 1 << 20) return 0;
    const label = (text orelse return 0)[0..len];
    if (!std.unicode.utf8ValidateSlice(label)) return 0;
    return @intFromEnum(f.router.buttonCaption(id, label));
}

export fn tidal_focus_hit(handle: ?*const Focus, x: u32, y: u32) u32 {
    const f = handle orelse return 0;
    if (!f.live()) return 0;
    return @intCast(f.router.hit(x, y) orelse 0);
}

export fn tidal_focus_neighbor(handle: ?*const Focus, code: u32) u32 {
    const f = handle orelse return 0;
    const Code = @import("input.zig").Code;
    if (!f.live() or code < @intFromEnum(Code.up) or code > @intFromEnum(Code.right)) return 0;
    return @intCast(f.router.neighbor(@enumFromInt(code)) orelse 0);
}

export fn tidal_focus_set(handle: ?*Focus, id: u32) u32 {
    const self = handle orelse return 0;
    const previous = self.router.focused_id;
    if (!self.live() or !self.router.focus(id)) return 0;
    if (previous != self.router.focused_id) self.surface.?.changed(true, true);
    self.reconcile();
    self.press.sync(&self.router);
    return 1;
}

export fn tidal_focus_bounds(handle: ?*const Focus, id: u32, out: ?*native.Rect) u32 {
    const f = handle orelse return 0;
    if (!f.live()) return 0;
    const s = &f.router;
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
    if (self.surface == null) return 0;
    const event = native.eventFromWords(words) orelse return 0;
    const dest = out orelse return 0;
    if (!self.live()) tidal_focus_invalidate(self);
    const s = &self.router;
    const previous = s.focused_id;
    if (event == .paste_begin) self.paste_owner = s.focused_id;
    var result = Result{};
    // Discard orphaned tails even if focus later returns to the original ID.
    const orphan = (event == .paste_byte or event == .paste_end) and self.paste_owner == null;
    result.consumed = @intFromBool(orphan or s.dispatch(event, &result, Result.receive));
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
    if (event == .mouse) {
        const m = event.mouse;
        if (m.kind == .press and m.button == .left) {
            self.grab = if (s.captured_id) |id| .{ .target = id, .owner = s.focused_id } else null;
        }
        if (m.kind == .release and (m.button == .left or m.button == .none)) self.grab = null;
    }
    self.reconcile();
    if (previous != s.focused_id) self.surface.?.changed(true, true);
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
