//! A single line of independently styled, indivisible phrases. Layout
//! carries only cell bounds and the selected form, never borrowed text.
const std = @import("std");
const core = @import("core.zig");
const design = @import("design.zig");
const metrics = @import("hint_metrics.zig");
const validCaption = @import("hint_keys.zig").validCaption;
const max_axis = core.Grid.max_axis;
pub const max_facts = @import("hints.zig").max_items;

pub const Fact = struct {
    text: []const u8,
    short: []const u8 = "",
    part: design.Part = .secondary,
    priority: u8 = 0,
    trailing: bool = false,
    /// A minimum column width, applied to the whole group or none of it.
    reserve_cells: usize = 0,
};

pub const Slot = struct {
    bounds: core.Rect = .{},
    form: enum(u32) { hidden, full, short } = .hidden,
};

pub const Layout = struct {
    count: usize,
    shown: usize = 0,
    gap: usize = 0,
    slots: [max_facts]Slot = @splat(.{}),

    pub fn placements(self: *const Layout) []const Slot {
        return self.slots[0..self.count];
    }
};

/// Keep complete phrases in priority order, preferring earlier items on
/// ties. Restore longer labels, then reservations, then the system gap.
/// Position both groups in source order, with at least one cell between
/// neighbors. Bounds are absolute and exclude reserved padding.
pub fn measure(area: core.Rect, system: design.System, facts: []const Fact) !Layout {
    if (area.x +| area.w > max_axis or area.y +| area.h > max_axis) return error.InvalidArea;
    if (facts.len > max_facts) return error.TooManyFacts;
    var bytes: usize = 1 << 20;
    for (facts) |fact| {
        if (fact.reserve_cells > max_axis) return error.InvalidReservation;
        if (fact.text.len +| fact.short.len > bytes) return error.TextTooLong;
        bytes -= fact.text.len + fact.short.len;
        if (!validCaption(fact.text) or (fact.short.len != 0 and !validCaption(fact.short)))
            return error.InvalidCaption;
    }
    var result = Layout{ .count = facts.len };
    if (area.h == 0 or area.w == 0) return result;
    var indices: [max_facts]u8 = undefined;
    const order = metrics.rank(facts, &indices);
    var full: [max_facts]usize = undefined;
    var left = area.w;
    for (order) |i| {
        const fact = facts[i];
        full[i] = metrics.measure(fact.text, area.w);
        const short = if (fact.short.len == 0) full[i] else metrics.measure(fact.short, area.w);
        const cells = @min(full[i], short);
        const cost = cells + @as(usize, @intFromBool(result.shown != 0));
        if (cost > left) continue;
        left -= cost;
        result.slots[i] = .{
            .form = if (short < full[i]) .short else .full,
            .bounds = .{ .y = area.y, .w = cells, .h = 1 },
        };
        result.shown += 1;
    }
    if (result.shown == 0) return result;
    var padding: usize = 0;
    for (order) |i| {
        const slot = &result.slots[i];
        if (slot.form == .hidden) continue;
        const extra = full[i] - slot.bounds.w;
        if (extra <= left) {
            slot.form = .full;
            slot.bounds.w = full[i];
            left -= extra;
        }
        padding += facts[i].reserve_cells -| slot.bounds.w;
    }
    const reserve = padding <= left;
    if (reserve) left -= padding;
    if (result.shown > 1) result.gap = @min(@max(1, system.gap(area.w)), 1 + left / (result.shown - 1));

    // Walk the trailing edge backwards so the last visible phrase is
    // flush right, even if an earlier phrase has a wider reservation.
    var start = area.x;
    var end = area.x + area.w;
    for (0..facts.len) |n| {
        const i = facts.len - 1 - n;
        const a = &result.slots[n];
        if (!facts[n].trailing and a.form != .hidden) {
            a.bounds.x = start;
            start += result.gap + @max(a.bounds.w, if (reserve) facts[n].reserve_cells else 0);
        }
        const b = &result.slots[i];
        if (facts[i].trailing and b.form != .hidden) {
            b.bounds.x = end - b.bounds.w;
            end -|= result.gap + @max(b.bounds.w, if (reserve) facts[i].reserve_cells else 0);
        }
    }
    return result;
}

/// Replace only the first row. Invalid input leaves every cell intact.
pub fn paint(c: core.Canvas, system: design.System, facts: []const Fact) !Layout {
    const result = try measure(.{ .x = c.ox, .y = c.oy, .w = c.w, .h = c.h }, system, facts);
    const row = c.view(.{ .w = c.w, .h = 1 });
    row.clear(system.style(.body, .{}));
    for (result.placements(), facts) |slot, fact| {
        const text = switch (slot.form) {
            .hidden => continue,
            .full => fact.text,
            .short => fact.short,
        };
        _ = row.text(slot.bounds.x - c.ox, 0, text, system.style(fact.part, .{}));
    }
    return result;
}

const t = std.testing;

test "a status phrase never loses its unit or escapes its column" {
    const facts = [_]Fact{
        .{ .text = "4 errors", .short = "E 4", .part = .danger, .priority = 9 },
        .{ .text = "位置 1/4", .short = "1/4", .priority = 10, .trailing = true, .reserve_cells = 12 },
        .{ .text = "6 warnings", .short = "W 6", .part = .warning, .priority = 1 },
        .{ .text = "東京駅", .short = "駅", .trailing = true },
        .{ .text = "cafe\u{301}", .priority = 1 },
    };
    var grid = try core.Grid.init(t.allocator, 130, 4);
    defer grid.deinit();
    const c = grid.canvas();
    for ([_]usize{ 0, 1, 2, 3, 8192 }) |gap| {
        const system = design.System{ .gap_cells = gap };
        for (0..127) |width| {
            c.fill(c.bounds(), '#', .{});
            const rect = core.Rect{ .x = 2, .y = 1, .w = width, .h = 2 };
            const plan = try measure(rect, system, &facts);
            const frame = try paint(c.view(rect), system, &facts);
            try t.expectEqualDeep(plan, frame);
            var used: usize = 0;
            var edge = rect.x;
            for ([_]bool{ false, true }) |trailing| {
                for (facts, frame.placements()) |fact, slot| {
                    if (fact.trailing != trailing) continue;
                    const text = switch (slot.form) {
                        .hidden => {
                            try t.expectEqualDeep(core.Rect{}, slot.bounds);
                            continue;
                        },
                        .full => fact.text,
                        .short => fact.short,
                    };
                    const r = slot.bounds;
                    try t.expect(r.x >= edge and r.x + r.w <= rect.x + width and r.h == 1 and r.y == 1);
                    try t.expectEqual(@import("unicode.zig").width(text), r.w);
                    try t.expectEqualDeep(system.style(fact.part, .{}), c.get(r.x, r.y).style);
                    edge = r.x + r.w + 1;
                    used += 1;
                }
            }
            try t.expectEqual(used, frame.shown);
            if (width >= 3) try t.expect(frame.slots[1].form != .hidden);
            if (width == 7) try t.expect(frame.slots[0].form == .short and frame.slots[1].form == .short);
            for ([_][2]usize{ .{ 1, 1 }, .{ width + 2, 1 }, .{ 2, 0 }, .{ 2, 2 } }) |p|
                try t.expectEqual(@as(u21, '#'), c.get(p[0], p[1]).cp);
        }
    }
}

test "reserve the entire group or use natural widths, retaining source order on ties" {
    const facts = [_]Fact{
        .{ .text = "a", .reserve_cells = 4 },
        .{ .text = "b" },
        .{ .text = "c", .trailing = true },
        .{ .text = "d", .trailing = true, .reserve_cells = 4 },
    };
    const wide = try measure(.{ .w = 16, .h = 1 }, .{}, &facts);
    const narrow = try measure(.{ .w = 10, .h = 1 }, .{}, &facts);
    for (0..4, [_]usize{ 0, 6, 9, 15 }, [_]usize{ 0, 3, 6, 9 }) |i, x, y| {
        try t.expectEqual(x, wide.slots[i].bounds.x);
        try t.expectEqual(y, narrow.slots[i].bounds.x);
    }
    const tie = try measure(.{ .w = 1, .h = 1 }, .{}, &facts);
    try t.expect(tie.shown == 1 and tie.slots[0].form == .full);
    const empty = try measure(.{ .w = 16 }, .{}, &facts);
    try t.expectEqual(@as(usize, 0), empty.shown);
    const many = [_]Fact{.{ .text = "A" }} ** (max_facts + 1);
    try t.expectError(error.TooManyFacts, measure(.{}, .{}, &many));
    try t.expectError(error.InvalidArea, measure(.{ .x = std.math.maxInt(usize), .w = 10 }, .{}, &facts));
    try t.expectError(error.InvalidReservation, measure(.{}, .{}, &.{.{ .text = "a", .reserve_cells = 8193 }}));
    for ([_][]const u8{ "\t", "　", "\xff", "bad\n", "\u{80}", "\u{2029}" }) |bad| {
        try t.expectError(error.InvalidCaption, measure(.{}, .{}, &.{.{ .text = bad }}));
        try t.expectError(error.InvalidCaption, measure(.{}, .{}, &.{.{ .text = "ok", .short = bad }}));
    }
}
