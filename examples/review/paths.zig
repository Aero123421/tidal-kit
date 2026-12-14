//! Compute the shortest distinguishing path suffix once per Git listing.
//! The full escaped path remains the picker label and --list output.
const std = @import("std");
const ui = @import("tidal");
const Text = []const u8;

fn before(paths: []const Text, lhs: usize, rhs: usize) bool {
    var a = std.mem.splitBackwardsScalar(u8, paths[lhs], '/');
    var b = std.mem.splitBackwardsScalar(u8, paths[rhs], '/');
    while (a.next()) |name| {
        const other = b.next() orelse return false;
        switch (std.mem.order(u8, name, other)) {
            .lt => return true,
            .gt => return false,
            .eq => {},
        }
    }
    return b.next() != null;
}

// Keep the first folder that differs, even if everything below it is shared.
fn required(path: Text, other: Text) Text {
    var a = std.mem.splitBackwardsScalar(u8, path, '/');
    var b = std.mem.splitBackwardsScalar(u8, other, '/');
    if (!std.mem.eql(u8, a.first(), b.first())) return "";
    while (a.next()) |folder| {
        if (b.next()) |peer| if (std.mem.eql(u8, folder, peer)) continue;
        const start = if (a.index) |end| end + 1 else 0;
        return path[start..];
    }
    return path;
}

pub fn suffixes(allocator: std.mem.Allocator, paths: []const Text) ![]Text {
    const result = try allocator.alloc(Text, paths.len);
    errdefer allocator.free(result);
    const order = try allocator.alloc(usize, paths.len);
    defer allocator.free(order);
    for (order, 0..) |*slot, i| slot.* = i;
    std.mem.sort(usize, order, paths, before);
    // All paths with a common suffix are adjacent in this ordering.
    for (order, 0..) |index, i| {
        const left = if (i > 0) required(paths[index], paths[order[i - 1]]) else "";
        const right = if (i + 1 < order.len) required(paths[index], paths[order[i + 1]]) else "";
        result[index] = if (left.len > right.len) left else right;
    }
    return result;
}

pub fn draw(c: ui.Canvas, path: Text, suffix: Text, directory: ui.Style, name: ui.Style) void {
    if (c.w < 5 or suffix.len == 0 or ui.width(path) <= c.w) return ui.widgets.pathLabel(c, path, directory, name);
    if (ui.width(suffix) <= c.w) return ui.widgets.pathLabel(c, suffix, directory, name);
    const parent = std.mem.indexOfScalar(u8, suffix, '/') orelse return ui.workspace.middle(c, path, name);
    const base = std.mem.lastIndexOfScalar(u8, suffix, '/').? + 1;
    const folder = suffix[0..parent];
    const file = suffix[base..];
    const separator: Text = if (base == parent + 1) "/" else "/…/";
    const gap = ui.width(separator);
    const budget = c.w - gap;
    const folder_width = @min(ui.width(folder), @max(budget / 2, budget -| ui.width(file)));
    ui.workspace.middle(c.view(.{ .w = folder_width, .h = 1 }), folder, directory);
    _ = c.text(folder_width, 0, separator, directory);
    ui.workspace.middle(c.view(.{ .x = folder_width + gap, .w = budget - folder_width, .h = 1 }), file, name);
}

test "duplicate basenames use the nearest distinct ancestor in Git order" {
    const t = std.testing;
    const labels = [_]Text{ "src/alpha/api/widgets/index.ts", "docs/readme", "src/beta/api/widgets/index.ts", "lib/海/index.ts", "index.ts" };
    const names = try suffixes(t.allocator, &labels);
    defer t.allocator.free(names);
    try t.expectEqualStrings("alpha/api/widgets/index.ts", names[0]);
    try t.expectEqualStrings("", names[1]);
    try t.expectEqualStrings("beta/api/widgets/index.ts", names[2]);
    try t.expectEqualStrings("海/index.ts", names[3]);
    try t.expectEqualStrings("index.ts", names[4]);
    var grid = try ui.Grid.init(t.allocator, 16, 1);
    defer grid.deinit();
    draw(grid.canvas(), labels[0], names[0], .{}, .{});
    try t.expectEqual(@as(u21, 'a'), grid.canvas().get(0, 0).cp);
    try t.expectEqual(@as(u21, '…'), grid.canvas().get(6, 0).cp);
    try t.expectEqual(@as(u21, 's'), grid.canvas().get(15, 0).cp);
}
