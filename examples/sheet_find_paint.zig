//! Search the decoded field, then paint only complete display glyphs.
//! Keep the list and its column widths untouched when the hit is offscreen.
const std = @import("std");
const ui = @import("tidal");
const View = @import("sheet_view.zig");
const Table = @import("sheet_table.zig");
const Match = ui.search.Match;
const Text = []const u8;
const Canvas = ui.Canvas;
const label = ui.widgets.label;
// At smaller widths the heading carries n/N, leaving room for Help.
const step_buttons = 70;

fn muted(t: ui.widgets.Theme) ui.Style {
    return .{ .fg = t.muted, .bg = t.bg };
}

pub fn heading(self: *View, c: Canvas, t: ui.widgets.Theme) void {
    const hits = &(self.search.hits orelse return);
    var buf: [48]u8 = undefined;
    const count = std.fmt.bufPrint(&buf, "{d}/{d}", .{ self.search.rank + 1, hits.count }) catch unreachable;
    if (count.len > c.w) return;
    label(c, count, .right, .{ .fg = t.accent, .bg = t.bg, .attrs = .{ .bold = true } });
    var right = c.w -| (count.len + 2);
    if (hits.count > 1 and c.w < step_buttons and right >= 12) {
        _ = c.text(right - 3, 0, "n/N", muted(t));
        right -= 5;
    }
    var x: usize = 0;
    if (c.w >= 70 and self.options.name.len > 0 and !self.options.sample) {
        const name = if (std.mem.eql(u8, self.options.name, "-")) "stdin" else self.options.name;
        const slot = c.view(.{ .w = c.w / 3, .h = 1 });
        var st = t.normal();
        st.attrs.bold = true;
        ui.workspace.middle(slot, name, st);
        x = @min(slot.w, ui.width(name)) + 3;
    }
    if (right >= x + 7) x += c.text(x, 0, "Find  ", muted(t));
    if (right > x) label(c.view(.{ .x = x, .w = right - x, .h = 1 }), hits.query.text(), .left, t.normal());
}

// Match offsets refer to the decoded field, never the quoted CSV spelling.
// Use the same one-cell line and tab symbols as the grid. An ellipsis alone
// must not unlock Enter when even the first matching glyph cannot fit.
fn snippet(c: Canvas, text: Text, hit: Match, t: ui.widgets.Theme) bool {
    const accent = ui.Style{ .fg = t.accent, .bg = t.bg, .attrs = .{ .bold = true, .underline = true } };
    const part = ui.widgets.excerpt(c, text, hit, t.normal(), accent) catch return false;
    return part.hit_start != part.hit_end;
}

pub fn result(self: *View, c: Canvas, t: ui.widgets.Theme) void {
    const at = self.grid.cursor;
    var addr: [16]u8 = undefined;
    const address = Table.address(at, &addr);
    const query = &self.search.hits.?.query;
    // Give the complete query first claim on the available cells.
    const query_width = ui.width(query.text());
    const name = self.table.heading(at.column, &self.storage.cell);
    var x = c.text(0, 0, address, .{ .fg = t.accent, .bg = t.bg, .attrs = .{ .bold = true } }) + 2;
    if (c.w >= 44 and x + @min(20, c.w / 5) + 2 + query_width <= c.w) {
        const slot = c.view(.{ .x = x, .w = @min(20, c.w / 5), .h = 1 });
        label(slot, name, .left, muted(t));
        x += @min(slot.w, ui.width(name)) + 2;
    }
    var buf: [32]u8 = undefined;
    const record = std.fmt.bufPrint(&buf, "record {d}", .{self.table.order.source(at.row) + 1}) catch unreachable;
    var end = c.w;
    if (end >= x + record.len + 2 + @max(28, query_width)) {
        label(c, record, .right, muted(t));
        end -= record.len + 2;
    }
    const text = self.table.value(at.row, at.column, &self.storage.cell) orelse return;
    const m = query.find(text) orelse return;
    if (end > x) self.search.shown = snippet(c.view(.{ .x = x, .w = end - x, .h = 1 }), text, m, t);
}

fn feedback(self: *const View, width: usize) ?Text {
    const field = &self.search.field;
    if (field.paste.active) return "Pasting…";
    if (field.submission() == null) {
        const message = "Edit rejected. Retry with one line, up to 256 bytes";
        if (width >= message.len) return message;
        return if (width >= "Edit rejected. Retry".len) "Edit rejected. Retry" else "Rejected";
    }
    return switch (self.search.feedback) {
        .none => null,
        .empty => if (width >= "Enter search text".len) "Enter search text" else "Enter text",
        .missing => "No matches",
        .failed => if (width >= "Search failed".len) "Search failed" else "Failed",
    };
}

pub fn footer(self: *View, c: Canvas, bottom: usize, focused: bool, t: ui.widgets.Theme) void {
    const field = &self.search.field;
    const info = c.view(.{ .y = c.h -| @max(1, bottom), .w = c.w, .h = 1 });
    const last = c.view(.{ .y = c.h - 1, .w = c.w, .h = 1 });
    var actions: [7]View.Footer.Action = undefined;
    var n: usize = 0;
    switch (self.mode) {
        .find => {
            const room = c.w -| @as(usize, if (c.w < 22) 5 else 12);
            const message = feedback(self, room);
            if (message != null and (bottom < 2 or ui.width(message.?) > room)) {
                // A very short pane still has to distinguish a failed
                // search from an empty one. Retire the editor's hit area.
                field.draw(info.view(.{}), "", focused, t);
                label(info, message.?, .left, t.normal());
            } else {
                const x = if (info.w >= 10) info.text(0, 0, "Find  ", .{ .fg = t.accent, .bg = t.bg, .attrs = .{ .bold = true } }) else 0;
                field.draw(info.view(.{ .x = x, .w = info.w - x, .h = 1 }), "Text in cells", focused, t);
                if (message) |msg| {
                    actions[n] = .{ .key = msg, .label = "", .priority = 8 };
                    n += 1;
                } else if (field.value().len != 0) {
                    actions[n] = .{ .id = .enter, .key = "Enter", .label = "Find", .priority = 8 };
                    n += 1;
                }
            }
        },
        .searching => {
            const x = info.text(0, 0, "Searching…  ", muted(t));
            label(info.view(.{ .x = x, .w = info.w - x, .h = 1 }), field.value(), .left, t.normal());
        },
        .results => {
            result(self, info, t);
            if (self.search.shown) {
                actions[n] = .{ .id = .enter, .key = "Enter", .label = "Select", .priority = 9 };
                n += 1;
                actions[n] = .{ .id = .inspect, .key = "Space", .label = "Inspect", .compact = "View", .priority = 8 };
                n += 1;
                if (self.search.hits.?.count > 1 and c.w >= step_buttons) {
                    actions[n] = .{ .id = .next, .key = "n", .label = "Next", .priority = 7 };
                    actions[n + 1] = .{ .id = .previous, .key = "N", .label = "Prev", .priority = 7 };
                    n += 2;
                }
                actions[n] = .{ .id = .find, .key = "/", .label = "Edit" };
                n += 1;
            } else {
                info.clear(t.normal());
                label(info, "Resize", .left, muted(t));
            }
        },
        else => unreachable,
    }
    if (bottom < 2) return self.footer.invalidate();
    const trailing = n;
    const results = self.mode == .results;
    if (results and self.search.shown) {
        actions[n] = .{ .id = .help, .key = "?", .label = "Help", .compact = "", .priority = 9 };
        n += 1;
    }
    actions[n] = .{ .id = .back, .key = "Esc", .label = if (results) "Back" else "Cancel", .compact = if (c.w < 22 or results) "" else null, .priority = 10 };
    _ = self.footer.draw(last, actions[0 .. n + 1], .{
        .theme = t,
        .primary = if (trailing > 0) 0 else null,
        .trailing = trailing,
        .padding = 0,
        .gap = 2,
    }) catch unreachable;
}

test "a narrow excerpt shows a trailing match and highlights both cells of a wide glyph" {
    var grid = try ui.Grid.init(std.testing.allocator, 10, 1);
    defer grid.deinit();
    const c = grid.canvas();
    const text = "other words\r\n東京";
    const m = Match{ .start = text.len - 6, .end = text.len };
    try std.testing.expect(snippet(c, text, m, .{}));
    try std.testing.expectEqual(@as(u21, '…'), c.get(0, 0).cp);
    try std.testing.expectEqual(@as(u21, '↵'), c.get(5, 0).cp);
    for (6..10) |x| try std.testing.expect(c.get(x, 0).style.attrs.underline);
    c.clear(.{});
    try std.testing.expect(snippet(c.view(.{ .w = 2, .h = 1 }), text, m, .{}));
    try std.testing.expectEqual(@as(u21, '東'), c.get(0, 0).cp);
    try std.testing.expect(!snippet(c.view(.{ .w = 1, .h = 1 }), text, m, .{}));
}

test "search layout follows a resized match until the reader scrolls away" {
    const t = std.testing;
    var table = try Table.init(t.allocator, "note,id\n\"" ++ "0123456789" ** 150 ++ "\r\nCafe\u{301} 東京\",B", ',', true, null);
    defer table.deinit();
    var storage = View.Storage{};
    var v = try View.init(t.allocator, &table, &storage, null, .{ .emit = true, .name = "stations.csv" });
    defer v.deinit();
    var screen = try ui.testing.init(t.allocator, &v, 36, 8, .{ .mode = .mono });
    defer screen.deinit();
    _ = screen.step(0);
    screen.feed("/Cafe\r");
    for ([_]usize{ 120, 36, 24, 86 }) |width| {
        try screen.resize(width, switch (width) {
            120 => 36,
            36 => 8,
            24 => 6,
            else => 1,
        });
        _ = screen.step(0);
        try screen.expectContains("Cafe\u{301}");
        try t.expect(!v.export_visible);
        if (width == 120) try screen.expectContains("stations.csv");
    }
    try t.expectEqual(@as(usize, 0), v.grid.window.body.h);
    try screen.resize(36, 8);
    _ = screen.step(0);
    screen.feed(" ");
    _ = screen.step(0);
    try screen.expectContains("Cafe\u{301}");
    _ = screen.press(.page_up);
    _ = screen.step(0);
    const anchor = v.scroll.first * 35;
    try t.expect(anchor > 0);
    try screen.resize(24, 6);
    _ = screen.step(0);
    try t.expectEqual(anchor / 23, v.scroll.first);
    try screen.expectContains("m Match");
    try screen.clickId(&v.footer, .match);
    _ = screen.step(0);
    try t.expect(v.preview.top_byte == null and v.mode == .details);
    try screen.expectContains("Cafe\u{301}");
    _ = screen.press(.home);
    _ = screen.step(0);
    try t.expectEqual(@as(usize, 0), v.scroll.first);
    screen.feed("m");
    _ = screen.step(0);
    try screen.expectContains("Cafe\u{301}");
    try t.expect(!v.accepted and !v.export_visible and v.mode == .details);
    _ = screen.press(.tab);
    _ = screen.step(0);
    try t.expect(v.raw and v.footer.bounds(.match) == null);
}

test "one-line matches keep the final flag, visible controls and a whole combining cluster" {
    const t = std.testing;
    const text = "🇯🇵" ** 125 ++ "\r\n\t" ++ "e\u{301}";
    const hit = Match{ .start = text.len - 3, .end = text.len - 2 };
    var grid = try ui.Grid.init(t.allocator, 6, 1);
    defer grid.deinit();
    const c = grid.canvas();
    try t.expect(snippet(c, text, hit, .{}));
    try t.expectEqual(@as(u21, '…'), c.get(0, 0).cp);
    try t.expectEqual(@as(u21, '↵'), c.get(3, 0).cp);
    try t.expectEqual(@as(u21, '⇥'), c.get(4, 0).cp);
    try t.expectEqual(@as(u21, 'e'), c.get(5, 0).cp);
    try t.expectEqual(0x301, c.get(5, 0).tail.a);
    try t.expect(c.get(5, 0).style.attrs.underline and !c.get(4, 0).style.attrs.underline);
}
