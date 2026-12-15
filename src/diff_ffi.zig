//! Native and WebAssembly patch viewer. Each handle owns the snapshot
//! it displays. Events never call the host or act on the user's behalf.
const std = @import("std");
const builtin = @import("builtin");
const Context = @import("ffi.zig").Context;
const draw = @import("abi_draw.zig");
const input = @import("abi_input.zig");
const Rect = draw.Rect;
const Theme = draw.Theme;
const diff = @import("diff.zig");
const allocator = if (builtin.target.cpu.arch.isWasm()) std.heap.wasm_allocator else if (builtin.is_test) std.testing.allocator else std.heap.page_allocator;
const failed = std.math.maxInt(u32);
const Text = []const u8;

const OwnedDiff = struct {
    bytes: Text,
    patch: diff.Patch,
    view: diff.View,
    surface: @import("ffi.zig").SurfaceRef,
    miss: [128]u8,
    miss_len: u8,

    fn retire(self: *OwnedDiff) u32 {
        self.view.invalidatePointer();
        self.surface.bind(null);
        return 0;
    }

    fn init(backing: std.mem.Allocator, bytes: Text) !*OwnedDiff {
        const self = try backing.create(OwnedDiff);
        errdefer backing.destroy(self);
        self.bytes = try backing.dupe(u8, bytes);
        errdefer backing.free(self.bytes);
        self.patch = try diff.Patch.parse(backing, self.bytes, .{});
        self.view = .{ .patch = &self.patch };
        self.surface = .{};
        self.miss_len = 0;
        return self;
    }
};

const DiffInfo = extern struct {
    files: u32,
    hunks: u32,
    additions: u32,
    deletions: u32,
    rows: u32,
    selected: u32,
    hunk: u32,
    split: u32,
    offset: u32,
};

// The patch is immutable and owns its source for the handle's lifetime.
// Expose a pair of counted slices so embedded NULs survive the C boundary.
const DiffRow = extern struct {
    text: [*]const u8,
    path: [*]const u8,
    text_len: u32,
    path_len: u32,
    kind: u32,
    hunk: u32,
    old_line: u32,
    new_line: u32,
};

export fn tidal_diff_get_row(handle: ?*const OwnedDiff, selected: u32, out: ?*DiffRow) u32 {
    const self = handle orelse return 0;
    const dest = out orelse return 0;
    if (selected == 0 or selected > self.patch.rows.len) return 0;
    const row = self.patch.rows[selected - 1];
    const path = self.patch.hunks[row.hunk].path;
    dest.* = .{
        .text = row.text.ptr,
        .path = path.ptr,
        .text_len = @intCast(row.text.len),
        .path_len = @intCast(path.len),
        .kind = switch (row.kind) {
            .header => 1,
            .context => 2,
            .added => 3,
            .removed => 4,
            .note => 5,
        },
        .hunk = @intCast(row.hunk + 1),
        .old_line = row.old,
        .new_line = row.new,
    };
    return 1;
}

export fn tidal_diff_create(raw: ?[*]const u8, len: u32) ?*OwnedDiff {
    if (len > (diff.Limits{}).max_bytes) return null;
    const bytes = if (len == 0) "" else (raw orelse return null)[0..len];
    return OwnedDiff.init(allocator, bytes) catch null;
}

export fn tidal_diff_destroy(handle: ?*OwnedDiff) void {
    const self = handle orelse return;
    const backing = self.patch.allocator;
    self.surface.bind(null);
    self.patch.deinit();
    backing.free(self.bytes);
    backing.destroy(self);
}

export fn tidal_diff_set_split(handle: ?*OwnedDiff, enabled: u32) u32 {
    const self = handle orelse return 0;
    if (enabled > 1) return 0;
    if (enabled == 1) _ = self.patch.splitView() catch return 0;
    self.view.layout = if (enabled == 1) .split else .unified;
    return 1;
}

export fn tidal_diff_select_row(handle: ?*OwnedDiff, selected: u32) u32 {
    const self = handle orelse return 0;
    return @intFromBool(selected != 0 and self.view.selectRow(selected - 1));
}

export fn tidal_diff_paired_row(handle: ?*const OwnedDiff) u32 {
    const self = handle orelse return 0;
    return @intCast((self.view.pairedRow() orelse return 0) + 1);
}

export fn tidal_diff_select_at(handle: ?*OwnedDiff, x: u32, y: u32) u32 {
    const self = handle orelse return 0;
    return @intFromBool(self.surface.current() and self.view.selectAt(x, y));
}

export fn tidal_diff_find(handle: ?*OwnedDiff, raw: ?[*]const u8, len: u32, backwards: u32) u32 {
    const self = handle orelse return failed;
    if (backwards > 1) return failed;
    const query = if (len == 0) "" else (raw orelse return failed)[0..len];
    if (!std.unicode.utf8ValidateSlice(query)) return failed;
    // This handle owns an immutable patch. A miss searched every source
    // row, so extending that literal cannot match in either direction.
    if (self.miss_len != 0 and std.mem.startsWith(u8, query, self.miss[0..self.miss_len])) {
        self.view.clearMatch();
        return 0;
    }
    if (self.view.find(query, backwards == 1)) return 1;
    // The caller owns query. Keep only complete misses: a prefix may hit.
    if (query.len != 0 and query.len <= self.miss.len) {
        @memcpy(self.miss[0..query.len], query);
        self.miss_len = @intCast(query.len);
    }
    return 0;
}

export fn tidal_diff_clear_match(handle: ?*OwnedDiff) void {
    if (handle) |self| self.view.clearMatch();
}

export fn tidal_diff_event(handle: ?*OwnedDiff, raw: ?*const [6]u32) u32 {
    const self = handle orelse return failed;
    return @intFromBool(self.view.handle(input.eventFromWords(raw) orelse return failed));
}

export fn tidal_diff_draw(handle: ?*OwnedDiff, ctx: ?*Context, area: ?*const Rect, colors: ?*const Theme) u32 {
    const self = handle orelse return 0;
    self.view.draw(draw.canvas(ctx, area) orelse return self.retire(), diff.Theme.fromBase(draw.theme(colors)));
    self.surface.bind(ctx);
    return 1;
}

export fn tidal_diff_draw_dusk(handle: ?*OwnedDiff, ctx: ?*Context, area: ?*const Rect) u32 {
    const self = handle orelse return 0;
    const canvas = draw.canvas(ctx, area) orelse return self.retire();
    // Inline edits need the cached alignment even in unified mode.
    _ = self.patch.splitView() catch return self.retire();
    self.view.draw(canvas, diff.Theme.dusk);
    self.surface.bind(ctx);
    return 1;
}

export fn tidal_diff_get_info(handle: ?*const OwnedDiff, out: ?*DiffInfo) u32 {
    const self = handle orelse return 0;
    const dest = out orelse return 0;
    const stats = self.patch.stats;
    const selected = self.view.selectedRow();
    dest.* = .{
        .files = @intCast(stats.files),
        .hunks = @intCast(stats.hunks),
        .additions = @intCast(stats.additions),
        .deletions = @intCast(stats.deletions),
        .rows = @intCast(self.patch.rows.len),
        .selected = if (selected) |i| @intCast(i + 1) else 0,
        .hunk = if (selected) |i| @intCast(self.patch.rows[i].hunk + 1) else 0,
        .split = @intFromBool(self.view.split_active),
        .offset = @intCast(self.view.offset),
    };
    return 1;
}

const t = std.testing;
fn words(tag: u32, code: u32, cp: u32) [6]u32 {
    return .{ std.mem.nativeToLittle(u32, tag), std.mem.nativeToLittle(u32, code), std.mem.nativeToLittle(u32, cp), 0, 0, 0 };
}

const patch_data = "@@ -1 +1 @@\n-one\n+日本語\n@@ -5 +6 @@\n-two\n+next\n";

test "owned patch preserves new-side selection through split and clipped draws" {
    var data = patch_data.*;
    const view = tidal_diff_create(&data, data.len).?;
    defer tidal_diff_destroy(view);
    @memset(&data, 0);
    try t.expectEqualStrings("日本語", view.patch.rows[2].text);
    try t.expectEqual(0, tidal_diff_set_split(view, 2));
    try t.expectEqual(failed, tidal_diff_event(view, null));
    try t.expectEqual(0, tidal_diff_get_info(view, null));
    var result: DiffInfo = undefined;
    try t.expectEqual(1, tidal_diff_get_info(view, &result));
    try t.expectEqualDeep(DiffInfo{ .files = 1, .hunks = 2, .additions = 2, .deletions = 2, .rows = 6, .selected = 1, .hunk = 1, .split = 0, .offset = 0 }, result);
    var ctx = Context{ .renderer = try @import("renderer.zig").Renderer.init(t.allocator, 100, 10), .output = std.ArrayList(u8).init(t.allocator) };
    defer ctx.renderer.deinit();
    var area = Rect{ .x = 5, .y = 1, .w = 200, .h = 8 };
    _ = tidal_diff_event(view, &words(1, 0, 'j'));
    _ = tidal_diff_event(view, &words(1, 0, 'j'));
    try t.expectEqual(1, tidal_diff_set_split(view, 1));
    try t.expectEqual(1, tidal_diff_draw(view, &ctx, &area, null));
    try t.expectEqual(1, tidal_diff_get_info(view, &result));
    try t.expectEqual(1, result.split);
    try t.expectEqual(3, result.selected);
    area.x = 29;
    try t.expectEqual(1, tidal_diff_draw(view, &ctx, &area, null));
    try t.expectEqual(1, tidal_diff_get_info(view, &result));
    try t.expectEqual(0, result.split);
    try t.expectEqual(3, result.selected);
    try t.expectEqual(1, tidal_diff_event(view, &words(1, 0, 'n')));
    try t.expectEqual(1, tidal_diff_get_info(view, &result));
    try t.expectEqual(2, result.hunk);
    try t.expectEqual(4, result.selected);
    try t.expectEqual(0, tidal_diff_event(view, &words(1, 0, 'n')));
}

test "native Dusk aligns unified edits and only exposes the overview while drawn" {
    const view = tidal_diff_create(patch_data, patch_data.len).?;
    defer tidal_diff_destroy(view);
    var ctx = Context{ .renderer = try @import("renderer.zig").Renderer.init(t.allocator, 100, 10), .output = std.ArrayList(u8).init(t.allocator) };
    defer ctx.renderer.deinit();
    const area = Rect{ .x = 5, .y = 1, .w = 90, .h = 8 };
    try t.expectEqual(0, tidal_diff_select_at(null, 5, 3));
    try t.expectEqual(0, tidal_diff_draw_dusk(null, &ctx, &area));
    try t.expectEqual(1, tidal_diff_draw_dusk(view, &ctx, &area));
    try t.expect(view.patch.alignment != null and !view.view.split_active);
    const chart = view.view.overview_rect;
    try t.expect(chart.w > 0);
    const x: u32 = @intCast(chart.x + chart.w - 1);
    const y: u32 = @intCast(chart.y);
    try t.expectEqual(1, tidal_diff_select_at(view, x, y));
    try t.expectEqual(3, view.view.selectedRow().?);
    try t.expectEqual(1, tidal_diff_draw(view, &ctx, &area, null));
    try t.expectEqual(0, tidal_diff_select_at(view, x, y));
}

test "native diff search borrows the query and rejects invalid calls without changing a hit" {
    const view = tidal_diff_create(patch_data.ptr, patch_data.len).?;
    defer tidal_diff_destroy(view);
    var query = "日本".*;
    try t.expectEqual(1, tidal_diff_find(view, &query, query.len, 0));
    @memset(&query, 0);
    const hit = view.view.match.?;
    try t.expectEqual(2, hit.row);
    try t.expectEqual(0, tidal_diff_select_row(view, 0));
    try t.expectEqual(0, tidal_diff_select_row(view, failed));
    try t.expectEqual(failed, tidal_diff_find(view, null, 1, 0));
    try t.expectEqual(failed, tidal_diff_find(view, "one", 3, 2));
    try t.expectEqual(failed, tidal_diff_find(view, "\xff", 1, 0));
    try t.expectEqualDeep(hit, view.view.match.?);
    tidal_diff_clear_match(view);
    try t.expect(view.view.match == null);
    try t.expectEqual(2, view.view.selectedRow().?);
    try t.expectEqual(1, tidal_diff_find(view, "ONE", 3, 1));
    try t.expectEqual(0, tidal_diff_find(view, null, 0, 0));
    try t.expect(view.view.match == null);
    try t.expectEqual(1, view.view.selectedRow().?);
    try t.expectEqual(1, tidal_diff_select_row(view, 6));
    try t.expectEqual(5, view.view.selectedRow().?);
}

test "an owned diff remembers a complete miss across shorter searches and direction changes" {
    const handle = tidal_diff_create(patch_data, patch_data.len).?;
    defer tidal_diff_destroy(handle);
    var query = "日本車".*;
    try t.expectEqual(0, tidal_diff_find(handle, &query, query.len, 0));
    @memcpy(&query, "日本語");
    try t.expectEqual(1, tidal_diff_find(handle, &query, query.len, 1));
    try t.expectEqual(1, tidal_diff_find(handle, "日本", "日本".len, 0));
    const hit = handle.view.match.?;
    const selection = handle.view.selection;
    try t.expectEqual(failed, tidal_diff_find(handle, "日本車\xff", "日本車".len + 1, 1));
    try t.expectEqual(failed, tidal_diff_find(handle, "日本車", "日本車".len, 2));
    try t.expectEqualDeep(hit, handle.view.match.?);
    try t.expectEqual(0, tidal_diff_find(handle, "日本車両", "日本車両".len, 1));
    try t.expect(handle.view.match == null);
    try t.expectEqualDeep(selection, handle.view.selection);
    try t.expectEqualStrings("日本車", handle.miss[0..handle.miss_len]);
    try t.expectEqual(0, tidal_diff_find(handle, null, 0, 1));
    try t.expectEqual(1, tidal_diff_find(handle, "ONE", 3, 0));
    try t.expectEqual(0, tidal_diff_find(handle, "日本車", "日本車".len, 0));
    try t.expect(handle.view.match == null);
    try t.expectEqual(1, handle.view.selectedRow().?);
}

test "a long miss never rejects a matching prefix at the cache boundary" {
    const prefix = "a" ** 125 ++ "海";
    const data = "--- a/x\n+++ b/x\n@@ -0,0 +1 @@\n+" ++ prefix ++ "b\n";
    const handle = tidal_diff_create(data, data.len).?;
    defer tidal_diff_destroy(handle);
    try t.expectEqual(handle.miss.len, prefix.len);
    try t.expectEqual(0, tidal_diff_find(handle, prefix ++ "c", prefix.len + 1, 0));
    try t.expectEqual(1, tidal_diff_find(handle, prefix, prefix.len, 0));
    try t.expectEqual(1, tidal_diff_find(handle, prefix ++ "B", prefix.len + 1, 1));
    const other = "a" ** 125 ++ "空";
    try t.expectEqual(0, tidal_diff_find(handle, other, other.len, 0));
    try t.expectEqual(0, tidal_diff_find(handle, other ++ "b", other.len + 1, 1));
    try t.expectEqualStrings(other, handle.miss[0..handle.miss_len]);
    try t.expectEqual(1, tidal_diff_find(handle, prefix, prefix.len, 0));
}

test "diff rows borrow complete UTF-8 fields and never change the selection" {
    const data = "--- a/old\x00label\tdate\r\n+++ /dev/null\r\n@@ -4294967295 +0,0 @@\r\n-\x1b海\x00\r\n";
    const view = tidal_diff_create(data, data.len).?;
    defer tidal_diff_destroy(view);
    var out: DiffRow = undefined;
    try t.expectEqual(1, tidal_diff_get_row(view, 2, &out));
    try t.expectEqualStrings("a/old\x00label", out.path[0..out.path_len]);
    try t.expectEqualStrings("\x1b海\x00", out.text[0..out.text_len]);
    try t.expectEqual(std.math.maxInt(u32), out.old_line);
    try t.expectEqual(0, out.new_line);
    try t.expectEqual(4, out.kind);
    try t.expectEqual(0, view.view.selectedRow().?);
    const saved = out;
    for ([_]u32{ 0, 3, std.math.maxInt(u32) }) |index| {
        try t.expectEqual(0, tidal_diff_get_row(view, index, &out));
        try t.expectEqual(saved, out);
    }
    try t.expectEqual(1, tidal_diff_select_row(view, 2));
    try t.expectEqual(1, tidal_diff_get_row(view, 1, &out));
    try t.expectEqual(1, view.view.selectedRow().?);
    try t.expectEqualStrings("@@ -4294967295 +0,0 @@", out.text[0..out.text_len]);
    try t.expectEqualStrings("\x1b海\x00", saved.text[0..saved.text_len]);
}

test "invalid native patch input and empty selection" {
    for ([_]Text{ "\xff", "no hunks", "@@ -1 +1 @@\n-old\n" }) |bad| {
        try t.expect(tidal_diff_create(bad.ptr, @intCast(bad.len)) == null);
    }
    const empty = tidal_diff_create(null, 0).?;
    defer tidal_diff_destroy(empty);
    var result: DiffInfo = undefined;
    try t.expectEqual(1, tidal_diff_get_info(empty, &result));
    try t.expect(result.selected == 0 and result.hunk == 0 and result.rows == 0);
    try t.expectEqual(0, tidal_diff_select_row(empty, 1));
    try t.expectEqual(0, tidal_diff_find(empty, "x", 1, 0));
    try t.expectEqual(0, tidal_diff_select_row(null, 1));
    try t.expectEqual(failed, tidal_diff_find(null, "x", 1, 0));
    tidal_diff_clear_match(null);
    try t.expect(tidal_diff_create(null, 1) == null);
    try t.expect(tidal_diff_create(null, (8 << 20) + 1) == null);
    try t.expectEqual(0, tidal_diff_draw(empty, null, null, null));
}

fn exerciseAllocations(a: std.mem.Allocator) !void {
    const view = try OwnedDiff.init(a, patch_data);
    defer tidal_diff_destroy(view);
    _ = try view.patch.splitView();
}

test "a failed allocation while indexing or aligning leaves no live native handle" {
    try t.checkAllAllocationFailures(t.allocator, exerciseAllocations, .{});
}

test "diff pointer targets expire on resize or destruction and follow the latest surface" {
    const api = struct {
        extern fn tidal_create(w: u32, h: u32) ?*Context;
        extern fn tidal_destroy(ctx: ?*Context) void;
        extern fn tidal_resize(ctx: ?*Context, w: u32, h: u32) u32;
    };
    const view = tidal_diff_create(patch_data, patch_data.len).?;
    defer tidal_diff_destroy(view);
    const a = api.tidal_create(80, 8).?;
    defer api.tidal_destroy(a);
    const area = Rect{ .x = 0, .y = 0, .w = 80, .h = 8 };
    try t.expectEqual(1, tidal_diff_draw(view, a, &area, null));
    try t.expectEqual(1, api.tidal_resize(a, 80, 8));
    try t.expectEqual(1, tidal_diff_select_at(view, 50, 2));
    try t.expectEqual(1, api.tidal_resize(a, 20, 2));
    try t.expectEqual(0, tidal_diff_select_at(view, 50, 3));
    try t.expectEqual(1, api.tidal_resize(a, 80, 8));
    try t.expectEqual(0, tidal_diff_select_at(view, 50, 3));
    try t.expectEqual(1, tidal_diff_draw_dusk(view, a, &area));
    try t.expectEqual(1, tidal_diff_select_at(view, 50, 3));
    {
        const b = api.tidal_create(80, 8).?;
        defer api.tidal_destroy(b);
        try t.expectEqual(1, tidal_diff_draw_dusk(view, b, &area));
        try t.expectEqual(1, api.tidal_resize(a, 10, 5));
        try t.expectEqual(1, tidal_diff_select_at(view, 50, 2));
    }
    try t.expectEqual(0, tidal_diff_select_at(view, 50, 3));
    try t.expectEqual(1, tidal_diff_draw(view, a, &area, null));
    try t.expectEqual(1, tidal_diff_select_at(view, 1, 2));
    try t.expectEqual(0, tidal_diff_draw_dusk(view, null, &area));
    try t.expectEqual(0, tidal_diff_select_at(view, 1, 2));
    try t.expectEqual(1, tidal_diff_draw_dusk(view, a, &area));
    try t.expectEqual(1, tidal_diff_select_at(view, 1, 2));
    try t.expectEqual(0, tidal_diff_draw(view, a, null, null));
    try t.expectEqual(0, tidal_diff_select_at(view, 1, 2));
}
