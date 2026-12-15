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

fn hitIn(self: *const View, value: Text) ?Match {
    const hits = &(self.search.hits orelse return null);
    const m = hits.query.find(value) orelse return null;
    return .{
        .start = ui.unicode.snap(value, m.start, false),
        .end = ui.unicode.snap(value, m.end, true),
    };
}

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

// Measure the same units we paint. Both bytes of CRLF become one ↵.
fn unit(s: Text) struct { len: usize, width: usize } {
    if (std.mem.startsWith(u8, s, "\r\n")) return .{ .len = 2, .width = 1 };
    const g = ui.unicode.next(s).?;
    return .{ .len = g.len, .width = g.width };
}

// Find the longest whole suffix that fits alongside its leading ellipsis.
// Walking backward one flag at a time would repeatedly scan the same run
// of regional indicators. Snap once, then slide the window forward.
fn contextStart(prefix: Text, room: usize) usize {
    if (room == 0) return prefix.len;
    const bound = prefix.len -| room *| ui.unicode.max_glyph_bytes;
    var first = ui.unicode.snap(prefix, bound, false);
    if (first > 0 and prefix[first] == '\n' and prefix[first - 1] == '\r') first -= 1;
    var i = first;
    var cells: usize = 0;
    while (i < prefix.len) {
        const add = unit(prefix[i..]);
        cells += add.width;
        i += add.len;
        while (cells + @as(usize, @intFromBool(first > 0)) > room) {
            const drop = unit(prefix[first..]);
            cells -= drop.width;
            first += drop.len;
        }
    }
    return first;
}

// Allocate context on both sides, reclaiming unused space at the end.
// Newlines and tabs occupy one visible cell each, as in the table.
fn snippet(c: Canvas, text: Text, hit: Match, t: ui.widgets.Theme) bool {
    if (c.w == 0) return false;
    var used = ui.width(text[hit.start..hit.end]);
    const limit = used + (c.w -| (used + 2)) / 2;
    var after = hit.end;
    while (after < text.len and used < limit) {
        const glyph = unit(text[after..]);
        if (used + glyph.width > limit) break;
        used += glyph.width;
        after += glyph.len;
    }
    used += @intFromBool(after < text.len);
    var start = contextStart(text[0..hit.start], c.w -| used);
    // Prefer a complete word over a short fragment in prose. Never skip
    // data on the strength of punctuation alone (identifiers, URLs).
    if (start > 0 and text[start - 1] != ' ') {
        if (std.mem.indexOfScalar(u8, text[start..hit.start], ' ')) |space| {
            const next = start + space + 1;
            if (next < hit.start and next - start <= c.w / 3 and ui.unicode.snap(text, next, false) == next) start = next;
        }
    }
    var x: usize = 0;
    if (start > 0) x = c.text(0, 0, "…", muted(t));
    var shown = false;
    while (start < text.len and x < c.w) {
        const tail = text[start..];
        const g = unit(tail);
        const len = g.len;
        if (g.width > c.w - x or (g.width == c.w - x and len < tail.len)) {
            c.put(x, 0, '…', muted(t));
            break;
        }
        const mark = start >= hit.start and start < hit.end;
        const glyph = switch (tail[0]) {
            '\n', '\r' => "↵",
            '\t' => "⇥",
            else => tail[0..len],
        };
        x += c.text(x, 0, glyph, if (mark) .{ .fg = t.accent, .bg = t.bg, .attrs = .{ .bold = true, .underline = true } } else t.normal());
        shown = shown or mark;
        start += len;
    }
    return shown;
}

pub fn result(self: *View, c: Canvas, t: ui.widgets.Theme) void {
    const at = self.grid.cursor;
    var addr: [16]u8 = undefined;
    const address = Table.address(at, &addr);
    const name = self.table.heading(at.column, &self.storage.cell);
    var x = c.text(0, 0, address, .{ .fg = t.accent, .bg = t.bg, .attrs = .{ .bold = true } }) + 2;
    if (c.w >= 44 and x + 26 < c.w) {
        const slot = c.view(.{ .x = x, .w = @min(20, c.w / 5), .h = 1 });
        label(slot, name, .left, muted(t));
        x += @min(slot.w, ui.width(name)) + 2;
    }
    var buf: [32]u8 = undefined;
    const record = std.fmt.bufPrint(&buf, "record {d}", .{self.table.order.source(at.row) + 1}) catch unreachable;
    var end = c.w;
    if (end >= x + record.len + 30) {
        label(c, record, .right, muted(t));
        end -= record.len + 2;
    }
    const text = self.table.value(at.row, at.column, &self.storage.cell) orelse return;
    const m = hitIn(self, text) orelse return;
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
    try std.testing.expect(!snippet(c.view(.{ .w = 2, .h = 1 }), text, m, .{}));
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
}

test "context is the longest whole suffix, even inside a long run of paired flags" {
    const t = std.testing;
    // Construct the reference by walking from the true start of the field.
    for ([_]Text{ "👨‍👩‍👧‍👦e\u{301}\t漢字\r\nend", "🇯🇵" ** 125 ++ "🇯", "a\r\n" ** 257, "a" ** 720 ++ "京" }) |value| {
        for (0..33) |room| {
            var expected = value.len;
            var first: usize = 0;
            var cells = ui.width(value) - std.mem.count(u8, value, "\r\n");
            while (first < value.len) {
                if (cells + @as(usize, @intFromBool(first != 0)) <= room) {
                    expected = first;
                    break;
                }
                const crlf = std.mem.startsWith(u8, value[first..], "\r\n");
                const g = ui.unicode.next(value[first..]).?;
                first += if (crlf) 2 else g.len;
                cells -= if (crlf) 1 else g.width;
            }
            try t.expectEqual(expected, contextStart(value, room));
        }
    }
}
