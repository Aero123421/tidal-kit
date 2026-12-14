//! A listing owns the filenames. Only the open file owns a patch index.
//! The worker borrows one listing until the UI joins it.
const std = @import("std");
const ui = @import("tidal");
const git = @import("git.zig");
const Text = []const u8;
const Allocator = std.mem.Allocator;

pub fn describe(err: anyerror) Text {
    return switch (err) {
        error.NotRepository => "Open a Git worktree or pass --repo DIR.",
        error.GitNotFound => "Git was not found on PATH.",
        error.InvalidRevision => "Cannot resolve --base. Use a local branch, tag or commit.",
        error.NoMergeBase => "No common ancestor found. Check the base and the local history.",
        error.NoHead => "The current branch has no commits.",
        error.GitOutputTooLarge => "Git output exceeds 8 MiB. Narrow the comparison.",
        error.TooManyFiles => "More than 50,000 changed files.",
        error.InvalidGitOutput, error.GitFailed => "Git could not read this comparison. Check the repository and try again.",
        error.FileNotChanged => "No change for --file. Use a path from --list, relative to the repository root.",
        error.PatchTooLarge, error.TooManyRows, error.TooManyHunks => "Patch exceeds the viewer limits.",
        error.InvalidUtf8 => "This patch is not UTF-8.",
        error.NotATerminal, error.NotForeground => "Use --list or --snapshot without a foreground terminal.",
        else => @errorName(err),
    };
}

// Preserve readable UTF-8. Escape controls, invalid bytes and backslashes
// consistently in the file picker and line-oriented output. -z uses raw bytes.
pub fn displayPath(a: Allocator, path: Text) !Text {
    var out = std.ArrayList(u8).init(a);
    errdefer out.deinit();
    var start: usize = 0;
    var i: usize = 0;
    while (i < path.len) {
        const b = path[i];
        const n = std.unicode.utf8ByteSequenceLength(b) catch 0;
        if (b != '\\' and n != 0 and n <= path.len - i) {
            const cp = std.unicode.utf8Decode(path[i..][0..n]) catch 0;
            if (ui.unicode.continuation(cp) == cp) {
                i += n;
                continue;
            }
        }
        try out.appendSlice(path[start..i]);
        switch (b) {
            '\n' => try out.appendSlice("\\n"),
            '\t' => try out.appendSlice("\\t"),
            '\r' => try out.appendSlice("\\r"),
            '\\' => try out.appendSlice("\\\\"),
            else => try out.writer().print("\\x{x:0>2}", .{b}),
        }
        i += 1;
        start = i;
    }
    if (start == 0) return path;
    try out.appendSlice(path[start..]);
    return out.toOwnedSlice();
}

pub const Visit = struct {
    row: usize = 0,
    fingerprint: ?u64 = null,
    viewed: bool = false,
};

pub const Listing = struct {
    arena: std.heap.ArenaAllocator,
    files: []const git.File,
    labels: []Text,
    suffixes: []const Text = &.{},
    visits: []Visit,
    picker: ui.Picker,
    added: usize = 0,
    removed: usize = 0,
    max_added: usize = 0,
    max_removed: usize = 0,
    viewed: usize = 0,

    pub fn load(a: Allocator, repo: git.Repo, source: git.Source) !*Listing {
        const self = try a.create(Listing);
        errdefer a.destroy(self);
        self.* = .{
            .arena = std.heap.ArenaAllocator.init(a),
            .files = undefined,
            .labels = undefined,
            .visits = undefined,
            .picker = undefined,
        };
        errdefer self.arena.deinit();
        const mem = self.arena.allocator();
        self.files = try repo.list(mem, source);
        self.labels = try mem.alloc(Text, self.files.len);
        self.visits = try mem.alloc(Visit, self.files.len);
        @memset(self.visits, .{});
        for (self.files, 0..) |file, i| {
            self.labels[i] = try displayPath(mem, file.path);
            self.added += file.added orelse 0;
            self.removed += file.removed orelse 0;
            self.max_added = @max(self.max_added, file.added orelse 0);
            self.max_removed = @max(self.max_removed, file.removed orelse 0);
        }
        self.suffixes = try @import("paths.zig").suffixes(mem, self.labels);
        self.picker = try ui.Picker.init(self.labels, try mem.alloc(usize, self.files.len), try mem.alloc(u8, 2048));
        return self;
    }

    pub fn drawPath(self: *const Listing, c: ui.Canvas, i: usize, dir: ui.Style, name: ui.Style) void {
        const suffix = if (i < self.suffixes.len) self.suffixes[i] else "";
        @import("paths.zig").draw(c, self.labels[i], suffix, dir, name);
    }

    pub fn destroy(self: *Listing) void {
        const a = self.arena.child_allocator;
        self.arena.deinit();
        a.destroy(self);
    }

    pub fn locate(self: *Listing, path: Text) ?usize {
        for (self.files, 0..) |file, i| if (std.mem.eql(u8, path, file.path)) return i;
        return null;
    }

    pub fn toggle(self: *Listing, i: usize) void {
        const visit = &self.visits[i];
        visit.viewed = !visit.viewed;
        if (visit.viewed) self.viewed += 1 else self.viewed -= 1;
    }

    pub fn restore(self: *Listing, index: usize, preview: *Preview) void {
        const visit = &self.visits[index];
        if (visit.fingerprint == preview.fingerprint) {
            if (preview.view) |*v| _ = v.selectRow(visit.row);
        } else {
            if (visit.viewed) self.toggle(index);
            visit.* = .{ .fingerprint = preview.fingerprint };
        }
    }
};

pub const Preview = struct {
    arena: std.heap.ArenaAllocator,
    patch: ui.diff.Patch = undefined,
    view: ?ui.diff.View = null,
    note: Text = "",
    metadata: Text = "",
    mode: Text = "",
    fingerprint: u64 = 0,

    pub fn load(a: Allocator, repo: git.Repo, source: git.Source, file: git.File) !*Preview {
        const self = try a.create(Preview);
        errdefer a.destroy(self);
        self.* = .{ .arena = std.heap.ArenaAllocator.init(a) };
        errdefer self.arena.deinit();
        const mem = self.arena.allocator();
        const bytes = try repo.patch(mem, source, file.path);
        self.fingerprint = std.hash.Wyhash.hash(0, bytes);
        if (bytes.len == 0) return error.FileNotChanged;
        self.patch = ui.diff.Patch.parse(mem, bytes, .{}) catch |err| {
            if (err != error.NoTextHunks) return err;
            self.note = if (file.status == 'U') "Unmerged path" else if (file.added == null) "Binary file" else "Metadata only";
            self.metadata = bytes;
            return self;
        };
        // A permission change is easy to miss when there are also text hunks.
        var lines = std.mem.splitScalar(u8, bytes, '\n');
        while (lines.next()) |line| {
            if (std.mem.startsWith(u8, line, "@@")) break;
            if (std.mem.startsWith(u8, line, "old mode ")) {
                const next = lines.next() orelse break;
                if (std.mem.startsWith(u8, next, "new mode "))
                    self.mode = try std.fmt.allocPrint(mem, "Mode {s} -> {s}", .{ line[9..], next[9..] });
                break;
            }
            if (std.mem.startsWith(u8, line, "new file mode ") or std.mem.startsWith(u8, line, "deleted file mode ")) {
                self.mode = line;
                break;
            }
        }
        self.view = try self.patch.splitView();
        return self;
    }

    pub fn destroy(self: *Preview) void {
        const a = self.arena.child_allocator;
        self.arena.deinit();
        a.destroy(self);
    }
};

/// At most one Git operation runs. A single pending index replaces obsolete
/// requests when the user holds a key. Files and source outlive the worker.
pub const Load = struct {
    pub const Job = ui.stream.Worker(void, 1);
    allocator: Allocator,
    repo: git.Repo,
    source: git.Source,
    request: union(enum) { list, file: git.File },
    result: union(enum) { empty, list: *Listing, file: *Preview } = .empty,

    pub fn run(self: *Load, sender: *Job.Sender) !void {
        try sender.check();
        self.result = switch (self.request) {
            .list => .{ .list = try Listing.load(self.allocator, self.repo, self.source) },
            .file => |f| .{ .file = try Preview.load(self.allocator, self.repo, self.source, f) },
        };
    }

    pub fn discard(self: *Load) void {
        switch (self.result) {
            .empty => {},
            .list => |list| list.destroy(),
            .file => |file| file.destroy(),
        }
    }
};

test "line-oriented names escape ambiguous bytes without changing valid paths" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("海/тест", try displayPath(a, "海/тест"));
    try std.testing.expectEqualStrings("a\\t\\r\\n\\\\\\x1b\\xff\\xe2\\x80\\xae", try displayPath(a, "a\t\r\n\\\x1b\xff\u{202e}"));
}
