//! Frame-local hit regions, persistent focus and nested modal scopes.
//! Registration order is keyboard order and paint order. No ownership of
//! canvases or application data. Keep both caller-provided arrays alive.
const std = @import("std");
const core = @import("core.zig");
const input = @import("input.zig");
const widgets = @import("widgets.zig");
const unicode = @import("unicode.zig");
const layout = @import("layout.zig");
const Rect = core.Rect;
const Canvas = core.Canvas;
const Point = layout.Point;

pub const Id = u64;
pub const Caption = enum(u32) { hidden, partial, full };
pub const Press = @import("press.zig");
pub const root_scope: Id = 0;

pub const Options = struct {
    /// Parent must appear earlier in the current frame.
    parent: ?Id = null,
    /// Defaults to the parent's scope, or the root scope for a top-level region.
    scope: ?Id = null,
    /// False skips Tab and direct focus. A press can focus an eligible
    /// ancestor. At the top level it leaves the keyboard owner unchanged.
    focusable: bool = true,
    /// False keeps Tab and direct focus but excludes both ends of spatial
    /// navigation, e.g. a virtual button waiting to scroll into view.
    spatial: bool = true,
    disabled: bool = false,
    hidden: bool = false,
    /// False keeps a keyboard-only stop even when another control covers it.
    /// It never blocks hits or obscures other regions. Children are independent.
    pointer: bool = true,
    /// A left press keeps drag and release events on this region.
    capture: bool = true,
};

/// Public for storage sizing. Register through Scene, never edit entries directly.
pub const Region = struct {
    id: Id,
    scope: Id,
    parent: ?usize,
    bounds: Rect,
    clip: Rect,
    focusable: bool,
    disabled: bool,
    hidden: bool,
    pointer: bool,
    capture: bool,
    spatial: bool = true,
    // A layout can briefly give the focused button no cells. Keep this
    // distinct from deliberately hiding it or painting an overlay.
    clipped: bool = false,
    exposed: bool = false, // Scratch for overlap classification only.
    resize_epoch: u32 = 0,
};

/// One entry per open modal. The root does not take a slot.
pub const Scope = struct { id: Id, restore: ?Id };

pub const Routed = struct {
    /// The original event. Mouse coordinates remain absolute.
    event: input.Event,
    /// First recipient and current recipient respectively.
    target: Id,
    current: Id,
    bounds: Rect,
    /// Mouse position relative to current, null outside its visible portion.
    local: ?Point = null,
    /// Mouse position clamped to the visible portion, useful during capture.
    clamped: ?Point = null,
};

pub const RegisterError = error{ FrameNotStarted, RegionsFull, DuplicateId, UnknownParent, CrossScope };
pub const ScopeError = error{ ScopesFull, DuplicateScope };

fn contains(r: Rect, x: usize, y: usize) bool {
    return x >= r.x and y >= r.y and x - r.x < r.w and y - r.y < r.h;
}
fn absolute(c: Canvas) Rect {
    return .{ .x = c.ox, .y = c.oy, .w = c.w, .h = c.h };
}

// Project up/down onto the same axis as left/right. Half-open intervals
// distinguish an aligned control from a diagonal one touching a corner.
const Projected = struct {
    start: usize,
    end: usize,
    low: usize,
    high: usize,

    fn init(r: Rect, vertical: bool) Projected {
        return if (vertical)
            .{ .start = r.y, .end = r.y + r.h, .low = r.x, .high = r.x + r.w }
        else
            .{ .start = r.x, .end = r.x + r.w, .low = r.y, .high = r.y + r.h };
    }

    fn rank(a: Projected, b: Projected, before: bool) ?Rank {
        const from = if (before) b.end else a.end;
        const to = if (before) a.start else b.start;
        if (to < from) return null;
        const gap = to - from;
        const low = @max(a.low, b.low);
        const high = @min(a.high, b.high);
        const cross = low -| high;
        // Twice the center retains half-cell offsets. Grid.max_axis bounds
        // both squared gaps even on 32-bit targets.
        const ac = a.low + a.high;
        const bc = b.low + b.high;
        return .{
            .aligned = high > low,
            .distance2 = gap * gap + cross * cross,
            .offset = @max(ac, bc) - @min(ac, bc),
        };
    }
};

const Rank = struct {
    aligned: bool,
    distance2: usize,
    offset: usize,

    fn better(a: Rank, b: Rank) bool {
        if (a.aligned != b.aligned) return a.aligned;
        if (a.distance2 != b.distance2) return a.distance2 < b.distance2;
        return a.offset < b.offset;
    }
};

pub const Scene = struct {
    regions: []Region,
    scopes: []Scope,
    len: usize = 0,
    depth: usize = 0,
    focused_id: ?Id = null,
    // A temporary empty frame has no active target. Remember only an ID,
    // never a capture, event, or rectangle, until focus becomes possible.
    suspended_id: ?Id = null,
    captured_id: ?Id = null,
    cancelled_drag: bool = false,
    building: bool = false,
    invalidated: bool = false,
    // Cleared only when the active scope is known to be disjoint.
    may_overlap: bool = true,
    epoch: usize = 0,

    pub fn init(regions: []Region, scopes: []Scope) Scene {
        return .{ .regions = regions, .scopes = scopes };
    }
    /// Retire the painted targets when their meaning changes. Dispatch
    /// consumes even fallback keys until the next complete frame. Preserve
    /// the preferred focus ID and modal restore chain, never a pointer grab.
    /// Call press.sync(s) too if using an independent Press.
    pub fn invalidate(s: *Scene) void {
        s.epoch +%= 1;
        s.len = 0;
        s.building = false;
        s.invalidated = true;
        s.suspended_id = s.focused_id orelse s.suspended_id;
        s.focused_id = null;
        s.cancelCapture();
    }
    /// Rebuild geometry every frame. Focus and capture survive by stable ID.
    pub fn beginFrame(s: *Scene) void {
        s.epoch +%= 1;
        s.len = 0;
        s.building = true;
    }

    /// Reconcile the open dialog IDs (outermost first) before registration.
    /// Returns true on a transition, including a change of ancestor with
    /// otherwise identical controls. Cancel any host-owned gestures then.
    /// Invalid input retires the hit map but preserves the last valid path.
    pub fn beginScopedFrame(s: *Scene, path: []const Id) ScopeError!bool {
        errdefer s.invalidate();
        if (path.len > s.scopes.len) return error.ScopesFull;
        var common: usize = 0;
        while (common < s.depth and common < path.len and s.scopes[common].id == path[common]) common += 1;
        for (path[common..], common..) |id, i| {
            if (id == root_scope or std.mem.indexOfScalar(Id, path[0..i], id) != null)
                return error.DuplicateScope;
        }

        s.beginFrame();
        if (common == s.depth and common == path.len) return false;
        // While building, pop restores the saved ID without resolving it
        // against the temporary empty layout. A sibling inherits that
        // return address, never the previous dialog's active control.
        while (s.depth > common) _ = s.pop();
        for (path[common..]) |id| s.push(id) catch unreachable;
        return true;
    }

    fn find(s: *const Scene, id: Id) ?usize {
        for (s.regions[0..s.len], 0..) |r, i| if (r.id == id) return i;
        return null;
    }
    pub fn activeScope(s: *const Scene) Id {
        return if (s.depth == 0) root_scope else s.scopes[s.depth - 1].id;
    }
    pub fn register(s: *Scene, id: Id, c: Canvas, opts: Options) RegisterError!void {
        if (!s.building) return error.FrameNotStarted;
        if (s.len == s.regions.len) return error.RegionsFull;
        if (s.find(id) != null) return error.DuplicateId;
        const parent: ?usize = if (opts.parent) |p| s.find(p) orelse return error.UnknownParent else null;
        const bounds = absolute(c);
        var clip = bounds;
        var hidden = opts.hidden;
        var disabled = opts.disabled;
        var scope = opts.scope orelse root_scope;
        if (parent) |i| {
            const p = s.regions[i];
            if (opts.scope != null and scope != p.scope) return error.CrossScope;
            scope = p.scope;
            clip = clip.intersect(p.clip);
            hidden = hidden or (p.hidden and !p.clipped);
            disabled = disabled or p.disabled;
        }
        s.regions[s.len] = .{
            .id = id,
            .resize_epoch = c.grid.resize_epoch,
            .bounds = bounds,
            .clip = clip,
            .parent = parent,
            .scope = scope,
            .focusable = opts.focusable,
            .spatial = opts.spatial,
            .pointer = opts.pointer,
            .capture = opts.capture,
            .disabled = disabled,
            .hidden = hidden or clip.w == 0 or clip.h == 0,
            .clipped = !hidden and (clip.w == 0 or clip.h == 0),
        };
        s.len += 1;
    }
    fn enabled(s: *const Scene, r: Region) bool {
        return !r.hidden and !r.disabled and r.scope == s.activeScope();
    }
    fn valid(s: *const Scene, id: ?Id, for_focus: bool) ?usize {
        const i = s.find(id orelse return null) orelse return null;
        const r = s.regions[i];
        if (!s.enabled(r)) return null;
        if (for_focus and !r.focusable) return null;
        if (!for_focus and !r.pointer) return null;
        return i;
    }
    // Hit order is constant between consecutive horizontal edges. Classify
    // just those bands in front-to-back order with one bit per axis position.
    // Caller-provided region storage has no fixed length limit.
    fn hideCovered(s: *Scene) void {
        s.may_overlap = false;
        if (s.len < 2) return;
        const limit = core.Grid.max_axis;
        const scope = s.activeScope();
        const regions = s.regions[0..s.len];
        var edges = std.StaticBitSet(limit + 1).initEmpty();
        var left: usize = limit;
        var right: usize = 0;
        var top: usize = limit;
        var bottom: usize = 0;
        var overlaps = false;
        for (regions) |*r| {
            if (r.scope != scope or r.hidden) continue;
            r.exposed = false;
            if (!r.pointer) continue;
            const a = r.clip;
            if (a.x < right and a.x + a.w > left and a.y < bottom and a.y + a.h > top) overlaps = true;
            left = @min(left, a.x);
            right = @max(right, a.x + a.w);
            top = @min(top, a.y);
            bottom = @max(bottom, a.y + a.h);
            edges.set(a.y);
            edges.set(a.y + a.h);
        }
        // A single row or column of disjoint controls needs no sweep.
        if (!overlaps) return;
        s.may_overlap = true;
        var bits: [limit / 64]u64 = undefined;
        var it = edges.iterator(.{});
        while (it.next()) |y| {
            if (y == bottom) break;
            @memset(bits[left / 64 .. (right + 63) / 64], 0);
            var remaining = right - left;
            var i = regions.len;
            while (i > 0) {
                i -= 1;
                const r = &regions[i];
                if (r.scope != scope or r.hidden or !r.pointer) continue;
                const a = r.clip;
                if (y < a.y or y >= a.y + a.h) continue;
                const end = a.x + a.w;
                const all: u64 = std.math.maxInt(u64);
                for (a.x / 64..(end + 63) / 64) |word| {
                    var mask = all;
                    if (word == a.x / 64) mask <<= @intCast(a.x % 64);
                    if (word == (end - 1) / 64) mask &= all >> @intCast(63 - (end - 1) % 64);
                    const fresh = mask & ~bits[word];
                    if (fresh == 0) continue;
                    r.exposed = true;
                    remaining -= @popCount(fresh);
                    bits[word] |= mask;
                }
                if (remaining == 0) break;
            }
        }
        // Descendants register after parents. Keep the entire focus and
        // bubbling chain of each exposed child, even through a transparent
        // container. A keyboard-only region never needs a cell of its own.
        var i = regions.len;
        while (i > 0) {
            i -= 1;
            const r = regions[i];
            if (r.scope != scope or r.hidden) continue;
            if (r.exposed) {
                if (r.parent) |parent| regions[parent].exposed = true;
            } else if (r.pointer) {
                regions[i].hidden = true;
            }
        }
    }

    /// A region needs an exposed cell in itself or its descendants, unless
    /// it has pointer=false. A disabled overlay still covers controls below.
    /// Validate previous focus against all registrations before painting any
    /// focused indicators. A missing or now-disabled focus falls back to the
    /// first eligible control in registration order. If the same enabled
    /// control is clipped to zero cells, suspend focus instead. Enter must
    /// not implicitly confirm a different action after a resize.
    pub fn endFrame(s: *Scene) void {
        s.building = false;
        s.invalidated = false;
        s.hideCovered();
        s.reconcileFocus();
        if (s.valid(s.captured_id, false) == null) s.cancelCapture();
    }
    fn reconcileFocus(s: *Scene) void {
        if (s.focused_id == null) s.focused_id = s.suspended_id;
        s.suspended_id = null;
        if (s.valid(s.focused_id, true) != null) return;
        if (!s.clippedFocus() and s.traverse(false)) return;
        s.suspended_id = s.focused_id;
        s.focused_id = null;
    }
    fn clippedFocus(s: *const Scene) bool {
        const index = s.find(s.focused_id orelse return false) orelse return false;
        const r = s.regions[index];
        return r.clipped and r.focusable and !r.disabled and r.scope == s.activeScope();
    }
    pub fn isFocused(s: *const Scene, id: Id) bool {
        return s.focused_id == id;
    }
    pub fn focus(s: *Scene, id: Id) bool {
        if (s.building or s.valid(id, true) == null) return false;
        s.focused_id = id;
        s.suspended_id = null;
        return true;
    }
    /// Query an arrow direction from the focused control in the last frame.
    /// Prefer a shared row or column, then the nearest pair of edges, the
    /// smallest perpendicular center offset and finally registration order.
    /// Only consider controls past the requested edge. Never wrap or scroll.
    pub fn neighbor(s: *const Scene, code: input.Code) ?Id {
        if (s.building) return null;
        const vertical = switch (code) {
            .up, .down => true,
            .left, .right => false,
            else => return null,
        };
        const before = code == .left or code == .up;
        const current = s.valid(s.focused_id, true) orelse return null;
        if (!s.regions[current].spatial) return null;
        const source = Projected.init(s.regions[current].clip, vertical);
        var best: ?Id = null;
        var score: Rank = undefined;
        for (s.regions[0..s.len]) |r| {
            if (!r.focusable or !r.spatial or !s.enabled(r)) continue;
            const rank = source.rank(Projected.init(r.clip, vertical), before) orelse continue;
            if (best == null or rank.better(score)) {
                best = r.id;
                score = rank;
            }
        }
        return best;
    }

    /// Opt in after a control declines an arrow. Dispatch never consumes
    /// arrows for spatial navigation on its own.
    pub fn moveFocus(s: *Scene, code: input.Code) bool {
        s.focused_id = s.neighbor(code) orelse return false;
        s.suspended_id = null;
        return true;
    }

    /// Move focus, wrapping within the active scope. True if a target exists.
    pub fn traverse(s: *Scene, backwards: bool) bool {
        if (s.building or s.len == 0) return false;
        var i = s.valid(s.focused_id, true) orelse if (backwards) @as(usize, 0) else s.len - 1;
        for (0..s.len) |_| {
            i = if (backwards) (if (i == 0) s.len - 1 else i - 1) else (if (i + 1 == s.len) 0 else i + 1);
            const r = s.regions[i];
            if (s.enabled(r) and r.focusable) {
                s.focused_id = r.id;
                s.suspended_id = null;
                return true;
            }
        }
        return false;
    }
    /// Open a modal scope on a state transition, not once per draw. A scope
    /// with no registered regions still prevents events reaching the surface.
    pub fn push(s: *Scene, id: Id) ScopeError!void {
        if (id == root_scope) return error.DuplicateScope;
        for (s.scopes[0..s.depth]) |scope| if (scope.id == id) return error.DuplicateScope;
        if (s.depth == s.scopes.len) return error.ScopesFull;
        s.scopes[s.depth] = .{ .id = id, .restore = s.focused_id orelse s.suspended_id };
        s.depth += 1;
        s.epoch +%= 1;
        s.cancelCapture();
        s.focused_id = null;
        s.suspended_id = null;
        if (!s.building) {
            s.hideCovered();
            _ = s.traverse(false);
        }
    }
    /// Close the top scope. A previously registered parent surface regains
    /// focus immediately. Missing controls are reconciled by endFrame.
    pub fn pop(s: *Scene) ?Id {
        if (s.depth == 0) return null;
        s.depth -= 1;
        const q = s.scopes[s.depth];
        s.epoch +%= 1;
        s.cancelCapture();
        s.focused_id = q.restore;
        s.suspended_id = null;
        if (!s.building) {
            s.hideCovered();
            s.reconcileFocus();
        }
        return q.id;
    }
    fn hitIndex(s: *const Scene, x: usize, y: usize) ?usize {
        if (s.building) return null;
        var i = s.len;
        while (i > 0) {
            i -= 1;
            const r = s.regions[i];
            if (r.scope != s.activeScope() or !r.pointer or r.hidden or !contains(r.clip, x, y)) continue;
            // A disabled control occludes the control behind it.
            if (r.disabled) return null;
            return i;
        }
        return null;
    }
    pub fn hit(s: *const Scene, x: usize, y: usize) ?Id {
        return s.regions[s.hitIndex(x, y) orelse return null].id;
    }

    /// Check the centered label of a widgets.buttonState in this region.
    /// Pass the original text and register all covering regions in paint
    /// order. The query uses geometry only and never borrows painted cells.
    /// Require .full for actions whose entire name must be readable.
    pub fn buttonCaption(s: *const Scene, id: Id, label: []const u8) Caption {
        if (s.building or s.invalidated) return .hidden;
        const i = s.valid(id, false) orelse return .hidden;
        const r = s.regions[i];
        const b = r.bounds;
        const y = b.y + (b.h - 1) / 2;
        if (y < r.clip.y or y >= r.clip.y + r.clip.h) return .hidden;
        const text = widgets.actionCaption(label, b.w) orelse return .hidden;
        const run = widgets.fitLabel(text, b.w, .center);
        const start = b.x + run.x;
        const end = start + run.cells;
        const left = @max(start, r.clip.x);
        const right = @min(end, r.clip.x + r.clip.w);
        if (left >= right) return .hidden;

        var intact = left == start and right == end;
        const fitted: Caption = if (run.text.len == label.len) .full else .partial;
        if (intact and (!s.may_overlap or i + 1 == s.len)) return fitted;

        // One bit per column on the caption row. Intersect whole spans
        // once instead of hit-testing every cell against all later layers.
        var exposed = std.StaticBitSet(core.Grid.max_axis).initEmpty();
        exposed.setRangeValue(.{ .start = left, .end = right }, true);
        for (s.regions[i + 1 .. s.len]) |*above| {
            if (!above.pointer or above.hidden or above.scope != r.scope) continue;
            const a = above.clip;
            if (y < a.y or y >= a.y + a.h) continue;
            const lo = @max(left, a.x);
            const hi = @min(right, a.x + a.w);
            if (lo >= hi) continue;
            if (lo == left and hi == right) return .hidden;
            exposed.setRangeValue(.{ .start = lo, .end = hi }, false);
            intact = false;
        }
        if (intact) return fitted;
        var x = start;
        var rest = run.text;
        while (unicode.next(rest)) |g| {
            if (widgets.captionGlyph(g.cp) and exposed.isSet(x) and
                (g.width == 1 or exposed.isSet(x + 1))) return .partial;
            rest = rest[g.len..];
            x += g.width;
        }
        return .hidden;
    }

    /// Override automatic capture, e.g. from a bubbling parent drag handler.
    pub fn capture(s: *Scene, id: Id) bool {
        if (s.building or s.valid(id, false) == null) return false;
        s.captured_id = id;
        s.cancelled_drag = false;
        return true;
    }
    /// End a completed drag. Use cancelCapture for an interrupted gesture.
    pub fn release(s: *Scene) void {
        s.captured_id = null;
    }
    /// Drop capture and consume any remaining held motion and left release.
    /// A new left press or an explicit capture starts a fresh gesture.
    pub fn cancelCapture(s: *Scene) void {
        if (s.captured_id != null) s.cancelled_drag = true;
        s.release();
    }

    // A new layer must not receive the tail of a drag it never started.
    fn stale(self: *Scene, m: input.Mouse) bool {
        if (!self.cancelled_drag) return false;
        if (m.kind == .press and m.button == .left) self.cancelled_drag = false;
        if (m.kind == .move and m.button == .left) return true;
        if (m.kind != .release or (m.button != .left and m.button != .none)) return false;
        self.cancelled_drag = false;
        return true;
    }

    fn mouseTarget(s: *Scene, m: input.Mouse) ?usize {
        if (m.kind == .move and m.button == .none and s.captured_id != null) {
            // The terminal lost our release. Deliver the hover to the true
            // target now and swallow a late tail instead of retargeting it.
            s.cancelCapture();
        }
        if (m.kind == .move or (m.kind == .release and (m.button == .left or m.button == .none))) {
            const locked = s.valid(s.captured_id, false);
            if (m.kind == .release) s.release();
            if (locked) |i| return i;
        }
        const i = s.hitIndex(m.x, m.y);
        if (m.kind == .press and m.button == .left) {
            s.release();
            if (i) |idx| {
                const r = s.regions[idx];
                if (r.capture) s.captured_id = r.id;
                var p: ?usize = idx;
                while (p) |j| {
                    const ancestor = s.regions[j];
                    if (ancestor.focusable) {
                        s.focused_id = ancestor.id;
                        s.suspended_id = null;
                        break;
                    }
                    p = ancestor.parent;
                }
            }
        }
        return i;
    }
    /// Dispatch to target, then its registered ancestors until handler(ctx,
    /// Routed) returns true. Plain Tab / Shift+Tab traverse focus first.
    /// Returns true for consumed events and events blocked by a modal scope.
    /// Do not forward an unhandled event past an active modal.
    pub fn dispatch(s: *Scene, event: input.Event, ctx: anytype, comptime handler: anytype) bool {
        if (s.invalidated) {
            // A press received during this gap cannot start a gesture on
            // the replacement controls, even if release arrives after paint.
            if (event == .mouse) {
                const m = event.mouse;
                if (m.kind == .press and m.button == .left) s.cancelled_drag = true else _ = s.stale(m);
            }
            return true;
        }
        if (s.building) return true;
        if (event == .mouse and s.stale(event.mouse)) return true;
        const blocked = s.depth != 0;
        const generation = s.epoch;
        const previous = s.focused_id;
        if (event == .key and event.key.code == .tab and !event.key.mods.ctrl and !event.key.mods.alt) {
            return s.traverse(event.key.mods.shift) or blocked;
        }
        if (event == .key and s.suspended_id != null and event.key.activates()) {
            for (s.regions[0..s.len]) |r| if (r.focusable and s.enabled(r)) return true;
        }
        if (event == .focus and !event.focus) s.cancelCapture();
        var cursor = if (event == .mouse) s.mouseTarget(event.mouse) else s.valid(s.focused_id, true);
        const target = s.regions[cursor orelse return blocked].id;
        while (cursor) |i| {
            const r = s.regions[i];
            // A keyboard-only child can outlive a fully covered parent.
            if (r.hidden) break;
            var routed = Routed{ .event = event, .target = target, .current = r.id, .bounds = r.bounds };
            if (event == .mouse) {
                const m = event.mouse;
                const pt = Point{
                    .x = std.math.clamp(m.x, r.clip.x, r.clip.x + r.clip.w - 1) - r.bounds.x,
                    .y = std.math.clamp(m.y, r.clip.y, r.clip.y + r.clip.h - 1) - r.bounds.y,
                };
                routed.clamped = pt;
                if (contains(r.clip, m.x, m.y)) routed.local = pt;
            }
            if (handler(ctx, routed) or s.epoch != generation) return true;
            cursor = r.parent;
        }
        return blocked or previous != s.focused_id;
    }
};

pub const Overlay = struct { frame: Canvas, body: Canvas };
pub const Placement = struct {
    side: layout.Popup.Side = .below,
    alignment: layout.Popup.Align = .start,
    gap: usize = 0,
    policy: layout.Popup.Policy = .flip,
};
pub const ModalOptions = struct {
    width: usize = 44,
    height: usize = 9,
    theme: widgets.Theme = .{},
    /// Paint fresh background content before applying the dim layer.
    dim: f32 = 0.6,
    /// Absolute cell bounds. A null anchor centers the dialog.
    anchor: ?Rect = null,
    placement: Placement = .{},
    /// A borderless dialog gives the whole frame to its contents.
    border: bool = true,
};

fn anchored(c: Canvas, a: Rect, width: usize, height: usize, p: Placement) Canvas {
    const popup = layout.placePopup(absolute(c), a, .{
        .width = width,
        .height = height,
        .side = p.side,
        .alignment = p.alignment,
        .gap = p.gap,
        .policy = p.policy,
    }) orelse return c.view(.{});
    const r = popup.area;
    return c.view(.{ .x = r.x - c.ox, .y = r.y - c.oy, .w = r.w, .h = r.h });
}

/// Compute both rectangles without writing any cells. A hidden anchor
/// yields an empty frame, even if there is space for a centered dialog.
pub fn measureModal(c: Canvas, opts: ModalOptions) Overlay {
    const frame = if (opts.anchor) |a|
        anchored(c, a, opts.width, opts.height, opts.placement)
    else
        layout.center(c, opts.width, opts.height);
    return .{ .frame = frame, .body = if (opts.border) frame.view(frame.bounds().inset(1, 1)) else frame };
}

/// Paint a centered or anchored panel. Geometry and focus are
/// separate. Push a scope once on open, then register this frame and its
/// controls with that scope on each draw.
pub fn modal(c: Canvas, title: []const u8, opts: ModalOptions) Overlay {
    const overlay = measureModal(c, opts);
    if (overlay.frame.w == 0 or overlay.frame.h == 0) return overlay;
    c.restyle(.{ .fg = opts.theme.bg, .bg = opts.theme.bg, .opacity = opts.dim });
    if (opts.border) {
        _ = widgets.panel(overlay.frame, title, opts.theme);
    } else {
        overlay.frame.clear(opts.theme.normal());
    }
    return overlay;
}

pub const PopoverOptions = struct {
    width: usize = 28,
    height: usize = 7,
    theme: widgets.Theme = .{},
    prefer_above: bool = false,
    align_end: bool = false,
};

/// Place a menu adjacent to an anchor view on the same grid. Flip to the
/// other side if needed, then shrink to the larger gap. No room gives an
/// empty view. Coordinates are relative to the supplied surface.
pub fn popover(c: Canvas, anchor: Canvas, title: []const u8, opts: PopoverOptions) Overlay {
    return modal(c, title, .{
        .anchor = if (c.grid == anchor.grid) absolute(anchor) else Rect{},
        .width = opts.width,
        .height = opts.height,
        .placement = .{
            .side = if (opts.prefer_above) .above else .below,
            .alignment = if (opts.align_end) .end else .start,
        },
        .dim = 0,
        .theme = opts.theme,
    });
}

const expect = std.testing.expect;
const Recorder = struct {
    events: [8]Routed = undefined,
    len: usize = 0,
    stop_at: ?Id = null,
    fn receive(rec: *Recorder, message: Routed) bool {
        rec.events[rec.len] = message;
        rec.len += 1;
        return message.current == rec.stop_at;
    }
    fn reset(rec: *Recorder) void {
        rec.len = 0;
    }
};
fn mouse(x: usize, y: usize, kind: input.MouseKind) input.Event {
    return .{ .mouse = .{ .x = x, .y = y, .kind = kind, .button = .left } };
}

test "retiring a pane from a child interrupts bubbling and preserves focus through a modal" {
    var grid = try core.Grid.init(std.testing.allocator, 4, 1);
    defer grid.deinit();
    const c = grid.canvas();
    var regions: [2]Region = undefined;
    var scopes: [1]Scope = undefined;
    var s = Scene.init(&regions, &scopes);
    s.beginFrame();
    try s.register(1, c, .{});
    try s.register(2, c.view(.{ .x = 2, .w = 2, .h = 1 }), .{ .parent = 1 });
    s.endFrame();
    const Dismiss = struct {
        fn receive(router: *Scene, ev: Routed) bool {
            std.debug.assert(ev.current == 2);
            router.invalidate();
            return false;
        }
    };
    try expect(s.dispatch(mouse(3, 0, .press), &s, Dismiss.receive));
    try expect(s.focused_id == null and s.captured_id == null and s.hit(3, 0) == null);
    s.invalidate();
    var rec = Recorder{};
    try expect(s.dispatch(.{ .key = .{ .code = .enter } }, &rec, Recorder.receive));
    try s.push(3);
    s.beginFrame();
    try s.register(4, c, .{ .scope = 3 });
    s.endFrame();
    try expect(s.isFocused(4));
    try expect(s.dispatch(mouse(1, 0, .release), &rec, Recorder.receive));
    try expect(rec.len == 0);
    s.invalidate();
    try expect(s.pop() == 3);
    try expect(s.dispatch(mouse(0, 0, .press), &rec, Recorder.receive));
    s.beginFrame();
    try s.register(1, c, .{});
    try s.register(2, c.view(.{ .x = 2, .w = 2, .h = 1 }), .{ .parent = 1 });
    s.endFrame();
    try expect(s.isFocused(2));
    try expect(s.dispatch(mouse(0, 0, .release), &rec, Recorder.receive));
    try expect(rec.len == 0);
    try expect(!s.dispatch(.{ .key = .{ .code = .enter } }, &rec, Recorder.receive));
    try expect(rec.len == 2 and rec.events[0].target == 2 and rec.events[1].current == 1);
}

test "traversal follows frame order, keeps IDs, and excludes disabled subtrees" {
    var grid = try core.Grid.init(std.testing.allocator, 20, 6);
    defer grid.deinit();
    const c = grid.canvas();
    var regions: [9]Region = undefined;
    var s = Scene.init(&regions, &.{});
    s.beginFrame();
    try s.register(99, c, .{ .focusable = false });
    try s.register(1, c.view(.{ .x = 0, .w = 1, .h = 1 }), .{ .parent = 99 });
    try s.register(2, c.view(.{ .x = 1, .w = 1, .h = 1 }), .{ .disabled = true });
    try s.register(3, c, .{ .parent = 2 });
    try s.register(4, c, .{ .hidden = true });
    try s.register(5, c.view(.{}), .{});
    try s.register(6, c.view(.{ .x = 5, .w = 1, .h = 1 }), .{});
    s.endFrame();
    try expect(s.isFocused(1));
    try expect(!s.focus(3) and !s.focus(4) and !s.focus(5) and !s.focus(99));
    var rec = Recorder{};
    try expect(s.dispatch(.{ .key = .{ .code = .tab, .mods = .{ .shift = true } } }, &rec, Recorder.receive));
    try expect(s.isFocused(6) and rec.len == 0);
    try expect(s.dispatch(.{ .key = .{ .code = .tab } }, &rec, Recorder.receive));
    try expect(s.isFocused(1));
    try expect(!s.dispatch(.{ .key = .{ .code = .tab, .mods = .{ .ctrl = true } } }, &rec, Recorder.receive));
    try expect(rec.len == 2);
    s.beginFrame();
    try s.register(6, c.view(.{ .x = 5, .w = 1, .h = 1 }), .{});
    try s.register(1, c.view(.{ .x = 0, .w = 1, .h = 1 }), .{});
    s.endFrame();
    try expect(s.isFocused(1));
    s.beginFrame();
    try s.register(6, c.view(.{ .x = 5, .w = 1, .h = 1 }), .{});
    s.endFrame();
    try expect(s.isFocused(6));
    s.beginFrame();
    s.endFrame();
    try expect(s.focused_id == null and !s.traverse(true));
}

test "empty frames keep a focus preference per scope without an active target or grab" {
    var grid = try core.Grid.init(std.testing.allocator, 4, 1);
    defer grid.deinit();
    const c = grid.canvas();
    var regions: [4]Region = undefined;
    var scopes: [2]Scope = undefined;
    var s = Scene.init(&regions, &scopes);
    s.beginFrame();
    try s.register(1, c, .{});
    try s.register(2, c.view(.{ .x = 1, .w = 1, .h = 1 }), .{});
    s.endFrame();
    try expect(s.focus(2));
    try s.push(10);
    s.beginFrame();
    try s.register(3, c, .{ .scope = 10 });
    try s.register(4, c.view(.{ .x = 3, .w = 1, .h = 1 }), .{ .scope = 10 });
    s.endFrame();
    try expect(s.focus(4) and s.capture(4));
    var rec = Recorder{};
    for (0..3) |_| {
        s.beginFrame();
        try s.register(1, c, .{});
        try s.register(4, c.view(.{}), .{ .scope = 10 });
        s.endFrame();
        try expect(s.focused_id == null and s.captured_id == null);
        try expect(s.dispatch(.{ .key = .{ .code = .enter } }, &rec, Recorder.receive));
        try expect(s.dispatch(mouse(0, 0, .press), &rec, Recorder.receive));
        try expect(rec.len == 0);
    }
    try s.push(20);
    try expect(s.pop() == 20 and s.focused_id == null);
    s.beginFrame();
    try s.register(3, c, .{ .scope = 10 });
    try s.register(4, c.view(.{ .x = 3, .w = 1, .h = 1 }), .{ .scope = 10 });
    s.endFrame();
    try expect(s.isFocused(4) and s.captured_id == null);
    try expect(s.pop() == 10 and s.focused_id == null);
    s.beginFrame();
    try s.register(1, c, .{});
    try s.register(2, c.view(.{ .x = 1, .w = 1, .h = 1 }), .{});
    s.endFrame();
    try expect(s.isFocused(2));
    // A real fallback replaces the preference. Later draws must not steal focus.
    s.beginFrame();
    s.endFrame();
    s.beginFrame();
    try s.register(1, c, .{});
    s.endFrame();
    s.beginFrame();
    try s.register(1, c, .{});
    try s.register(2, c.view(.{ .x = 1, .w = 1, .h = 1 }), .{});
    s.endFrame();
    try expect(s.isFocused(1));
}

test "nested scopes trap mouse and tab, restore focus, and never leak a callback" {
    var grid = try core.Grid.init(std.testing.allocator, 24, 8);
    defer grid.deinit();
    const c = grid.canvas();
    var regions: [8]Region = undefined;
    var scopes: [2]Scope = undefined;
    var s = Scene.init(&regions, &scopes);
    s.beginFrame();
    try s.register(1, c, .{});
    try s.register(2, c.view(.{ .x = 1, .w = 1, .h = 1 }), .{});
    try s.register(10, c.view(.{ .x = 4, .w = 15, .h = 6 }), .{ .scope = 100, .focusable = false });
    try s.register(11, c.view(.{ .x = 4, .y = 2, .w = 3, .h = 1 }), .{ .parent = 10 });
    try s.register(12, c.view(.{ .x = 10, .y = 2, .w = 4, .h = 1 }), .{ .parent = 10 });
    try s.register(20, c, .{ .scope = 200 });
    s.endFrame();
    try expect(s.focus(2));
    try expect(s.capture(1));
    try s.push(100);
    try expect(s.isFocused(11) and s.captured_id == null and !s.focus(2));
    var rec = Recorder{};
    try expect(s.dispatch(mouse(1, 1, .press), &rec, Recorder.receive));
    try expect(rec.len == 0 and s.hit(1, 1) == null);
    try expect(s.dispatch(mouse(11, 2, .press), &rec, Recorder.receive));
    try expect(s.isFocused(12) and rec.len == 2);
    try s.push(200);
    try std.testing.expectError(error.ScopesFull, s.push(300));
    try std.testing.expectError(error.DuplicateScope, s.push(100));
    try expect(s.isFocused(20) and s.traverse(false) and s.isFocused(20));
    try expect(s.pop() == 200 and s.isFocused(12));
    try expect(s.pop() == 100 and s.isFocused(2) and s.pop() == null);
    try s.push(400);
    rec.reset();
    try expect(s.dispatch(.{ .key = .{ .code = .enter } }, &rec, Recorder.receive) and rec.len == 0);
    try expect(s.pop() == 400 and s.isFocused(2));
}

test "an interrupted capture cannot send held motion or release to a replacement" {
    var grid = try core.Grid.init(std.testing.allocator, 8, 1);
    defer grid.deinit();
    const c = grid.canvas();
    const Cause = enum { removed, clipped, disabled, open, close, blur };
    for (std.enums.values(Cause)) |cause| {
        var regions: [2]Region = undefined;
        var scopes: [1]Scope = undefined;
        var s = Scene.init(&regions, &scopes);
        if (cause == .close) try s.push(1);
        s.beginFrame();
        try s.register(1, c, .{ .scope = s.activeScope() });
        s.endFrame();
        var rec = Recorder{};
        _ = s.dispatch(mouse(0, 0, .press), &rec, Recorder.receive);
        try expect(s.captured_id == 1);
        if (cause == .blur) _ = s.dispatch(.{ .focus = false }, &rec, Recorder.receive);
        s.beginFrame();
        switch (cause) {
            .removed, .blur => {},
            .clipped => try s.register(1, c.view(.{}), .{}),
            .disabled => try s.register(1, c.view(.{ .x = 4, .w = 4, .h = 1 }), .{ .disabled = true }),
            .open => try s.push(1),
            .close => try expect(s.pop() == 1),
        }
        try s.register(2, c.view(.{ .w = 4, .h = 1 }), .{ .scope = s.activeScope() });
        s.endFrame();
        try expect(s.captured_id == null and s.hit(0, 0) == 2);
        rec.reset();
        try expect(s.dispatch(mouse(0, 0, .move), &rec, Recorder.receive));
        try expect(rec.len == 0);
        // Hover and wheel still reach the current surface.
        _ = s.dispatch(.{ .mouse = .{ .kind = .move, .button = .none, .x = 0, .y = 0 } }, &rec, Recorder.receive);
        _ = s.dispatch(.{ .mouse = .{ .kind = .press, .button = .wheel_up, .x = 0, .y = 0 } }, &rec, Recorder.receive);
        try expect(rec.len == 2 and rec.events[0].target == 2 and rec.events[1].target == 2);
        var up = mouse(0, 0, .release);
        if (cause == .blur) up.mouse.button = .none;
        try expect(s.dispatch(up, &rec, Recorder.receive));
        try expect(rec.len == 2);
        _ = s.dispatch(mouse(0, 0, .press), &rec, Recorder.receive);
        try expect(s.captured_id == 2);
        // A lost release cannot block the next press and drag.
        s.cancelCapture();
        _ = s.dispatch(mouse(1, 0, .press), &rec, Recorder.receive);
        _ = s.dispatch(mouse(7, 0, .move), &rec, Recorder.receive);
        _ = s.dispatch(mouse(7, 0, .release), &rec, Recorder.receive);
        try expect(rec.len == 6 and rec.events[4].target == 2 and rec.events[5].target == 2);
        try expect(rec.events[5].local == null and s.captured_id == null);
    }
}

test "relative coordinates, capture outside, release, wheel routing, and ancestor bubbling" {
    var grid = try core.Grid.init(std.testing.allocator, 30, 12);
    defer grid.deinit();
    const c = grid.canvas();
    var regions: [4]Region = undefined;
    var s = Scene.init(&regions, &.{});
    s.beginFrame();
    try s.register(1, c, .{});
    try s.register(2, c.view(.{ .x = 4, .y = 2, .w = 16, .h = 7 }), .{ .parent = 1 });
    try s.register(3, c.view(.{ .x = 2, .y = 4, .w = 12, .h = 4 }), .{ .parent = 2, .focusable = false });
    s.endFrame();
    try expect(s.hit(3, 4) == 1 and s.hit(4, 4) == 3 and s.hit(30, 4) == null);
    var rec = Recorder{ .stop_at = 2 };
    try expect(s.dispatch(mouse(5, 5, .press), &rec, Recorder.receive));
    try expect(rec.len == 2 and s.captured_id == 3 and s.isFocused(2));
    try expect(rec.events[0].target == 3 and rec.events[0].local.?.x == 3 and rec.events[0].local.?.y == 1);
    try expect(rec.events[1].target == 3 and rec.events[1].current == 2 and rec.events[1].local.?.x == 1);
    rec.reset();
    try expect(s.dispatch(mouse(std.math.maxInt(usize), 0, .move), &rec, Recorder.receive));
    try expect(rec.events[0].local == null and rec.events[0].clamped.?.x == 11 and rec.events[0].clamped.?.y == 0);
    rec.reset();
    _ = s.dispatch(.{ .mouse = .{ .kind = .press, .button = .wheel_up, .x = 0, .y = 0 } }, &rec, Recorder.receive);
    try expect(rec.events[0].target == 1 and s.captured_id == 3 and s.isFocused(2));
    rec.reset();
    try expect(s.dispatch(mouse(0, 0, .release), &rec, Recorder.receive));
    try expect(s.captured_id == null and rec.events[0].current == 3);
    rec.reset();
    _ = s.dispatch(mouse(0, 0, .move), &rec, Recorder.receive);
    try expect(rec.events[0].target == 1);
    try expect(s.capture(3));
    _ = s.dispatch(.{ .focus = false }, &rec, Recorder.receive);
    try expect(s.captured_id == null);
    try expect(s.capture(2));
    s.beginFrame();
    try s.register(2, c, .{ .hidden = true });
    s.endFrame();
    try expect(s.captured_id == null);
}
test "registration is bounded, parent tree cannot cycle, disabled controls block hit-through" {
    var grid = try core.Grid.init(std.testing.allocator, 24, 8);
    defer grid.deinit();
    const c = grid.canvas();
    var regions: [4]Region = undefined;
    var s = Scene.init(&regions, &.{});
    try std.testing.expectError(error.FrameNotStarted, s.register(1, c, .{}));
    try std.testing.expectError(error.DuplicateScope, s.push(0));
    try std.testing.expectError(error.ScopesFull, s.push(1));
    s.beginFrame();
    try std.testing.expectError(error.UnknownParent, s.register(7, c, .{ .parent = 7 }));
    try s.register(1, c, .{});
    try std.testing.expectError(error.DuplicateId, s.register(1, c, .{}));
    try std.testing.expectError(error.CrossScope, s.register(8, c, .{ .parent = 1, .scope = 99 }));
    try s.register(2, c.view(.{ .w = 3, .h = 8 }), .{ .disabled = true });
    try s.register(3, c, .{ .hidden = true });
    try s.register(4, c, .{ .pointer = false });
    try std.testing.expectError(error.RegionsFull, s.register(5, c, .{}));
    s.endFrame();
    try expect(s.hit(1, 1) == null and s.hit(4, 1) == 1);
    try expect(!s.capture(4));
}
test "scope change in a child handler ends dispatch immediately" {
    var grid = try core.Grid.init(std.testing.allocator, 24, 8);
    defer grid.deinit();
    const c = grid.canvas();
    var regions: [2]Region = undefined;
    var scopes: [1]Scope = undefined;
    var s = Scene.init(&regions, &scopes);
    s.beginFrame();
    try s.register(1, c, .{ .focusable = false });
    try s.register(2, c, .{ .parent = 1 });
    s.endFrame();
    const Handler = struct {
        fn receive(scene: *Scene, msg: Routed) bool {
            std.debug.assert(msg.current == 2);
            scene.push(9) catch unreachable;
            return false;
        }
    };
    try expect(s.dispatch(.{ .key = .{ .code = .enter } }, &s, Handler.receive));
    try expect(s.activeScope() == 9);
    s.beginFrame();
    try s.register(3, c, .{ .scope = 9 });
    s.endFrame();
    try expect(s.isFocused(3));
    try expect(s.pop() == 9);
    s.beginFrame();
    try s.register(1, c, .{});
    try s.register(2, c, .{});
    s.endFrame();
    try expect(s.isFocused(2));
}
test "modal and popover geometry respect subviews, narrow screens and wide glyphs" {
    var grid = try core.Grid.init(std.testing.allocator, 30, 15);
    defer grid.deinit();
    const c = grid.canvas();
    _ = c.text(1, 1, "海", .{ .fg = 0xabcdef });
    _ = c.text(6, 1, "👩‍💻", .{ .fg = 0xabcdef });
    const v = c.view(.{ .x = 2, .y = 1, .w = 24, .h = 13 });
    const dialog = modal(v, "Confirm", .{ .width = 12, .height = 7 });
    try expect(dialog.frame.ox == 8 and dialog.frame.oy == 4 and dialog.body.w == 10 and dialog.body.h == 5);
    try expect(c.get(1, 1).style.fg == 0xabcdef and c.get(2, 1).style.fg == 0xabcdef);
    try expect(c.get(6, 1).tail.a == 0x200d and c.get(6, 1).style.fg != 0xabcdef and c.get(6, 1).style.fg == c.get(7, 1).style.fg);
    const bottom = v.view(.{ .x = 22, .y = 11, .w = 2, .h = 1 });
    const menu = popover(v, bottom, "Pick", .{ .width = 9, .height = 5 });
    try expect(menu.frame.ox == 17 and menu.frame.oy == 7);
    const top = v.view(.{ .x = 5, .w = 2, .h = 1 });
    const flipped = popover(v, top, "Other", .{ .width = 8, .height = 6, .prefer_above = true, .align_end = true });
    try expect(flipped.frame.oy == 2 and flipped.frame.ox == 2);
    const no_space = popover(v, v, "Empty", .{});
    try expect(no_space.frame.h == 0 and no_space.body.w <= v.w);
    const tiny = modal(v.view(.{ .w = 1, .h = 1 }), "Tiny", .{});
    try expect(tiny.frame.w == 1 and tiny.body.w == 0);
    const empty = popover(c, v.view(.{}), "", .{});
    try expect(empty.frame.w == 0 and empty.frame.h == 0);
}

test "button caption follows centered source glyphs through disabled layers and scopes" {
    var grid = try core.Grid.init(std.testing.allocator, 70, 6);
    defer grid.deinit();
    const c = grid.canvas().view(.{ .x = 60, .y = 1, .w = 8, .h = 4 });
    var regions: [7]Region = undefined;
    var scopes: [1]Scope = undefined;
    var s = Scene.init(&regions, &scopes);
    for ([_]Caption{ .full, .partial, .hidden }, 0..) |expected, n| {
        s.beginFrame();
        try s.register(1, c, .{});
        try expect(s.buttonCaption(1, "Delete") == .hidden);
        try s.register(2, c, .{ .pointer = false });
        try s.register(3, c, .{ .scope = 8 });
        try s.register(4, c.view(.{ .y = 2, .w = 8, .h = 2 }), .{});
        try s.register(5, c.view(.{ .x = 7, .w = 1, .h = 4 }), .{});
        if (n >= 1) try s.register(6, c.view(.{ .x = 1, .y = 1, .w = 3, .h = 1 }), .{ .disabled = true });
        if (n >= 2) try s.register(7, c.view(.{ .x = 4, .y = 1, .w = 3, .h = 1 }), .{ .disabled = true });
        s.endFrame();
        try expect(s.hit(60, 2) == 1);
        try expect(s.buttonCaption(1, "Delete") == expected);
        try expect(s.buttonCaption(1, " 👩‍💻 ") == if (n == 0) Caption.full else Caption.hidden);
        try expect(s.buttonCaption(2, "Delete") == .hidden);
        try expect(s.buttonCaption(3, "Delete") == .hidden);
        try expect(s.buttonCaption(6, "x") == .hidden);
    }
    try s.push(8);
    try expect(s.buttonCaption(3, "Delete") == .full);
    s.invalidate();
    try expect(s.buttonCaption(3, "Delete") == .hidden);
}

test "button caption distinguishes truncation from an ellipsis or incomplete glyph" {
    var grid = try core.Grid.init(std.testing.allocator, 8, 3);
    defer grid.deinit();
    const c = grid.canvas();
    var regions: [2]Region = undefined;
    var s = Scene.init(&regions, &.{});
    for (1..4) |width| {
        s.beginFrame();
        const strip = c.view(.{ .w = width, .h = 1 });
        try s.register(1, strip, .{});
        s.endFrame();
        widgets.buttonState(strip, "削除", .normal, .{});
        try expect(strip.get(0, 0).cp == if (width == 1) @as(u21, '…') else '削');
        try expect(s.buttonCaption(1, "削除") == if (width == 1) Caption.hidden else Caption.partial);
        try expect(s.buttonCaption(1, "Delete") == .partial);
        try expect(s.buttonCaption(1, "é") == .full);
        try expect(s.buttonCaption(1, "  ") == .hidden);
    }
    s.beginFrame();
    try s.register(1, c.view(.{ .w = 3, .h = 1 }), .{});
    try s.register(2, c.view(.{ .w = 2, .h = 1 }), .{});
    s.endFrame();
    try expect(s.buttonCaption(1, "Delete") == .hidden); // Only the ellipsis survives.
    s.beginFrame();
    try s.register(1, c.view(.{ .x = 4, .w = 4, .h = 3 }), .{});
    try s.register(2, c, .{ .parent = 1 });
    s.endFrame();
    try expect(s.buttonCaption(2, "海") == .hidden); // Only the continuation cell survives.
    try expect(s.buttonCaption(2, "海風") == .partial);
    try expect(s.buttonCaption(2, "海風山川") == .partial);
    s.beginFrame();
    try s.register(1, c.view(.{ .w = 8, .h = 1 }), .{});
    try s.register(2, c, .{ .parent = 1 });
    s.endFrame();
    try expect(s.buttonCaption(2, "Delete") == .hidden);
}

test "combined sibling coverage drops focus and consumes interrupted drag before a replacement" {
    var grid = try core.Grid.init(std.testing.allocator, 130, 4);
    defer grid.deinit();
    const c = grid.canvas().view(.{ .x = 1, .y = 1, .w = 128, .h = 3 });
    var regions: [6]Region = undefined;
    var s = Scene.init(&regions, &.{});
    var rec = Recorder{};
    for (0..3) |frame| {
        s.beginFrame();
        try s.register(1, c, .{});
        try s.register(2, c.view(.{ .w = 63, .h = 3 }), .{ .disabled = true });
        try s.register(3, c.view(.{ .x = 63, .w = 65, .h = 2 }), .{ .disabled = true });
        try s.register(4, c.view(.{ .x = 63, .y = 2, .w = if (frame == 0) 64 else 65, .h = 1 }), .{ .disabled = true });
        try s.register(5, c, .{ .hidden = frame < 2 });
        s.endFrame();
        switch (frame) {
            0 => {
                try expect(s.isFocused(1) and s.hit(128, 3) == 1);
                _ = s.dispatch(mouse(128, 3, .press), &rec, Recorder.receive);
                try expect(s.captured_id == 1);
                rec.reset();
            },
            1 => {
                try expect(!s.focus(1) and !s.capture(1) and s.captured_id == null);
                try expect(s.focused_id == null and !s.traverse(false));
                _ = s.dispatch(.{ .key = .{ .code = .enter } }, &rec, Recorder.receive);
                try expect(rec.len == 0);
            },
            2 => {
                try expect(s.isFocused(5) and !s.focus(1));
                try expect(s.dispatch(mouse(128, 3, .move), &rec, Recorder.receive));
                try expect(s.dispatch(mouse(128, 3, .release), &rec, Recorder.receive));
                try expect(rec.len == 0);
                _ = s.dispatch(mouse(128, 3, .press), &rec, Recorder.receive);
                try expect(rec.events[0].target == 5);
            },
            else => unreachable,
        }
    }
}

test "exposed clipped grandchildren keep parents reachable through a transparent container" {
    var grid = try core.Grid.init(std.testing.allocator, 8, 1);
    defer grid.deinit();
    const c = grid.canvas();
    const right = c.view(.{ .x = 4, .w = 4, .h = 1 });
    var regions: [7]Region = undefined;
    var s = Scene.init(&regions, &.{});
    for ([_]bool{ false, true }) |covered| {
        s.beginFrame();
        try s.register(1, c, .{});
        try s.register(2, right, .{});
        try s.register(3, c, .{ .parent = 2, .pointer = false, .focusable = false });
        try s.register(4, c, .{ .parent = 3 });
        try s.register(5, right, .{ .hidden = !covered });
        try s.register(6, c, .{ .parent = 2, .pointer = false });
        s.endFrame();
        try expect(s.hit(0, 0) == 1 and s.hit(4, 0) == (if (covered) @as(Id, 5) else 4));
        try expect(s.focus(6) and !s.capture(6));
        if (covered) {
            var rec = Recorder{};
            _ = s.dispatch(.{ .key = .{ .code = .enter } }, &rec, Recorder.receive);
            try expect(rec.len == 1 and rec.events[0].current == 6);
            try expect(!s.focus(2) and !s.focus(4) and !s.capture(2));
            try expect(s.traverse(true) and s.isFocused(5));
            try expect(s.traverse(true) and s.isFocused(1));
        } else {
            try expect(s.focus(2) and s.capture(2));
            try expect(s.traverse(false) and s.isFocused(4));
            var rec = Recorder{};
            _ = s.dispatch(.{ .key = .{ .code = .enter } }, &rec, Recorder.receive);
            try expect(rec.len == 3 and rec.events[2].current == 2);
        }
    }
}

test "prebuilt and redrawn modal scopes classify only their own layers before restoring focus" {
    var grid = try core.Grid.init(std.testing.allocator, 8, 1);
    defer grid.deinit();
    const c = grid.canvas();
    var regions: [5]Region = undefined;
    var scopes: [2]Scope = undefined;
    var s = Scene.init(&regions, &scopes);
    s.beginFrame();
    try s.register(1, c, .{});
    try s.register(2, c, .{ .scope = 10 });
    try s.register(3, c, .{ .scope = 10 });
    try s.register(4, c, .{ .scope = 20 });
    s.endFrame();
    try expect(s.isFocused(1));
    try s.push(10);
    try expect(s.isFocused(3) and !s.focus(2));
    try s.push(20);
    try expect(s.isFocused(4));
    s.beginFrame();
    try s.register(1, c, .{});
    try s.register(3, c, .{ .scope = 10 });
    try s.register(4, c, .{ .scope = 20 });
    try s.register(2, c, .{ .scope = 10 });
    try s.register(5, c, .{ .disabled = true });
    s.endFrame();
    try expect(s.isFocused(4));
    try expect(s.pop() == 20 and s.isFocused(2) and !s.focus(3));
    try expect(s.pop() == 10 and s.focused_id == null and s.hit(0, 0) == null);
}

test "coverage at both grid axis limits includes the last cell" {
    const max = core.Grid.max_axis;
    for ([_]usize{ max, 1 }, [_]usize{ 1, max }) |w, h| {
        var grid = try core.Grid.init(std.testing.allocator, w, h);
        defer grid.deinit();
        const c = grid.canvas();
        var regions: [3]Region = undefined;
        var s = Scene.init(&regions, &.{});
        s.beginFrame();
        try s.register(1, c, .{});
        try s.register(2, c.view(.{ .w = @max(1, w - 1), .h = @max(1, h - 1) }), .{});
        try s.register(3, c.view(.{ .x = w - 1, .y = h - 1, .w = 1, .h = 1 }), .{});
        s.endFrame();
        try expect(!s.focus(1) and s.isFocused(2) and s.hit(w - 1, h - 1) == 3);
    }
}

test "a clipped choice cannot redirect Enter and restores unless the user navigates" {
    const t = std.testing;
    var g = try core.Grid.init(t.allocator, 14, 2);
    defer g.deinit();
    const c = g.canvas();
    var regions: [3]Region = undefined;
    var scopes: [1]Scope = undefined;
    var s = Scene.init(&regions, &scopes);
    var rec = Recorder{};
    const Form = struct {
        fn draw(scene: *Scene, view: Canvas, opts: Options) !void {
            scene.beginFrame();
            try scene.register(1, view.view(.{ .w = 14, .h = 1 }), .{});
            try scene.register(2, view.view(.{ .y = 1, .w = 14, .h = 1 }), opts);
            scene.endFrame();
        }
    };
    const small = c.view(.{ .w = 14, .h = 1 });
    try Form.draw(&s, c, .{});
    try t.expect(s.focus(2));
    for (0..3) |_| {
        try Form.draw(&s, small, .{});
        try t.expect(s.focused_id == null and s.suspended_id == 2);
        try t.expect(!s.focus(2));
        try t.expect(s.dispatch(.{ .key = .{ .code = .enter } }, &rec, Recorder.receive));
        try t.expect(s.dispatch(.{ .key = .{ .code = .char, .cp = ' ' } }, &rec, Recorder.receive));
        try t.expect(rec.len == 0);
    }
    try Form.draw(&s, c, .{});
    try t.expect(s.isFocused(2));
    for (0..3) |i| {
        try t.expect(s.focus(2));
        try Form.draw(&s, small, .{});
        switch (i) {
            0 => try t.expect(s.dispatch(.{ .key = .{ .code = .tab } }, &rec, Recorder.receive)),
            1 => try t.expect(s.dispatch(mouse(0, 0, .press), &rec, Recorder.receive)),
            2 => try t.expect(s.focus(1)),
            else => unreachable,
        }
        try Form.draw(&s, c, .{});
        try t.expect(s.isFocused(1) and s.suspended_id == null);
    }
    for ([_]Options{ .{ .disabled = true }, .{ .hidden = true }, .{ .focusable = false } }) |opts| {
        try Form.draw(&s, c, .{});
        try t.expect(s.focus(2));
        try Form.draw(&s, small, opts);
        try t.expect(s.isFocused(1));
    }
}

test "spatial focus follows painted geometry, skips covered controls and does not wrap" {
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 32, 12);
    defer grid.deinit();
    const c = grid.canvas();
    var regions: [13]Region = undefined;
    var scopes: [1]Scope = undefined;
    var s = Scene.init(&regions, &scopes);
    s.beginFrame();
    try s.register(0, c.view(.{ .x = 1, .y = 4, .w = 5, .h = 3 }), .{});
    try s.register(1, c.view(.{ .x = 6, .y = 3, .w = 1, .h = 1 }), .{});
    try s.register(2, c.view(.{ .x = 6, .y = 4, .w = 2, .h = 2 }), .{});
    try s.register(3, c.view(.{ .x = 6, .y = 4, .w = 1, .h = 2 }), .{ .disabled = true });
    try s.register(4, c.view(.{ .x = 7, .y = 4, .w = 1, .h = 2 }), .{ .focusable = false });
    try s.register(5, c.view(.{ .x = 8, .y = 4, .w = 1, .h = 2 }), .{ .spatial = false });
    try s.register(6, c.view(.{ .x = 23, .y = 4, .w = 50, .h = 1 }), .{});
    try s.register(7, c.view(.{ .x = 23, .y = 5, .w = 9, .h = 1 }), .{});
    try s.register(8, c.view(.{ .x = 23, .y = 6, .w = 9, .h = 1 }), .{});
    try s.register(9, c.view(.{ .x = 22, .y = 4, .w = 1, .h = 3 }), .{ .scope = 1 });
    try s.register(10, c.view(.{ .x = 21, .y = 4, .w = 1, .h = 3 }), .{ .scope = 1 });
    try t.expect(s.neighbor(.right) == null and !s.moveFocus(.right));
    s.endFrame();
    try t.expect(s.neighbor(.right) == 7 and s.isFocused(0));
    try t.expect(s.neighbor(.up) == 1 and s.neighbor(.down) == null);
    try t.expect(!s.moveFocus(.tab) and !s.moveFocus(.left));
    try t.expect(s.moveFocus(.right) and s.isFocused(7));
    try t.expect(!s.moveFocus(.right) and s.neighbor(.up) == 6 and s.neighbor(.down) == 8);
    try t.expect(s.moveFocus(.left) and s.isFocused(0));
    try t.expect(s.focus(5) and s.neighbor(.right) == null and s.traverse(false));
    try t.expect(s.isFocused(6));
    try s.push(1);
    try t.expect(s.neighbor(.right) == null and s.moveFocus(.left) and s.isFocused(10));
    try t.expect(s.pop() == 1 and s.isFocused(6));
    s.invalidate();
    try t.expect(s.neighbor(.left) == null and !s.moveFocus(.down));
}

test "spatial focus ranks diagonals using parent clips and stable ties" {
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 32, 12);
    defer grid.deinit();
    const c = grid.canvas();
    var regions: [6]Region = undefined;
    var s = Scene.init(&regions, &.{});
    s.beginFrame();
    try s.register(10, c.view(.{ .x = 1, .y = 5, .w = 2, .h = 2 }), .{});
    try s.register(42, c.view(.{ .x = 5, .y = 2, .w = 2, .h = 2 }), .{});
    try s.register(1, c.view(.{ .x = 5, .y = 8, .w = 2, .h = 2 }), .{});
    try s.register(2, c.view(.{ .x = 3, .w = 2, .h = 1 }), .{ .focusable = false });
    try s.register(3, c.view(.{ .x = 3, .w = 2, .h = 9 }), .{ .parent = 2 });
    // Horizontal overlap with the source disqualifies a nearer center.
    try s.register(4, c.view(.{ .x = 2, .y = 4, .w = 2, .h = 1 }), .{});
    s.endFrame();
    try t.expect(s.neighbor(.right) == 42);
    try t.expect(s.neighbor(.up) == 4);
    try t.expect(s.neighbor(.down) == 1);
    try t.expect(s.capture(10) and s.neighbor(.right) == 42 and s.captured_id == 10);
}

test "scoped frames track replacements and skips like a stack, including empty ancestors" {
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 2, 1);
    defer grid.deinit();
    const c = grid.canvas();
    var regions: [2]Region = undefined;
    var storage: [4]Scope = undefined;
    var s = Scene.init(&regions, &storage);

    // A frame may close multiple dialogs, replace an ancestor and open a
    // child before its parent ever painted. Reuse button IDs at every level.
    var chosen = [_]Id{1} ** 5;
    var previous = [_]Id{0} ** 4;
    var depth: usize = 0;
    var rng = std.Random.DefaultPrng.init(202612);
    const rand = rng.random();
    for (0..2048) |i| {
        var path: [4]Id = undefined;
        const next = rand.uintLessThan(usize, 5);
        for (path[0..next], 0..) |*id, j| id.* = 2 * j + 1 + @as(usize, rand.int(u1));
        var common: usize = 0;
        while (common < @min(next, depth) and path[common] == previous[common]) common += 1;
        @memset(chosen[common + 1 ..], 1);
        if (i % 13 == 0) s.invalidate();
        const changed = try s.beginScopedFrame(path[0..next]);
        try t.expectEqual(common != next or common != depth, changed);
        try t.expectEqual(if (next == 0) root_scope else path[next - 1], s.activeScope());
        for (0..2) |x| {
            try s.register(x + 1, c.view(.{ .x = x, .w = 1, .h = 1 }), .{ .scope = s.activeScope() });
        }
        s.endFrame();
        try t.expectEqual(chosen[next], s.focused_id.?);
        chosen[next] = 1 + @as(usize, rand.int(u1));
        try t.expect(s.focus(chosen[next]));
        @memcpy(previous[0..next], path[0..next]);
        depth = next;

        if (i % 7 == 0) {
            try t.expectError(error.DuplicateScope, s.beginScopedFrame(&.{ 9, 10, 9 }));
            try t.expect(!s.building and s.len == 0 and s.focused_id == null);
            try t.expectEqual(next, s.depth);
            try t.expectError(error.ScopesFull, s.beginScopedFrame(&.{ 1, 2, 3, 4, 5 }));
            try t.expectError(error.DuplicateScope, s.beginScopedFrame(&.{0}));
            try t.expectEqual(next, s.depth);
        }
    }
}
