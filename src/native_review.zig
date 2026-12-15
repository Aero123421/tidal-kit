//! Native command palette and patch viewer. Each handle owns the snapshot
//! it displays. Events never call the host or act on the user's behalf.
const std = @import("std");
const builtin = @import("builtin");
const Context = @import("ffi.zig").Context;
const native = @import("native_widgets.zig");
const Rect = native.Rect;
const Theme = native.Theme;
const Palette = @import("commands.zig").CommandPalette;
const diff = @import("diff.zig");
const allocator = if (builtin.is_test) std.testing.allocator else std.heap.page_allocator;
const failed = std.math.maxInt(u32);
const Text = []const u8;

fn field(rest: *Text) !Text {
    const end = std.mem.indexOfScalar(u8, rest.*, 0) orelse return error.Unterminated;
    const value = rest.*[0..end];
    rest.* = rest.*[end + 1 ..];
    return value;
}

const Registry = struct {
    commands: usize = 0,
    aliases: usize = 0,

    // Count first, then fill exactly two stable slices. No borrowed pointer
    // or alias range can be invalidated by a later append.
    fn scan(bytes: Text, commands: ?[]Palette.Command, aliases: ?[]Text) !Registry {
        var count = Registry{};
        var rest = bytes;
        while (rest.len > 0) {
            if (count.commands == 8192) return error.TooManyCommands;
            const title = try field(&rest);
            if (title.len == 0) return error.MissingTitle;
            const shortcut = try field(&rest);
            const reason = try field(&rest);
            const first = count.aliases;
            while (true) {
                const alias = try field(&rest);
                if (alias.len == 0) break;
                if (count.aliases == 65536) return error.TooManyAliases;
                if (aliases) |dest| dest[count.aliases] = alias;
                count.aliases += 1;
            }
            if (commands) |dest| dest[count.commands] = .{
                .id = count.commands,
                .title = title,
                .shortcut = shortcut,
                .disabled = if (reason.len == 0) null else reason,
                .aliases = aliases.?[first..count.aliases],
            };
            count.commands += 1;
        }
        return count;
    }
};

const OwnedPalette = struct {
    arena: std.heap.ArenaAllocator,
    palette: Palette,
    scratch: [2048]u8,

    fn init(backing: std.mem.Allocator, records: Text) !*OwnedPalette {
        const self = try backing.create(OwnedPalette);
        errdefer backing.destroy(self);
        self.arena = std.heap.ArenaAllocator.init(backing);
        errdefer self.arena.deinit();
        const mem = self.arena.allocator();
        const copy = try mem.dupe(u8, records);
        var chars = (try std.unicode.Utf8View.init(copy)).iterator();
        while (chars.nextCodepoint()) |cp| {
            if ((cp != 0 and cp < 32) or (cp >= 127 and cp <= 159)) return error.ControlCharacter;
        }
        const count = try Registry.scan(copy, null, null);
        const commands = try mem.alloc(Palette.Command, count.commands);
        _ = try Registry.scan(copy, commands, try mem.alloc(Text, count.aliases));
        self.palette = try Palette.init(commands, try mem.alloc(usize, commands.len), try mem.alloc(usize, commands.len), &self.scratch);
        return self;
    }
};

export fn tidal_palette_create(raw: ?[*]const u8, len: u32) ?*OwnedPalette {
    if (len > 1 << 20) return null;
    const bytes = if (len == 0) "" else (raw orelse return null)[0..len];
    return OwnedPalette.init(allocator, bytes) catch null;
}

export fn tidal_palette_destroy(handle: ?*OwnedPalette) void {
    const self = handle orelse return;
    const backing = self.arena.child_allocator;
    self.arena.deinit();
    backing.destroy(self);
}

export fn tidal_palette_reset(handle: ?*OwnedPalette) void {
    if (handle) |self| self.palette.reset();
}

export fn tidal_palette_count(handle: ?*const OwnedPalette) u32 {
    const self = handle orelse return 0;
    return @intCast(self.palette.count());
}

export fn tidal_palette_selected(handle: ?*const OwnedPalette) u32 {
    const self = handle orelse return 0;
    const command = self.palette.selected() orelse return 0;
    return @intCast(command.id + 1);
}

export fn tidal_palette_query(handle: ?*const OwnedPalette, out: ?[*]u8, capacity: u32) u32 {
    const self = handle orelse return failed;
    const query = self.palette.query();
    if (capacity >= query.len) if (out) |ptr| {
        @memcpy(ptr[0..query.len], query);
    };
    return @intCast(query.len);
}

export fn tidal_palette_event(handle: ?*OwnedPalette, raw: ?*const [6]u32) u32 {
    const self = handle orelse return failed;
    const event = native.eventFromWords(raw) orelse return failed;
    return switch (self.palette.handle(event)) {
        .ignored => 0,
        .changed => 1,
        .cancelled => 2,
        .rejected => 3,
        .chosen => 4,
        .disabled => 5,
    };
}

export fn tidal_palette_draw(handle: ?*OwnedPalette, ctx: ?*Context, area: ?*const Rect, colors: ?*const Theme) u32 {
    const self = handle orelse return 0;
    self.palette.draw(native.canvas(ctx, area) orelse return 0, native.theme(colors));
    return 1;
}

const OwnedDiff = struct {
    bytes: Text,
    patch: diff.Patch,
    view: diff.View,
    surface: @import("ffi.zig").SurfaceRef,

    fn retire(self: *OwnedDiff) u32 {
        self.view.invalidatePointer();
        self.surface.bind(null);
        return 0;
    }

    fn init(backing: std.mem.Allocator, input: Text) !*OwnedDiff {
        const self = try backing.create(OwnedDiff);
        errdefer backing.destroy(self);
        self.bytes = try backing.dupe(u8, input);
        errdefer backing.free(self.bytes);
        self.patch = try diff.Patch.parse(backing, self.bytes, .{});
        self.view = .{ .patch = &self.patch };
        self.surface = .{};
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

export fn tidal_diff_select_at(handle: ?*OwnedDiff, x: u32, y: u32) u32 {
    const self = handle orelse return 0;
    return @intFromBool(self.surface.current() and self.view.selectAt(x, y));
}

export fn tidal_diff_find(handle: ?*OwnedDiff, raw: ?[*]const u8, len: u32, backwards: u32) u32 {
    const self = handle orelse return failed;
    if (backwards > 1) return failed;
    const query = if (len == 0) "" else (raw orelse return failed)[0..len];
    if (!std.unicode.utf8ValidateSlice(query)) return failed;
    return @intFromBool(self.view.find(query, backwards == 1));
}

export fn tidal_diff_clear_match(handle: ?*OwnedDiff) void {
    if (handle) |self| self.view.clearMatch();
}

export fn tidal_diff_event(handle: ?*OwnedDiff, raw: ?*const [6]u32) u32 {
    const self = handle orelse return failed;
    return @intFromBool(self.view.handle(native.eventFromWords(raw) orelse return failed));
}

export fn tidal_diff_draw(handle: ?*OwnedDiff, ctx: ?*Context, area: ?*const Rect, colors: ?*const Theme) u32 {
    const self = handle orelse return 0;
    self.view.draw(native.canvas(ctx, area) orelse return self.retire(), diff.Theme.fromBase(native.theme(colors)));
    self.surface.bind(ctx);
    return 1;
}

export fn tidal_diff_draw_dusk(handle: ?*OwnedDiff, ctx: ?*Context, area: ?*const Rect) u32 {
    const self = handle orelse return 0;
    const canvas = native.canvas(ctx, area) orelse return self.retire();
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

const registry = "Other\x00\x00\x00\x00" ++
    "Open\x00Ctrl+O\x00\x00load\x00海\x00\x00" ++
    "Open\x00\x00Read only\x00公開\x00\x00";

test "owned command results use original indices and cannot choose disabled commands" {
    var data = registry.*;
    const palette = tidal_palette_create(&data, data.len).?;
    defer tidal_palette_destroy(palette);
    @memset(&data, 0);
    try t.expectEqual(3, tidal_palette_count(palette));
    try t.expectEqual(1, tidal_palette_selected(palette));
    try t.expectEqual(1, tidal_palette_event(palette, &words(1, 0, '海')));
    try t.expectEqual(2, tidal_palette_selected(palette));
    try t.expectEqual(4, tidal_palette_event(palette, &words(1, 1, 0)));
    var query = [_]u8{0xee} ** 3;
    try t.expectEqual(3, tidal_palette_query(palette, &query, 2));
    try t.expectEqual(0xee, query[0]);
    try t.expectEqual(3, tidal_palette_query(palette, &query, 3));
    try t.expectEqualStrings("海", &query);
    tidal_palette_reset(palette);
    try t.expectEqual(1, tidal_palette_event(palette, &words(1, 0, '公')));
    try t.expectEqual(5, tidal_palette_event(palette, &words(1, 1, 0)));
    try t.expectEqual(3, tidal_palette_selected(palette));
    try t.expectEqual(failed, tidal_palette_event(palette, &words(1, 500, 0)));
    try t.expectEqual(0, tidal_palette_draw(palette, null, null, null));
    _ = tidal_palette_event(palette, &words(4, 0, 0));
    _ = tidal_palette_event(palette, &words(5, 0, '\n'));
    try t.expectEqual(3, tidal_palette_event(palette, &words(6, 0, 0)));
    try t.expectEqual(3, tidal_palette_event(palette, &words(1, 1, 0)));
}

test "packed command records reject malformed fields, invalid UTF-8 and oversized registries" {
    const empty = tidal_palette_create(null, 0).?;
    defer tidal_palette_destroy(empty);
    try t.expectEqual(0, tidal_palette_count(empty));
    try t.expectEqual(0, tidal_palette_selected(empty));
    for ([_]Text{
        "title",                     "title\x00",             "title\x00\x00",        "title\x00\x00\x00",    "title\x00\x00\x00alias\x00",
        "\x00\x00\x00\x00",          "x\x00\x00\x00\x00\x00", "x\x00\x00a\n\x00\x00", "\xff\x00\x00\x00\x00", "x\x00\u{009b}\x00\x00\x00",
        "x\x00\x00\x00\x7f\x00\x00",
    }) |bad| try t.expect(tidal_palette_create(bad.ptr, @intCast(bad.len)) == null);
    try t.expect(tidal_palette_create(null, 1) == null);
    try t.expect(tidal_palette_create(null, (1 << 20) + 1) == null);
    const many = "x\x00\x00\x00\x00" ** 8193;
    try t.expect(tidal_palette_create(many.ptr, many.len) == null);
    const aliases = "x\x00\x00\x00" ++ "a\x00" ** 65537 ++ "\x00";
    try t.expect(tidal_palette_create(aliases.ptr, aliases.len) == null);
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
    const p = try OwnedPalette.init(a, registry);
    defer tidal_palette_destroy(p);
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
