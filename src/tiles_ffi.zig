//! A portable value snapshot. No handle, retained pointers or heap storage.
const std = @import("std");
const limit = @import("core.zig").Grid.max_axis;
const Rect = @import("abi_draw.zig").Rect;
const Code = @import("input.zig").Code;
const Tiles = @import("tiles.zig");
const none = std.math.maxInt(u32);

const Options = extern struct {
    min_width: u32,
    min_height: u32,
    gap_x: u32,
    gap_y: u32,
    max_columns: u32,
    max_rows: u32,
};

fn valid(r: Rect) bool {
    return r.x <= limit and r.y <= limit and r.w <= limit - r.x and r.h <= limit - r.y;
}

const Page = extern struct {
    area: Rect,
    count: u32,
    first: u32,
    end: u32,
    columns: u32,
    rows: u32,
    gap_x: u32,
    gap_y: u32,

    // Validate caller-owned data before using any dimension as a divisor.
    fn read(self: Page) ?Tiles {
        if (!valid(self.area) or self.gap_x > limit or self.gap_y > limit) return null;
        if (self.area.w == 0 or self.area.h == 0) return null;
        const cols = self.columns;
        const rows = self.rows;
        if (cols == 0 or cols > (self.area.w + self.gap_x) / (1 + self.gap_x) or
            rows == 0 or rows > (self.area.h + self.gap_y) / (1 + self.gap_y)) return null;
        if (self.first >= self.count or self.first % cols != 0 or
            self.end != @min(self.count, self.first +| cols * rows)) return null;
        if (self.first > 0 and self.count - self.first <= cols * (rows - 1)) return null;
        return .{
            .area = self.area.area(),
            .count = self.count,
            .first = self.first,
            .end = self.end,
            .columns = cols,
            .rows = rows,
            .gap_x = self.gap_x,
            .gap_y = self.gap_y,
        };
    }
};

export fn tidal_tiles_layout(bounds: ?*const Rect, count: u32, options: ?*const Options, first: u32, reveal: u32, out: ?*Page) u32 {
    const b = (bounds orelse return 0).*;
    const o = (options orelse return 0).*;
    const dst = out orelse return 0;
    if (!valid(b) or o.min_width == 0 or o.min_height == 0 or o.min_width > limit or o.min_height > limit or
        o.max_columns > limit or o.max_rows > limit or o.gap_x > limit or o.gap_y > limit) return 0;
    const p = Tiles.init(b.area(), count, .{
        .min_width = o.min_width,
        .min_height = o.min_height,
        .max_columns = o.max_columns,
        .max_rows = o.max_rows,
        .gap_x = o.gap_x,
        .gap_y = o.gap_y,
        .first = first,
        .reveal = if (reveal == none) null else reveal,
    });
    dst.* = .{
        .area = b,
        .count = count,
        .first = @intCast(p.first),
        .end = @intCast(p.end),
        .columns = @intCast(p.columns),
        .rows = @intCast(p.rows),
        .gap_x = o.gap_x,
        .gap_y = o.gap_y,
    };
    return 1;
}

export fn tidal_tiles_rect(tiles: ?*const Page, index: u32, out: ?*Rect) u32 {
    const page = (tiles orelse return 0).read() orelse return 0;
    const r = page.rect(index) orelse return 0;
    (out orelse return 0).* = Rect.fromRect(r);
    return 1;
}

export fn tidal_tiles_hit(tiles: ?*const Page, x: u32, y: u32) u32 {
    const page = (tiles orelse return none).read() orelse return none;
    return @intCast(page.hit(x, y) orelse return none);
}

export fn tidal_tiles_step(tiles: ?*const Page, index: u32, code: u32) u32 {
    if (code < @intFromEnum(Code.up) or code > @intFromEnum(Code.page_down)) return none;
    const page = (tiles orelse return none).read() orelse return none;
    return @intCast(page.step(index, @enumFromInt(code)) orelse return none);
}

test "tile queries reject malformed snapshots, bad bounds and absent output buffers" {
    const t = std.testing;
    const area = Rect{ .x = 7, .y = 4, .w = 33, .h = 15 };
    const opts = Options{ .min_width = 8, .min_height = 4, .gap_x = 1, .gap_y = 1, .max_columns = 3, .max_rows = 3 };
    var frame: Page = undefined;
    try t.expectEqual(1, tidal_tiles_layout(&area, none, &opts, none, none, &frame));
    try t.expectEqual(3, frame.columns);
    try t.expectEqual(3, frame.rows);
    try t.expectEqual(none - 9, frame.first);
    try t.expectEqual(none, frame.end);
    try t.expectEqual(none - 1, tidal_tiles_hit(&frame, 39, 18));
    try t.expectEqual(none - 1, tidal_tiles_step(&frame, 0, @intFromEnum(Code.end)));
    const valid_frame = frame;
    var r = area;
    try t.expectEqual(0, tidal_tiles_layout(null, 1, &opts, 0, 0, &frame));
    try t.expectEqual(0, tidal_tiles_layout(&area, 1, null, 0, 0, &frame));
    try t.expectEqual(0, tidal_tiles_layout(&area, 1, &opts, 0, 0, null));
    try t.expectEqual(none, tidal_tiles_hit(null, 0, 0));
    try t.expectEqual(none, tidal_tiles_step(null, 0, @intFromEnum(Code.right)));
    try t.expectEqual(none, tidal_tiles_step(&frame, 0, none));
    try t.expectEqual(0, tidal_tiles_rect(&frame, none - 1, null));
    try t.expectEqual(0, tidal_tiles_rect(null, 0, &r));
    try t.expectEqual(0, tidal_tiles_rect(&frame, 0, &r));
    inline for (std.meta.fields(Options)) |field| {
        var invalid = opts;
        @field(invalid, field.name) = none;
        try t.expectEqual(0, tidal_tiles_layout(&area, 3, &invalid, 0, none, &frame));
    }
    inline for (std.meta.fields(Rect)) |field| {
        var invalid = area;
        @field(invalid, field.name) = none;
        try t.expectEqual(0, tidal_tiles_layout(&invalid, 3, &opts, 0, none, &frame));
        var stale = frame;
        stale.area = invalid;
        try t.expectEqual(0, tidal_tiles_rect(&stale, none - 1, &r));
    }
    inline for (std.meta.fields(Page)) |field| {
        if (field.type == u32) {
            var invalid = frame;
            @field(invalid, field.name) = if (@field(invalid, field.name) == none) 0 else none;
            try t.expectEqual(none, tidal_tiles_step(&invalid, 0, @intFromEnum(Code.right)));
            try t.expectEqual(none, tidal_tiles_hit(&invalid, 7, 4));
            try t.expectEqual(0, tidal_tiles_rect(&invalid, none - 1, &r));
        }
    }
    try t.expectEqual(valid_frame, frame);
    try t.expectEqual(area, r);
}
