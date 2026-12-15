//! Read-only unified diff index and virtualized review pane.
const std = @import("std");
const core = @import("core.zig");
const widgets = @import("widgets.zig");
const palette = @import("palette.zig");
const input = @import("input.zig");
const uni = @import("unicode.zig");
const LineQuery = @import("casefold.zig").LineQuery;
const tokens = @import("code_tokens.zig");
const spans = @import("diff_spans.zig");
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
    // Prefix sums let the overview combine thousands of hunks in O(columns).
    additions_before: usize = 0,
    deletions_before: usize = 0,
    // Compact panes only fold spaces shared by every nonempty source row.
    common_spaces: usize = std.math.maxInt(usize),
    widest: usize = 0,

    fn include(self: *Hunk, row: Row) void {
        self.widest = @max(self.widest, row.width);
        if (row.text.len == 0 or self.common_spaces == 0) return;
        const rest = std.mem.trimLeft(u8, row.text, " ");
        var i = row.text.len - rest.len;
        // A combining mark can belong to the last space. Leave that glyph
        // intact, and never fold a change consisting only of whitespace.
        if (i > 0 and uni.next(row.text[i - 1 ..]).?.len > 1) i -= 1;
        self.common_spaces = if (rest.len == 0) 0 else @min(self.common_spaces, i);
    }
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
                try hunks.append(.{
                    .row = rows.items.len,
                    .path = path,
                    .additions_before = stats.additions,
                    .deletions_before = stats.deletions,
                });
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
            if (row.kind != .header and row.kind != .note) {
                try row.measure(&stops);
                hunks.items[row.hunk].include(row);
            }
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

    // The prefix at index hunks.len is the total for the patch.
    fn tally(self: *const Patch, first: usize, end: usize) [2]usize {
        const start = self.hunks[first];
        const removed = if (end == self.hunks.len) self.stats.deletions else self.hunks[end].deletions_before;
        const added = if (end == self.hunks.len) self.stats.additions else self.hunks[end].additions_before;
        return .{ removed - start.deletions_before, added - start.additions_before };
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

/// Opt-in line-local syntax colors. Unknown paths keep ordinary text.
pub const CodeColors = struct {
    keyword: core.Color = 0xc7abff,
    number: core.Color = 0xffaa8e,
    string: core.Color = 0xffd597,
    comment: core.Color = 0x99a9c7,
    function: core.Color = 0x89d5f6,
    type_name: core.Color = 0x8ed8d2,
    operator: core.Color = 0xb0b8d3,

    fn foreground(self: CodeColors, kind: tokens.Kind, normal: core.Color) core.Color {
        return switch (kind) {
            .keyword, .builtin => self.keyword,
            .number => self.number,
            .string => self.string,
            .comment => self.comment,
            .function, .key => self.function,
            .type_name => self.type_name,
            .operator => self.operator,
            .plain => normal,
        };
    }
};

pub const Theme = struct {
    base: widgets.Theme = .{},
    added: core.Color = 0x86e5ad,
    removed: core.Color = 0xff9b98,
    code: ?CodeColors = null,
    /// Emphasize edits within paired lines. Requires a splitView index,
    /// even if the current layout is unified.
    inline_changes: bool = false,
    /// Draw a clickable chart of deletions and additions in the heading.
    overview: bool = false,
    /// In narrow panes, use one number column and fold shared leading
    /// spaces on overflowing hunks. A vertical guide marks the fold.
    compact: bool = false,

    /// Use change colors suited to the host surface and selected row.
    /// As with the default view, richer syntax and inline edits are opt-in.
    pub fn fromBase(base: widgets.Theme) Theme {
        const surfaces = [_]core.Color{ base.bg, base.selected };
        const minimum = palette.textMinimum(base);
        const defaults = Theme{};
        return .{
            .base = base,
            .added = palette.semantic(&surfaces, defaults.added, 0x004326, minimum),
            .removed = palette.semantic(&surfaces, defaults.removed, 0x780026, minimum),
        };
    }

    const Tints = struct { header: core.Color, added: core.Color, removed: core.Color };

    // A strong accent can push the line-number gutter over an xterm
    // quantization boundary. Try lighter tints, then the original paper.
    fn tint(base: widgets.Theme, ink: core.Color, minimum: f64) core.Color {
        for ([_]f32{ 0.085, 0.055, 0.025 }) |weight| {
            const bg = core.mix(base.bg, ink, weight);
            if (palette.score(ink, &.{bg}) >= minimum and palette.score(base.muted, &.{bg}) >= minimum) return bg;
        }
        return base.bg;
    }

    fn tints(self: Theme) Tints {
        const minimum = palette.textMinimum(self.base);
        return .{
            .header = tint(self.base, self.base.accent, minimum),
            .added = tint(self.base, self.added, minimum),
            .removed = tint(self.base, self.removed, minimum),
        };
    }

    pub const dusk = Theme{
        .base = widgets.Theme.dusk,
        .added = 0x72e5bc,
        .removed = 0xff9195,
        .code = .{},
        .inline_changes = true,
        .overview = true,
        .compact = true,
    };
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
    /// Absolute grid coordinates recorded by draw, empty when hidden.
    overview_rect: core.Rect = .{},
    body_rect: core.Rect = .{},
    // Keys and searches may scroll or reflow the next frame before a click.
    painted_first: usize = 0,
    painted_split: bool = false,
    title_visible: bool = false,
    compact: bool = false,

    fn count(self: *const View) usize {
        return if (self.split_active) self.patch.alignment.?.count else self.patch.rows.len;
    }

    fn pairAt(self: *const View, index: usize) Pair {
        return if (self.split_active) self.patch.alignment.?.pairs[index] else .{ .first = index };
    }

    fn position(self: *const View, row: usize) usize {
        return if (self.split_active) self.patch.alignment.?.positions[row] else row;
    }

    pub const Side = enum { old, new };

    /// The selected half of a replacement. Headers, context lines, notes
    /// and unpaired changes each represent a single unified row.
    pub fn pairedSide(self: *const View) ?Side {
        if (!self.split_active or self.selection.index >= self.count()) return null;
        if (self.pairAt(self.selection.index).added == Pair.none) return null;
        return if (self.prefer_added) .new else .old;
    }

    /// Original row on the other side of the current replacement, if any.
    pub fn pairedRow(self: *const View) ?usize {
        const side = self.pairedSide() orelse return null;
        const pair = self.pairAt(self.selection.index);
        return if (side == .old) pair.added else pair.first;
    }

    fn rememberSide(self: *View, row: usize) void {
        const pair = self.pairAt(self.selection.index);
        if (pair.added != Pair.none) self.prefer_added = pair.added == row;
    }

    /// Index in Patch.rows, stable across reflow. Start on the removed
    /// side and remember an explicit side choice across vertical moves.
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
        if (self.match != null) self.measured_first = null;
        self.match = null;
    }

    fn focus(self: *View, row: usize, hit: ?Match) void {
        _ = self.reflow();
        self.selection.index = self.position(row);
        self.rememberSide(row);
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
        self.rememberSide(selected);
        return true;
    }

    fn end(self: *const View) usize {
        return @min(self.count(), self.selection.first +| self.page);
    }

    fn folded(self: *const View, row: Row) usize {
        if (!self.compact or self.available > 56) return 0;
        const h = self.patch.hunks[row.hunk];
        if (h.widest <= self.available or h.common_spaces < 4) return 0;
        if (self.match) |hit| {
            if (self.patch.rows[hit.row].hunk == row.hunk and hit.start < h.common_spaces) return 0;
        }
        return h.common_spaces;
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
            const indent = self.folded(row);
            overflow = @max(overflow, row.width -| indent -| capacity);
            if (pair.added != Pair.none) overflow = @max(overflow, self.patch.rows[pair.added].width -| indent -| right);
        }
        self.max_offset = overflow;
        if (self.match) |hit| {
            const row = self.patch.rows[hit.row];
            const capacity = if (row.kind == .added) right else left;
            const margin = (capacity -| (hit.end - hit.start)) / 2;
            const indent = self.folded(row);
            self.offset = if (hit.end - indent <= capacity) 0 else @min(hit.start - indent -| margin, row.width -| indent -| capacity);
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
        const two = !split and (!self.compact or width >= 60) and width >= lead + 2 * d + 12;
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
        if (key.code == .char and key.cp == 't' and !key.mods.shift) {
            if (self.pairedSide() == null) return false;
            self.prefer_added = !self.prefer_added;
            self.clearMatch();
            return true;
        }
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
        if ((code == .left or code == .right) and self.viewport_width != 0) {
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
            // A subsequent layout switch maps both selection and scroll
            // origin. Keep them in sync even between paints.
            sel.fit(self.count(), self.page);
        }
        const moved = before != sel.index or previous != self.offset;
        if (moved) self.clearMatch();
        return moved;
    }

    /// Retire click targets when a host hides the view without drawing it.
    /// This leaves selection, horizontal offset and search state untouched.
    pub fn invalidatePointer(self: *View) void {
        self.overview_rect = .{};
        self.body_rect = .{};
    }

    /// Select the line under a pointer, or jump to the first hunk in an
    /// overview column. Coordinates are absolute, like input.Mouse. The
    /// host decides whether a press or drag belongs to this view.
    pub fn selectAt(self: *View, x: usize, y: usize) bool {
        const chart = self.overview_rect;
        if (y == chart.y and x >= chart.x and x - chart.x < chart.w) {
            const i = (x - chart.x) / 3 * self.patch.hunks.len / (chart.w / 3);
            const row = self.patch.hunks[i].row;
            self.focus(row, null);
            self.selection.first = self.selection.index;
            self.selection.fit(self.count(), self.page);
            return true;
        }
        const body = self.body_rect;
        if (x < body.x or x - body.x >= body.w or y < body.y or y - body.y >= body.h) return false;
        const index = self.painted_first + (y - body.y);
        var row = index;
        var first = self.painted_first;
        if (self.painted_split) {
            const alignment = self.patch.alignment.?;
            if (index >= alignment.count) return false;
            const pair = alignment.pairs[index];
            row = pair.first;
            first = alignment.pairs[first].first;
            const kind = self.patch.rows[row].kind;
            if (kind != .note) {
                const divider = (body.w - 1) / 2;
                if (x - body.x == divider) return false;
                const right = x - body.x > divider;
                if (right and pair.added != Pair.none) {
                    row = pair.added;
                } else if ((right and kind == .removed) or (!right and kind == .added)) return false;
            }
        } else if (row >= self.patch.rows.len) return false;

        // Restore the clicked window in the current layout, preserving pan.
        self.selection.first = self.position(first);
        self.selection.index = self.position(row);
        self.rememberSide(row);
        self.selection.fit(self.count(), self.page);
        self.clearMatch();
        return true;
    }

    // Two bars per group, deletions on the left and additions on the right.
    // A group covers a contiguous, nonempty range even when the hunk count
    // is not a multiple of the chart width. No source rows are visited.
    fn drawChart(self: *View, c: core.Canvas, active: usize, theme: Theme) usize {
        const patch = self.patch;
        const n = patch.hunks.len;
        const groups: usize = @min(n, 16, (c.w -| 34) / 4);
        if (groups < 2) return 0;
        const width = groups * 3;
        const start = c.w - 1 - width;
        self.overview_rect = .{ .x = c.ox + start, .y = c.oy, .w = width, .h = 1 };
        var counts: [16][2]usize = undefined;
        var peak: usize = 1;
        for (0..groups) |i| {
            counts[i] = patch.tally(i * n / groups, (i + 1) * n / groups);
            peak = @max(peak, counts[i][0], counts[i][1]);
        }
        for (counts[0..groups], 0..) |pair, i| {
            const x = start + i * 3;
            const selected = active >= i * n / groups and active < (i + 1) * n / groups;
            const bg = if (selected) core.mix(theme.base.selected, theme.base.accent, 0.2) else theme.base.selected;
            if (selected) c.put(x, 0, '›', .{ .fg = theme.base.accent, .bg = bg, .attrs = .{ .bold = true } });
            for (pair, 0..) |value, j| {
                const color = if (j == 0) theme.removed else theme.added;
                // Square-root scale keeps small edits legible beside a large insertion.
                const ratio = @as(f64, @floatFromInt(value)) / @as(f64, @floatFromInt(peak));
                const level: u21 = @intFromFloat(@ceil(@sqrt(ratio) * 8));
                c.put(x + j + 1, 0, if (level == 0) ' ' else '▁' + level - 1, .{
                    .bg = bg,
                    .fg = if (selected) color else core.mix(color, bg, 0.20),
                });
            }
        }
        return width + 2;
    }

    /// Refit on every frame, including when the parent changes the viewport.
    pub fn draw(self: *View, canvas: core.Canvas, theme: Theme) void {
        const patch = self.patch;
        const base = theme.base;
        canvas.clear(base.normal());
        self.invalidatePointer();
        const title: usize = @intFromBool(canvas.h >= 3);
        self.title_visible = title != 0;
        self.page = @max(1, canvas.h - title);
        self.viewport_width = canvas.w;
        self.compact = theme.compact;
        _ = self.reflow();
        self.selection.fit(self.count(), self.page);
        if (canvas.w == 0 or canvas.h == 0) return;
        if (patch.rows.len == 0) {
            widgets.label(canvas, "No changes", .left, base.normal());
            return;
        }
        self.body_rect = .{ .x = canvas.ox, .y = canvas.oy + title, .w = canvas.w, .h = canvas.h - title };
        const first = self.selection.first;
        const split = self.split_active;
        self.painted_first = first;
        self.painted_split = split;
        const columns = self.fitColumns();
        const pane_width = columns.pane_width;
        if (title != 0) {
            const h = patch.rows[self.selectedRow().?].hunk;
            const style = core.Style{ .fg = base.fg, .bg = base.selected, .attrs = .{ .bold = true } };
            canvas.fill(.{ .w = canvas.w, .h = 1 }, ' ', style);
            var x: usize = 0;
            if (self.offset != 0) x += canvas.print(x, 0, "+{d} cols  ", .{self.offset}, style);
            if (canvas.w - x >= 24) x += canvas.print(x, 0, " Hunk {d}/{d}  ", .{ h + 1, patch.hunks.len }, style);
            const reserve = if (theme.overview) self.drawChart(canvas, h, theme) else 0;
            const space = canvas.view(.{ .x = x, .w = canvas.w -| x -| reserve, .h = 1 });
            const path = patch.hunks[h].path;
            if (theme.code != null) {
                // A long Git context can consume the whole unified header.
                // Keep the path in the title unless it has room below too.
                const header_index = patch.hunks[h].row;
                const named_below = patch.stats.files > 1 and self.position(header_index) >= first and
                    (split or patch.rows[header_index].text.len <= canvas.w -| 12);
                const counts = patch.tally(h, h + 1);
                const size: usize = @intCast(std.fmt.count("+{d} -{d}", .{ counts[1], counts[0] }));
                const show_stats = space.w >= size and ((named_below and canvas.w >= 40) or space.w >= size + 30);
                if (show_stats) {
                    const at = if (named_below) 0 else space.w - size - 1;
                    const plus = space.print(at, 0, "+{d}", .{counts[1]}, .{ .fg = theme.added, .bg = base.selected });
                    _ = space.print(at + plus + 1, 0, "-{d}", .{counts[0]}, .{ .fg = theme.removed, .bg = base.selected });
                }
                if (!named_below or !show_stats) {
                    widgets.pathLabel(space.view(.{ .w = if (show_stats) space.w - size - 3 else space.w, .h = 1 }), path, .{ .fg = base.muted, .bg = base.selected }, style);
                }
            } else widgets.label(space, path, .left, style);
        }
        const tints = if (theme.code == null) theme.tints() else Theme.Tints{ .header = base.bg, .added = base.bg, .removed = base.bg };
        for (first..self.end(), 0..) |index, y| {
            const c = canvas.view(.{ .y = y + title, .w = canvas.w, .h = 1 });
            const pair = self.pairAt(index);
            const row = patch.rows[pair.first];
            const active = index == self.selection.index;
            const edits = if (theme.inline_changes and (row.kind == .removed or row.kind == .added))
                self.inlineEdits(pair.first)
            else
                spans.Result{};
            const changes = if (row.kind == .added) edits.new.slice() else edits.old.slice();
            if (split and row.kind != .note) {
                const left = c.view(.{ .w = pane_width, .h = 1 });
                const right = tail(c, pane_width + 1);
                c.put(pane_width, 0, '│', .{ .fg = base.edge, .bg = base.bg });
                if (row.kind != .added) {
                    self.paintRow(left, theme, tints, pair.first, active, .old, changes);
                } else if (theme.code != null) gap(left, base);
                if (pair.added != Pair.none) {
                    self.paintRow(right, theme, tints, pair.added, active, .new, edits.new.slice());
                } else if (row.kind != .removed) {
                    self.paintRow(right, theme, tints, pair.first, active, .new, changes);
                } else if (theme.code != null) gap(right, base);
            } else self.paintRow(c, theme, tints, pair.first, active, columns.gutter, changes);
        }
    }

    const Gutter = enum { none, single, both, old, new };

    fn inlineEdits(self: *const View, row: usize) spans.Result {
        const a = self.patch.alignment orelse return .{};
        const pair = a.pairs[a.positions[row]];
        if (pair.added == Pair.none) return .{};
        return spans.compare(self.patch.rows[pair.first].text, self.patch.rows[pair.added].text);
    }

    fn gap(c: core.Canvas, base: widgets.Theme) void {
        // A missing side is different from a real, empty source line.
        c.put(3, 0, '·', .{ .fg = base.edge, .bg = base.bg });
    }

    fn paintRow(self: *const View, c: core.Canvas, theme: Theme, tints: Theme.Tints, index: usize, selected: bool, numbers: Gutter, changes: []const spans.Span) void {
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
        const rich = theme.code != null;
        const changed = row.kind == .added or row.kind == .removed;
        const bg = if (rich and changed)
            core.mix(base.bg, fg, if (active) 0.22 else 0.115)
        else if (rich and row.kind == .header)
            core.mix(base.bg, if (active) base.accent else base.selected, if (active) 0.08 else 0.48)
        else if (active)
            base.selected
        else switch (row.kind) {
            .header => tints.header,
            .added => tints.added,
            .removed => tints.removed,
            else => base.bg,
        };
        const header = row.kind == .header;
        const style = core.Style{
            .fg = if (rich and header and !active) base.muted else fg,
            .bg = bg,
            .attrs = .{ .bold = header and !rich },
        };
        c.clear(style);
        var x: usize = if (c.w >= 5) 2 else 0;
        // A split header has a single selection marker, beside the range.
        const path_only = row.kind == .header and numbers == .new;
        const cursor = if (rich) core.Style{ .fg = base.accent, .bg = bg, .attrs = .{ .bold = true } } else style;
        if (active and x != 0 and !path_only) {
            const points_here = self.selectedRow().? == index and (numbers != .new or row.kind == .added);
            if (points_here) c.put(0, 0, '>', cursor);
        }
        if (row.kind == .header) {
            // In a single-file view the title keeps the path visible. Use
            // the right pane for function context instead of repeating it.
            if (rich and self.patch.stats.files == 1 and self.title_visible and self.viewport_width >= 24) {
                if (numbers == .old or path_only) {
                    const stop = if (std.mem.indexOfPos(u8, row.text[0..@min(row.text.len, 96)], 2, "@@")) |pos| pos + 2 else row.text.len;
                    const label = if (path_only) row.text[stop + @as(usize, @intFromBool(stop < row.text.len)) ..] else row.text[0..stop];
                    return widgets.label(tail(c, x), label, .left, style);
                }
                return widgets.label(tail(c, x), row.text, .left, style);
            }
            if (numbers == .old) return widgets.label(tail(c, x), row.text, .left, style);
            if (!path_only) x += c.text(x, 0, row.text, style) + 2;
            if (x + 1 < c.w) {
                const space = tail(c, x);
                const path = self.patch.hunks[row.hunk].path;
                if (rich) {
                    // A conventional Git side prefix can be dropped if doing
                    // so makes the complete repository path fit. Otherwise
                    // keep whole trailing folders to disambiguate basenames.
                    const trim = (starts(path, "a/") or starts(path, "b/")) and
                        path.len > space.w and path.len <= (space.w + 2) * uni.max_glyph_bytes and
                        uni.width(path) > space.w and uni.width(path[2..]) <= space.w;
                    widgets.pathLabel(space, if (trim) path[2..] else path, style, style);
                } else widgets.label(space, compactPath(path, space.w), .left, style);
            }
            return;
        }
        const gutter = core.Style{ .fg = if (rich and changed) fg else if (rich and active) base.fg else base.muted, .bg = bg };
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
        const indent = self.folded(row);
        if (row.width > 0 and sign_width == 2) {
            if (self.offset != 0) {
                c.put(x + 1, 0, '<', gutter);
            } else if (indent > 0) c.put(x + 1, 0, '┊', .{ .fg = base.muted, .bg = bg });
        }
        const lang = if (rich and row.text.len <= tokens.max_line_bytes)
            tokens.language(self.patch.hunks[row.hunk].path)
        else
            .plain;
        var syntax = Syntax{
            .lexer = tokens.Lexer.init(row.text, lang),
            .colors = if (lang == .plain) null else theme.code,
            .edits = changes,
            .ink = .{ .fg = if (lang == .plain) fg else base.fg, .bg = bg },
            .emphasis = .{ .fg = base.fg, .bg = core.mix(bg, fg, 0.26), .attrs = .{ .bold = true } },
        };
        source(tail(c, x + sign_width), row, self.patch.stops, self.offset +| indent, &syntax, if (active) self.match else null);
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

const Syntax = struct {
    lexer: tokens.Lexer,
    colors: ?CodeColors,
    edits: []const spans.Span,
    ink: core.Style,
    emphasis: core.Style,
    whitespace: bool = false,

    fn at(self: *Syntax, byte: usize, marked: bool) core.Style {
        var style = self.ink;
        self.whitespace = false;
        if (marked) {
            style.attrs.reverse = true;
            return style;
        }
        while (self.edits.len != 0 and byte >= self.edits[0].end) self.edits = self.edits[1..];
        if (self.edits.len != 0 and byte >= self.edits[0].start) {
            self.whitespace = self.edits[0].whitespace;
            return self.emphasis;
        }
        if (self.colors) |colors| style.fg = colors.foreground(self.lexer.kindAt(byte), style.fg);
        return style;
    }
};

// Keep tabs anchored to the original line and skip a partial leading glyph.
fn source(c: core.Canvas, row: Row, stops: []const Stop, offset: usize, syntax: *Syntax, hit: ?Match) void {
    if (offset >= row.width or c.w == 0) return;
    const style = syntax.ink;
    if (row.direct and hit == null and syntax.colors == null and syntax.edits.len == 0) {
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
            const ink = syntax.at(row.text.len - rest.len, marked);
            if (syntax.whitespace) {
                // Only pure whitespace edits get glyphs. Preserve ordinary
                // spaces inside renamed phrases and the original tab stops.
                if (w > 1) c.fill(.{ .x = x, .w = w, .h = 1 }, ' ', ink);
                c.put(x, 0, if (rest[0] == '\t') '→' else '·', ink);
            } else if (rest[0] != '\t') {
                _ = c.text(x, 0, rest[0..g.len], ink);
            } else if (marked or ink.bg != style.bg) c.fill(.{ .x = x, .w = w, .h = 1 }, ' ', ink);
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
    try t.expect(wide.get(0, 4).cp != '>' and wide.get(50, 4).cp == '>');
    try t.expect(wide.get(49, 4).cp == '│');
    try t.expect(wide.get(0, 5).style.bg == (Theme{}).base.bg);
    try t.expect(wide.get(50, 7).style.bg == (Theme{}).base.bg);
    try t.expect(!view.selectAt(0, 5) and !view.selectAt(50, 7));
    try t.expectEqual(5, view.selectedRow().?);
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

test "dusk pointer selection uses cropped absolute coordinates, preserves pan and expires on resize" {
    const t = std.testing;
    const delta = "@@ -1 +1 @@\n-old " ++ "x" ** 60 ++ "\n+new " ++ "x" ** 60;
    var patch = try Patch.parse(t.allocator, delta, .{});
    defer patch.deinit();
    var view = try patch.splitView();
    var grid = try core.Grid.init(t.allocator, 86, 6);
    defer grid.deinit();
    const c = grid.canvas().view(.{ .x = 6, .y = 2, .w = 100, .h = 20 });
    try t.expect(!view.selectAt(6, 4));
    view.draw(c, Theme.dusk);
    try t.expect(view.find("new", false));
    try t.expect(view.selectAt(c.ox, c.oy + 2) and view.match == null);
    try t.expectEqual(1, view.selectedRow().?);
    try t.expect(view.handle(.{ .key = .{ .code = .right } }));
    const offset = view.offset;
    view.draw(c, Theme.dusk);
    try t.expect(view.selectAt(c.ox + c.w / 2, c.oy + 2));
    try t.expectEqual(2, view.selectedRow().?);
    try t.expectEqual(offset, view.offset);
    try t.expect(!view.selectAt(c.ox - 1, c.oy + 2));
    try t.expect(!view.selectAt(c.ox + c.w, c.oy + 2));
    try t.expect(!view.selectAt(c.ox, c.oy + 3)); // empty row inside the view
    try t.expect(!view.selectAt(c.ox, c.oy + c.h));
    view.draw(c.view(.{ .w = 1, .h = 1 }), Theme.dusk);
    try t.expect(!view.selectAt(c.ox, c.oy + 2));
    try t.expect(view.selectAt(c.ox, c.oy));
    try t.expectEqual(2, view.selectedRow().?);
}

test "dusk separates file and function headings and prioritizes search over inline changes" {
    const t = std.testing;
    const delta = "--- a/lib.zig\n+++ b/lib.zig\n@@ -1 +1 @@ fn display()\n-\tconst value = \"猫\";\n+    const value = \"海\";";
    var patch = try Patch.parse(t.allocator, delta, .{});
    defer patch.deinit();
    var view = try patch.splitView();
    var grid = try core.Grid.init(t.allocator, 100, 4);
    defer grid.deinit();
    const c = grid.canvas();
    view.draw(c, Theme.dusk);
    var buf: [512]u8 = undefined;
    var lines = std.mem.splitScalar(u8, buf[0..@import("snapshot.zig").copy(&grid, &buf)], '\n');
    const title = lines.first();
    try t.expect(std.mem.indexOf(u8, title, "lib.zig") != null and std.mem.indexOf(u8, title, "+1 -1") != null);
    const header = lines.next().?;
    try t.expect(std.mem.indexOf(u8, header, "@@ -1 +1 @@") != null);
    try t.expect(std.mem.indexOf(u8, header, "fn display()") != null and std.mem.indexOf(u8, header, "lib.zig") == null);

    const left = 6; // marker, single number gutter, sign
    const right = c.w / 2 + left;
    const glyph = 4 + "const value = \"".len;
    for ([_]usize{ left, right }) |x| {
        for (0..4) |col| try t.expect(c.get(x + col, 2).style.attrs.bold);
        try t.expectEqual(Theme.dusk.code.?.keyword, c.get(x + 4, 2).style.fg);
        try t.expectEqual(Theme.dusk.code.?.string, c.get(x + glyph - 1, 2).style.fg);
        try t.expect(c.get(x + glyph, 2).style.attrs.bold and c.get(x + glyph + 1, 2).style.attrs.bold);
        try t.expect(c.get(x + glyph, 2).style.bg != c.get(x + 4, 2).style.bg);
    }
    try t.expect(view.find("海", false));
    view.draw(c, Theme.dusk);
    for (0..2) |i| {
        const hit = c.get(right + glyph + i, 2).style;
        try t.expect(hit.attrs.reverse and !hit.attrs.bold);
        try t.expect(!c.get(left + glyph + i, 2).style.attrs.reverse);
    }
    try t.expectEqual(Theme.dusk.code.?.string, c.get(right + glyph + 2, 2).style.fg);
    view.clearMatch();
    const narrow = c.view(.{ .w = 48, .h = 4 });
    view.draw(narrow, Theme.dusk);
    try t.expect(narrow.get(left + glyph, 2).style.attrs.bold);
    try t.expect(narrow.get(left + glyph, 3).style.attrs.bold);
    view.draw(c, .{});
    try t.expect(!c.get(right + glyph, 2).style.attrs.bold);
}

test "dusk overview groups uneven hunk counts, tracks the selection and clears stale targets" {
    const t = std.testing;
    var grid = try core.Grid.init(t.allocator, 110, 7);
    defer grid.deinit();
    const c = grid.canvas().view(.{ .x = 5, .y = 1, .w = 100, .h = 6 });
    const deletion = "@@ -1 +0,0 @@\n-old\n";
    const addition = "@@ -0,0 +1 @@\n+new\n";
    for ([_]Text{ deletion ** 16 ++ addition, deletion ** 439 ++ addition }) |delta| {
        var patch = try Patch.parse(t.allocator, delta, .{});
        defer patch.deinit();
        var view = try patch.splitView();
        view.draw(c, Theme.dusk);
        const chart = view.overview_rect;
        try t.expectEqual(16 * 3, chart.w);
        const root = grid.canvas();
        try t.expectEqual('›', root.get(chart.x, chart.y).cp);
        try t.expectEqual(' ', root.get(chart.x + 2, chart.y).cp);
        const last = chart.x + chart.w - 1;
        const bar = root.get(last, chart.y).cp;
        try t.expect(bar >= '▁' and bar <= '█'); // only the last hunk adds a line
        try t.expect(view.selectRow(patch.rows.len - 1));
        view.draw(c, Theme.dusk);
        try t.expectEqual('›', root.get(last - 2, chart.y).cp);
        try t.expectEqual(Theme.dusk.added, root.get(last, chart.y).style.fg);
        try t.expect(!view.selectAt(last + 1, chart.y));
        for (0..16) |i| {
            const x = chart.x + 3 * i;
            try t.expect(view.selectAt(x + 2, chart.y));
            try t.expectEqual(patch.hunks[i * patch.hunks.len / 16].row, view.selectedRow().?);
            view.draw(c, Theme.dusk);
            try t.expectEqual('›', root.get(x, chart.y).cp);
        }
        for ([_]core.Rect{ .{ .w = 0, .h = 6 }, .{ .w = 100, .h = 0 } }) |rect| {
            view.draw(c.view(rect), Theme.dusk);
            try t.expect(!view.selectAt(last, chart.y) and !view.selectAt(c.ox, c.oy + 1));
            view.draw(c, Theme.dusk);
        }
        view.draw(c, .{});
        try t.expect(!view.selectAt(last, chart.y));
    }
}

test "compact code keeps relative indentation, search columns and full whitespace changes" {
    const t = std.testing;
    const text =
        \\--- a/job.zig
        \\+++ b/job.zig
        \\@@ -102,2 +102,2 @@
        \\         const root = "東京";
        \\-            try startJob(root, .{ .title = "North" });
        \\+            try startJob(root, .{ .title = "South" });
        \\@@ -110,1 +110,1 @@
    ++ "\n-    \n+    const name = \"the changed whitespace must stay visible\";";
    var patch = try Patch.parse(t.allocator, text, .{});
    defer patch.deinit();
    try t.expectEqual(8, patch.hunks[0].common_spaces);
    try t.expectEqual(0, patch.hunks[1].common_spaces);
    var view = View{ .patch = &patch };
    var grid = try core.Grid.init(t.allocator, 96, 9);
    defer grid.deinit();
    const c = grid.canvas();
    const narrow = c.view(.{ .w = 48, .h = 9 });
    view.draw(narrow, Theme.dusk);
    try t.expectEqual(40, view.available);
    try t.expectEqual('┊', c.get(7, 2).cp);
    try t.expectEqual('c', c.get(8, 2).cp);
    try t.expectEqual('t', c.get(12, 3).cp);
    try t.expectEqual(' ', c.get(7, 6).cp);
    try t.expect(view.find("South", false));
    const hit = view.match.?;
    try t.expect(view.offset > 0);
    view.draw(narrow, Theme.dusk);
    const x = hit.start - view.offset;
    try t.expect(c.get(x, 4).style.attrs.reverse);
    try t.expectEqual('S', c.get(x, 4).cp);
    try t.expect(view.find("        const", false));
    view.draw(narrow, Theme.dusk);
    try t.expectEqual(0, view.offset);
    try t.expect(c.get(8, 2).style.attrs.reverse);
    try t.expectEqual('c', c.get(16, 2).cp);
    view.clearMatch();
    view.draw(c, Theme.dusk);
    try t.expectEqual('c', c.get(20, 2).cp);
    view.draw(narrow, .{});
    try t.expectEqual('c', c.get(20, 2).cp);
}

test "dusk code and sign colors remain readable on selected changes in RGB and indexed modes" {
    const t = std.testing;
    const ratio = @import("testing.zig").contrastRatio;
    const theme = Theme.dusk;
    const base = theme.base;
    const colors = theme.code.?;
    for ([_]@import("renderer.zig").Mode{ .rgb, .indexed }) |mode| {
        for ([_]core.Color{ base.fg, base.muted, base.accent }) |fg| {
            try t.expect(ratio(fg, base.bg, mode).? >= 4.5);
            try t.expect(ratio(fg, base.selected, mode).? >= 4.5);
        }
        for ([_]core.Color{ theme.added, theme.removed }) |sign| {
            for ([_]f32{ 0.115, 0.22 }) |weight| {
                const bg = core.mix(base.bg, sign, weight);
                try t.expect(ratio(sign, bg, mode).? >= 4.5);
                try t.expect(ratio(base.fg, core.mix(bg, sign, 0.26), mode).? >= 4.5);
                inline for (std.meta.fields(CodeColors)) |field|
                    try t.expect(ratio(@field(colors, field.name), bg, mode).? >= 4.5);
            }
        }
    }
}

test "dusk preserves a distinguishing folder and renders space-only and tab-only edits" {
    const t = std.testing;
    const text = "--- a/packages/something-very-long/0/nested/index.ts\n" ++
        "+++ b/packages/something-very-long/0/nested/index.ts\n" ++
        "@@ -1,2 +1,2 @@\n     same\n-        \n+\t\n" ++
        "--- a/packages/something-very-long/1/nested/index.ts\n" ++
        "+++ b/packages/something-very-long/1/nested/index.ts\n" ++
        "@@ -1 +1 @@\n-    \u{301}same very long line 1234567890\n+    \u{302}same very long line 1234567890";
    var patch = try Patch.parse(t.allocator, text, .{});
    defer patch.deinit();
    try t.expectEqual(0, patch.hunks[0].common_spaces);
    try t.expectEqual(3, patch.hunks[1].common_spaces);
    var view = try patch.splitView();
    var grid = try core.Grid.init(t.allocator, 72, 8);
    defer grid.deinit();
    const c = grid.canvas();
    view.draw(c, Theme.dusk);
    try t.expectEqual('·', c.get(6, 3).cp);
    try t.expectEqual('·', c.get(13, 3).cp);
    try t.expectEqual('→', c.get(42, 3).cp);
    try t.expectEqual(' ', c.get(43, 3).cp);
    var buffer: [2048]u8 = undefined;
    const rendered = buffer[0..@import("snapshot.zig").copy(&grid, &buffer)];
    try t.expect(std.mem.indexOf(u8, rendered, "…/0/nested/index.ts") != null);
    try t.expect(std.mem.indexOf(u8, rendered, "…/1/nested/index.ts") != null);
}

test "pointer hits use the displayed rows across pending searches and layout changes" {
    const t = std.testing;
    const delta = "@@ -1 +1,9 @@\n-old\n+new\n+two\n+three\n+four\n+five\n+six\n+seven\n+eight\n+nine";
    var patch = try Patch.parse(t.allocator, delta, .{});
    defer patch.deinit();
    var view = try patch.splitView();
    var grid = try core.Grid.init(t.allocator, 80, 5);
    defer grid.deinit();
    const c = grid.canvas();
    view.layout = .unified;
    view.draw(c, .{});
    try t.expect(view.find("nine", false));
    try t.expect(view.selectAt(10, 2));
    try t.expectEqual(1, view.selectedRow().?);
    try t.expectEqual(0, view.selection.first);
    try t.expect(view.match == null);

    // Reflow before painting. The old unified addition still spans the width.
    view.layout = .split;
    try t.expect(view.find("nine", false));
    try t.expect(view.selectAt(2, 3));
    try t.expectEqual(2, view.selectedRow().?);
    view.draw(c, .{});
    try t.expectEqual('>', c.get(40, 2).cp);
    try t.expect(c.get(0, 2).cp != '>');
    view.layout = .unified;
    try t.expect(view.find("nine", false));
    try t.expect(!view.selectAt(39, 2)); // divider
    try t.expect(!view.selectAt(10, 3)); // no old side
    try t.expectEqual(10, view.selectedRow().?);
    try t.expect(view.match != null);
    try t.expect(view.selectAt(40, 2));
    try t.expectEqual(2, view.selectedRow().?);
    try t.expect(view.selectAt(38, 2));
    try t.expectEqual(1, view.selectedRow().?);
    view.layout = .split;
    view.draw(c, .{});
    try t.expectEqual('>', c.get(0, 2).cp);
    try t.expect(c.get(40, 2).cp != '>');
}

test "keyboard side follows real replacement rows across context, notes, gaps and reflow" {
    const t = std.testing;
    const delta =
        \\@@ -10,4 +20,5 @@
        \\-old a
        \\-old b
        \\+new a
        \\+new b
        \\+extra
        \\ same
        \\-old c
        \\+new c
        \\\ No newline at end of file
    ;
    var patch = try Patch.parse(t.allocator, delta, .{});
    defer patch.deinit();
    var view = try patch.splitView();
    var grid = try core.Grid.init(t.allocator, 72, 8);
    defer grid.deinit();
    const c = grid.canvas();
    const compact = c.view(.{ .w = 71, .h = 8 });
    view.draw(c, .{});
    try t.expect(view.pairedRow() == null and !view.handle(testKey('t')));
    try t.expect(view.handle(testKey('j')));
    try t.expectEqual(View.Side.old, view.pairedSide().?);
    try t.expectEqual(3, view.pairedRow().?);
    for ([_]input.Mods{ .{ .shift = true }, .{ .ctrl = true }, .{ .alt = true } }) |mods|
        try t.expect(!view.handle(.{ .key = .{ .code = .char, .cp = 't', .mods = mods } }));

    try t.expect(view.handle(testKey('t')));
    try t.expectEqual(3, view.selectedRow().?);
    try t.expectEqual(1, view.pairedRow().?);
    view.draw(c, .{});
    try t.expect(c.get(36, 2).cp == '>' and c.get(0, 2).cp != '>');
    try t.expect(view.handle(testKey('j')));
    try t.expectEqual(4, view.selectedRow().?);
    view.draw(compact, .{});
    try t.expect(view.pairedRow() == null and !view.handle(testKey('t')));
    try t.expectEqual(4, view.selectedRow().?);
    view.draw(c, .{});
    try t.expectEqual(View.Side.new, view.pairedSide().?);
    for ([_]usize{ 5, 6 }) |i| {
        try t.expect(view.handle(testKey('j')));
        try t.expectEqual(i, view.selectedRow().?);
        try t.expect(view.pairedSide() == null and !view.handle(testKey('t')));
    }
    try t.expect(view.handle(testKey('j')));
    try t.expectEqual(8, view.selectedRow().?);
    try t.expect(view.handle(testKey('j')));
    try t.expectEqual(9, view.selectedRow().?);
    try t.expect(!view.handle(testKey('t')));
    try t.expect(view.handle(testKey('k')));
    try t.expectEqual(8, view.selectedRow().?);
    try t.expect(view.handle(testKey('t')));
    try t.expectEqual(7, view.selectedRow().?);
    for (0..3) |_| try t.expect(view.handle(testKey('k')));
    try t.expectEqual(2, view.selectedRow().?);

    // An explicit search, selection or click wins over vertical preference.
    try t.expect(view.find("new a", false));
    try t.expect(view.handle(testKey('j')));
    try t.expectEqual(4, view.selectedRow().?);
    try t.expect(view.selectRow(1));
    try t.expect(view.handle(testKey('j')));
    try t.expectEqual(2, view.selectedRow().?);
    try t.expect(view.selectAt(46, 2));
    try t.expect(view.handle(testKey('j')));
    try t.expectEqual(4, view.selectedRow().?);
}

test "switching sides clears search ink but preserves the horizontal and vertical viewport" {
    const t = std.testing;
    const delta = "@@ -1 +1 @@\n-" ++ ("x" ** 96) ++ "\n+" ++ ("x" ** 95) ++ "y";
    var patch = try Patch.parse(t.allocator, delta, .{});
    defer patch.deinit();
    var view = try patch.splitView();
    var grid = try core.Grid.init(t.allocator, 72, 4);
    defer grid.deinit();
    view.draw(grid.canvas(), .{});
    try t.expect(view.find("y", false));
    try t.expect(view.match != null and view.offset > 0);
    const left = view.offset;
    const first = view.selection.first;
    try t.expect(view.handle(testKey('t')));
    try t.expect(view.match == null);
    view.draw(grid.canvas(), .{});
    try t.expectEqual(left, view.offset);
    try t.expectEqual(first, view.selection.first);
    try t.expectEqual(1, view.selectedRow().?);
}
