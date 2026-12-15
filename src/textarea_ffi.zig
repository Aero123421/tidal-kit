//! Owned multiline drafts shared by native callers and WebAssembly.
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
const eventFromWords = @import("abi_input.zig").eventFromWords;

fn text(bytes: ?[*]const u8, len: u32) ?[]const u8 {
    if (len == 0) return "";
    if (len > 1 << 20) return null;
    return (bytes orelse return null)[0..len];
}

const TextArea = @import("textarea.zig");

export fn tidal_textarea_create(raw: ?[*]const u8, len: u32, max_bytes: u32) ?*TextArea {
    const bytes = text(raw, len) orelse return null;
    const h = allocator.create(TextArea) catch return null;
    h.* = TextArea.init(allocator, bytes, max_bytes) catch {
        allocator.destroy(h);
        return null;
    };
    return h;
}

export fn tidal_textarea_destroy(handle: ?*TextArea) void {
    const h = handle orelse return;
    h.deinit();
    allocator.destroy(h);
}

export fn tidal_textarea_set(handle: ?*TextArea, raw: ?[*]const u8, len: u32) u32 {
    const h = handle orelse return 0;
    h.set(text(raw, len) orelse return 0) catch return 0;
    return 1;
}

export fn tidal_textarea_set_wrap(handle: ?*TextArea, value: u32) u32 {
    const h = handle orelse return 0;
    const mode: ?TextArea.Wrap = if (value == 2) null else TextArea.Wrap.fromCode(value) orelse return 0;
    h.setWrap(mode) catch return 0;
    return 1;
}

export fn tidal_textarea_wrap(handle: ?*const TextArea) u32 {
    const h = handle orelse return failed;
    return if (h.wrap()) |mode| @intFromEnum(mode) else 2;
}

export fn tidal_textarea_height(handle: ?*TextArea, width: u32, max_rows: u32) u32 {
    const h = handle orelse return failed;
    if (width > 8192) return failed;
    return @intCast(h.heightForWidth(width, max_rows));
}

export fn tidal_textarea_insert(handle: ?*TextArea, raw: ?[*]const u8, len: u32) u32 {
    const h = handle orelse return 0;
    h.insert(text(raw, len) orelse return 0) catch return 0;
    return 1;
}

export fn tidal_textarea_revision(handle: ?*const TextArea) u64 {
    return (handle orelse return 0).revision();
}

export fn tidal_textarea_modified(handle: ?*const TextArea) u32 {
    return @intFromBool((handle orelse return failed).modified());
}

export fn tidal_textarea_mark_saved(handle: ?*TextArea, token: u64) u32 {
    const h = handle orelse return 0;
    h.markSavedAt(token) catch return 0;
    return 1;
}

export fn tidal_textarea_find(handle: ?*TextArea, raw: ?[*]const u8, len: u32, flags: u32) u32 {
    const h = handle orelse return failed;
    if (flags > 7 or len > 512) return failed;
    const query = text(raw, len) orelse return failed;
    return @intFromBool(h.find(query, .{
        .backward = flags & 1 != 0,
        .ignore_case = flags & 2 != 0,
        .wrap = flags & 4 == 0,
    }) catch return failed);
}

export fn tidal_textarea_paste(handle: ?*TextArea, raw: ?[*]const u8, len: u32, truncated: u32) u32 {
    const h = handle orelse return failed;
    if (truncated > 1) return failed;
    const discard = truncated == 1 or len > h.paste.storage.len;
    const bytes = if (discard) "" else text(raw, len) orelse return failed;
    return @intFromEnum(h.pasteBytes(bytes, discard) catch return failed);
}

export fn tidal_textarea_select(handle: ?*TextArea, anchor: u32, cursor: u32) u32 {
    const h = handle orelse return 0;
    h.selectBytes(anchor, cursor) catch return 0;
    return 1;
}

export fn tidal_textarea_move_to(handle: ?*TextArea, row: u32, column: u32, extend: u32) u32 {
    const h = handle orelse return 0;
    if (extend > 1) return 0;
    h.moveTo(.{ .row = row, .column = column }, extend == 1);
    return 1;
}

export fn tidal_textarea_selected(handle: ?*const TextArea, out: ?[*]u8, capacity: u32) u32 {
    const h = handle orelse return failed;
    return @import("ffi.zig").copyText(h.selected(), out, capacity);
}

export fn tidal_textarea_text(handle: ?*const TextArea, out: ?[*]u8, capacity: u32) u32 {
    const h = handle orelse return failed;
    return @import("ffi.zig").copyText(h.text(), out, capacity);
}

export fn tidal_textarea_submission_state(handle: ?*const TextArea) u32 {
    return @intFromEnum((handle orelse return 0).submissionState());
}

export fn tidal_textarea_submission(handle: ?*const TextArea, out: ?[*]u8, capacity: u32) u32 {
    const h = handle orelse return failed;
    return @import("ffi.zig").copyText(h.submission() orelse return failed, out, capacity);
}

export fn tidal_textarea_acknowledge_rejection(handle: ?*TextArea) u32 {
    return @intFromBool((handle orelse return 0).acknowledgeRejection());
}

export fn tidal_textarea_state(handle: ?*const TextArea, out: ?*[5]u32) u32 {
    const h = handle orelse return 0;
    const dest = out orelse return 0;
    const s = h.state();
    dest.* = .{ @intCast(s.row), @intCast(s.column), @intCast(s.line_count), @intCast(s.selection.start), @intCast(s.selection.end) };
    return 1;
}

export fn tidal_textarea_cancel_paste(handle: ?*TextArea) void {
    (handle orelse return).cancelPaste();
}

export fn tidal_textarea_event(handle: ?*TextArea, in: ?*const [6]u32) u32 {
    const h = handle orelse return failed;
    const event = eventFromWords(in) orelse return failed;
    return @intFromEnum(h.handle(event) catch return failed);
}

export fn tidal_textarea_draw(handle: ?*TextArea, ctx: ?*Context, area: ?*const Rect, focused: u32, colors: ?*const Theme) u32 {
    const h = handle orelse return 0;
    if (focused > 1) return 0;
    h.draw(canvas(ctx, area) orelse return 0, focused == 1, theme(colors));
    return 1;
}

export fn tidal_textarea_draw_styled(handle: ?*TextArea, ctx: ?*Context, area: ?*const Rect, sys: ?*const workspace.System, bits: u32) u32 {
    const h = handle orelse return 0;
    const control = workspace.Control.read(ctx, area, sys, bits) orelse return 0;
    h.drawStyled(control.canvas, &control.system, control.state);
    return 1;
}

test "guarded textarea copies preserve sizing, valid empties and the caller's output on failure" {
    const t = std.testing;
    var output = [_]u8{0xa5} ** 5;
    const before = output;
    try t.expectEqual(0, tidal_textarea_submission_state(null));
    try t.expectEqual(failed, tidal_textarea_submission(null, &output, output.len));
    try t.expectEqual(0, tidal_textarea_acknowledge_rejection(null));
    const draft = tidal_textarea_create("海x", 4, 4) orelse return error.OutOfMemory;
    defer tidal_textarea_destroy(draft);
    try t.expectEqual(1, tidal_textarea_submission_state(draft));
    try t.expectEqual(4, tidal_textarea_submission(draft, null, 0));
    try t.expectEqual(4, tidal_textarea_submission(draft, &output, 3));
    const token = tidal_textarea_revision(draft);
    const begin = [6]u32{ std.mem.nativeToLittle(u32, 4), 0, 0, 0, 0, 0 };
    try t.expectEqual(0, tidal_textarea_event(draft, &begin));
    try t.expectEqual(2, tidal_textarea_submission_state(draft));
    try t.expectEqual(failed, tidal_textarea_submission(draft, &output, output.len));
    try t.expectEqual(0, tidal_textarea_acknowledge_rejection(draft));
    tidal_textarea_cancel_paste(draft);
    try t.expectEqual(3, tidal_textarea_submission_state(draft));
    try t.expectEqual(failed, tidal_textarea_submission(draft, &output, output.len));
    try t.expectEqual(before, output);
    try t.expectEqual(1, tidal_textarea_acknowledge_rejection(draft));
    try t.expectEqual(0, tidal_textarea_acknowledge_rejection(draft));
    try t.expectEqual(token, tidal_textarea_revision(draft));
    try t.expectEqual(4, tidal_textarea_submission(draft, &output, output.len));
    try t.expectEqualStrings("海x\xa5", &output);
    try t.expectEqual(3, tidal_textarea_paste(draft, null, 0, 1));
    try t.expectEqual(failed, tidal_textarea_submission(draft, null, 0));
    try t.expectEqual(1, tidal_textarea_set(draft, null, 0));
    try t.expectEqual(0, tidal_textarea_submission(draft, null, 0));
}

test "styled textarea rejects invalid calls before displacing pending input" {
    const t = std.testing;
    var ctx = Context{
        .renderer = try @import("renderer.zig").Renderer.init(t.allocator, 24, 6),
        .output = std.ArrayList(u8).init(t.allocator),
    };
    defer ctx.renderer.deinit();
    const c = ctx.renderer.canvas();
    const h = tidal_textarea_create("東京", "東京".len, 32).?;
    defer tidal_textarea_destroy(h);
    const r = Rect{ .x = 2, .y = 1, .w = 22, .h = 8 };
    try t.expectEqual(1, tidal_textarea_draw_styled(h, &ctx, &r, null, 4));
    const caret = c.grid.text_cursor.?;
    _ = try h.handle(.paste_begin);
    _ = try h.handle(.{ .paste_byte = '!' });
    try t.expectEqual(0, tidal_textarea_draw_styled(h, null, &r, null, 0));
    try t.expectEqual(0, tidal_textarea_draw_styled(null, &ctx, &r, null, 0));
    try t.expectEqual(0, tidal_textarea_draw_styled(h, &ctx, null, null, 0));
    var bad = r;
    bad.y = 8191;
    try t.expectEqual(0, tidal_textarea_draw_styled(h, &ctx, &bad, null, 0));
    try t.expectEqual(0, tidal_textarea_draw_styled(h, &ctx, &r, &.{ .density = 9 }, 0));
    for ([_]u32{ 1, 2, 8, 32, 0xffff_ffff }) |bits|
        try t.expectEqual(0, tidal_textarea_draw_styled(h, &ctx, &r, null, bits));
    try t.expectEqual(caret, c.grid.text_cursor.?);
    try t.expectEqual(TextArea.Result.edited, try h.handle(.paste_end));
    try t.expectEqualStrings("東京!", h.text());
    _ = try h.handle(.paste_begin);
    _ = try h.handle(.{ .paste_byte = '?' });
    try t.expectEqual(1, tidal_textarea_draw_styled(h, &ctx, &r, null, 4 | 16));
    _ = try h.handle(.paste_end);
    try t.expectEqualStrings("東京!", h.text());
    try t.expect(c.grid.text_cursor == null);
}
