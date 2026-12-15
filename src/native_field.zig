//! Owning bridge for the same single-line editor used by view.Field.
//! A handle owns its edit and paste capacity. Events never allocate.
const std = @import("std");
const builtin = @import("builtin");
const Field = @import("field.zig");
const widgets = @import("native_widgets.zig");
const workspace = @import("workspace_ffi.zig");
const Context = @import("ffi.zig").Context;
const allocator = if (builtin.is_test) std.testing.allocator else std.heap.page_allocator;
const failed = std.math.maxInt(u32);

fn input(raw: ?[*]const u8, len: u32, limit: usize) ?[]const u8 {
    if (len == 0) return "";
    if (len > limit) return null;
    return (raw orelse return null)[0..len];
}

export fn tidal_field_create(raw: ?[*]const u8, len: u32, max_bytes: u32) ?*Field {
    if (max_bytes == 0 or max_bytes > 65536) return null;
    const bytes = input(raw, len, max_bytes) orelse return null;
    const block = allocator.alignedAlloc(u8, @alignOf(Field), @sizeOf(Field) + 2 * max_bytes) catch return null;
    const h: *Field = @ptrCast(block.ptr);
    h.* = Field.init(block[@sizeOf(Field)..]);
    if (!h.set(bytes)) {
        allocator.free(block);
        return null;
    }
    return h;
}

export fn tidal_field_destroy(handle: ?*Field) void {
    const h = handle orelse return;
    const block: [*]align(@alignOf(Field)) u8 = @ptrCast(h);
    allocator.free(block[0 .. @sizeOf(Field) + 2 * h.editor.storage.len]);
}

export fn tidal_field_set(handle: ?*Field, raw: ?[*]const u8, len: u32) u32 {
    const h = handle orelse return 0;
    const bytes = input(raw, len, h.editor.storage.len) orelse {
        _ = h.reject();
        return 0;
    };
    return @intFromBool(h.set(bytes));
}

export fn tidal_field_insert(handle: ?*Field, raw: ?[*]const u8, len: u32) u32 {
    const h = handle orelse return failed;
    const bytes = input(raw, len, h.editor.storage.len) orelse return @intFromEnum(h.reject());
    return @intFromEnum(h.insert(bytes));
}

export fn tidal_field_select(handle: ?*Field, anchor: u32, cursor: u32) u32 {
    const h = handle orelse return 0;
    h.selectBytes(anchor, cursor) catch return 0;
    return 1;
}

export fn tidal_field_selected(handle: ?*const Field, out: ?[*]u8, capacity: u32) u32 {
    const h = handle orelse return failed;
    return @import("ffi.zig").copyText(h.selected(), out, capacity);
}

export fn tidal_field_can_submit(handle: ?*const Field) u32 {
    return @intFromBool((handle orelse return 0).submission() != null);
}

export fn tidal_field_revision(handle: ?*const Field) u64 {
    return (handle orelse return 0).revision();
}

export fn tidal_field_cancel_paste(handle: ?*Field) void {
    (handle orelse return).cancelPaste();
}

export fn tidal_field_text(handle: ?*const Field, out: ?[*]u8, capacity: u32) u32 {
    const h = handle orelse return failed;
    return @import("ffi.zig").copyText(h.value(), out, capacity);
}

export fn tidal_field_state(handle: ?*const Field, out: ?*[4]u32) u32 {
    const h = handle orelse return 0;
    const dest = out orelse return 0;
    const s = h.editor.selection();
    dest.* = .{ @intCast(h.editor.cursor), @intCast(s.start), @intCast(s.end), @intFromBool(h.rejected) };
    return 1;
}

export fn tidal_field_event(handle: ?*Field, raw: ?*const [6]u32) u32 {
    const h = handle orelse return failed;
    const event = widgets.eventFromWords(raw) orelse return failed;
    return @intFromEnum(h.handle(event));
}

export fn tidal_field_draw(handle: ?*Field, ctx: ?*Context, area: ?*const widgets.Rect, raw: ?[*]const u8, len: u32, focused: u32, colors: ?*const widgets.Theme) u32 {
    const h = handle orelse return 0;
    const placeholder = input(raw, len, 1 << 20) orelse return 0;
    if (focused > 1 or !std.unicode.utf8ValidateSlice(placeholder)) return 0;
    h.draw(widgets.canvas(ctx, area) orelse return 0, placeholder, focused == 1, widgets.theme(colors));
    return 1;
}

export fn tidal_field_draw_styled(handle: ?*Field, ctx: ?*Context, area: ?*const widgets.Rect, raw: ?[*]const u8, len: u32, sys: ?*const workspace.System, bits: u32) u32 {
    const h = handle orelse return 0;
    const placeholder = input(raw, len, 1 << 20) orelse return 0;
    if (!std.unicode.utf8ValidateSlice(placeholder)) return 0;
    const control = workspace.Control.read(ctx, area, sys, bits) orelse return 0;
    h.drawStyled(control.canvas, placeholder, &control.system, control.state);
    return 1;
}

test "owned field protects the last value across invalid API inputs and partial copies" {
    const t = std.testing;
    try t.expect(tidal_field_create(null, 0, 0) == null);
    try t.expect(tidal_field_create(null, 0, 65537) == null);
    try t.expect(tidal_field_create("\n", 1, 12) == null);
    try t.expect(tidal_field_create(null, 1, 12) == null);
    const h = tidal_field_create("海", 3, 4).?;
    defer tidal_field_destroy(h);
    try t.expectEqual(0, tidal_field_revision(null));
    const created = tidal_field_revision(h);
    var enter = [_]u32{ 1, 1, 0, 0, 0, 0 };
    for (&enter) |*word| word.* = std.mem.nativeToLittle(u32, word.*);
    var state: [4]u32 = undefined;
    try t.expectEqual(4, tidal_field_event(h, &enter));
    try t.expectEqual(failed, tidal_field_event(h, null));
    try t.expectEqual(0, tidal_field_set(h, "a", 65537));
    try t.expectEqual(3, tidal_field_event(h, &enter));
    try t.expectEqual(1, tidal_field_state(h, &state));
    try t.expectEqual([_]u32{ 3, 3, 3, 1 }, state);
    var out = [_]u8{'_'} ** 4;
    try t.expectEqual(3, tidal_field_text(h, &out, 2));
    try t.expectEqualStrings("____", &out);
    try t.expectEqual(0, tidal_field_insert(h, null, 0));
    try t.expectEqual(created, tidal_field_revision(h));
    try t.expectEqual(3, tidal_field_event(h, &enter));
    try t.expectEqual(2, tidal_field_insert(h, "!", 1));
    try t.expect(tidal_field_revision(h) != created);
    try t.expectEqual(4, tidal_field_event(h, &enter));
    try t.expectEqual(3, tidal_field_insert(h, "\t", 1));
    try t.expectEqual(3, tidal_field_insert(h, "x", 65537));
    try t.expectEqual(3, tidal_field_event(h, &enter));
    try t.expectEqual(4, tidal_field_text(h, &out, 4));
    try t.expectEqualStrings("海!", &out);
    try t.expectEqual(1, tidal_field_set(h, null, 0));
    try t.expectEqual(1, tidal_field_state(h, &state));
    try t.expectEqual([_]u32{ 0, 0, 0, 0 }, state);
}

test "selected field bytes copy in document order only when they fit" {
    const t = std.testing;
    const h = tidal_field_create("a海", 4, 4).?;
    defer tidal_field_destroy(h);
    var out = [_]u8{'_'} ** 4;
    try t.expectEqual(0, tidal_field_select(null, 1, 1));
    try t.expectEqual(failed, tidal_field_selected(null, null, 0));
    try t.expectEqual(1, tidal_field_select(h, 4, 1));
    try t.expectEqual(0, tidal_field_select(h, 1, 2));
    try t.expectEqual(0, tidal_field_select(h, failed, 0));
    try t.expectEqual(3, tidal_field_selected(h, null, 0));
    try t.expectEqual(3, tidal_field_selected(h, &out, 2));
    try t.expectEqualStrings("____", &out);
    try t.expectEqual(3, tidal_field_selected(h, &out, 4));
    try t.expectEqualStrings("海_", &out);
}

test "Save and Enter share acceptance even when a resize interrupts a paste" {
    const t = std.testing;
    const field = tidal_field_create("本番", 6, 12).?;
    defer tidal_field_destroy(field);
    const begin = [_]u32{ std.mem.nativeToLittle(u32, 4), 0, 0, 0, 0, 0 };
    const append = [_]u32{ std.mem.nativeToLittle(u32, 5), 0, std.mem.nativeToLittle(u32, 'X'), 0, 0, 0 };
    const end = [_]u32{ std.mem.nativeToLittle(u32, 6), 0, 0, 0, 0, 0 };
    const enter = [_]u32{ std.mem.nativeToLittle(u32, 1), std.mem.nativeToLittle(u32, 1), 0, 0, 0, 0 };
    try t.expectEqual(0, tidal_field_can_submit(null));
    tidal_field_cancel_paste(null);
    try t.expectEqual(1, tidal_field_can_submit(field));
    try t.expectEqual(0, tidal_field_event(field, &begin));
    try t.expectEqual(0, tidal_field_event(field, &append));
    try t.expectEqual(0, tidal_field_can_submit(field));
    // Repeated inspection cannot drop pending input.
    try t.expectEqual(0, tidal_field_can_submit(field));
    try t.expectEqual(2, tidal_field_event(field, &end));
    try t.expectEqualStrings("本番X", field.value());
    try t.expectEqual(0, tidal_field_event(field, &begin));
    try t.expectEqual(0, tidal_field_event(field, &append));
    tidal_field_cancel_paste(field);
    tidal_field_cancel_paste(field);
    try t.expectEqual(0, tidal_field_can_submit(field));
    try t.expectEqual(3, tidal_field_event(field, &enter));
    try t.expectEqualStrings("本番X", field.value());
    try t.expectEqual(1, tidal_field_set(field, null, 0));
    try t.expectEqual(1, tidal_field_can_submit(field));
    try t.expectEqual(4, tidal_field_event(field, &enter));
}

test "styled field validates before changing the selection, IME anchor or paste owner" {
    const t = std.testing;
    var ctx = Context{
        .renderer = try @import("renderer.zig").Renderer.init(t.allocator, 24, 6),
        .output = std.ArrayList(u8).init(t.allocator),
    };
    defer ctx.renderer.deinit();
    const c = ctx.renderer.canvas();
    const h = tidal_field_create("東京", "東京".len, 32).?;
    defer tidal_field_destroy(h);
    const rect = widgets.Rect{ .x = 2, .y = 1, .w = 20, .h = 2 };
    c.put(2, 2, 'x', .{ .fg = 0x345678 });
    const second = c.get(2, 2);
    try t.expectEqual(1, tidal_field_draw_styled(h, &ctx, &rect, null, 0, null, 4));
    const cursor = c.grid.text_cursor.?;
    try t.expectEqual(6, cursor.x);
    try t.expectEqual(1, cursor.y);
    try t.expectEqual(second, c.get(2, 2));
    const before = c.get(6, 1);
    try t.expect(before.style.attrs.reverse);
    _ = h.handle(.paste_begin);
    _ = h.handle(.{ .paste_byte = '!' });
    const bad = widgets.Rect{ .x = 8192, .y = 0, .w = 1, .h = 1 };
    try t.expectEqual(0, tidal_field_draw_styled(h, &ctx, &bad, null, 0, null, 0));
    try t.expectEqual(0, tidal_field_draw_styled(h, &ctx, &rect, null, 1, null, 0));
    try t.expectEqual(0, tidal_field_draw_styled(h, &ctx, &rect, "\xff", 1, null, 0));
    try t.expectEqual(0, tidal_field_draw_styled(h, &ctx, &rect, "a", (1 << 20) + 1, null, 0));
    try t.expectEqual(0, tidal_field_draw_styled(h, &ctx, &rect, null, 0, &.{ .flags = 8 }, 0));
    for ([_]u32{ 1, 2, 8, 32, 0xffff_ffff }) |bits|
        try t.expectEqual(0, tidal_field_draw_styled(h, &ctx, &rect, null, 0, null, bits));
    try t.expectEqual(cursor, c.grid.text_cursor.?);
    try t.expectEqual(before, c.get(6, 1));
    try t.expectEqual(Field.Result.edited, h.handle(.paste_end));
    try t.expectEqualStrings("東京!", h.value());

    _ = h.handle(.paste_begin);
    _ = h.handle(.{ .paste_byte = '?' });
    try t.expectEqual(1, tidal_field_draw_styled(h, &ctx, &rect, null, 0, null, 4 | 16));
    _ = h.handle(.paste_end);
    try t.expectEqualStrings("東京!", h.value());
    try t.expect(c.grid.text_cursor == null);
    try t.expectEqual(second, c.get(2, 2));
}
