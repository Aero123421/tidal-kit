//! Read-only unified diff index and virtualized review pane.
const std = @import("std");
const core = @import("core.zig");
const widgets = @import("widgets.zig");
const input = @import("input.zig");
const uni = @import("unicode.zig");
const LineQuery = @import("casefold.zig").LineQuery;
const Text = []const u8;

pub const Limits = struct {
    max_bytes: usize = 8 * 1024 * 1024,
    max_rows: usize = 100_000,
    max_hunks: usize = 10_000,
};

pub const Stats = struct {
    files: usize = 0,
    hunks: usize = 0,
    additions: usize = 0,
    deletions: usize = 0,
};

pub const Hunk = struct {
    row: usize,
    path: Text,
};

// Resume no more than one block before the requested display column.
// If a wide glyph straddles a boundary, resume immediately after it.
const block = 128;
const Stop = struct {
    byte: usize = 0,
    column: usize = 0,

    fn orderByte(byte: usize, stop: Stop) std.math.Order {
        return std.math.order(byte, stop.byte);
    }
};

pub const Row = struct {
    kind: enum { header, context, added, removed, note },
    text: Text,
    hunk: usize,
    /// Zero denotes an absent line number.
    old: u32 = 0,
    new: u32 = 0,
    width: usize = 0,
    first_stop: usize = 0,
    direct: bool = false,

    fn measure(self: *Row, stops: *std.ArrayList(Stop)) !void {
        // A plain ASCII source line already has one byte per display cell.
        for (self.text) |b| {
            if (!std.ascii.isPrint(b)) break;
        } else {
            self.direct = true;
            self.width = self.text.len;
            return;
        }
        self.first_stop = stops.items.len;
        var byte: usize = 0;
        while (byte < self.text.len) {
            const rest = self.text[byte..];
            const g = uni.next(rest).?;
            const next = try std.math.add(usize, self.width, advance(rest, self.width, g));
            byte += g.len;
            if (next / block != self.width / block)
                try stops.append(.{ .byte = byte, .column = next });
            self.width = next;
        }
    }

    // A literal can start or end inside a display glyph. Include that
    // whole glyph, respecting the tab stops from the start of the line.
    fn columnAt(self: Row, stops: []const Stop, byte: usize, right: bool) usize {
        if (self.direct) return byte;
        const checkpoints = stops[self.first_stop..][0 .. self.width / block];
        const i = std.sort.upperBound(Stop, checkpoints, byte, Stop.orderByte);
        var pos = if (i == 0) Stop{} else checkpoints[i - 1];
        while (pos.byte < byte) {
            const rest = self.text[pos.byte..];
            const g = uni.next(rest).?;
            pos.byte += g.len;
            if (pos.byte > byte and !right) break;
            pos.column += advance(rest, pos.column, g);
        }
        return pos.column;
    }
};

/// Byte offset in Row.text and half-open display columns [start, end).
pub const Match = struct { row: usize, byte: usize, start: usize, end: usize };

// Preserve the source index for every side of a comparison. Pair a run
// of removed lines with immediately following additions in order. Context,
// hunk headers and missing-newline notes are strict alignment boundaries.
const Pair = struct {
    first: usize,
    added: usize = none,
    const none = std.math.maxInt(usize);
};

const Alignment = struct {
    pairs: []Pair,
    positions: []usize,
    count: usize = 0,

    fn init(a: std.mem.Allocator, rows: []const Row) !Alignment {
        const pairs = try a.alloc(Pair, rows.len);
        errdefer a.free(pairs);
        var result = Alignment{ .pairs = pairs, .positions = try a.alloc(usize, rows.len) };
        var i: usize = 0;
        while (i < rows.len) {
            if (rows[i].kind != .removed) {
                result.append(.{ .first = i });
                i += 1;
                continue;
            }
            const old = i;
            while (i < rows.len and rows[i].kind == .removed) i += 1;
            const new = i;
            while (i < rows.len and rows[i].kind == .added) i += 1;
            const shared = @min(new - old, i - new);
            for (0..shared) |j| result.append(.{ .first = old + j, .added = new + j });
            for (old + shared..new) |j| result.append(.{ .first = j });
            for (new + shared..i) |j| result.append(.{ .first = j });
        }
        return result;
    }

    fn append(self: *Alignment, pair: Pair) void {
        self.positions[pair.first] = self.count;
        if (pair.added != Pair.none) self.positions[pair.added] = self.count;
        self.pairs[self.count] = pair;
        self.count += 1;
    }

    fn deinit(self: Alignment, a: std.mem.Allocator) void {
        a.free(self.pairs);
        a.free(self.positions);
    }
};

pub const Patch = struct {
    allocator: std.mem.Allocator,
    rows: []const Row,
    hunks: []const Hunk,
    stats: Stats,
    digits: usize,
    stops: []const Stop,
    alignment: ?Alignment = null,

    /// Borrow bytes until deinit. The index scales with actual text.
    pub fn parse(allocator: std.mem.Allocator, bytes: Text, limits: Limits) !Patch {
        if (bytes.len > limits.max_bytes) return error.PatchTooLarge;
        if (!std.unicode.utf8ValidateSlice(bytes)) return error.InvalidUtf8;
        var rows = std.ArrayList(Row).init(allocator);
        defer rows.deinit();
        var hunks = std.ArrayList(Hunk).init(allocator);
        defer hunks.deinit();
        var stops = std.ArrayList(Stop).init(allocator);
        defer stops.deinit();
        var stats = Stats{};
        var path: Text = "(patch)";
        var first = true;
        var old = Range{};
        var new = Range{};
        var largest: u32 = 1;
        var lines = std.mem.splitScalar(u8, bytes, '\n');
        while (lines.next()) |raw| {
            const line = clean(raw);
            var row = Row{ .kind = .context, .text = line, .hunk = hunks.items.len -| 1 };
            if (starts(line, "\\ ") and !first) {
                row.kind = .note;
            } else if (old.left != 0 or new.left != 0) {
                // Count down before considering file headers. A source line
                // can legitimately start with "--- " or "+++ " in a patch.
                // diff.suppressBlankEmpty can omit the space for empty context.
                // A trailing split after the final LF is never a physical line.
                if (line.len == 0 and lines.peek() == null) return error.IncompleteHunk;
                const marker = if (line.len == 0) ' ' else line[0];
                if (line.len != 0) row.text = line[1..];
                switch (marker) {
                    ' ' => {
                        row.old = try old.take();
                        row.new = try new.take();
                    },
                    '-' => {
                        row.kind = .removed;
                        row.old = try old.take();
                        stats.deletions += 1;
                    },
                    '+' => {
                        row.kind = .added;
                        row.new = try new.take();
                        stats.additions += 1;
                    },
                    else => return error.IncompleteHunk,
                }
                largest = @max(largest, row.old, row.new);
            } else if (starts(line, "@@")) {
                var parts = std.mem.splitScalar(u8, line, ' ');
                if (!same(parts.first(), "@@")) return error.BadHunk;
                old = try Range.read(parts.next() orelse return error.BadHunk, '-');
                new = try Range.read(parts.next() orelse return error.BadHunk, '+');
                if (!same(parts.next() orelse return error.BadHunk, "@@")) return error.BadHunk;
                if (hunks.items.len >= limits.max_hunks) return error.TooManyHunks;
                if (first) stats.files += 1;
                first = false;
                row.kind = .header;
                row.hunk = hunks.items.len;
                try hunks.append(.{ .row = rows.items.len, .path = path });
                stats.hunks += 1;
            } else {
                if (starts(line, "diff ")) {
                    first = true;
                    path = "(patch)";
                } else if (starts(line, "--- ") and starts(clean(lines.peek() orelse ""), "+++ ")) {
                    const before = filename(line[4..]);
                    const after = filename(clean(lines.next().?)[4..]);
                    path = if (same(after, "/dev/null")) before else after;
                    first = true;
                } else if (!first and (starts(line, "+") or starts(line, "-")) and !same(line, "-- ")) {
                    return error.ExcessChanges;
                }
                continue;
            }
            if (rows.items.len >= limits.max_rows) return error.TooManyRows;
            if (row.kind != .header and row.kind != .note) try row.measure(&stops);
            try rows.append(row);
        }
        if (old.left != 0 or new.left != 0) return error.IncompleteHunk;
        if (stats.hunks == 0 and bytes.len != 0) return error.NoTextHunks;
        const index = try rows.toOwnedSlice();
        errdefer allocator.free(index);
        const checkpoints = try stops.toOwnedSlice();
        errdefer allocator.free(checkpoints);
        return .{
            .allocator = allocator,
            .rows = index,
            .stops = checkpoints,
            .hunks = try hunks.toOwnedSlice(),
            .stats = stats,
            .digits = @intCast(std.fmt.count("{d}", .{largest})),
        };
    }

    /// Index side-by-side alignment once, shared by views borrowing this
    /// patch. Keep the patch in place until every view is retired. On a
    /// narrow canvas the view falls back to unified lines automatically.
    pub fn splitView(self: *Patch) !View {
        if (self.alignment == null) self.alignment = try Alignment.init(self.allocator, self.rows);
        return .{ .patch = self, .layout = .split };
    }

    /// First literal hit per source line, using Unicode simple case folding.
    /// Scan in patch order after (or before) the given row, wrapping once.
    /// A null or stale anchor starts at the first (or last) row.
    pub fn find(self: *const Patch, query: Text, after: ?usize, backwards: bool) ?Match {
        const n = self.rows.len;
        if (n == 0 or query.len == 0) return null;
        const q = LineQuery.init(query);
        var i = after orelse n;
        if (i >= n) i = if (backwards) 0 else n - 1;
        for (0..n) |_| {
            i = if (backwards) (if (i == 0) n - 1 else i - 1) else (i + 1) % n;
            const row = self.rows[i];
            if (row.kind == .header or row.kind == .note) continue;
            const byte = q.indexOf(row.text) orelse continue;
            // Simple folding preserves scalar count, but e.g. K and K
            // have different byte lengths. Measure the original spelling.
            const count = std.unicode.utf8CountCodepoints(query) catch unreachable;
            var chars = std.unicode.Utf8View.initUnchecked(row.text[byte..]).iterator();
            const len = chars.peek(count).len;
            return .{
                .row = i,
                .byte = byte,
                .start = row.columnAt(self.stops, byte, false),
                .end = row.columnAt(self.stops, byte + len, true),
            };
        }
        return null;
    }

    pub fn deinit(self: *Patch) void {
        if (self.alignment) |alignment| alignment.deinit(self.allocator);
        self.allocator.free(self.rows);
        self.allocator.free(self.stops);
        self.allocator.free(self.hunks);
        self.* = undefined;
    }
};

fn same(a: Text, b: Text) bool {
    return std.mem.eql(u8, a, b);
}

fn starts(a: Text, b: Text) bool {
    return std.mem.startsWith(u8, a, b);
}

fn clean(line: Text) Text {
    return if (line.len != 0 and line[line.len - 1] == '\r') line[0 .. line.len - 1] else line;
}

fn filename(line: Text) Text {
    return line[0 .. std.mem.indexOfScalar(u8, line, '\t') orelse line.len];
}

const Range = struct {
    start: u32 = 0,
    left: u32 = 0,

    fn number(bytes: Text) !u32 {
        for (bytes) |byte| if (!std.ascii.isDigit(byte)) return error.BadHunk;
        return std.fmt.parseUnsigned(u32, bytes, 10) catch error.BadHunk;
    }

    fn read(token: Text, sign: u8) !Range {
        if (token.len < 2 or token[0] != sign) return error.BadHunk;
        var pair = std.mem.splitScalar(u8, token[1..], ',');
        const start = try number(pair.first());
        const count = if (pair.next()) |value| try number(value) else 1;
        if (pair.next() != null or
            (count != 0 and (start == 0 or count - 1 > std.math.maxInt(u32) - start)))
            return error.BadHunk;
        return .{ .start = start, .left = count };
    }

    fn take(self: *Range) !u32 {
        if (self.left == 0) return error.ExcessChanges;
        self.left -= 1;
        const line = self.start;
        if (self.left != 0) self.start += 1;
        return line;
    }
};

pub const Theme = struct {
    base: widgets.Theme = .{},
    added: core.Color = 0x86e5ad,
    removed: core.Color = 0xff9b98,
};

pub const Layout = enum { unified, split };

pub const View = struct {
    /// Below this width the requested split view shows unified lines.
    pub const split_min_width = 72;

    /// Desired layout. Construct with Patch.splitView to enable switching.
    layout: Layout = .unified,
    split_active: bool = false,
    prefer_added: bool = false,
    patch: *const Patch,
    /// Indices into the current display. Use selectedRow for source indices.
    selection: widgets.Selection = .{},
    page: usize = 1,
    match: ?Match = null,

    offset: usize = 0,
    max_offset: usize = 0,
    step: usize = 1,
    viewport_width: usize = 0,
    available: usize = 0,
    measured_first: ?usize = null,

    fn count(self: *const View) usize {
        return if (self.split_active) self.patch.alignment.?.count else self.patch.rows.len;
    }

    fn pairAt(self: *const View, index: usize) Pair {
        return if (self.split_active) self.patch.alignment.?.pairs[index] else .{ .first = index };
    }

    fn position(self: *const View, row: usize) usize {
        return if (self.split_active) self.patch.alignment.?.positions[row] else row;
    }

    /// Index in Patch.rows, stable across reflow. Moving onto a replacement
    /// selects the removed line. A previously focused addition is preserved.
    pub fn selectedRow(self: *const View) ?usize {
        if (self.count() == 0) return null;
        const pair = self.pairAt(@min(self.selection.index, self.count() - 1));
        return if (self.prefer_added and pair.added != Pair.none) pair.added else pair.first;
    }

    /// Reveal a Patch.rows index, including either side of a split pair.
    /// A valid row resets the horizontal offset and clears the search hit.
    pub fn selectRow(self: *View, row: usize) bool {
        if (row >= self.patch.rows.len) return false;
        self.focus(row, null);
        return true;
    }

    /// Select the next or previous matching source line. The query is
    /// borrowed only for this call. A miss clears the mark without moving.
    pub fn find(self: *View, query: Text, backwards: bool) bool {
        const hit = self.patch.find(query, self.selectedRow(), backwards) orelse {
            self.clearMatch();
            return false;
        };
        self.focus(hit.row, hit);
        return true;
    }

    pub fn clearMatch(self: *View) void {
        self.match = null;
    }

    fn focus(self: *View, row: usize, hit: ?Match) void {
        _ = self.reflow();
        self.selection.index = self.position(row);
        self.prefer_added = self.pairAt(self.selection.index).added == row;
        self.selection.fit(self.count(), self.page);
        self.offset = 0;
        self.match = hit;
        if (self.viewport_width != 0) _ = self.fitColumns();
    }

    fn reflow(self: *View) bool {
        const split = self.layout == .split and self.viewport_width >= split_min_width and self.patch.alignment != null;
        if (split == self.split_active or self.count() == 0) return false;
        const selected = self.selectedRow().?;
        const first = self.pairAt(@min(self.selection.first, self.count() - 1)).first;
        self.split_active = split;
        self.selection.index = self.position(selected);
        self.selection.first = self.position(first);
        self.prefer_added = self.pairAt(self.selection.index).added == selected;
        return true;
    }

    fn end(self: *const View) usize {
        return @min(self.count(), self.selection.first +| self.page);
    }

    fn fitOffset(self: *View) void {
        // On an even canvas the right pane gets the spare column. Context
        // appears on both sides, so it must fit the narrower pane.
        const left = @max(1, self.available);
        const right = left + @as(usize, @intFromBool(self.split_active and self.viewport_width % 2 == 0));
        var overflow: usize = 0;
        for (self.selection.first..self.end()) |index| {
            const pair = self.pairAt(index);
            const row = self.patch.rows[pair.first];
            const capacity = if (row.kind == .added) right else left;
            overflow = @max(overflow, row.width -| capacity);
            if (pair.added != Pair.none) overflow = @max(overflow, self.patch.rows[pair.added].width -| right);
        }
        self.max_offset = overflow;
        if (self.match) |hit| {
            const row = self.patch.rows[hit.row];
            const capacity = if (row.kind == .added) right else left;
            const margin = (capacity -| (hit.end - hit.start)) / 2;
            self.offset = if (hit.end <= capacity) 0 else @min(hit.start -| margin, row.width -| capacity);
        }
        self.offset = @min(self.offset, self.max_offset);
        self.measured_first = self.selection.first;
    }

    const Columns = struct { pane_width: usize, gutter: Gutter };

    fn fitColumns(self: *View) Columns {
        const width = self.viewport_width;
        const split = self.split_active;
        const pane_width = if (split) (width - 1) / 2 else width;
        const lead: usize = if (width >= 5) 2 else 0;
        const d = self.patch.digits;
        const two = !split and width >= lead + 2 * d + 12;
        const one = width >= lead + d + 7;
        const gutter_width = if (two) 2 * (d + 1) else if (one) d + 1 else 0;
        const sign_width: usize = if (width >= 4) 2 else 1;
        const available = pane_width - lead - gutter_width - sign_width;
        self.available = available;
        self.fitOffset();
        self.step = std.math.clamp(available -| 3, 1, 8);
        return .{ .pane_width = pane_width, .gutter = if (two) .both else if (one) .single else .none };
    }

    /// Returns true when the view moved. Quit keys belong to the host.
    pub fn handle(self: *View, event: input.Event) bool {
        if (event != .key or self.patch.rows.len == 0) return false;
        const key = event.key;
        if (key.mods.alt or key.mods.ctrl) return false;
        // A host can switch layouts and deliver more keys before drawing.
        // Interpret those keys using the new rows and last known viewport.
        if (self.reflow()) {
            self.selection.fit(self.count(), self.page);
            _ = self.fitColumns();
        }
        const previous = self.offset;
        if (key.code == .char and key.cp == '0') {
            if (previous != 0) self.clearMatch();
            self.offset = 0;
            return previous != 0;
        }
        const sel = &self.selection;
        const before = sel.index;
        const last = self.count() - 1;
        const code: input.Code = if (key.code == .char) switch (key.cp) {
            'j' => .down,
            'k' => .up,
            'g' => .home,
            'G' => .end,
            'n', 'p' => .char,
            else => return false,
        } else key.code;
        // Navigation and a pan can arrive in one input batch. Refit just
        // the new visible window before using its horizontal limit.
        if ((code == .left or code == .right) and self.measured_first != null) {
            sel.fit(self.count(), self.page);
            if (sel.first != self.measured_first) self.fitOffset();
        }
        switch (code) {
            .left => self.offset -|= self.step,
            .right => self.offset = @min(self.max_offset, self.offset +| self.step),
            .up => sel.index -|= 1,
            .down => sel.index = @min(last, before +| 1),
            .page_up => sel.index -|= self.page,
            .page_down => sel.index = @min(last, before +| self.page),
            .home => sel.index = 0,
            .end => sel.index = last,
            .char => {
                const i = self.patch.rows[self.pairAt(@min(before, last)).first].hunk;
                const hunks = self.patch.hunks;
                if (key.cp == 'n') {
                    if (i + 1 == hunks.len) return false;
                    sel.index = self.position(hunks[i + 1].row);
                } else sel.index = self.position(hunks[i -| 1].row);
                sel.first = sel.index;
                self.offset = 0;
            },
            else => return false,
        }
        if (self.patch.rows[self.pairAt(@min(before, last)).first].hunk != self.patch.rows[self.pairAt(@min(sel.index, last)).first].hunk)
            self.offset = 0;
        if (sel.index != before) {
            self.prefer_added = false;
            // A subsequent layout switch maps both selection and scroll
            // origin. Keep them in sync even between paints.
            sel.fit(self.count(), self.page);
        }
        const moved = before != sel.index or previous != self.offset;
        if (moved) self.clearMatch();
        return moved;
    }

    /// Refit on every frame, including when the parent changes the viewport.
    pub fn draw(self: *View, canvas: core.Canvas, theme: Theme) void {
        const patch = self.patch;
        const base = theme.base;
        canvas.clear(base.normal());
        const title: usize = @intFromBool(canvas.h >= 3);
        self.page = @max(1, canvas.h - title);
        self.viewport_width = canvas.w;
        _ = self.reflow();
        self.selection.fit(self.count(), self.page);
        if (canvas.w == 0 or canvas.h == 0) return;
        if (patch.rows.len == 0) {
            widgets.label(canvas, "No changes", .left, base.normal());
            return;
        }
        const first = self.selection.first;
        const split = self.split_active;
        const columns = self.fitColumns();
        const pane_width = columns.pane_width;
        if (title != 0) {
            const h = patch.rows[self.selectedRow().?].hunk;
            const style = core.Style{ .fg = base.fg, .bg = base.selected, .attrs = .{ .bold = true } };
            canvas.fill(.{ .w = canvas.w, .h = 1 }, ' ', style);
            var x: usize = 0;
            if (self.offset != 0) x += canvas.print(x, 0, "+{d} cols  ", .{self.offset}, style);
            if (canvas.w - x >= 24) x += canvas.print(x, 0, " Hunk {d}/{d}  ", .{ h + 1, patch.hunks.len }, style);
            widgets.label(canvas.view(.{ .x = x, .w = canvas.w - x, .h = 1 }), patch.hunks[h].path, .left, style);
        }
        for (first..self.end(), 0..) |index, y| {
            const c = canvas.view(.{ .y = y + title, .w = canvas.w, .h = 1 });
            const pair = self.pairAt(index);
            const row = patch.rows[pair.first];
            const active = index == self.selection.index;
            if (split and row.kind != .note) {
                const left = c.view(.{ .w = pane_width, .h = 1 });
                const right = tail(c, pane_width + 1);
                c.put(pane_width, 0, '│', .{ .fg = base.edge, .bg = base.bg });
                if (row.kind != .added) self.paintRow(left, theme, pair.first, active, .old);
                if (pair.added != Pair.none) {
                    self.paintRow(right, theme, pair.added, active, .new);
                } else if (row.kind != .removed) self.paintRow(right, theme, pair.first, active, .new);
            } else self.paintRow(c, theme, pair.first, active, columns.gutter);
        }
    }

    const Gutter = enum { none, single, both, old, new };

    fn paintRow(self: *const View, c: core.Canvas, theme: Theme, index: usize, selected: bool, numbers: Gutter) void {
        const row = self.patch.rows[index];
        const active = selected and (self.match == null or self.match.?.row == index);
        const base = theme.base;
        const fg = switch (row.kind) {
            .header => base.accent,
            .context => base.fg,
            .added => theme.added,
            .removed => theme.removed,
            .note => base.muted,
        };
        const bg = if (active) base.selected else switch (row.kind) {
            .header, .added, .removed => core.mix(base.bg, fg, 0.085),
            else => base.bg,
        };
        const style = core.Style{ .fg = fg, .bg = bg, .attrs = .{ .bold = row.kind == .header } };
        c.clear(style);
        var x: usize = if (c.w >= 5) 2 else 0;
        // A split header has a single selection marker, beside the range.
        const path_only = row.kind == .header and numbers == .new;
        if (active and x != 0 and !path_only) c.put(0, 0, '>', style);
        if (row.kind == .header) {
            if (numbers == .old) return widgets.label(tail(c, x), row.text, .left, style);
            if (!path_only) x += c.text(x, 0, row.text, style) + 2;
            if (x + 1 < c.w) {
                const space = tail(c, x);
                const path = self.patch.hunks[row.hunk].path;
                widgets.label(space, compactPath(path, space.w), .left, style);
            }
            return;
        }
        const gutter = core.Style{ .fg = base.muted, .bg = bg };
        const d = self.patch.digits;
        switch (numbers) {
            .both => {
                x += lineNumber(c, x, d, row.old, gutter);
                x += lineNumber(c, x, d, row.new, gutter);
            },
            .old => x += lineNumber(c, x, d, row.old, gutter),
            .new => x += lineNumber(c, x, d, row.new, gutter),
            .single => x += lineNumber(c, x, d, if (row.new == 0) row.old else row.new, gutter),
            .none => {},
        }
        if (row.kind == .note) {
            widgets.label(tail(c, x), row.text, .left, style);
            return;
        }
        const sign_width: usize = if (c.w >= 4) 2 else 1;
        c.put(x, 0, switch (row.kind) {
            .added => '+',
            .removed => '-',
            else => ' ',
        }, style);
        if (self.offset != 0 and row.width > 0 and sign_width == 2) c.put(x + 1, 0, '<', gutter);
        source(tail(c, x + sign_width), row, self.patch.stops, self.offset, style, if (active) self.match else null);
    }
};

// Prefer a complete basename when the full path would be cut off.
// Only inspect a visible suffix, even when many hunks share a very long path.
fn compactPath(path: Text, columns: usize) Text {
    if (path.len <= columns) return path;
    const suffix = path[path.len -| (uni.max_glyph_bytes * columns + 1)..];
    if (suffix.len == path.len and uni.width(path) <= columns) return path;
    const slash = std.mem.lastIndexOfScalar(u8, suffix, '/') orelse return path;
    const name = suffix[slash + 1 ..];
    return if (name.len > 0 and uni.width(name) <= columns) name else path;
}

fn tail(c: core.Canvas, x: usize) core.Canvas {
    return c.view(.{ .x = x, .w = c.w -| x, .h = 1 });
}

fn lineNumber(c: core.Canvas, x: usize, digits: usize, number: u32, style: core.Style) usize {
    if (number != 0) {
        var buf: [10]u8 = undefined;
        const label = std.fmt.bufPrint(&buf, "{d}", .{number}) catch unreachable;
        _ = c.text(x + digits - label.len, 0, label, style);
    }
    return digits + 1;
}

fn advance(rest: Text, column: usize, g: uni.Glyph) usize {
    return if (rest[0] == '\t') 4 - column % 4 else g.width;
}

// Keep tabs anchored to the original line and skip a partial leading glyph.
fn source(c: core.Canvas, row: Row, stops: []const Stop, offset: usize, style: core.Style, hit: ?Match) void {
    if (offset >= row.width or c.w == 0) return;
    if (row.direct and hit == null) {
        const clipped = c.w > 2 and row.width - offset > c.w;
        const end = if (clipped) offset + c.w - 1 else row.width;
        _ = c.text(0, 0, row.text[offset..end], style);
        if (clipped) c.put(c.w - 1, 0, '…', style);
        return;
    }
    const i = offset / block;
    const start = if (row.direct) Stop{ .byte = offset, .column = offset } else if (i == 0) Stop{} else stops[row.first_stop + i - 1];
    var rest = row.text[start.byte..];
    var column = start.column;
    while (rest.len != 0) {
        const g = uni.next(rest).?;
        const w = advance(rest, column, g);
        if (column >= offset) {
            const x = column - offset;
            if (x >= c.w) return;
            const marked = hit != null and column >= hit.?.start and column < hit.?.end;
            if (x + w > c.w or (!marked and c.w > 2 and x + w == c.w and rest.len > g.len)) {
                c.put(x, 0, '…', style);
                return;
            }
            var ink = style;
            ink.attrs.reverse = marked;
            if (rest[0] != '\t') {
                _ = c.text(x, 0, rest[0..g.len], ink);
            } else if (marked) c.fill(.{ .x = x, .w = w, .h = 1 }, ' ', ink);
        }
        rest = rest[g.len..];
        column += w;
    }
}

const fixture =
    \\diff --git a/help b/help
    \\index 2535c..ac299 100644
    \\--- a/help
    \\+++ b/help
    \\@@ -9,2 +12,2 @@ title
    \\ A
    \\--- old
    \\\ No newline at end of file
    \\+++ new
    \\@@ -53,0 +57 @@
    \\+日本語
    \\--- previous
    \\+++ /dev/null
    \\@@ -1 +0,0 @@
    \\-bye
;

test "index source prefixes, notes, paths and hunks without copying text" {
    var patch = try Patch.parse(std.testing.allocator, fixture, .{});
    defer patch.deinit();
    try std.testing.expectEqual(Stats{ .files = 2, .hunks = 3, .additions = 2, .deletions = 2 }, patch.stats);
    try std.testing.expectEqualStrings("b/help", patch.hunks[0].path);
    try std.testing.expectEqualStrings("previous", patch.hunks[2].path);
    try std.testing.expectEqual(9, patch.rows[1].old);
    try std.testing.expectEqual(12, patch.rows[1].new);
    try std.testing.expectEqual(10, patch.rows[2].old);
    try std.testing.expectEqual(0, patch.rows[2].new);
    try std.testing.expectEqual(.note, patch.rows[3].kind);
    try std.testing.expectEqual(13, patch.rows[4].new);
    try std.testing.expectEqualStrings("++ new", patch.rows[4].text);
    try std.testing.expect(patch.rows[6].text.ptr == fixture.ptr + std.mem.indexOf(u8, fixture, "日本語").?);
}

test "malformed and over-budget patches fail cleanly" {
    const a = std.testing.allocator;
    try std.testing.expectError(error.InvalidUtf8, Patch.parse(a, "\xff", .{}));
    try std.testing.expectError(error.NoTextHunks, Patch.parse(a, "log", .{}));
    for ([_]Text{ "@@ -1 +2", "@@ -0 +1 @@", "@@ -1 +1_0 @@", "@@ -4294967296 +1 @@", "@@ -4294967295,2 +1 @@", "@@@ -1 -2 +2 @@@" }) |bad| {
        try std.testing.expectError(error.BadHunk, Patch.parse(a, bad, .{}));
    }
    try std.testing.expectError(error.IncompleteHunk, Patch.parse(a, "@@ -1,4294967295 +1 @@\n a", .{}));
    try std.testing.expectError(error.ExcessChanges, Patch.parse(a, "@@ -1 +1 @@\n a\n+b", .{}));
    try std.testing.expectError(error.TooManyRows, Patch.parse(a, fixture, .{ .max_rows = 1 }));
    try std.testing.expectError(error.TooManyHunks, Patch.parse(a, fixture, .{ .max_hunks = 2 }));
    try std.testing.expectError(error.PatchTooLarge, Patch.parse(a, fixture, .{ .max_bytes = fixture.len - 1 }));
}

fn testKey(cp: u21) input.Event {
    return .{ .key = .{ .code = .char, .cp = cp } };
}

test "hunk navigation, two numeric gutters, physical 1x1 resize and recovery" {
    var patch = try Patch.parse(std.testing.allocator, fixture, .{});
    defer patch.deinit();
    var view = View{ .patch = &patch };
    var wide = try core.Grid.init(std.testing.allocator, 40, 6);
    defer wide.deinit();
    const c = wide.canvas();
    view.draw(c, .{});
    try std.testing.expectEqual('9', c.get(3, 2).cp);
    try std.testing.expectEqual('1', c.get(5, 2).cp);
    try std.testing.expectEqual('2', c.get(6, 2).cp);
    try std.testing.expectEqual('-', c.get(8, 3).cp);
    try std.testing.expect(view.handle(testKey('n')));
    try std.testing.expectEqual(patch.hunks[1].row, view.selection.index);
    try std.testing.expect(view.handle(testKey('j')));
    var tiny = try core.Grid.init(std.testing.allocator, 1, 1);
    defer tiny.deinit();
    view.draw(tiny.canvas(), .{});
    try std.testing.expectEqual('+', tiny.canvas().get(0, 0).cp);
    try std.testing.expectEqual(view.selection.index, view.selection.first);
    try std.testing.expect(view.handle(.{ .key = .{ .code = .page_down } }));
    try std.testing.expectEqual(patch.hunks[2].row, view.selection.index);
    try std.testing.expect(!view.handle(testKey('n')));
    try std.testing.expect(view.handle(testKey('p')));
    view.draw(c, .{});
    try std.testing.expectEqual(4, view.selection.first);
    try std.testing.expectEqual('日', c.get(10, 3).cp);
    try std.testing.expectEqual(0, c.get(11, 3).cp);
    try std.testing.expect(!view.handle(.{ .paste_byte = 'j' }));
    try std.testing.expect(view.handle(testKey('G')));
    try std.testing.expectEqual(patch.rows.len - 1, view.selection.index);
    try std.testing.expect(view.handle(testKey('g')));
}

test "long CRLF input, maximum line number, tab, controls and clipped Japanese" {
    const prefix = "--- a\told\r\n+++ b\tnew\r\n@@ -0,0 +4294967295 @@\r\n+\t\x1b\x07日本語";
    const bytes = try std.testing.allocator.alloc(u8, 1024 * 1024);
    defer std.testing.allocator.free(bytes);
    @memcpy(bytes[0..prefix.len], prefix);
    @memset(bytes[prefix.len..], 'x');
    var patch = try Patch.parse(std.testing.allocator, bytes, .{});
    defer patch.deinit();
    try std.testing.expectEqualStrings("b", patch.hunks[0].path);
    try std.testing.expectEqual(std.math.maxInt(u32), patch.rows[1].new);
    var grid = try core.Grid.init(std.testing.allocator, 13, 2);
    defer grid.deinit();
    const c = grid.canvas();
    var view = View{ .patch = &patch };
    view.draw(c, .{});
    try std.testing.expectEqual('+', c.get(2, 1).cp);
    try std.testing.expectEqual('�', c.get(8, 1).cp);
    try std.testing.expectEqual('�', c.get(9, 1).cp);
    try std.testing.expectEqual('日', c.get(10, 1).cp);
    try std.testing.expectEqual('…', c.get(12, 1).cp);
}

test "empty input, omitted space on blank context and exact final newline" {
    const a = std.testing.allocator;
    var empty = try Patch.parse(a, "", .{});
    defer empty.deinit();
    try std.testing.expectEqual(Stats{}, empty.stats);
    var patch = try Patch.parse(a, "@@ -1 +1 @@\n\n", .{});
    defer patch.deinit();
    try std.testing.expectEqual(1, patch.rows[1].new);
    try std.testing.expectError(error.IncompleteHunk, Patch.parse(a, "@@ -1 +1 @@\n", .{}));
}

fn parseForTest(allocator: std.mem.Allocator) !void {
    var patch = try Patch.parse(allocator, fixture ++ ("\t" ** 300), .{});
    defer patch.deinit();
    _ = try patch.splitView();
}

test "partial index cleanup on allocation failure" {
    try std.testing.checkAllAllocationFailures(std.testing.allocator, parseForTest, .{});
}

test "pan preserves gutters, skips partial CJK and joined emoji, resets between hunks" {
    const bytes = "@@ -1 +1 @@\n-" ++ ("a" ** 127) ++ "日A\tZabcdefghijklmnop\n+" ++
        ("b" ** 127) ++ "👩‍💻B\tYabcdefghijklmnop\n@@ -3 +3 @@\n x";
    var patch = try Patch.parse(std.testing.allocator, bytes, .{});
    defer patch.deinit();
    try std.testing.expectEqual(2, patch.stops.len);
    var view = View{ .patch = &patch };
    var grid = try core.Grid.init(std.testing.allocator, 20, 6);
    defer grid.deinit();
    const c = grid.canvas();
    view.draw(c, .{});
    const right = input.Event{ .key = .{ .code = .right } };
    for (0..16) |_| try std.testing.expect(view.handle(right));
    view.draw(c, .{});
    try std.testing.expectEqual(128, view.offset);
    try std.testing.expectEqual('+', c.get(0, 0).cp);
    try std.testing.expectEqual('1', c.get(2, 2).cp);
    try std.testing.expectEqual('1', c.get(4, 3).cp);
    try std.testing.expectEqual('-', c.get(6, 2).cp);
    try std.testing.expectEqual('+', c.get(6, 3).cp);
    try std.testing.expectEqual('<', c.get(7, 3).cp);
    try std.testing.expectEqual(' ', c.get(8, 2).cp);
    try std.testing.expectEqual(' ', c.get(8, 3).cp);
    try std.testing.expectEqual('A', c.get(9, 2).cp);
    try std.testing.expectEqual('B', c.get(9, 3).cp);
    try std.testing.expectEqual('Z', c.get(12, 2).cp);
    try std.testing.expectEqual('Y', c.get(12, 3).cp);
    try std.testing.expect(view.handle(.{ .key = .{ .code = .left } }));
    view.draw(c, .{});
    try std.testing.expectEqual('日', c.get(15, 2).cp);
    try std.testing.expectEqual('👩', c.get(15, 3).cp);
    try std.testing.expectEqual(0, c.get(16, 3).cp);
    try std.testing.expect(view.handle(testKey('0')));
    try std.testing.expectEqual(0, view.offset);
    try std.testing.expect(view.handle(right));
    try std.testing.expect(view.handle(testKey('n')));
    try std.testing.expectEqual(0, view.offset);
    try std.testing.expectEqual(patch.hunks[1].row, view.selection.index);
    view.offset = std.math.maxInt(usize);
    view.draw(c, .{});
    try std.testing.expectEqual('p', c.get(19, 3).cp);
    try std.testing.expect(!view.handle(right));
}

test "same-batch hunk jump and pan use the newly visible line lengths" {
    var patch = try Patch.parse(std.testing.allocator, "@@ -1 +1 @@\n-A\n+B\n@@ -9 +9 @@\n-a\n+01234567abcdefghij" ++ ("x" ** 50), .{});
    defer patch.deinit();
    var view = View{ .patch = &patch };
    var grid = try core.Grid.init(std.testing.allocator, 32, 4);
    defer grid.deinit();
    const c = grid.canvas();
    const right = input.Event{ .key = .{ .code = .right } };
    view.draw(c, .{});
    try std.testing.expect(!view.handle(right));
    try std.testing.expect(view.handle(testKey('n')));
    try std.testing.expect(view.handle(right));
    view.draw(c, .{});
    try std.testing.expectEqual(8, view.offset);
    try std.testing.expectEqual('a', c.get(8, 3).cp);
    try std.testing.expect(view.handle(testKey('p')));
    try std.testing.expect(!view.handle(right));
    try std.testing.expectEqual(0, view.offset);
}

test "tabs keep absolute stops when clipped on the left and resize reclamps offset" {
    var patch = try Patch.parse(std.testing.allocator, "@@ -0,0 +1 @@\n+X\tZabcdefghij", .{});
    defer patch.deinit();
    var view = View{ .patch = &patch, .offset = 2 };
    var grid = try core.Grid.init(std.testing.allocator, 40, 3);
    defer grid.deinit();
    const c = grid.canvas();
    view.draw(c.view(.{ .w = 9, .h = 3 }), .{});
    try std.testing.expectEqual('Z', c.get(6, 2).cp);
    view.draw(c, .{});
    try std.testing.expectEqual(0, view.offset);
    try std.testing.expectEqual('X', c.get(8, 2).cp);
    try std.testing.expectEqual('Z', c.get(12, 2).cp);
}

test "plain ASCII indexes directly even far into a long line" {
    var patch = try Patch.parse(std.testing.allocator, "@@ -0,0 +1 @@\n+" ++ ("x" ** 3000) ++ "end", .{});
    defer patch.deinit();
    try std.testing.expectEqual(0, patch.stops.len);
    var view = View{ .patch = &patch, .offset = 3000 };
    var grid = try core.Grid.init(std.testing.allocator, 20, 3);
    defer grid.deinit();
    const c = grid.canvas();
    view.draw(c, .{});
    try std.testing.expectEqual('d', c.get(19, 2).cp);
    try std.testing.expect(view.handle(testKey('0')));
    view.draw(c, .{});
    try std.testing.expectEqual('…', c.get(19, 2).cp);
}

test "split index pairs runs, respects boundaries and preserves source selection during reflow" {
    const t = std.testing;
    const delta =
        \\@@ -1,5 +1,5 @@
        \\ same
        \\-old one
        \\-old two
        \\+new one
        \\+new two
        \\+extra
        \\ gap
        \\-gone
        \\@@ -10,0 +11 @@
        \\+new file
    ;
    var patch = try Patch.parse(t.allocator, delta, .{});
    defer patch.deinit();
    try t.expect(patch.alignment == null);
    var view = try patch.splitView();
    const alignment = patch.alignment.?;
    _ = try patch.splitView();
    try t.expect(patch.alignment.?.pairs.ptr == alignment.pairs.ptr);
    try t.expectEqual(@as(usize, 9), alignment.count);
    try t.expectEqualSlices(usize, &.{ 0, 1, 2, 3, 2, 3, 4, 5, 6, 7, 8 }, alignment.positions);
    try t.expectEqual(Pair{ .first = 2, .added = 4 }, alignment.pairs[2]);
    try t.expectEqual(Pair{ .first = 3, .added = 5 }, alignment.pairs[3]);

    var grid = try core.Grid.init(t.allocator, 100, 14);
    defer grid.deinit();
    const wide = grid.canvas();
    const compact = wide.view(.{ .w = 71, .h = 5 });
    view.selection.index = 5;
    view.draw(compact, .{});
    try t.expect(!view.split_active and view.selectedRow().? == 5);
    view.draw(wide, .{});
    try t.expect(view.split_active and view.selectedRow().? == 5);
    try t.expectEqual(@as(usize, 3), view.selection.index);
    try t.expect(wide.get(0, 4).cp == '>' and wide.get(50, 4).cp == '>');
    try t.expect(wide.get(49, 4).cp == '│');
    try t.expect(wide.get(0, 5).style.bg == (Theme{}).base.bg);
    try t.expect(wide.get(50, 7).style.bg == (Theme{}).base.bg);
    view.draw(compact, .{});
    try t.expect(view.selection.index == 5 and view.selectedRow().? == 5);
    view.draw(wide, .{});
    try t.expect(view.handle(testKey('j')));
    try t.expectEqual(@as(?usize, 6), view.selectedRow());
    try t.expect(view.handle(testKey('n')));
    try t.expectEqual(@as(?usize, 9), view.selectedRow());
    try t.expect(view.handle(testKey('p')));
    try t.expectEqual(@as(?usize, 0), view.selectedRow());
    view.layout = .unified;
    view.draw(wide, .{});
    try t.expect(!view.split_active);
    try t.expectEqual(@as(?usize, 0), view.selectedRow());
}

test "split hunk headers keep wide text, the marker and file names inside their panes" {
    const t = std.testing;
    const path = "b/" ++ ("深" ** 40) ++ "/表.zig";
    const delta = "--- a/old\n+++ " ++ path ++ "\n@@ -1 +1 @@ " ++ ("界" ** 48) ++ "\n-a\n+b";
    var patch = try Patch.parse(t.allocator, delta, .{});
    defer patch.deinit();
    var view = try patch.splitView();
    var grid = try core.Grid.init(t.allocator, 102, 4);
    defer grid.deinit();
    const canvas = grid.canvas();
    for (View.split_min_width..canvas.w) |width| {
        const c = canvas.view(.{ .w = width, .h = canvas.h });
        canvas.put(width, 1, '#', .{});
        view.draw(c, .{});
        const divider = (width - 1) / 2;
        try t.expectEqual('>', c.get(0, 1).cp);
        try t.expect(c.get(divider - 1, 1).cp == '…' or c.get(divider - 2, 1).cp == '…');
        try t.expectEqual('│', c.get(divider, 1).cp);
        try t.expectEqual(' ', c.get(divider + 1, 1).cp);
        try t.expectEqual('表', c.get(divider + 3, 1).cp);
        try t.expectEqual(0, c.get(divider + 4, 1).cp);
        try t.expectEqual('g', c.get(divider + 8, 1).cp);
        try t.expectEqual('#', canvas.get(width, 1).cp);
    }
    try t.expectEqualStrings("b/表.zig", compactPath("b/表.zig", 8));
    try t.expectEqualStrings("表.zig", compactPath("b/表.zig", 6));
    try t.expectEqualStrings("b/表.zig", compactPath("b/表.zig", 5));
}

test "comparison handles empty patches, notes, clipping, and pan after a jump" {
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 125, 8);
    defer grid.deinit();
    var empty = try Patch.parse(t.allocator, "", .{});
    defer empty.deinit();
    var v = try empty.splitView();
    v.draw(grid.canvas(), .{});
    try t.expect(v.selectedRow() == null);
    try t.expect(!v.handle(testKey('n')));

    var patch = try Patch.parse(t.allocator, fixture ++ "\n@@ -99 +99 @@\n-old\n+" ++ ("界" ** 110) ++ "\tend", .{});
    defer patch.deinit();
    var view = try patch.splitView();
    try t.expectEqual(patch.rows.len - 1, patch.alignment.?.count);
    for (0..126) |width| {
        const c = grid.canvas().view(.{ .w = width, .h = 4 });
        view.draw(c, .{});
        try t.expectEqual(width >= View.split_min_width, view.split_active);
        try t.expect(view.handle(testKey('G')));
        try t.expect(view.handle(.{ .key = .{ .code = .right } }) or width == 0);
        view.draw(c, .{});
        if (width > 0) {
            const spare: usize = @intFromBool(view.split_active and width % 2 == 0);
            try t.expect(view.offset > 0 and @max(1, view.available) + spare + view.max_offset == 227);
            const selected = patch.rows[view.selectedRow().?];
            try t.expect(selected.hunk == 3 and (if (view.split_active) selected.kind == .removed else selected.kind == .added));
        }
        try t.expect(view.handle(testKey('g')));
        try t.expect(view.offset == 0);
    }
}

test "layout switches affect navigation and panning before the next draw" {
    const t = std.testing;
    var patch = try Patch.parse(t.allocator, "@@ -1,2 +1,2 @@\n-a\n+" ++ ("b" ** 60) ++ "\n same", .{});
    defer patch.deinit();
    var view = try patch.splitView();
    var grid = try core.Grid.init(t.allocator, 96, 10);
    defer grid.deinit();
    const c = grid.canvas();
    view.draw(c, .{});
    view.layout = .unified;
    try t.expect(view.handle(testKey('j')));
    try t.expect(view.handle(testKey('j')));
    try t.expectEqual(@as(?usize, 2), view.selectedRow());
    view.draw(c, .{});
    view.layout = .split;
    try t.expect(view.handle(testKey('j')));
    try t.expectEqual(@as(?usize, 3), view.selectedRow());
    try t.expect(!view.handle(testKey('j')));

    const right = input.Event{ .key = .{ .code = .right } };
    view.layout = .unified;
    view.draw(c, .{});
    view.layout = .split;
    try t.expect(view.handle(right));
    try t.expectEqual(8, view.offset);
    view.layout = .unified;
    _ = view.handle(right);
    try t.expectEqual(0, view.offset);
}

test "an extra right column affects paired and unpaired additions only" {
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 97, 6);
    defer grid.deinit();
    const line = "x" ** 42;
    const cases = [_][]const u8{
        "@@ -1 +1 @@\n-x\n+" ++ line,
        "@@ -0,0 +1 @@\n+" ++ line,
        "@@ -1 +1 @@\n-" ++ line ++ "\n+x",
        "@@ -1 +1 @@\n " ++ line,
    };
    for (cases, 0..) |bytes, i| {
        var patch = try Patch.parse(t.allocator, bytes, .{});
        defer patch.deinit();
        var view = try patch.splitView();
        for (95..98) |width| {
            const c = grid.canvas().view(.{ .w = width, .h = 6 });
            view.draw(c, .{});
            const clipped = width == 95 or (width == 96 and i >= 2);
            try t.expectEqual(@as(usize, @intFromBool(clipped)), view.max_offset);
        }
    }
}

test "navigation before a switch carries the scrolled window into the next pan" {
    const t = std.testing;
    var patch = try Patch.parse(t.allocator, "@@ -1,2 +1,2 @@\n-a\n-b\n+A\n+" ++ ("B" ** 60), .{});
    defer patch.deinit();
    var grid = try core.Grid.init(t.allocator, 96, 3);
    defer grid.deinit();
    var view = try patch.splitView();
    view.layout = .unified;
    view.draw(grid.canvas(), .{});
    // Scroll to +A. The last two unified rows in view are -b and +A.
    // They reflow to A and B together, making the long line pannable.
    for (0..3) |_| try t.expect(view.handle(testKey('j')));
    view.layout = .split;
    try t.expect(view.handle(.{ .key = .{ .code = .right } }));
    try t.expectEqual(@as(?usize, 3), view.selectedRow());
    try t.expectEqual(8, view.offset);
}

test "patch search wraps by source line, ignores metadata, and folds Unicode scalars" {
    const t = std.testing;
    var patch = try Patch.parse(t.allocator,
        \\--- a/src
        \\+++ b/src
        \\@@ -1,2 +1,2 @@ title
        \\ 日KÉ
        \\-Σ old ς
        \\+σ new
        \\\ No newline at end of file
    , .{});
    defer patch.deinit();
    for ([_]Text{ "", "\xff", "src", "title", "newline", "-Σ" }) |query|
        try t.expect(patch.find(query, null, false) == null);
    try t.expectEqual(Match{ .row = 1, .byte = "日".len, .start = 2, .end = 4 }, patch.find("ké", null, false).?);
    try t.expectEqual(Match{ .row = 2, .byte = 0, .start = 0, .end = 1 }, patch.find("ς", null, false).?);
    try t.expectEqual(3, patch.find("Σ", null, true).?.row);
    try t.expectEqual(2, patch.find("σ", 3, false).?.row);
    try t.expectEqual(3, patch.find("σ", 2, true).?.row);
    try t.expectEqual(1, patch.find("日", 1, true).?.row);
    try t.expectEqual(3, patch.find("Σ", std.math.maxInt(usize), true).?.row);
    var empty = try Patch.parse(t.allocator, "", .{});
    defer empty.deinit();
    var view = View{ .patch = &empty };
    try t.expect(!view.find("a", false) and !view.selectRow(0));
}

test "find and selectRow distinguish both sides of a replacement through reflow" {
    const t = std.testing;
    var patch = try Patch.parse(t.allocator, "@@ -1 +1 @@\n-old token\n+new TOKEN", .{});
    defer patch.deinit();
    var view = try patch.splitView();
    var grid = try core.Grid.init(t.allocator, 96, 4);
    defer grid.deinit();
    const wide = grid.canvas();
    const narrow = wide.view(.{ .w = 32, .h = 1 });
    try t.expect(view.find("token", false));
    view.draw(wide, .{});
    try t.expectEqual(1, view.selectedRow().?);
    try t.expectEqual('>', wide.get(0, 2).cp);
    try t.expectEqual(' ', wide.get(48, 2).cp);
    try t.expect(wide.get(10, 2).style.attrs.reverse);
    try t.expect(view.find("token", false));
    try t.expectEqual(1, view.selection.index);
    try t.expectEqual(2, view.selectedRow().?);
    try t.expect(!view.selectRow(patch.rows.len));
    view.draw(wide, .{});
    try t.expectEqual(' ', wide.get(0, 2).cp);
    try t.expectEqual('>', wide.get(48, 2).cp);
    try t.expect(!wide.get(10, 2).style.attrs.reverse and wide.get(58, 2).style.attrs.reverse);
    view.draw(narrow, .{});
    try t.expectEqual(2, view.selection.first);
    try t.expectEqual('+', narrow.get(6, 0).cp);
    try t.expect(narrow.get(12, 0).style.attrs.reverse);
    view.draw(wide, .{});
    try t.expectEqual(2, view.selectedRow().?);
    try t.expect(view.find("token", true));
    try t.expectEqual(1, view.selectedRow().?);
    try t.expect(view.selectRow(2) and view.match == null);
    try t.expectEqual(2, view.selectedRow().?);
    view.layout = .unified;
    try t.expect(view.selectRow(1));
    try t.expectEqual(1, view.selectedRow().?);
    view.layout = .split;
    try t.expect(view.selectRow(2));
    try t.expectEqual(2, view.selectedRow().?);
    try t.expect(view.handle(testKey('k')));
    try t.expectEqual(0, view.selectedRow().?);
}

test "search reveals long lines across tab stops, glyph boundaries and resizes" {
    const t = std.testing;
    const delta = "@@ -1 +1 @@\n-" ++ ("x" ** 4096) ++ "ABC" ++ ("x" ** 128) ++
        "\n+" ++ ("界" ** 1024) ++ "X\t👩‍💻海" ++ ("x" ** 128);
    var patch = try Patch.parse(t.allocator, delta, .{});
    defer patch.deinit();
    var grid = try core.Grid.init(t.allocator, 96, 4);
    defer grid.deinit();
    var view = try patch.splitView();
    try t.expect(view.find("abc", false));
    const tiny = grid.canvas().view(.{ .w = 7, .h = 1 });
    view.draw(tiny, .{});
    try t.expectEqual(4096, view.offset);
    try t.expectEqual('C', tiny.get(6, 0).cp);
    try t.expect(tiny.get(6, 0).style.attrs.reverse);
    try t.expect(view.find("💻海", false));
    try t.expectEqual(2052, view.match.?.start);
    try t.expectEqual(2056, view.match.?.end);
    for (0..97) |width| {
        const c = grid.canvas().view(.{ .w = width, .h = 4 });
        view.draw(c, .{});
        try t.expectEqual(2, view.selectedRow().?);
        if (view.available < 4 or width == 0) continue;
        const x = width - view.available - @as(usize, @intFromBool(view.split_active and width % 2 == 0)) + 2052 - view.offset;
        const y: usize = if (view.split_active) 2 else 3;
        try t.expectEqual('👩', c.get(x, y).cp);
        try t.expectEqual('海', c.get(x + 2, y).cp);
        try t.expect(c.get(x, y).style.attrs.reverse and c.get(x + 3, y).style.attrs.reverse);
    }
    try t.expect(view.find("\t", true));
    try t.expectEqual(2049, view.match.?.start);
    try t.expectEqual(2052, view.match.?.end);
    const offset = view.offset;
    try t.expect(!view.find("absent", false) and view.match == null);
    try t.expectEqual(offset, view.offset);
    try t.expectEqual(2, view.selectedRow().?);
    try t.expect(view.find("海", true));
    try t.expect(view.handle(.{ .key = .{ .code = .left } }));
    try t.expect(view.match == null);
    try t.expect(view.selectRow(0));
    try t.expectEqual(0, view.offset);
}
