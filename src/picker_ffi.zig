//! Owned single and multi selection shared by all hosts.
const std = @import("std");
const builtin = @import("builtin");
const allocator = if (builtin.target.cpu.arch.isWasm()) std.heap.wasm_allocator else if (builtin.is_test) std.testing.allocator else std.heap.page_allocator;
const failed = std.math.maxInt(u32);
const Context = @import("ffi.zig").Context;
const draw = @import("abi_draw.zig");
const workspace = @import("workspace_ffi.zig");
const Rect = draw.Rect;
const Theme = draw.Theme;
const theme = draw.theme;
const canvas = draw.canvas;
const Picker = @import("picker.zig").Picker;
const MultiPicker = @import("multi_picker.zig");
const confirmed = 131076;

const OwnedPicker = struct {
    arena: std.heap.ArenaAllocator,
    value: union(enum) { single: Picker, multi: MultiPicker },
    scratch: [2048]u8,
    surface: @import("ffi.zig").SurfaceRef,

    fn invalidateView(self: *OwnedPicker) void {
        switch (self.value) {
            inline else => |*p| p.invalidateView(),
        }
        self.surface.bind(null);
    }

    fn bind(self: *OwnedPicker, ctx: *Context) void {
        if (self.surface.life != null and !self.surface.matches(ctx)) self.invalidateView();
        self.surface.bind(ctx);
    }

    fn picker(self: *const OwnedPicker) *const Picker {
        return switch (self.value) {
            .single => |*p| p,
            .multi => |*m| &m.picker,
        };
    }

    fn init(bytes: []const u8, multiple: bool) !*OwnedPicker {
        const count = std.mem.count(u8, bytes, "\x00");
        if (count > 131072 or (bytes.len != 0 and bytes[bytes.len - 1] != 0) or
            !std.unicode.utf8ValidateSlice(bytes)) return error.InvalidLabels;
        const self = try allocator.create(OwnedPicker);
        errdefer allocator.destroy(self);
        self.surface = .{};
        self.arena = std.heap.ArenaAllocator.init(allocator);
        errdefer self.arena.deinit();
        const mem = self.arena.allocator();
        const labels = try mem.alloc([]const u8, count);
        const copy = try mem.dupe(u8, bytes);
        var it = std.mem.splitScalar(u8, copy, 0);
        for (labels) |*label| label.* = it.next().?;
        const base = try Picker.init(labels, try mem.alloc(usize, count), &self.scratch);
        self.value = if (multiple)
            .{ .multi = try MultiPicker.fromPicker(base, try mem.alloc(u8, MultiPicker.bytesFor(count))) }
        else
            .{ .single = base };
        return self;
    }
};

export fn tidal_picker_create(bytes: ?[*]const u8, len: u32) ?*OwnedPicker {
    return create(bytes, len, false);
}

export fn tidal_picker_create_multi(bytes: ?[*]const u8, len: u32) ?*OwnedPicker {
    return create(bytes, len, true);
}

fn create(bytes: ?[*]const u8, len: u32, multiple: bool) ?*OwnedPicker {
    if (len > 16 << 20) return null;
    const packed_labels = if (len == 0) "" else (bytes orelse return null)[0..len];
    return OwnedPicker.init(packed_labels, multiple) catch null;
}

export fn tidal_picker_destroy(handle: ?*OwnedPicker) void {
    const self = handle orelse return;
    self.surface.bind(null);
    self.arena.deinit();
    allocator.destroy(self);
}

export fn tidal_picker_reset(handle: ?*OwnedPicker) void {
    const self = handle orelse return;
    switch (self.value) {
        inline else => |*p| p.reset(),
    }
}

export fn tidal_picker_count(handle: ?*const OwnedPicker) u32 {
    const self = handle orelse return 0;
    return @intCast(self.picker().count);
}

export fn tidal_picker_selected(handle: ?*const OwnedPicker) u32 {
    const self = handle orelse return 0;
    return @intCast((self.picker().selected() orelse return 0) + 1);
}

export fn tidal_picker_confirmation(handle: ?*const OwnedPicker) u32 {
    const self = handle orelse return 0;
    const state = switch (self.value) {
        inline else => |*p| p.confirmation(),
    };
    // Match invalidateView without mutating a read-only query.
    if (state != .pending_paste and state != .rejected and !self.surface.current())
        return @intFromEnum(Picker.Confirmation.stale);
    return @intFromEnum(state);
}

export fn tidal_picker_query(handle: ?*const OwnedPicker, out: ?[*]u8, capacity: u32) u32 {
    const self = handle orelse return failed;
    const s = self.picker().query();
    if (capacity >= s.len) if (out) |ptr| {
        @memcpy(ptr[0..s.len], s);
    };
    return @intCast(s.len);
}

pub const eventFromWords = @import("abi_input.zig").eventFromWords;

export fn tidal_picker_event(handle: ?*OwnedPicker, in: ?*const [6]u32) u32 {
    const self = handle orelse return failed;
    const event = eventFromWords(in) orelse return failed;
    if (!self.surface.current()) self.invalidateView();
    if (self.value == .multi) return switch (self.value.multi.handle(event)) {
        .ignored => 0,
        .changed => 1,
        .cancelled => 2,
        .rejected => 3,
        .confirmed => confirmed,
    };
    return switch (self.value.single.handle(event)) {
        .ignored => 0,
        .changed => 1,
        .cancelled => 2,
        .rejected => 3,
        .chosen => |i| @intCast(4 + i),
    };
}

export fn tidal_picker_draw(handle: ?*OwnedPicker, ctx: ?*Context, area: ?*const Rect, focused: u32, colors: ?*const Theme) u32 {
    const self = handle orelse return 0;
    if (focused > 1) return 0;
    const c = canvas(ctx, area) orelse return 0;
    self.bind(ctx.?);
    switch (self.value) {
        inline else => |*p| p.drawFocused(c, theme(colors), focused == 1),
    }
    return 1;
}

export fn tidal_picker_draw_styled(handle: ?*OwnedPicker, ctx: ?*Context, area: ?*const Rect, sys: ?*const workspace.System, bits: u32) u32 {
    const self = handle orelse return 0;
    const state = draw.checkedState(bits) orelse return 0;
    if (state.hovered or state.selected or state.pressed) return 0;
    const rect = workspace.bounds(area) orelse return 0;
    const c = (ctx orelse return 0).renderer.canvas().view(rect);
    const system = workspace.System.read(sys) orelse return 0;
    self.bind(ctx.?);
    switch (self.value) {
        inline else => |*p| p.drawStyled(c, &system, state),
    }
    return 1;
}

export fn tidal_picker_checked(handle: ?*const OwnedPicker, out: ?[*]u32, capacity: u32) u32 {
    const self = handle orelse return failed;
    if (self.value != .multi) return failed;
    const m = &self.value.multi;
    if (capacity >= m.total) if (out) |ptr| {
        var it = m.checked();
        for (ptr[0..m.total]) |*i| i.* = @intCast(it.next().?);
    };
    return @intCast(m.total);
}

export fn tidal_picker_is_checked(handle: ?*const OwnedPicker, index: u32) u32 {
    const self = handle orelse return failed;
    if (self.value != .multi or index >= self.picker().labels.len) return failed;
    return @intFromBool(self.value.multi.isChecked(index));
}

export fn tidal_picker_set_checked(handle: ?*OwnedPicker, index: u32, value: u32) u32 {
    const self = handle orelse return 0;
    if (self.value != .multi or value > 1) return 0;
    return @intFromBool(self.value.multi.setChecked(index, value == 1));
}

export fn tidal_picker_set_review_enabled(handle: ?*OwnedPicker, enabled: u32) u32 {
    const self = handle orelse return 0;
    if (self.value != .multi or enabled > 1) return 0;
    self.value.multi.setReviewEnabled(enabled == 1);
    return 1;
}

export fn tidal_picker_reviewing(handle: ?*const OwnedPicker) u32 {
    const self = handle orelse return 0;
    return @intFromBool(self.value == .multi and self.value.multi.reviewing());
}

fn dispatch(handle: *OwnedPicker, words: [6]u32) u32 {
    var v: [6]u32 = undefined;
    for (words, 0..) |word, i| v[i] = std.mem.nativeToLittle(u32, word);
    return tidal_picker_event(handle, &v);
}

test "owned native picker rejects malformed data and invalid event codes without changing state" {
    const t = std.testing;
    try t.expect(tidal_picker_create("abc", 3) == null);
    try t.expect(tidal_picker_create("\xff\x00", 2) == null);
    try t.expect(tidal_picker_create(null, 1) == null);
    try t.expect(tidal_picker_create(null, 1 << 25) == null);
    const p = tidal_picker_create(null, 0).?;
    defer tidal_picker_destroy(p);
    try t.expectEqual(0, tidal_picker_count(p));
    try t.expectEqual(0, tidal_picker_selected(p));
    for ([_][6]u32{
        .{ 1, 28, 0, 0, 0, 0 },  .{ 1, 0, 0xd800, 0, 0, 0 }, .{ 2, 0, 3, 0, 0, 0 },
        .{ 2, 8, 0, 0, 0, 0 },   .{ 3, 0, 99, 0, 0, 0 },     .{ 5, 0, 256, 0, 0, 0 },
        .{ 1, 0, 'j', 8, 0, 0 }, .{ 9, 0, 0, 0, 0, 0 },
    }) |invalid| try t.expectEqual(failed, dispatch(p, invalid));
    try t.expectEqual(0, tidal_picker_query(p, null, 0));
}

test "native picker preserves duplicates, copies bytes and records clicks in screen coordinates" {
    const t = std.testing;
    var labels = "one\x00海\x00two\x00海\x00".*;
    const p = tidal_picker_create(&labels, labels.len).?;
    defer tidal_picker_destroy(p);
    @memset(&labels, 0);
    try t.expectEqual(1, dispatch(p, .{ 1, 0, '海', 0, 0, 0 }));
    try t.expectEqual(2, tidal_picker_count(p));
    try t.expectEqual(2, tidal_picker_selected(p));
    var small = [_]u8{ 42, 42, 42 };
    try t.expectEqual(3, tidal_picker_query(p, &small, 2));
    try t.expectEqual(42, small[0]);
    try t.expectEqual(3, tidal_picker_query(p, &small, 3));
    try t.expectEqualStrings("海", &small);
    var ctx = Context{ .renderer = try @import("renderer.zig").Renderer.init(t.allocator, 40, 12), .output = std.ArrayList(u8).init(t.allocator) };
    defer ctx.renderer.deinit();
    const r = Rect{ .x = 7, .y = 3, .w = 20, .h = 6 };
    try t.expectEqual(1, tidal_picker_draw(p, &ctx, &r, 1, null));
    try t.expectEqual(1, dispatch(p, .{ 2, 0, 0, 0, 10, 5 }));
    try t.expectEqual(4, tidal_picker_selected(p));
    try t.expectEqual(4 + 3, dispatch(p, .{ 1, 1, 0, 0, 0, 0 }));
    tidal_picker_reset(p);
    try t.expectEqual(4, tidal_picker_count(p));
    try t.expectEqual(1, tidal_picker_selected(p));
}

test "multi selection copies complete, ordered results to a sufficient destination" {
    const t = std.testing;
    const labels = "same\x00京\x00same\x00";
    const single = tidal_picker_create(labels, labels.len).?;
    defer tidal_picker_destroy(single);
    const p = tidal_picker_create_multi(labels, labels.len).?;
    defer tidal_picker_destroy(p);
    try t.expectEqual(failed, tidal_picker_checked(single, null, 0));
    try t.expectEqual(failed, tidal_picker_is_checked(single, 0));
    try t.expectEqual(0, tidal_picker_set_checked(single, 0, 1));
    try t.expectEqual(failed, tidal_picker_checked(null, null, 0));
    try t.expectEqual(failed, tidal_picker_is_checked(p, 3));
    try t.expectEqual(0, tidal_picker_set_checked(p, 3, 1));
    try t.expectEqual(0, tidal_picker_set_checked(p, 0, 2));
    try t.expectEqual(1, tidal_picker_set_checked(p, 2, 1));
    try t.expectEqual(1, tidal_picker_is_checked(p, 2));
    try t.expectEqual(1, tidal_picker_set_checked(p, 0, 1));
    try t.expectEqual(1, dispatch(p, .{ 1, 0, '京', 0, 0, 0 }));
    try t.expectEqual(confirmed, dispatch(p, .{ 1, 1, 0, 0, 0, 0 }));
    try t.expectEqual(2, tidal_picker_checked(p, null, 0));
    var out = [_]u32{ 97, 97, 97 };
    try t.expectEqual(2, tidal_picker_checked(p, &out, 1));
    try t.expectEqual([_]u32{ 97, 97, 97 }, out);
    try t.expectEqual(2, tidal_picker_checked(p, &out, out.len));
    try t.expectEqual([_]u32{ 0, 2, 97 }, out);
    tidal_picker_reset(p);
    try t.expectEqual(0, tidal_picker_checked(p, &out, out.len));
    try t.expectEqual(confirmed, dispatch(p, .{ 1, 1, 0, 0, 0, 0 }));
    try t.expectEqual(1, tidal_picker_checked(p, &out, out.len));
    try t.expectEqual(0, out[0]);
}

test "styled picker validates system, state and bounds before changing cells or input" {
    const t = std.testing;
    var ctx = Context{ .renderer = try @import("renderer.zig").Renderer.init(t.allocator, 20, 6), .output = std.ArrayList(u8).init(t.allocator) };
    defer ctx.renderer.deinit();
    const c = ctx.renderer.canvas();
    const labels = "one\x00two\x00";
    const area = Rect{ .x = 2, .y = 1, .w = 32, .h = 4 };
    for ([_]bool{ false, true }) |multiple| {
        const p = create(labels, labels.len, multiple).?;
        defer tidal_picker_destroy(p);
        try t.expectEqual(1, tidal_picker_draw_styled(p, &ctx, &area, null, 4));
        const before = p.picker().area;
        try t.expect(c.get(2, 2).style.attrs.reverse and c.grid.text_cursor != null);
        const invalid = Rect{ .x = 8192, .y = 0, .w = 1, .h = 1 };
        try t.expectEqual(0, tidal_picker_draw_styled(p, &ctx, &invalid, null, 0));
        try t.expectEqual(0, tidal_picker_draw_styled(p, &ctx, null, null, 0));
        try t.expectEqual(0, tidal_picker_draw_styled(p, null, &area, null, 0));
        try t.expectEqual(0, tidal_picker_draw_styled(null, &ctx, &area, null, 0));
        for ([_]u32{ 1, 2, 8, 32, failed }) |bits|
            try t.expectEqual(0, tidal_picker_draw_styled(p, &ctx, &area, null, bits));
        for ([_]workspace.System{ .{ .flags = 8 }, .{ .count = 1 }, .{ .count = failed } }) |bad|
            try t.expectEqual(0, tidal_picker_draw_styled(p, &ctx, &area, &bad, 0));
        try t.expectEqual(before, p.picker().area);
        try t.expect(c.get(2, 2).style.attrs.reverse and c.grid.text_cursor != null);
        try t.expectEqual(1, tidal_picker_draw_styled(p, &ctx, &area, &.{}, 4 | 16));
        try t.expect(!c.get(2, 2).style.attrs.reverse and c.grid.text_cursor == null);
        try t.expectEqual(before, p.picker().area);
        try t.expectEqual(1, dispatch(p, .{ 2, 0, 0, 0, 4, 3 }));
        try t.expectEqual(2, tidal_picker_selected(p));
    }
}

test "confirmation is a read-only prediction, including stale and unreadable labels" {
    const t = std.testing;
    const labels = "海\x00海\x00";
    const p = tidal_picker_create(labels, labels.len).?;
    defer tidal_picker_destroy(p);
    var ctx = Context{ .renderer = try @import("renderer.zig").Renderer.init(t.allocator, 24, 4), .output = std.ArrayList(u8).init(t.allocator) };
    defer ctx.renderer.deinit();
    const compact = Rect{ .x = 1, .y = 1, .w = 18, .h = 1 };
    const enter = [6]u32{ 1, 1, 0, 0, 0, 0 };
    try t.expectEqual(0, tidal_picker_confirmation(null));
    // Headless use before the first paint is supported.
    try t.expectEqual(1, tidal_picker_confirmation(p));
    try t.expectEqual(4, dispatch(p, enter));
    try t.expectEqual(1, tidal_picker_draw(p, &ctx, &compact, 1, null));
    try t.expectEqual(1, dispatch(p, .{ 1, 6, 0, 0, 0, 0 }));
    for (0..3) |_| try t.expectEqual(6, tidal_picker_confirmation(p));
    try t.expectEqual(0, dispatch(p, enter));
    try t.expectEqual(1, tidal_picker_draw(p, &ctx, &compact, 1, null));
    try t.expectEqual(1, tidal_picker_confirmation(p));
    try t.expectEqual(5, dispatch(p, enter));
    for ([_]u32{ 5, 8 }, [_]u32{ 1, 3 }) |reason, h| {
        const small = Rect{ .x = 0, .y = 0, .w = 1, .h = h };
        try t.expectEqual(1, tidal_picker_draw(p, &ctx, &small, 1, null));
        try t.expectEqual(reason, tidal_picker_confirmation(p));
        try t.expectEqual(0, dispatch(p, enter));
    }
    try t.expectEqual(1, tidal_picker_draw(p, &ctx, &compact, 1, null));
    try t.expectEqual(0, dispatch(p, .{ 4, 0, 0, 0, 0, 0 }));
    try t.expectEqual(3, tidal_picker_confirmation(p));
    try t.expect(!p.picker().rejected);
    _ = dispatch(p, .{ 5, 0, '\n', 0, 0, 0 });
    try t.expectEqual(3, dispatch(p, .{ 6, 0, 0, 0, 0, 0 }));
    try t.expectEqual(4, tidal_picker_confirmation(p));
    try t.expectEqual(3, dispatch(p, enter));
    try t.expectEqual(1, dispatch(p, .{ 1, 0, 'z', 0, 0, 0 }));
    try t.expectEqual(7, tidal_picker_confirmation(p));
    try t.expectEqual(0, dispatch(p, enter));
}

test "multi confirmation observes all checks without checking the highlighted item" {
    const t = std.testing;
    const labels = "Anna\x00Ben\x00";
    const p = tidal_picker_create_multi(labels, labels.len).?;
    defer tidal_picker_destroy(p);
    try t.expectEqual(1, tidal_picker_confirmation(p));
    try t.expectEqual(0, tidal_picker_checked(p, null, 0));
    try t.expectEqual(1, tidal_picker_set_checked(p, 1, 1));
    try t.expectEqual(1, dispatch(p, .{ 1, 0, 'x', 0, 0, 0 }));
    try t.expectEqual(0, tidal_picker_count(p));
    try t.expectEqual(0, tidal_picker_selected(p));
    try t.expectEqual(2, tidal_picker_confirmation(p));
    try t.expectEqual(confirmed, dispatch(p, .{ 1, 1, 0, 0, 0, 0 }));
    try t.expectEqual(1, tidal_picker_checked(p, null, 0));
    try t.expectEqual(1, tidal_picker_is_checked(p, 1));
}
