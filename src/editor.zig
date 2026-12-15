//! A bounded UTF-8 multiline text model with indexed lines, incremental
//! updates and reversible replacements. The model owns the storage. Treat
//! its fields as private. Returned slices borrow storage until the next edit.
const std = @import("std");
const motion = @import("edit_motion.zig");
const Pattern = @import("casefold.zig").Pattern;
const uni = @import("unicode.zig");
const core = @import("core.zig");
const input = @import("input.zig");
const rich = @import("richtext.zig");
const soft = @import("editor_wrap.zig");
const mem = std.mem;
const Bytes = []const u8;

pub const Wrap = soft.Wrap;
pub const Options = struct {
    max_bytes: usize = 2 * 1024 * 1024,
    tab_width: u8 = 4,
    /// Prefer horizontal scrolling unless soft rows are requested.
    wrap: ?Wrap = null,
};
pub const Theme = struct {
    syntax: rich.Theme = .{},
    gutter: u32 = 0x687894,
    active: u32 = 0x161f31,
    selection: u32 = 0x5e4b88,
};
pub const View = struct {
    language: rich.Language = .plain,
    theme: Theme = .{},
    numbers: bool = true,
    focused: bool = true,
};
pub const Range = struct { start: usize, end: usize };
pub const SearchOptions = struct {
    backward: bool = false,
    ignore_case: bool = false,
    wrap: bool = true,
};
/// All positions are zero-based. Columns are terminal cells after tab expansion.
pub const Position = struct { row: usize, column: usize };
pub const Result = enum { ignored, moved, edited, copied, cut, no_selection, empty_clipboard, no_undo, no_redo };
const Mark = struct {
    cursor: usize = 0,
    anchor: usize = 0,
    revision: u64 = 0,

    fn span(m: Mark) Range {
        return .{ .start = @min(m.cursor, m.anchor), .end = @max(m.cursor, m.anchor) };
    }
};
// Keep small edits inside their undo record. With a page allocator, even
// one typed byte would otherwise retain a page until it left the history.
const Payload = union(enum) {
    small: struct { len: u8, data: [capacity]u8 },
    owned: []u8,

    // Length and data together fit in the space of a 64-bit slice.
    const capacity = 15;

    fn capture(a: mem.Allocator, removed: Bytes, inserted: Bytes) !Payload {
        const n = removed.len + inserted.len;
        var p: Payload = if (n <= capacity)
            .{ .small = .{ .len = @intCast(n), .data = undefined } }
        else
            .{ .owned = try a.alloc(u8, n) };
        const dest = switch (p) {
            .small => |*s| s.data[0..s.len],
            .owned => |buf| buf,
        };
        @memcpy(dest[0..removed.len], removed);
        @memcpy(dest[removed.len..], inserted);
        return p;
    }

    // History can move when the list grows or an older record is evicted.
    // Borrow inline bytes from their current address, never a saved slice.
    fn bytes(p: *const Payload) Bytes {
        return switch (p.*) {
            .small => |*s| s.data[0..s.len],
            .owned => |buf| buf,
        };
    }

    fn deinit(p: Payload, a: mem.Allocator) void {
        if (p == .owned) a.free(p.owned);
    }
};
const Change = struct {
    before: Mark,
    after: Mark,
    // The offset and length are bounded by Editor.max_size, as for the line index.
    start: u32,
    removed: u32,
    payload: Payload,
    fn old(self: *const Change) Bytes {
        return self.payload.bytes()[0..self.removed];
    }
    fn new(self: *const Change) Bytes {
        return self.payload.bytes()[self.removed..];
    }
};
const Viewport = struct {
    x: usize = 0,
    y: usize = 0,
    w: usize = 0,
    h: usize = 0,
    gutter: usize = 0,
    top: usize = 0,
    painted_top: usize = 0,
    top_byte: usize = 0,
    left: usize = 0,
    follow: bool = true,
    drag_at: ?struct { x: usize, y: usize } = null,
};
// A small two-way cache of glyph boundaries near the visible columns.
// Offsets are relative to each line, so inserting bytes in another line
// can move its storage without invalidating the prefix. Drawing needs no
// allocation. Even a 32 MiB line of tabs fits in u32 columns.
const LineHints = struct {
    const count = 64;
    const Slot = struct { row: u32, skip: u32, column: u32 };
    const empty = Slot{ .row = std.math.maxInt(u32), .skip = 0, .column = 0 };
    rows: [count]Slot = @splat(empty),
    tab: u8 = 0,

    fn find(self: *const LineHints, row: usize) ?usize {
        const a = row % count;
        const b = a ^ (count / 2);
        if (self.rows[a].row == row) return a;
        if (self.rows[b].row == row) return b;
        return null;
    }

    fn cost(slot: Slot, v: *const Viewport, cursor_row: usize) usize {
        if (slot.row < v.top or slot.row >= v.top + v.h or slot.column > v.left) return 0;
        return if (slot.row == cursor_row) std.math.maxInt(usize) else slot.skip;
    }

    fn remember(self: *LineHints, row: usize, skip: usize, column: usize, tab: u8, v: *const Viewport, cursor_row: usize) void {
        if (self.tab != tab) self.* = .{ .tab = tab };
        const hint = Slot{ .row = @intCast(row), .skip = @intCast(skip), .column = @intCast(column) };
        const index = self.find(row) orelse blk: {
            // Any 64 consecutive rows still fit. In taller views keep the
            // caret and the most expensive visible prefixes. Equal-cost
            // rows must not evict each other on every pass.
            const a = row % count;
            const b = a ^ (count / 2);
            const ca = cost(self.rows[a], v, cursor_row);
            const cb = cost(self.rows[b], v, cursor_row);
            if (cost(hint, v, cursor_row) <= @min(ca, cb)) return;
            break :blk if (ca <= cb) a else b;
        };
        self.rows[index] = hint;
    }

    fn invalidate(self: *LineHints, row: usize, at: usize, breaks_changed: bool) void {
        if (self.tab == 0) return;
        // A change just past a cached boundary can regroup nearby marks.
        if (self.find(row)) |i| {
            if (at <= self.rows[i].skip + uni.max_glyph_bytes) self.rows[i] = empty;
        }
        if (breaks_changed) {
            for (&self.rows) |*later| {
                if (later.row > row) later.* = empty;
            }
        }
    }
};
const Scan = struct { byte: usize, column: usize };

// No borrowed source survives a draw. Keep only a token and the lexer
// state after it so a small upward scroll can resume near the viewport.
const TokenHint = struct { row: usize, language: rich.Language, token: rich.Token, state: rich.LexState };

const PaintTokens = struct {
    row: ?usize = null,
    lexer: rich.Lexer = undefined,
    token: ?rich.Token = null,
    saved: bool = false,

    fn advance(self: *PaintTokens, byte: usize) void {
        while (self.token != null and self.token.?.end <= byte) self.token = self.lexer.next();
    }

    fn style(self: *PaintTokens, e: *Editor, view: View, row: usize, offset: usize) core.Style {
        const syntax = view.theme.syntax;
        if (view.language == .plain) return syntax.normal();
        if (self.row != row) {
            self.row = row;
            self.lexer = rich.Lexer.init(e.line(row), view.language);
            self.token = null;
            if (e.token_hint) |hint| {
                if (hint.row == row and hint.language == view.language and hint.token.start <= offset) {
                    self.lexer.offset = hint.token.end;
                    self.lexer.state = hint.state;
                    self.token = hint.token;
                }
            }
            if (self.token == null) self.token = self.lexer.next();
            if (!self.saved and offset > 2048) {
                self.advance(offset - 2048);
                if (self.token) |tok| {
                    e.token_hint = .{ .row = row, .language = view.language, .token = tok, .state = self.lexer.state };
                    self.saved = true;
                }
            }
        }
        // Successive visual rows of one logical line share this lexer.
        self.advance(offset);
        return if (self.token) |tok| tok.style(syntax) else syntax.normal();
    }
};

const Step = struct { len: usize, width: usize };
fn step(s: Bytes, col: usize, tab: usize) Step {
    if (s[0] == '\t') return .{ .len = 1, .width = tab - col % tab };
    const g = uni.next(s).?;
    return .{ .len = g.len, .width = g.width };
}

fn validate(retained: Bytes, text: Bytes) !void {
    const utf = std.unicode.Utf8View.init(text) catch return error.InvalidUtf8;
    var it = utf.iterator();
    while (it.i < text.len) {
        const inserted = text[0..it.i];
        const cp = it.nextCodepoint().?;
        if (cp == '\n' or cp == '\t') continue;
        if (cp == '\r' and it.i < text.len and text[it.i] == '\n') continue;
        if (!uni.validEditScalar(cp, retained, inserted)) return error.UnsupportedControl;
    }
}

pub const Editor = struct {
    allocator: mem.Allocator,
    options: Options,
    data: std.ArrayList(u8),
    starts: std.ArrayList(u32),
    changes: std.ArrayList(Change),
    applied: usize = 0,
    history_bytes: usize = 0,
    first_revision: u64 = 1,
    next_revision: u64 = 2,
    saved: u64 = 1,
    current: Mark = .{ .revision = 1 },
    desired: ?usize = null,
    clip: Bytes = "",
    viewport: Viewport = .{},
    breaks: soft.Index = .{},
    hints: LineHints = .{},
    token_hint: ?TokenHint = null,
    crlf: bool = false,
    pub const max_size = 32 * 1024 * 1024;
    pub const history_limit = 256;

    pub fn init(a: mem.Allocator, source: Bytes, options: Options) !Editor {
        if (options.max_bytes == 0 or options.max_bytes > max_size or options.tab_width == 0 or options.tab_width > 32) return error.InvalidOptions;
        if (source.len > options.max_bytes) return error.DocumentTooLarge;
        try validate("", source);
        var e = Editor{ .allocator = a, .options = options, .data = std.ArrayList(u8).init(a), .starts = std.ArrayList(u32).init(a), .changes = std.ArrayList(Change).init(a) };
        errdefer e.deinit();
        try e.data.appendSlice(source);
        if (options.wrap != null) try e.breaks.reserve(a, e.data.capacity);
        try e.starts.ensureTotalCapacityPrecise(1 + mem.count(u8, source, "\n"));
        e.starts.appendAssumeCapacity(0);
        for (source, 0..) |byte, i| if (byte == '\n') {
            if (e.starts.items.len == 1) e.crlf = i > 0 and source[i - 1] == '\r';
            e.starts.appendAssumeCapacity(@intCast(i + 1));
        };
        return e;
    }

    pub fn deinit(e: *Editor) void {
        for (e.changes.items) |change| change.payload.deinit(e.allocator);
        e.changes.deinit();
        e.allocator.free(e.clip);
        e.starts.deinit();
        e.breaks.deinit(e.allocator);
        e.data.deinit();
        e.* = undefined;
    }

    /// Open a clean document at its start. Retain the allocator and limits.
    /// Outstanding saves from the previous document cannot mark this one.
    pub fn reload(e: *Editor, source: Bytes) !void {
        if (e.next_revision == std.math.maxInt(u64)) return error.RevisionExhausted;
        var next = try init(e.allocator, source, e.options);
        next.first_revision = e.next_revision;
        next.current.revision = e.next_revision;
        next.saved = e.next_revision;
        next.next_revision = e.next_revision + 1;
        e.deinit();
        e.* = next;
    }
    pub fn text(e: *const Editor) Bytes {
        return e.data.items;
    }
    pub fn lineCount(e: *const Editor) usize {
        return e.starts.items.len;
    }

    /// Preserve the source, undo history, selection and revision. The new
    /// geometry becomes available to keyboard and pointer input at draw.
    pub fn setWrap(e: *Editor, mode: ?Wrap) error{OutOfMemory}!void {
        if (mode == e.options.wrap) return;
        if (mode != null) {
            // Undo may restore a larger document without allocating.
            try e.breaks.reserve(e.allocator, e.data.capacity);
        } else e.breaks.deinit(e.allocator);
        e.options.wrap = mode;
        e.viewport = .{};
        e.desired = null;
    }

    pub fn wrap(e: *const Editor) ?Wrap {
        return e.options.wrap;
    }

    /// Editable height at a text width excluding the optional line numbers.
    /// This query can populate the index without changing any hit regions.
    pub fn heightForWidth(e: *Editor, width: usize, max_rows: usize) usize {
        if (width == 0 or max_rows == 0) return 0;
        const mode = e.options.wrap orelse return @min(e.lineCount(), max_rows);
        return e.breaks.view(e.text(), width, e.options.tab_width, mode).height(max_rows);
    }

    fn wrapped(e: *Editor) ?soft.View {
        const v = &e.viewport;
        const mode = e.options.wrap orelse return null;
        if (v.h == 0 or v.w <= v.gutter) return null;
        return e.breaks.view(e.text(), v.w - v.gutter, e.options.tab_width, mode);
    }
    pub fn line(e: *const Editor, row: usize) Bytes {
        if (row >= e.lineCount()) return "";
        return e.text()[e.starts.items[row]..e.lineEnd(row)];
    }
    pub fn selection(e: *const Editor) Range {
        return e.current.span();
    }
    pub fn selected(e: *const Editor) Bytes {
        const r = e.selection();
        return e.text()[r.start..r.end];
    }
    pub fn clipboard(e: *const Editor) Bytes {
        return e.clip;
    }
    pub fn modified(e: *const Editor) bool {
        return e.current.revision != e.saved;
    }
    /// A token scoped to this editor. Undo and redo restore earlier tokens.
    pub fn revision(e: *const Editor) u64 {
        return e.current.revision;
    }
    pub fn markSaved(e: *Editor) void {
        e.saved = e.current.revision;
    }
    /// Acknowledge an earlier snapshot after the host finishes writing it.
    /// Edits made during the write remain modified even on a new branch.
    pub fn markSavedAt(e: *Editor, token: u64) error{InvalidRevision}!void {
        if (token < e.first_revision or token >= e.next_revision) return error.InvalidRevision;
        e.saved = token;
    }
    pub fn newline(e: *const Editor) Bytes {
        return if (e.crlf) "\r\n" else "\n";
    }
    pub fn cursor(e: *const Editor) Position {
        const r = e.rowAt(e.current.cursor);
        return .{ .row = r, .column = e.column(r, e.current.cursor) };
    }
    fn lineEnd(e: *const Editor, row: usize) usize {
        if (row + 1 >= e.lineCount()) return e.data.items.len;
        const end = e.starts.items[row + 1] - 1;
        return if (end > 0 and e.data.items[end - 1] == '\r') end - 1 else end;
    }
    fn rowAt(e: *const Editor, offset: usize) usize {
        var lo: usize = 0;
        var hi = e.lineCount();
        while (lo + 1 < hi) {
            const mid = lo + (hi - lo) / 2;
            if (e.starts.items[mid] <= offset) lo = mid else hi = mid;
        }
        return lo;
    }
    fn scanStart(e: *const Editor, row: usize, end: usize, col: usize) Scan {
        const base = e.starts.items[row];
        var best = Scan{ .byte = base, .column = 0 };
        if (e.hints.tab == e.options.tab_width) {
            if (e.hints.find(row)) |i| {
                const h = e.hints.rows[i];
                if (h.skip <= end - base and h.column <= col)
                    best = .{ .byte = base + h.skip, .column = h.column };
            }
        }
        if (e.options.wrap != null and e.breaks.tab == e.options.tab_width) {
            if (e.breaks.prefix(base, end, col)) |p| {
                if (p.start > best.byte) return .{ .byte = p.start, .column = p.column };
            }
        }
        return best;
    }

    fn offsetAt(e: *const Editor, row: usize, col: usize) usize {
        return e.hitOffset(row, col, false);
    }
    fn hitOffset(e: *const Editor, row: usize, col: usize, past_right_edge: bool) usize {
        const end = e.lineEnd(row);
        const start = e.scanStart(row, end, col);
        var i = start.byte;
        var x = start.column;
        while (i < end and x < col) {
            const s = step(e.data.items[i..end], x, e.options.tab_width);
            if (x + s.width > col) {
                // A drag past the viewport must be able to cross even a
                // clipped tab or a glyph wider than the entire viewport.
                if (past_right_edge) i += s.len;
                break;
            }
            i += s.len;
            x += s.width;
        }
        // A single grapheme may span several terminal display glyphs.
        // Hit testing and vertical movement must land between clusters.
        return e.snap(i, past_right_edge);
    }
    fn column(e: *const Editor, row: usize, offset: usize) usize {
        const start = e.scanStart(row, offset, std.math.maxInt(usize));
        var i = start.byte;
        var x = start.column;
        while (i < offset) {
            const s = step(e.data.items[i..offset], x, e.options.tab_width);
            x += s.width;
            i += s.len;
        }
        return x;
    }
    // Combining marks can join the text on either side of a replacement.
    fn snap(e: *const Editor, offset: usize, right: bool) usize {
        return motion.snap(e.text(), offset, right);
    }
    fn seek(e: *Editor, offset: usize, extend: bool) void {
        e.cancelDrag();
        e.current.cursor = offset;
        if (!extend) e.current.anchor = offset;
        e.desired = null;
        e.viewport.follow = true;
    }
    pub fn moveTo(e: *Editor, pos: Position, extend: bool) void {
        e.seek(e.offsetAt(@min(e.lineCount() - 1, pos.row), pos.column), extend);
    }
    /// Select UTF-8 bytes in either direction. Invalid offsets leave the
    /// document, cursor and history untouched. See edit_motion.selection.
    pub fn selectBytes(e: *Editor, anchor: usize, caret: usize) error{InvalidOffset}!void {
        const sel = try motion.selection(e.text(), anchor, caret);
        e.current.anchor = sel.anchor;
        e.seek(sel.cursor, true);
    }
    pub fn selectAll(e: *Editor) void {
        e.current.anchor = 0;
        e.seek(e.data.items.len, true);
    }
    fn vertical(e: *Editor, count: usize, up: bool, extend: bool) void {
        if (e.wrapped()) |flow| {
            const here = flow.at(e.current.cursor);
            const col = e.desired orelse flow.column(here, e.current.cursor);
            const target = flow.rowAt(if (up) here.number -| count else here.number +| count);
            e.seek(flow.hit(target, col, false), extend);
            e.desired = col;
            return;
        }
        const row = e.rowAt(e.current.cursor);
        const col = e.desired orelse e.column(row, e.current.cursor);
        e.moveTo(.{ .row = if (up) row -| count else row +| count, .column = col }, extend);
        e.desired = col;
    }
    /// Find the next exact substring, with wrap-around. Selection is expanded
    /// to whole graphemes. A miss or empty query leaves the model intact.
    pub fn find(e: *Editor, query: Bytes) bool {
        if (query.len <= Pattern.capacity) return e.findWithOptions(query, .{}) catch false;
        if (!std.unicode.utf8ValidateSlice(query)) return false;
        const at = mem.indexOfPos(u8, e.text(), e.selection().end, query) orelse mem.indexOf(u8, e.text(), query) orelse return false;
        e.selectBytes(at, at + query.len) catch unreachable;
        return true;
    }
    /// Search toward the start with wrap-around. The caret moves to the
    /// start of the match, including matches expanded to whole graphemes.
    pub fn findPrevious(e: *Editor, query: Bytes) bool {
        if (query.len <= Pattern.capacity) return e.findWithOptions(query, .{ .backward = true }) catch false;
        if (!std.unicode.utf8ValidateSlice(query)) return false;
        const at = mem.lastIndexOf(u8, e.text()[0..e.selection().start], query) orelse mem.lastIndexOf(u8, e.text(), query) orelse return false;
        e.selectBytes(at + query.len, at) catch unreachable;
        return true;
    }
    /// Bounded, linear-time search in either direction. A miss or invalid
    /// query leaves selection, preferred column and drag state untouched.
    pub fn findWithOptions(e: *Editor, query: Bytes, options: SearchOptions) error{ InvalidUtf8, QueryTooLong }!bool {
        if (query.len == 0) return false;
        const pattern = try Pattern.initWithOptions(query, .{
            .backward = options.backward,
            .case_sensitive = !options.ignore_case,
        });
        const bytes = e.text();
        const sel = e.selection();
        var base = if (options.backward) @as(usize, 0) else sel.end;
        const region = if (options.backward) bytes[0..sel.start] else bytes[base..];
        // Search the full text on wrap so a caret in the middle of the
        // only occurrence cannot hide it.
        const hit = pattern.find(region) orelse wrapped: {
            if (!options.wrap or region.len == bytes.len) return false;
            base = 0;
            break :wrapped pattern.find(bytes) orelse return false;
        };
        const start = base + hit.start;
        const end = base + hit.end;
        const anchor, const caret = if (options.backward) .{ end, start } else .{ start, end };
        e.selectBytes(anchor, caret) catch unreachable;
        return true;
    }
    fn release(e: *Editor, change: Change) void {
        e.history_bytes -= change.payload.bytes().len;
        change.payload.deinit(e.allocator);
    }
    /// Replace only the affected line starts and adjust the untouched suffix.
    /// Deletion never shrinks allocated capacity, so undo/redo need no allocation.
    fn apply(e: *Editor, at: usize, remove: usize, bytes: Bytes) void {
        e.cancelDrag();
        const start = e.rowAt(at) + 1;
        const n = e.rowAt(at + remove) + 1 - start;
        const m = mem.count(u8, bytes, "\n");
        // Edits, undo and redo share this path. A multiline replacement
        // can change later lines even if the total line count stays equal.
        e.hints.invalidate(start - 1, at - e.starts.items[start - 1], n != 0 or m != 0);
        e.token_hint = null;
        if (e.options.wrap != null) e.breaks.invalidate(at);
        if (m > n) {
            _ = e.starts.addManyAtAssumeCapacity(start + n, m - n);
        } else if (n > m) {
            e.starts.replaceRangeAssumeCapacity(start + m, n - m, &.{});
        }
        if (m != 0) {
            var k = start;
            for (bytes, 0..) |byte, i| if (byte == '\n') {
                e.starts.items[k] = @intCast(at + i + 1);
                k += 1;
            };
        }
        if (remove != bytes.len) for (e.starts.items[start + m ..]) |*v| {
            v.* = @intCast(@as(usize, v.*) - remove + bytes.len);
        };
        e.data.replaceRangeAssumeCapacity(at, remove, bytes);
        e.desired = null;
        e.viewport.follow = true;
    }
    fn replace(e: *Editor, range: Range, bytes: Bytes) !void {
        const n = range.end - range.start;
        if (bytes.len > e.options.max_bytes - (e.data.items.len - n)) return error.DocumentTooLarge;
        try validate(e.text()[0..range.start], bytes);
        const old = e.data.items[range.start..range.end];
        if (mem.eql(u8, old, bytes)) {
            e.seek(range.end, false);
            return;
        }
        if (e.next_revision == std.math.maxInt(u64)) return error.RevisionExhausted;
        const payload = try Payload.capture(e.allocator, old, bytes);
        errdefer payload.deinit(e.allocator);
        const encoded = payload.bytes();
        const inserted = encoded[n..];
        const next_count = e.lineCount() - mem.count(u8, old, "\n") + mem.count(u8, inserted, "\n");
        try e.starts.ensureTotalCapacity(next_count);
        try e.changes.ensureTotalCapacity(@min(history_limit, e.applied + 1));
        if (e.options.wrap != null) try e.breaks.reserve(e.allocator, e.data.items.len - n + inserted.len);
        try e.data.ensureTotalCapacity(e.data.items.len - n + inserted.len);
        // Commit only after every fallible operation is complete.
        while (e.changes.items.len > e.applied) e.release(e.changes.pop().?);
        while (e.applied >= history_limit or e.history_bytes + encoded.len > 2 * e.options.max_bytes) {
            e.release(e.changes.orderedRemove(0));
            e.applied -= 1;
        }
        const before = e.current;
        e.apply(range.start, n, inserted);
        e.seek(e.snap(range.start + inserted.len, true), false);
        e.current.revision = e.next_revision;
        e.next_revision += 1;
        e.changes.appendAssumeCapacity(.{
            .start = @intCast(range.start),
            .before = before,
            .after = e.current,
            .removed = @intCast(n),
            .payload = payload,
        });
        e.applied += 1;
        e.history_bytes += encoded.len;
    }
    /// Insert valid UTF-8 at the cursor or replace the selection atomically.
    /// Tabs, LF and CRLF are allowed. Isolated CR and controls are rejected.
    pub fn insert(e: *Editor, bytes: Bytes) !void {
        if (bytes.len == 0) return;
        try e.replace(e.selection(), bytes);
    }
    pub fn eraseSelection(e: *Editor) !void {
        try e.replace(e.selection(), "");
    }
    pub fn undo(e: *Editor) bool {
        if (e.applied == 0) return false;
        e.applied -= 1;
        const change = &e.changes.items[e.applied];
        e.apply(change.start, change.new().len, change.old());
        e.current = change.before;
        return true;
    }
    pub fn redo(e: *Editor) bool {
        if (e.applied == e.changes.items.len) return false;
        const change = &e.changes.items[e.applied];
        e.apply(change.start, change.removed, change.new());
        e.current = change.after;
        e.applied += 1;
        return true;
    }
    pub fn copy(e: *Editor) !bool {
        const selected_bytes = e.selected();
        if (selected_bytes.len == 0) return false;
        const clip = try e.allocator.dupe(u8, selected_bytes);
        e.allocator.free(e.clip);
        e.clip = clip;
        return true;
    }
    /// Keep the previous clipboard and document intact if allocation fails.
    pub fn cut(e: *Editor) !bool {
        const bytes = e.selected();
        if (bytes.len == 0) return false;
        const clip = try e.allocator.dupe(u8, bytes);
        errdefer e.allocator.free(clip);
        try e.eraseSelection();
        e.allocator.free(e.clip);
        e.clip = clip;
        return true;
    }
    pub fn paste(e: *Editor) !bool {
        if (e.clip.len == 0) return false;
        try e.insert(e.clip);
        return true;
    }
    /// Ctrl+C copies internally. A host must forward Ctrl+C to use this binding.
    /// Shift extends movement, including Ctrl+Left/Right and Ctrl+Home/End.
    pub fn key(e: *Editor, k: input.Key) !Result {
        e.cancelDrag();
        const extend = k.mods.shift;
        const by_word = k.mods.ctrl or k.mods.alt;
        const i = e.current.cursor;
        if (k.isCtrl('a')) {
            e.selectAll();
            return .moved;
        }
        if (k.isCtrl('c')) return if (try e.copy()) .copied else .no_selection;
        if (k.isCtrl('x')) return if (try e.cut()) .cut else .no_selection;
        if (k.isCtrl('v')) return if (try e.paste()) .edited else .empty_clipboard;
        if (k.isCtrl('z')) return if (e.undo()) .edited else .no_undo;
        const shift_z = k.code == .char and k.mods.ctrl and k.mods.shift and !k.mods.alt and (k.cp == 'z' or k.cp == 'Z');
        if (k.isCtrl('y') or shift_z) return if (e.redo()) .edited else .no_redo;
        switch (k.code) {
            .left, .right => {
                const left = k.code == .left;
                const r = e.selection();
                const target = if (!by_word and !extend and r.start != r.end)
                    (if (left) r.start else r.end)
                else
                    motion.boundary(e.text(), i, left, by_word);
                e.seek(target, extend);
            },
            .home => e.seek(if (k.mods.ctrl) 0 else e.starts.items[e.rowAt(i)], extend),
            .end => e.seek(if (k.mods.ctrl) e.data.items.len else e.lineEnd(e.rowAt(i)), extend),
            .up, .down => e.vertical(1, k.code == .up, extend),
            .page_up, .page_down => e.vertical(@max(1, e.viewport.h -| 1), k.code == .page_up, extend),
            .escape => e.seek(i, false),
            .delete, .backspace => {
                var r = e.selection();
                if (r.start == r.end) {
                    const left = k.code == .backspace;
                    const target = motion.boundary(e.text(), i, left, by_word);
                    if (left) r.start = target else r.end = target;
                }
                if (r.start == r.end) return .ignored;
                try e.replace(r, "");
                return .edited;
            },
            .enter, .tab, .char => {
                if (k.mods.ctrl or k.mods.alt) return .ignored;
                var buf: [4]u8 = undefined;
                const s: Bytes = if (k.code == .enter) e.newline() else if (k.code == .tab) "\t" else blk: {
                    if (k.cp > 0x10ffff or k.cp < 32) return .ignored;
                    const n = std.unicode.utf8Encode(k.cp, &buf) catch return error.InvalidUtf8;
                    break :blk buf[0..n];
                };
                try e.insert(s);
                return .edited;
            },
            else => return .ignored,
        }
        return .moved;
    }
    /// Scroll independently of the insertion point. Cursor input resumes tracking.
    pub fn scroll(e: *Editor, lines: isize) void {
        e.cancelDrag();
        const v = &e.viewport;
        v.follow = false;
        if (e.wrapped()) |flow| {
            const top = if (lines < 0) v.top -| @abs(lines) else v.top +| @abs(lines);
            v.top = @min(top, flow.height(top +| v.h) -| v.h);
            v.top_byte = flow.rowAt(v.top).start;
        } else v.top = if (lines < 0) v.top -| @abs(lines) else @min(e.lineCount() -| @max(v.h, 1), v.top +| @abs(lines));
    }
    /// End pointer capture on blur, even if focus returns before another draw.
    pub fn cancelDrag(e: *Editor) void {
        e.viewport.drag_at = null;
    }

    /// Pass absolute terminal coordinates. The hit target is the last drawn view.
    pub fn mouse(e: *Editor, m: input.Mouse) bool {
        const v = &e.viewport;
        if (v.h == 0 or v.w <= v.gutter) return false;
        const inside = m.x >= v.x and m.x < v.x + v.w and m.y >= v.y and m.y < v.y + v.h;
        if (m.kind == .press) {
            if (m.button == .left) e.cancelDrag();
            if (!inside) return false;
            switch (m.button) {
                .wheel_up, .wheel_down => {
                    e.scroll(if (m.button == .wheel_up) -3 else 3);
                    return true;
                },
                // A wheel and press can arrive in one input batch. Hit
                // the content still on screen, not the pending scroll.
                .left => v.top = v.painted_top,
                else => return false,
            }
        } else {
            const prev = v.drag_at orelse return false;
            if (m.kind == .move and m.button == .none) {
                e.cancelDrag();
                return false;
            }
            if (m.button != .left and !(m.kind == .release and m.button == .none)) return false;
            if (m.kind == .release) e.cancelDrag();
            // Following the caret can move text under a stationary pointer
            // between press and release. Only new cells extend a selection.
            // Repeated moves outside still allow continuous edge scrolling.
            if (prev.x == m.x and prev.y == m.y and (inside or m.kind == .release)) return true;
        }
        if (m.y < v.y) e.scroll(-1);
        if (m.y >= v.y + v.h) e.scroll(1);
        const offset = if (m.y < v.y) 0 else @min(m.y - v.y, v.h - 1);
        const target_col = if (m.x < v.x + v.gutter) v.left -| 1 else v.left +| @min(m.x - v.x - v.gutter, v.w - v.gutter);
        const past = m.x >= v.x + v.w;
        // While vertically autoscrolling, hitting the far side of a
        // soft break would move the caret onto the next visual row.
        const byte = if (e.wrapped()) |flow|
            flow.hit(flow.rowAt(v.top + offset), target_col, past and m.y >= v.y and m.y < v.y + v.h)
        else
            e.hitOffset(@min(e.lineCount() - 1, v.top + offset), target_col, past);
        e.seek(byte, m.kind != .press or m.mods.shift);
        if (m.kind != .release) v.drag_at = .{ .x = m.x, .y = m.y };
        return true;
    }

    fn syncViewport(e: *Editor, c: core.Canvas, gutter: usize) void {
        const v = &e.viewport;
        const resized = v.h != c.h or v.w != c.w or v.gutter != gutter;
        if (resized or v.x != c.ox or v.y != c.oy) e.cancelDrag();
        v.x = c.ox;
        v.y = c.oy;
        v.w = c.w;
        v.h = c.h;
        v.gutter = gutter;
        if (c.w <= gutter or c.h == 0) return;
        if (e.wrapped()) |flow| {
            v.left = 0;
            if (resized) {
                e.desired = null;
                v.top = flow.at(v.top_byte).number;
            }
            if (v.follow) {
                const row = flow.at(e.current.cursor).number;
                if (row < v.top) v.top = row;
                if (row >= v.top + v.h) v.top = row - v.h + 1;
            }
            if (v.top != 0) v.top = @min(v.top, flow.height(v.top + v.h) -| v.h);
            v.top_byte = flow.rowAt(v.top).start;
            return;
        }
        v.top = @min(v.top, e.lineCount() -| v.h);
        if (!v.follow) {
            // Horizontal scrolling follows the insertion point. Once that row
            // leaves the screen, show the starts of the lines being browsed.
            // Keep drag coordinates relative to the last painted viewport.
            const row = e.rowAt(e.current.cursor);
            if (row < v.top or row >= v.top + v.h) {
                if (v.drag_at == null) v.left = 0;
                return;
            }
        }
        const p = e.cursor();
        if (p.row < v.top) v.top = p.row;
        if (p.row >= v.top + v.h) v.top = p.row - v.h + 1;
        const width = v.w - gutter;
        const at = e.current.cursor;
        const n = if (at >= e.lineEnd(p.row) or e.data.items[at] == '\t') @as(usize, 1) else step(e.data.items[at..], p.column, e.options.tab_width).width;
        const need = @min(width, n);
        if (resized) v.left = 0;
        if (p.column < v.left) v.left = if (p.column < width) 0 else p.column;
        const min_left = (p.column + need) -| width;
        if (v.left < min_left) v.left = min_left;
        if (!v.follow or v.drag_at != null or v.left == min_left) return;

        // Reclaim space after the end of a shortened line. Inspect at
        // most the visible suffix, including tabs at their logical stops.
        const end = e.lineEnd(p.row);
        var i = at;
        var right = p.column;
        while (i < end and right < v.left + width) {
            const s = step(e.data.items[i..end], right, e.options.tab_width);
            i += s.len;
            right += s.width;
        }
        v.left = @min(v.left, @max(min_left, right -| width));
        // A forward match can start just outside the viewport even
        // when the caret already fits. Avoid scanning a long selection.
        const anchor = e.current.anchor;
        if (anchor < at and v.left > min_left) {
            const start = if (anchor < e.starts.items[p.row] or at - anchor > width * uni.max_glyph_bytes)
                0
            else
                e.column(p.row, anchor);
            v.left = std.math.clamp(start, min_left, v.left);
        }
    }
    fn renderRow(e: *Editor, c: core.Canvas, y: usize, row: usize, cursor_row: usize, view: View, segment: ?soft.Row, tokens: *PaintTokens) void {
        const active = row == cursor_row;
        const theme = view.theme;
        const syntax = theme.syntax;
        const bg = if (active) theme.active else syntax.bg;
        const gutter = e.viewport.gutter;
        if (active) c.fill(.{ .y = y, .w = c.w, .h = 1 }, ' ', .{ .bg = bg });
        if (gutter != 0) {
            var buf: [16]u8 = undefined;
            const number = std.fmt.bufPrint(&buf, "{d}", .{row + 1}) catch unreachable;
            const style: core.Style = .{ .fg = if (active) syntax.accent else theme.gutter, .bg = bg, .attrs = .{ .bold = active } };
            if (segment == null or segment.?.start == e.starts.items[row])
                _ = c.text(gutter - number.len - 3, y, number, style);
            c.put(gutter - 2, y, if (active) '┃' else '│', style);
        }
        const left = e.viewport.left;
        const end = left + c.w - gutter;
        const data = e.line(row);
        const base = e.starts.items[row];
        const r = e.selection();
        const origin = if (segment) |s| Scan{ .byte = s.start, .column = 0 } else e.scanStart(row, base + data.len, left);
        const limit = if (segment) |s| s.end - base else data.len;
        // Underline marks the selected range. Reverse marks only the caret,
        // which is just past the last selected glyph for forward selections.
        const highlight = core.Style{ .fg = syntax.fg, .bg = theme.selection, .attrs = .{ .underline = true } };
        const caret = core.Style{
            .fg = syntax.accent,
            .bg = bg,
            .attrs = .{ .reverse = true, .underline = e.current.cursor >= r.start and e.current.cursor < r.end },
        };
        var col = origin.column;
        var offset = origin.byte - base;
        // Keep some text before the viewport for backspace and small pans.
        const anchor = left -| (2 * uni.max_glyph_bytes);
        if (segment != null and segment.?.ellipsis) {
            const at = base + offset;
            const has_caret = view.focused and at == e.current.cursor;
            const style = if (has_caret) caret else if (at >= r.start and at < r.end) highlight else core.Style{ .fg = syntax.fg, .bg = bg };
            c.put(gutter, y, '…', style);
            if (has_caret) c.setEditorCursor(gutter, y);
            offset = limit;
            col = 1;
        }
        while (offset < limit and col < end) {
            const s = step(data[offset..], col, e.options.tab_width);
            const next = col + s.width;
            if (col != 0 and col <= anchor and next > anchor)
                e.hints.remember(row, offset, col, e.options.tab_width, &e.viewport, cursor_row);
            if (next > left) {
                var style = tokens.style(e, view, row, offset);
                style.bg = bg;
                const at = base + offset;
                const has_caret = view.focused and at == e.current.cursor;
                if (at >= r.start and at < r.end) style = highlight;
                const x = gutter + (col -| left);
                if (data[offset] == '\t') {
                    c.fill(.{ .x = x, .y = y, .w = @min(end, next) - @max(col, left), .h = 1 }, ' ', style);
                    if (has_caret) c.put(x, y, ' ', caret);
                } else if (col >= left and next <= end) {
                    if (has_caret) style = caret;
                    _ = c.text(x, y, data[offset..][0..s.len], style);
                } else if (has_caret) c.put(x, y, ' ', caret);
                if (has_caret) c.setEditorCursor(x, y);
            }
            col = next;
            offset += s.len;
        }
        // A shorter row can be entirely offscreen to the left.
        if (col != 0 and col <= anchor and offset == data.len)
            e.hints.remember(row, offset, col, e.options.tab_width, &e.viewport, cursor_row);
        if (col >= left and col < end and (segment == null or !segment.?.soft())) {
            const at = base + offset;
            const x = gutter + col - left;
            if (view.focused and at == e.current.cursor) {
                c.put(x, y, ' ', caret);
                c.setEditorCursor(x, y);
            } else if (at >= r.start and at < r.end) c.put(x, y, ' ', highlight);
        }
    }
    /// Draw only rows in the viewport. Clipping never splits a wide glyph.
    pub fn draw(e: *Editor, c: core.Canvas, view: View) void {
        const digits = std.fmt.count("{d}", .{e.lineCount()});
        const gutter = if (view.numbers and c.w >= digits + 9) @as(usize, @intCast(digits)) + 4 else 0;
        if (!view.focused or c.h == 0 or c.w <= gutter) e.cancelDrag();
        e.syncViewport(c, gutter);
        e.viewport.painted_top = e.viewport.top;
        c.clear(view.theme.syntax.normal());
        if (c.w == 0 or c.h == 0) return;
        const current_row = e.rowAt(e.current.cursor);
        var tokens = PaintTokens{};
        if (e.wrapped()) |flow| {
            var part = flow.rowAt(e.viewport.top);
            for (0..c.h) |y| {
                const row = e.rowAt(part.start);
                e.renderRow(c, y, row, current_row, view, part, &tokens);
                if (y + 1 == c.h) break;
                part = flow.next(part) orelse break;
            }
            return;
        }
        for (0..@min(c.h, e.lineCount() - e.viewport.top)) |y| {
            const row = e.viewport.top + y;
            e.renderRow(c, y, row, current_row, view, null, &tokens);
        }
    }
};

const testing = std.testing;
test {
    _ = @import("editor_wrap_test.zig");
}
const expect = testing.expect;
const eq = testing.expectEqualStrings;
fn ctrl(cp: u21) input.Key {
    return .{ .code = .char, .cp = cp, .mods = .{ .ctrl = true } };
}
test "editor cursor is anchored after painting a tab, wide glyph or end of line" {
    var e = try Editor.init(testing.allocator, "\t海", .{});
    defer e.deinit();
    var grid = try core.Grid.init(testing.allocator, 9, 2);
    defer grid.deinit();
    const c = grid.canvas();
    for ([_]usize{ 0, 4, 6 }) |x| {
        e.moveTo(.{ .row = 0, .column = x }, false);
        e.draw(c, .{ .focused = true, .numbers = false });
        try expect(grid.text_cursor.?.x == x);
        c.put(if (x == 4) x + 1 else x, 0, 'x', .{});
        try expect(grid.text_cursor == null);
    }
}

test "editor indexes CRLF and navigates tabs, wide glyphs and combining marks" {
    var e = try Editor.init(testing.allocator, "a\t海e\u{301}\r\nb\n\ta愛\n", .{});
    defer e.deinit();
    try expect(e.lineCount() == 4 and !e.modified());
    try eq("a\t海e\u{301}", e.line(0));
    try eq("\r\n", e.newline());
    try eq("", e.line(3));
    _ = try e.key(.{ .code = .end });
    try expect(e.cursor().column == 7);
    _ = try e.key(.{ .code = .down });
    try expect(e.cursor().column == 1);
    _ = try e.key(.{ .code = .down });
    try expect(e.cursor().column == 7);
    e.moveTo(.{ .row = 0, .column = 5 }, false);
    try expect(e.cursor().column == 4);
    _ = try e.key(.{ .code = .right, .mods = .{ .shift = true } });
    try eq("海", e.selected());
    _ = try e.key(.{ .code = .end });
    _ = try e.key(.{ .code = .backspace });
    try eq("a\t海", e.line(0));
    _ = try e.key(.{ .code = .delete });
    try eq("a\t海b", e.line(0));
    _ = try e.key(.{ .code = .enter });
    try eq("a\t海\r\nb\n\ta愛\n", e.text());
    _ = try e.key(.{ .code = .backspace });
    try expect(e.lineCount() == 3);
    try eq("a\t海b", e.line(0));
}
test "editor clipboard, find, replacement and save point through history branches" {
    var e = try Editor.init(testing.allocator, "alpha\ncat\nbeta\ncat", .{});
    defer e.deinit();
    try expect(e.find("cat") and e.cursor().row == 1);
    try expect(e.find("cat") and e.cursor().row == 3);
    try expect(e.find("cat") and e.cursor().row == 1);
    try expect(!e.find("dog"));
    try expect(try e.key(ctrl('x')) == .cut);
    try eq("alpha\n\nbeta\ncat", e.text());
    try expect(try e.key(ctrl('v')) == .edited);
    try eq("alpha\ncat\nbeta\ncat", e.text());
    e.markSaved();
    try expect(!e.modified());
    try expect(e.find("alpha\ncat"));
    try e.insert("海");
    try eq("海\nbeta\ncat", e.text());
    try expect(e.undo() and !e.modified());
    try eq("alpha\ncat", e.selected());
    _ = try e.key(ctrl('c'));
    try eq("alpha\ncat", e.clipboard());
    try expect(e.redo() and e.modified());
    try expect(e.undo() and e.undo());
    try e.insert("cat2");
    try expect(!e.redo() and e.modified());
}
test "editor rejects unsupported input and limits history without dropping redo on failed edits" {
    try testing.expectError(error.InvalidUtf8, Editor.init(testing.allocator, "\xff", .{}));
    try testing.expectError(error.UnsupportedControl, Editor.init(testing.allocator, "a\rb", .{}));
    var e = try Editor.init(testing.allocator, "abcd", .{ .max_bytes = 4 });
    defer e.deinit();
    e.selectAll();
    try e.insert("ok");
    try expect(e.undo());
    try testing.expectError(error.DocumentTooLarge, e.insert("abcde"));
    try testing.expectError(error.UnsupportedControl, e.insert("\x1b"));
    try expect(e.redo());
    for (0..400) |i| {
        e.selectAll();
        try e.insert(if (i % 2 == 0) "abcd" else "ABCD");
        try expect(e.history_bytes <= 8);
    }
    try expect(e.undo() and !e.undo());
    try eq("abcd", e.text());
}
test "forward selections and the following caret remain distinct without color" {
    var g = try core.Grid.init(testing.allocator, 8, 2);
    defer g.deinit();
    var e = try Editor.init(testing.allocator, "a海\t\nb", .{});
    defer e.deinit();
    const c = g.canvas();
    for ([_]usize{ 1, 3, 4, 8 }) |next| {
        _ = try e.key(.{ .code = .right, .mods = .{ .shift = true } });
        e.draw(c, .{ .numbers = false });
        const caret = c.get(next % 8, next / 8).style.attrs;
        try expect(caret.reverse and !caret.underline);
        for ([_]usize{ 0, 1, 3, 4 }) |x| {
            if (x >= next) break;
            const selected = c.get(x, 0).style.attrs;
            try expect(selected.underline and !selected.reverse);
        }
    }
}
test "editor viewport handles nested views, wheel, mouse drag, resize and wide glyph clipping" {
    var g = try core.Grid.init(testing.allocator, 20, 7);
    defer g.deinit();
    var e = try Editor.init(testing.allocator, "abc海\nx\ny\nz\n", .{});
    defer e.deinit();
    const c = g.canvas().view(.{ .x = 2, .y = 1, .w = 14, .h = 3 });
    e.draw(c, .{ .language = .zig });
    try expect(c.get(5, 0).cp == 'a' and c.get(5, 0).style.attrs.reverse);
    try expect(e.mouse(.{ .button = .left, .kind = .press, .x = 7, .y = 1 }));
    try expect(e.mouse(.{ .button = .left, .kind = .move, .x = 12, .y = 1 }));
    try eq("abc海", e.selected());
    try expect(e.mouse(.{ .button = .left, .kind = .release, .x = 8, .y = 2 }));
    try eq("abc海\nx", e.selected());
    try expect(e.mouse(.{ .button = .wheel_down, .kind = .press, .x = 5, .y = 1 }));
    e.draw(c, .{});
    try expect(c.get(5, 0).cp == 'y');
    e.moveTo(.{ .row = 0, .column = 3 }, false);
    const narrow = c.view(.{ .w = 2, .h = 1 });
    e.draw(narrow, .{});
    try expect(narrow.get(0, 0).cp == '海');
    e.draw(c.view(.{ .w = 1, .h = 1 }), .{});
    e.draw(c.view(.{}), .{});
}
test "editor document mutation remains atomic if any allocation fails" {
    const trial = struct {
        fn run(a: mem.Allocator) !void {
            var e = try Editor.init(a, "abc\ndef", .{});
            defer e.deinit();
            e.selectAll();
            e.insert("東京\n大阪\n神戸\n京都") catch |err| {
                try eq("abc\ndef", e.selected());
                try expect(!e.modified() and !e.undo() and e.lineCount() == 2);
                return err;
            };
            try expect(e.undo());
            try eq("abc\ndef", e.text());
            try expect(e.redo());
            try eq("神戸", e.line(2));
        }
    };
    try testing.checkAllAllocationFailures(testing.allocator, trial.run, .{});
}
test "editor deterministic mixed actions keep indexed rows and selection on glyph boundaries" {
    var e = try Editor.init(testing.allocator, "abc", .{ .max_bytes = 2048 });
    defer e.deinit();
    var prng = std.Random.DefaultPrng.init(7178221);
    const r = prng.random();
    const sample = [_]Bytes{ "\n", "\r\n", "🧑‍💻", "🏁", "a", "e\u{301}", "あ", "\t", "\u{301}", "1234", "क्षि", "গি", "ᄀ", "ᅡ", "🧑🏼‍🦯‍➡️" };
    const moves = [_]input.Code{ .up, .down, .left, .right, .backspace, .delete, .home, .end };
    for (0..2000) |_| {
        switch (r.uintLessThan(u8, 12)) {
            0 => _ = e.undo(),
            1 => _ = e.redo(),
            2 => _ = e.find(sample[r.uintLessThan(usize, sample.len)]),
            3...5 => e.insert(sample[r.uintLessThan(usize, sample.len)]) catch |err| if (err != error.DocumentTooLarge) return err,
            else => _ = try e.key(.{ .code = moves[r.uintLessThan(usize, moves.len)], .mods = .{ .shift = r.boolean(), .ctrl = r.boolean() } }),
        }
        try expect(e.lineCount() == mem.count(u8, e.text(), "\n") + 1);
        var row: usize = 0;
        for (e.text(), 0..) |b, i| if (b == '\n') {
            row += 1;
            try expect(e.starts.items[row] == i + 1);
        };
        const pos = e.cursor();
        try expect(e.offsetAt(pos.row, pos.column) == e.current.cursor);
        try expect(e.snap(e.current.anchor, true) == e.current.anchor);
        try expect(std.unicode.utf8ValidateSlice(e.text()));
    }
}
test "editor clips history count and safely replaces from its own borrowed slices" {
    var e = try Editor.init(testing.allocator, "abc\n", .{});
    defer e.deinit();
    for (0..300) |_| try e.insert("x");
    var count: usize = 0;
    while (e.undo()) count += 1;
    try expect(count == Editor.history_limit);
    const before = e.text().len;
    try e.insert(e.text());
    try expect(e.text().len == 2 * before and !e.redo());
    try expect(e.undo() and e.text().len == before);
}
test "editor cut failure preserves the clipboard and the text" {
    const trial = struct {
        fn run(a: std.mem.Allocator) !void {
            var e = try Editor.init(a, "ab\ncd", .{});
            defer e.deinit();
            try expect(e.find("ab") and try e.copy());
            try expect(e.find("cd"));
            _ = e.cut() catch |err| {
                try eq("ab", e.clipboard());
                try eq("ab\ncd", e.text());
                try eq("cd", e.selected());
                return err;
            };
            try eq("cd", e.clipboard());
            try eq("ab\n", e.text());
        }
    };
    try testing.checkAllAllocationFailures(testing.allocator, trial.run, .{});
}

test "mixed Japanese editing and search preserve complex glyphs through undo" {
    const first = "葛\u{e0100}ｶﾞ";
    const last = "か\u{3099}🧑🏾‍🤝‍🧑🏻";
    const sample = first ++ "\r\n" ++ last;
    var e = try Editor.init(testing.allocator, sample, .{});
    defer e.deinit();
    e.moveTo(.{ .row = 0, .column = 3 }, false);
    try expect(e.cursor().column == 2);
    _ = try e.key(.{ .code = .delete });
    try eq("葛\u{e0100}\r\n" ++ last, e.text());
    try expect(e.undo() and e.find("ﾞ"));
    try eq("ｶﾞ", e.selected());
    try expect(e.find("\u{3099}"));
    try eq("か\u{3099}", e.selected());
    _ = try e.key(.{ .code = .end });
    try expect(e.cursor().column == 4);
    _ = try e.key(.{ .code = .backspace });
    try eq(first ++ "\r\nか\u{3099}", e.text());
    try expect(e.undo());
    _ = try e.key(.{ .code = .left, .mods = .{ .shift = true } });
    try eq("🧑🏾‍🤝‍🧑🏻", e.selected());
    try eq(sample, e.text());
}

test "inserting a joiner snaps past the joined glyph and undo restores the gap" {
    var e = try Editor.init(testing.allocator, "済👩🏽💻末", .{});
    defer e.deinit();
    e.moveTo(.{ .row = 0, .column = 4 }, false);
    try e.insert("\u{200d}");
    try expect(e.current.cursor == "済👩🏽‍💻".len and e.cursor().column == 4);
    try expect(e.undo() and e.current.cursor == "済👩🏽".len);
    try expect(e.redo());
    _ = try e.key(.{ .code = .backspace });
    try eq("済末", e.text());
}

test "long line hint matches full scans across edits, undo, mouse placement and resize" {
    const text_sample = "A\t猫🇺🇸e\u{301}👩‍💻Z" ** 128;
    var e = try Editor.init(testing.allocator, "head\n" ++ text_sample ++ "\r\n" ++ text_sample, .{});
    defer e.deinit();
    var full = try core.Grid.init(testing.allocator, 91, 4);
    defer full.deinit();
    var fast = try core.Grid.init(testing.allocator, 91, 4);
    defer fast.deinit();

    e.moveTo(.{ .row = 1, .column = 1139 }, false);
    e.draw(fast.canvas(), .{});
    @memcpy(full.cells, fast.cells);
    try expect(e.hints.rows[1].column > 900);
    try e.insert("界");
    try expect(e.hints.rows[1].column > 900);

    var prng = std.Random.DefaultPrng.init(709115);
    const rng = prng.random();
    const samples = [_]Bytes{ "あ", "\t", "x", "\u{301}", "🇫🇮", "\r\n", "👩‍💻" };
    for (0..500) |i| {
        switch (rng.uintLessThan(u8, 16)) {
            0 => _ = e.undo(),
            1 => _ = e.redo(),
            2 => _ = try e.key(.{ .code = .backspace }),
            3 => _ = try e.key(.{ .code = .end }),
            4 => _ = try e.key(.{ .code = .left, .mods = .{ .shift = true } }),
            5 => e.moveTo(.{ .row = rng.uintLessThan(usize, e.lineCount()), .column = rng.uintLessThan(usize, 2400) }, false),
            6 => _ = e.mouse(.{ .kind = .press, .button = .left, .x = 6, .y = 1 }),
            7 => e.scroll(if (i % 2 == 0) 1 else -1),
            else => try e.insert(samples[rng.uintLessThan(usize, samples.len)]),
        }
        var reference = e;
        reference.hints = .{};
        try testing.expectEqual(reference.cursor(), e.cursor());
        const row = e.cursor().row;
        const x = rng.uintLessThan(usize, 2200);
        try testing.expectEqual(reference.offsetAt(row, x), e.offsetAt(row, x));

        const r = core.Rect{ .w = 1 + rng.uintLessThan(usize, fast.w), .h = 4 };
        const view = View{ .numbers = i % 2 == 0, .language = if (i % 3 == 0) .zig else .plain };
        reference.draw(full.canvas().view(r), view);
        e.draw(fast.canvas().view(r), view);
        try testing.expectEqualSlices(core.Cell, full.cells, fast.cells);
        if (i == 0) {
            e.moveTo(.{ .row = 0, .column = 1 }, false);
            try e.insert("shift\n");
            try expect(e.hints.rows[1].column == 0);
        }
    }
}

test "word movement, selection and deletion respect Unicode spaces in both directions" {
    const first = "東京";
    const last = "大阪";
    for ([_]u21{ 0x20, 0xa0, 0x1680, 0x2000, 0x2001, 0x2002, 0x2003, 0x2004, 0x2005, 0x2006, 0x2007, 0x2008, 0x2009, 0x200a, 0x202f, 0x205f, 0x3000 }) |space| {
        var buf: [32]u8 = undefined;
        const text_sample = try std.fmt.bufPrint(&buf, first ++ "{u}" ++ last, .{space});
        const prefix = text_sample[0 .. text_sample.len - last.len];
        var e = try Editor.init(testing.allocator, text_sample, .{});
        defer e.deinit();

        _ = try e.key(.{ .code = .right, .mods = .{ .ctrl = true, .shift = true } });
        try eq(prefix, e.selected());
        _ = try e.key(.{ .code = .left, .mods = .{ .alt = true } });
        try expect(e.selection().end == 0);
        _ = try e.key(.{ .code = .delete, .mods = .{ .ctrl = true } });
        try eq(last, e.text());
        try expect(e.undo());
        try eq(text_sample, e.text());

        _ = try e.key(.{ .code = .end });
        _ = try e.key(.{ .code = .left, .mods = .{ .ctrl = true, .shift = true } });
        try eq(last, e.selected());
        _ = try e.key(.{ .code = .right, .mods = .{ .alt = true } });
        try expect(e.selection().start == text_sample.len);
        _ = try e.key(.{ .code = .backspace, .mods = .{ .ctrl = true } });
        try eq(prefix, e.text());
        try expect(e.undo());
        try eq(text_sample, e.text());
        try expect(e.selection().start == text_sample.len);
    }
}

test "word moves keep mixed separators, CRLF and combining sequences intact" {
    const first = "file_42";
    const gap = ".\t\r\n\u{a0}\u{3000}\u{301}";
    const last = "e\u{301}한👩🏻‍❤️‍💋‍👨🏾";
    var e = try Editor.init(testing.allocator, first ++ gap ++ last, .{});
    defer e.deinit();
    _ = try e.key(.{ .code = .right, .mods = .{ .ctrl = true } });
    try expect(e.selection().start == first.len + gap.len);
    _ = try e.key(.{ .code = .backspace, .mods = .{ .alt = true } });
    try eq(last, e.text());
    try expect(e.undo());
    _ = try e.key(.{ .code = .end });
    _ = try e.key(.{ .code = .left, .mods = .{ .alt = true, .shift = true } });
    try eq(last, e.selected());
    _ = try e.key(.{ .code = .delete });
    try eq(first ++ gap, e.text());
    try expect(e.undo());
    try eq(last, e.selected());
}

test "word moves across long regional indicator and space runs" {
    const flags = "🇨🇦" ** 4096;
    const spaces = "\u{202f}" ** 4096;
    var e = try Editor.init(testing.allocator, flags ++ spaces ++ flags, .{});
    defer e.deinit();
    _ = try e.key(.{ .code = .right, .mods = .{ .ctrl = true } });
    try expect(e.selection().start == flags.len + spaces.len);
    _ = try e.key(.{ .code = .left, .mods = .{ .ctrl = true } });
    try expect(e.selection().start == 0);
}

test "explicit Ctrl Shift Z redoes a change without consuming Alt shortcuts" {
    var e = try Editor.init(testing.allocator, "", .{});
    defer e.deinit();
    try e.insert("海");
    for ([_]u21{ 'z', 'Z' }) |cp| {
        try expect(e.undo());
        try expect(try e.key(.{ .code = .char, .cp = cp, .mods = .{ .ctrl = true, .alt = true, .shift = true } }) == .ignored);
        try eq("", e.text());
        try expect(try e.key(.{ .code = .char, .cp = cp, .mods = .{ .ctrl = true, .shift = true } }) == .edited);
        try eq("海", e.text());
    }
}

test "short replacements need no payload allocation and failed spill preserves redo" {
    var fail = testing.FailingAllocator.init(testing.allocator, .{});
    var e = try Editor.init(fail.allocator(), "東京", .{});
    defer e.deinit();
    try e.changes.ensureTotalCapacity(1);
    try e.data.ensureTotalCapacity(32);
    fail.fail_index = fail.alloc_index;
    e.selectAll();
    try e.insert("abcdefghi"); // 6 removed + 9 inserted fits inline.
    try expect(e.history_bytes == 15 and e.undo());
    try eq("東京", e.selected());
    try testing.expectError(error.OutOfMemory, e.insert("abcdefghij"));
    try eq("東京", e.selected());
    try expect(e.history_bytes == 15 and e.redo());
    try eq("abcdefghi", e.text());
}

test "inline and owned undo bytes survive list growth, eviction and branching" {
    var e = try Editor.init(testing.allocator, "", .{});
    defer e.deinit();
    const pair = "海" ++ "0123456789abcdef";
    for (0..Editor.history_limit / 2 + 1) |_| {
        try e.insert("海");
        try e.insert("0123456789abcdef");
    }
    const all = pair ** (Editor.history_limit / 2 + 1);
    try eq(all, e.text());
    try expect(e.history_bytes == all.len - pair.len);
    for (0..Editor.history_limit) |_| try expect(e.undo());
    try expect(!e.undo());
    try eq(pair, e.text());
    for (0..Editor.history_limit) |_| try expect(e.redo());
    try eq(all, e.text());
    try expect(e.undo() and e.undo());
    try e.insert("!");
    try expect(!e.redo());
    try eq(pair ** (Editor.history_limit / 2) ++ "!", e.text());
}

test "multiple long lines retain independent scan starts across edits and collisions" {
    const compare = struct {
        fn paint(e: *Editor, cached: *core.Grid, full: *core.Grid) !void {
            var reference = e.*;
            reference.hints = .{};
            const view = View{ .numbers = false };
            reference.draw(full.canvas(), view);
            e.draw(cached.canvas(), view);
            try testing.expectEqual(reference.cursor(), e.cursor());
            try testing.expectEqual(full.text_cursor, cached.text_cursor);
            try testing.expectEqualSlices(core.Cell, full.cells, cached.cells);
            for (e.viewport.top..@min(e.lineCount(), e.viewport.top + cached.h)) |row| {
                const x = e.viewport.left + 3;
                try testing.expectEqual(reference.offsetAt(row, x), e.offsetAt(row, x));
                try testing.expectEqual(reference.column(row, e.lineEnd(row)), e.column(row, e.lineEnd(row)));
            }
        }
    }.paint;
    const long = "x海\te\u{301}🇵🇹" ** 96;
    const other = "🧑🏾‍💻\t-" ** 96;
    const data = "short\r\n" ++ (long ++ "\n" ++ other ++ "\r\n") ** (LineHints.count / 2) ++ long;
    var e = try Editor.init(testing.allocator, data, .{});
    defer e.deinit();
    var a = try core.Grid.init(testing.allocator, 29, 8);
    defer a.deinit();
    var b = try core.Grid.init(testing.allocator, 29, 8);
    defer b.deinit();

    e.moveTo(.{ .row = 3, .column = 485 }, false);
    try compare(&e, &a, &b);
    const left = e.viewport.left;
    for (0..8) |row| {
        const start = e.scanStart(row, e.lineEnd(row), left);
        try expect(start.column > 300 or (row == 0 and start.byte == "short".len));
    }
    // A single-line replacement shifts the byte indices of later rows,
    // but their own byte-to-column mapping is unchanged.
    const retained = e.hints.rows[6];
    try e.insert("longer");
    try expect(retained.column != 0);
    try testing.expectEqual(retained, e.hints.rows[6]);
    try compare(&e, &a, &b);
    try e.selectBytes(e.starts.items[3] + 1, e.starts.items[4]);
    try e.insert("changed\n");
    try compare(&e, &a, &b);
    try expect(e.undo());
    try compare(&e, &a, &b);
    try expect(e.redo());
    for ([_]u8{ 8, 3, 32, 1, 4 }) |tab| {
        e.options.tab_width = tab;
        for ([_]usize{ LineHints.count + 1, 1, 3 }) |row| {
            e.moveTo(.{ .row = row, .column = 383 }, false);
            try compare(&e, &a, &b);
            try compare(&e, &a, &b);
        }
    }
}

test "equal-cost prefixes keep hitting when there are more visible rows than hints" {
    const n = LineHints.count;
    var hints = LineHints{};
    var v = Viewport{ .h = 2 * n, .left = 500 };
    const caret = v.h - 1;
    for (0..v.h) |row| hints.remember(row, 400, 400, 4, &v, caret);
    try expect(hints.find(caret) != null);
    var hits: usize = 0;
    for (0..v.h) |row| {
        hits += @intFromBool(hints.find(row) != null);
        hints.remember(row, 400, 400, 4, &v, caret);
    }
    try testing.expectEqual(n, hits);

    // A smaller viewport can reclaim every offscreen slot in one pass.
    v.top = n / 2;
    v.h = n;
    for (v.top..v.top + v.h) |row| hints.remember(row, 200, 200, 4, &v, v.top);
    for (v.top..v.top + v.h) |row| try expect(hints.find(row) != null);
}

test "tall viewport retains two expensive colliding prefixes through redraw and editing" {
    const last = LineHints.count;
    const long = "海\te\u{301}🇵🇹" ** 128;
    const text = long ++ "\n" ++ "short\n" ** (last - 1) ++ long;
    var e = try Editor.init(testing.allocator, text, .{});
    defer e.deinit();
    var grid = try core.Grid.init(testing.allocator, 32, last + 1);
    defer grid.deinit();
    const view = View{ .numbers = false };
    e.moveTo(.{ .row = last, .column = 500 }, false);
    for (0..3) |_| {
        e.draw(grid.canvas(), view);
        for ([_]usize{ 0, last }) |row| {
            const start = e.scanStart(row, e.lineEnd(row), e.viewport.left);
            try expect(start.column > 300);
        }
        _ = try e.key(.{ .code = .left });
    }

    // The last row's hint may be in the alternate slot. An edit near
    // its start must retire it without evicting the first row's prefix.
    const left = e.viewport.left;
    e.moveTo(.{ .row = last, .column = 0 }, false);
    try e.insert("a\t");
    try expect(e.scanStart(last, e.lineEnd(last), left).column == 0);
    try expect(e.scanStart(0, e.lineEnd(0), left).column > 300);
    try expect(e.undo());
    e.moveTo(.{ .row = last, .column = 500 }, false);
    e.draw(grid.canvas(), view);
    try expect(e.redo());
    try expect(e.scanStart(last, e.lineEnd(last), left).column == 0);
}

test "long literal searches retain the unbounded editor contract in both directions" {
    const t = std.testing;
    const needle = "海" ** 220;
    var e = try Editor.init(t.allocator, needle ++ "!" ++ needle, .{});
    defer e.deinit();
    try t.expect(e.findPrevious(needle));
    try t.expectEqual(needle.len + 1, e.selection().start);
    try t.expect(e.findPrevious(needle));
    try t.expectEqual(0, e.selection().start);
    try t.expect(e.find(needle));
    try t.expectEqual(needle.len + 1, e.selection().start);
    try t.expectError(error.QueryTooLong, e.findWithOptions(needle, .{}));
    try t.expect(!e.modified());
}

test "revision tokens never wrap or alias a prior save" {
    const t = std.testing;
    var e = try Editor.init(t.allocator, "line", .{});
    defer e.deinit();
    e.next_revision = std.math.maxInt(u64) - 1;
    try e.insert("_");
    try t.expectEqual(std.math.maxInt(u64) - 1, e.revision());
    try t.expectError(error.RevisionExhausted, e.insert("x"));
    try t.expectError(error.RevisionExhausted, e.reload("different"));
    try t.expectEqualStrings("_line", e.text());
    try t.expect(e.modified());
    try t.expect(e.undo() and !e.modified());
}

test "a conjunct occupies several cells but is one editing unit even after vertical movement" {
    const unit = "क्षि";
    var e = try Editor.init(testing.allocator, "ABCD\n" ++ unit ++ "Z", .{});
    defer e.deinit();
    e.moveTo(.{ .row = 0, .column = 2 }, false);
    _ = try e.key(.{ .code = .down });
    try expect(e.cursor().column == 0);
    _ = try e.key(.{ .code = .right, .mods = .{ .shift = true } });
    try eq(unit, e.selected());
    try expect(e.cursor().column == uni.width(unit));
    _ = try e.key(.{ .code = .backspace });
    try eq("ABCD\nZ", e.text());
    try expect(e.undo());
    try eq(unit, e.selected());
    try expect(e.find("ष"));
    try eq(unit, e.selected());
    e.moveTo(.{ .row = 1, .column = 1 }, false);
    _ = try e.key(.{ .code = .delete });
    try eq("ABCD\nZ", e.text());
}

test "editor scroll reveals the retained prefix and forward search hit" {
    var g = try core.Grid.init(testing.allocator, 5, 1);
    defer g.deinit();
    const c = g.canvas();
    var e = try Editor.init(testing.allocator, "", .{});
    defer e.deinit();
    for ([_]Bytes{ "海空", "e\u{301} 🧑‍💻", "a\t" }) |prefix| {
        try e.reload(prefix);
        e.moveTo(.{ .row = 0, .column = 4 }, false);
        try e.insert("山川");
        e.draw(c, .{});
        for (0..2) |_| {
            _ = try e.key(.{ .code = .backspace });
            e.draw(c, .{});
        }
        try eq(prefix, e.text());
        try expect(e.viewport.left == 0 and g.text_cursor.?.x == 4);
        try expect(c.get(0, 0).cp == uni.next(prefix).?.cp);
    }
    const narrow = c.view(.{ .w = 4, .h = 1 });
    try e.reload("123456789海空XY");
    e.moveTo(.{ .row = 0, .column = 15 }, false);
    e.draw(narrow, .{});
    try expect(e.find("海"));
    e.draw(narrow, .{});
    try expect(narrow.get(0, 0).cp == '海' and narrow.get(0, 0).style.attrs.underline);
    try expect(narrow.get(2, 0).cp == '空' and g.text_cursor.?.x == 2);
}
