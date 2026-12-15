//! Multi-selection owns its paths independently of every directory snapshot.
const std = @import("std");
const ui = @import("tidal");
const src = @import("files_source.zig");
const Inspection = @import("files.zig").Inspection;
const Text = []const u8;
const Allocator = std.mem.Allocator;

const Item = struct {
    raw: Text,
    kind: std.fs.File.Kind,
    path: Inspection,

    fn deinit(self: Item, a: Allocator) void {
        a.free(self.raw);
        a.free(self.path.text);
    }
};

pub const Marks = struct {
    entries: std.ArrayListUnmanaged(Item) = .empty,
    bytes: usize = 0,
    selection: ui.widgets.Selection = .{},
    reviewing: bool = false,
    /// Removing a row requires the highlight from the last visible review.
    /// A mutation invalidates it even if the next row reuses the index.
    painted_index: ?usize = null,
    confirmed: bool = false,
    failed: ?usize = null,

    pub fn deinit(self: *Marks, a: Allocator) void {
        for (self.entries.items) |e| e.deinit(a);
        self.entries.deinit(a);
    }

    pub fn count(self: *const Marks) usize {
        return self.entries.items.len;
    }

    pub fn find(self: *const Marks, dir: Text, name: Text) ?usize {
        for (self.entries.items, 0..) |e, i| {
            if (std.mem.eql(u8, std.fs.path.basename(e.raw), name) and
                std.mem.eql(u8, std.fs.path.dirname(e.raw) orelse "", dir)) return i;
        }
        return null;
    }

    /// Take ownership only on success. The escaped label is at most four times
    /// the raw length, plus quotes.
    pub fn add(self: *Marks, a: Allocator, raw: Text, e: src.Entry) !void {
        if (self.count() >= 256 or self.bytes + raw.len > 1024 * 1024) return error.MarkLimit;
        const inspection = try Inspection.init(a, raw, e);
        errdefer a.free(inspection.text);
        try self.entries.append(a, .{ .raw = raw, .kind = e.kind, .path = inspection });
        self.bytes += raw.len;
        self.selection.index = self.count() - 1;
    }

    pub fn remove(self: *Marks, a: Allocator, i: usize) void {
        const removed = self.entries.orderedRemove(i);
        self.bytes -= removed.raw.len;
        removed.deinit(a);
        self.selection.index = @min(self.selection.index, self.count() -| 1);
        if (self.failed) |failed| {
            self.failed = if (i == failed) null else if (i < failed) failed - 1 else failed;
        }
        self.painted_index = null;
        if (self.count() == 0) self.reviewing = false;
    }

    pub fn current(self: *Marks) *Inspection {
        return &self.entries.items[self.selection.index].path;
    }

    pub fn validate(self: *Marks) bool {
        self.failed = null;
        for (self.entries.items, 0..) |e, i| {
            src.checkKind(e.raw, e.kind) catch {
                self.selection.index = i;
                self.failed = i;
                self.painted_index = null;
                return false;
            };
        }
        return true;
    }
};

test "marked paths have bounded storage and retain insertion order" {
    const t = std.testing;
    const a = t.allocator;
    var marks = Marks{};
    defer marks.deinit(a);
    const entry = src.Entry{ .name = "x", .display = "x", .kind = .file, .size = 0 };
    const big = try a.alloc(u8, 1024 * 1024 + 1);
    defer a.free(big);
    try t.expectError(error.MarkLimit, marks.add(a, big, entry));
    for (0..256) |n| {
        const raw = try std.fmt.allocPrint(a, "/{d}/x", .{n});
        errdefer a.free(raw);
        try marks.add(a, raw, entry);
    }
    try t.expectError(error.MarkLimit, marks.add(a, "/last/x", entry));
    marks.remove(a, 1);
    try t.expectEqualStrings("/2/x", marks.entries.items[1].raw);
    try marks.add(a, try a.dupe(u8, "/last/x"), entry);
    try t.expectEqualStrings("/last/x", marks.entries.items[255].raw);
}
