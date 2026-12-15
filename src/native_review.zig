//! Native command palette. Each handle owns the snapshot
//! it displays. Events never call the host or act on the user's behalf.
const std = @import("std");
const builtin = @import("builtin");
const Context = @import("ffi.zig").Context;
const native = @import("native_widgets.zig");
const Rect = native.Rect;
const Theme = native.Theme;
const Palette = @import("commands.zig").CommandPalette;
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
    surface: @import("ffi.zig").SurfaceRef,

    fn invalidateView(self: *OwnedPalette) void {
        self.palette.picker.invalidateView();
        self.surface.bind(null);
    }

    fn init(backing: std.mem.Allocator, records: Text) !*OwnedPalette {
        const self = try backing.create(OwnedPalette);
        errdefer backing.destroy(self);
        self.surface = .{};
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
    self.surface.bind(null);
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
    if (!self.surface.current()) self.invalidateView();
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
    const c = native.canvas(ctx, area) orelse return 0;
    if (self.surface.life != null and !self.surface.matches(ctx)) self.invalidateView();
    self.surface.bind(ctx);
    self.palette.draw(c, native.theme(colors));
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

fn exerciseAllocations(a: std.mem.Allocator) !void {
    const p = try OwnedPalette.init(a, registry);
    defer tidal_palette_destroy(p);
}

test "a failed allocation while copying commands leaves no live palette" {
    try t.checkAllAllocationFailures(t.allocator, exerciseAllocations, .{});
}

test "command confirmation follows the last drawn surface across resize and destruction" {
    const api = struct {
        extern fn tidal_create(w: u32, h: u32) ?*Context;
        extern fn tidal_destroy(ctx: ?*Context) void;
        extern fn tidal_resize(ctx: ?*Context, w: u32, h: u32) u32;
    };
    const p = tidal_palette_create(registry, registry.len).?;
    defer tidal_palette_destroy(p);
    const enter = words(1, 1, 0);
    var click = words(2, 0, 0);
    click[4] = std.mem.nativeToLittle(u32, 2);
    click[5] = std.mem.nativeToLittle(u32, 2);
    try t.expectEqual(4, tidal_palette_event(p, &enter)); // keyboard-only
    const area = Rect{ .x = 0, .y = 0, .w = 30, .h = 6 };
    const a = api.tidal_create(30, 6).?;
    defer api.tidal_destroy(a);
    try t.expectEqual(1, tidal_palette_draw(p, a, &area, null));
    try t.expectEqual(1, api.tidal_resize(a, 30, 6));
    try t.expectEqual(4, tidal_palette_event(p, &enter));
    try t.expectEqual(1, api.tidal_resize(a, 10, 1));
    try t.expectEqual(1, api.tidal_resize(a, 30, 6));
    try t.expectEqual(0, tidal_palette_event(p, &click));
    try t.expectEqual(1, tidal_palette_selected(p));
    try t.expectEqual(0, tidal_palette_event(p, &enter));
    try t.expectEqual(1, tidal_palette_draw(p, a, &area, null));
    {
        const b = api.tidal_create(30, 6).?;
        defer api.tidal_destroy(b);
        try t.expectEqual(1, tidal_palette_draw(p, b, &area, null));
        try t.expectEqual(1, api.tidal_resize(a, 10, 1));
        try t.expectEqual(1, tidal_palette_event(p, &click));
        try t.expectEqual(2, tidal_palette_selected(p));
    }
    try t.expectEqual(0, tidal_palette_event(p, &enter));
    try t.expectEqual(1, api.tidal_resize(a, 30, 6));
    try t.expectEqual(1, tidal_palette_draw(p, a, &area, null));
    try t.expectEqual(4, tidal_palette_event(p, &enter));
    try t.expectEqual(2, tidal_palette_selected(p));
}
