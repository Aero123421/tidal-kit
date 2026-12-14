//! Owned directory and text snapshots. Only raw names are used for filesystem I/O.
const std = @import("std");
const ui = @import("tidal");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const Arena = std.heap.ArenaAllocator;
const Text = []const u8;
const File = std.fs.File;
const windows = builtin.os.tag == .windows;

pub const max_entries = 4096;
pub const max_sample = 128;
pub const max_bytes = 64 * 1024;
pub const max_lines = 512;

/// Return owned, single-line UTF-8 even for arbitrary POSIX filename bytes.
pub fn sanitize(a: Allocator, raw: Text) ![]u8 {
    return clean(a, raw, false);
}

fn clean(a: Allocator, raw: Text, expand_tabs: bool) ![]u8 {
    var out = try std.ArrayList(u8).initCapacity(a, raw.len);
    var segment: usize = 0;
    errdefer out.deinit();
    var i: usize = 0;
    while (i < raw.len) {
        const n = std.unicode.utf8ByteSequenceLength(raw[i]) catch {
            try out.append('?');
            i += 1;
            continue;
        };
        const bytes = raw[i..][0..@min(n, raw.len - i)];
        const cp = if (bytes.len == n) std.unicode.utf8Decode(bytes) catch null else null;
        if (cp) |c| {
            switch (c) {
                9 => {
                    // Previous tab stops are multiples of four. Measure each segment once.
                    const spaces = if (expand_tabs) 4 - ui.width(out.items[segment..]) % 4 else 1;
                    try out.appendNTimes(' ', spaces);
                    segment = out.items.len;
                },
                0...8, 10...31, 127...159, 0x061c, 0x200e, 0x200f, 0x2028...0x202e, 0x2066...0x2069 => try out.append('?'),
                else => try out.appendSlice(bytes),
            }
            i += n;
        } else {
            try out.append('?');
            i += 1;
        }
    }
    return out.toOwnedSlice();
}

pub const Entry = struct {
    name: Text,
    display: Text,
    kind: File.Kind,
    size: ?u64,

    fn before(_: void, lhs: Entry, rhs: Entry) bool {
        if ((lhs.kind == .directory) != (rhs.kind == .directory)) return lhs.kind == .directory;
        return std.mem.lessThan(u8, lhs.name, rhs.name);
    }
};

fn statEntry(dir: std.fs.Dir, name: Text) !File.Stat {
    if (windows) {
        const w = std.os.windows;
        const path = try w.sliceToPrefixedFileW(dir.fd, name);
        const file = File{ .handle = try w.OpenFile(path.span(), .{
            .dir = dir.fd,
            .access_mask = w.FILE_READ_ATTRIBUTES,
            .filter = .any,
            .creation = w.FILE_OPEN,
            .follow_symlinks = false,
        }) };
        defer file.close();
        return file.stat();
    }
    return File.Stat.fromPosix(try std.posix.fstatat(dir.fd, name, std.posix.AT.SYMLINK_NOFOLLOW));
}

/// Escape what cannot be painted faithfully, but keep visible graphemes
/// together, including composed emoji and combining accents.
pub fn label(a: Allocator, name: Text) !Text {
    var out = try std.ArrayList(u8).initCapacity(a, name.len);
    errdefer out.deinit();
    var rest = name;
    while (ui.unicode.next(rest)) |g| {
        const glyph = rest[0..g.len];
        if (g.cp == ' ' and (rest.len == name.len or rest.len == g.len)) {
            try out.appendSlice("\\x20");
            try out.appendSlice(glyph[1..]);
        } else if (g.cp == 0xfffd or g.cp == '\\' or g.cp == '"' or
            (g.cp != ' ' and ui.unicode.spaceSeparator(g.cp)) or g.cp == 0x2800 or g.cp == 0x3164 or g.cp == 0xffa0)
        {
            try out.writer().print("{}", .{std.zig.fmtEscapes(glyph)});
        } else try out.appendSlice(glyph);
        rest = rest[g.len..];
    }
    return out.toOwnedSlice();
}

pub fn checkKind(path: Text, expected: File.Kind) !void {
    const now = try statEntry(std.fs.cwd(), path);
    if (now.kind != expected) return error.EntryChanged;
}

// Zig 0.14's NT device-to-drive lookup can fail on Wine. Ask Win32
// for the resolved DOS path instead, still following the initial directory.
fn windowsRealpath(a: Allocator, path: Text) !Text {
    const win = std.os.windows;
    const api = struct {
        extern "kernel32" fn GetFinalPathNameByHandleW(handle: win.HANDLE, buf: [*]u16, size: u32, flags: u32) callconv(.winapi) u32;
    };
    var dir = try std.fs.cwd().openDir(path, .{});
    defer dir.close();
    var buf: [win.PATH_MAX_WIDE]u16 = undefined;
    const n = api.GetFinalPathNameByHandleW(dir.fd, &buf, buf.len, 0);
    if (n == 0) return error.Unexpected;
    if (n >= buf.len) return error.NameTooLong;
    return windowsDosPath(a, buf[0..n]);
}

fn windowsDosPath(a: Allocator, buf: []u16) !Text {
    const prefix = std.unicode.utf8ToUtf16LeStringLiteral("\\\\?\\");
    if (!std.mem.startsWith(u16, buf, prefix)) return error.Unexpected;
    var name = buf[prefix.len..];
    if (std.mem.startsWith(u16, name, std.unicode.utf8ToUtf16LeStringLiteral("UNC\\"))) {
        name = name[2..];
        name[0] = '\\';
    }
    if (!std.fs.path.isAbsoluteWindowsWTF16(name)) return error.Unexpected;
    return std.unicode.wtf16LeToWtf8Alloc(a, name);
}

test "resolved Windows paths retain the drive or both UNC slashes" {
    const a = std.testing.allocator;
    for ([_][2]Text{
        .{ "\\\\?\\C:\\", "C:\\" },
        .{ "\\\\?\\D:\\近畿\\大阪 🌊", "D:\\近畿\\大阪 🌊" },
        .{ "\\\\?\\UNC\\host\\share\\資料", "\\\\host\\share\\資料" },
    }) |pair| {
        const path = try std.unicode.utf8ToUtf16LeAlloc(a, pair[0]);
        defer a.free(path);
        const absolute = try windowsDosPath(a, path);
        defer a.free(absolute);
        try std.testing.expectEqualStrings(pair[1], absolute);
    }
    const relative = try std.unicode.utf8ToUtf16LeAlloc(a, "\\\\?\\local\\file");
    defer a.free(relative);
    try std.testing.expectError(error.Unexpected, windowsDosPath(a, relative));
}

pub const Directory = struct {
    arena: Arena,
    path: Text,
    entries: []const Entry,
    truncated: bool,

    pub fn open(a: Allocator, path: Text) !Directory {
        const absolute = std.fs.cwd().realpathAlloc(a, path) catch |err| switch (err) {
            error.Unexpected => if (windows) try windowsRealpath(a, path) else return err,
            else => return err,
        };
        defer a.free(absolute);
        return openAbsolute(a, absolute);
    }

    /// Navigation already has a canonical parent and an exact child name.
    /// Do not resolve a replacement symlink between selection and opening.
    pub fn openAbsolute(a: Allocator, path: Text) !Directory {
        var arena = Arena.init(a);
        errdefer arena.deinit();
        const alloc = arena.allocator();
        const absolute = try alloc.dupe(u8, path);
        var dir = try std.fs.openDirAbsolute(absolute, .{ .iterate = true, .no_follow = true });
        defer dir.close();
        if (windows and (try dir.stat()).kind != .directory) return error.NotDir;
        var entries = std.ArrayList(Entry).init(alloc);
        var it = dir.iterate();
        var truncated = false;
        while (try it.next()) |item| {
            if (entries.items.len == max_entries) {
                truncated = true;
                break;
            }
            var kind = item.kind;
            var size: ?u64 = null;
            if (kind == .file or kind == .unknown) {
                if (statEntry(dir, item.name)) |stat| {
                    kind = stat.kind;
                    if (kind == .file) size = stat.size;
                } else |_| {} // Keep unreadable entries visible.
            }
            try entries.append(.{
                .name = try alloc.dupe(u8, item.name),
                .display = try label(alloc, item.name),
                .kind = kind,
                .size = size,
            });
        }
        std.mem.sortUnstable(Entry, entries.items, {}, Entry.before);
        return .{ .arena = arena, .path = absolute, .entries = entries.items, .truncated = truncated };
    }

    pub fn deinit(self: *Directory) void {
        self.arena.deinit();
    }
};

const WinFileType = struct {
    const disk = 1;
    extern "kernel32" fn GetFileType(handle: std.os.windows.HANDLE) callconv(.winapi) u32;
};

fn openRegular(a: Allocator, path: Text) !File {
    const file: File = if (windows) blk: {
        // Use a synchronous handle while opening reparse points themselves.
        const w = std.os.windows;
        const wide = try std.unicode.wtf8ToWtf16LeAllocZ(a, path);
        defer a.free(wide);
        const handle = w.kernel32.CreateFileW(wide.ptr, w.GENERIC_READ, w.FILE_SHARE_READ | w.FILE_SHARE_WRITE | w.FILE_SHARE_DELETE, null, w.OPEN_EXISTING, w.FILE_FLAG_OPEN_REPARSE_POINT, null);
        if (handle == w.INVALID_HANDLE_VALUE) return switch (w.kernel32.GetLastError()) {
            .FILE_NOT_FOUND, .PATH_NOT_FOUND => error.FileNotFound,
            else => error.AccessDenied,
        };
        break :blk .{ .handle = handle };
    } else blk: {
        if ((try statEntry(std.fs.cwd(), path)).kind != .file) return error.NotRegularFile;
        // A directory entry could have changed into a FIFO or link since stat.
        break :blk .{ .handle = try std.posix.open(path, .{
            .ACCMODE = .RDONLY,
            .CLOEXEC = true,
            .NOFOLLOW = true,
            .NONBLOCK = true,
            .NOCTTY = true,
        }, 0) };
    };
    errdefer file.close();
    // Windows File.stat classifies some pipes and character devices as files.
    if (windows and WinFileType.GetFileType(file.handle) != WinFileType.disk) return error.NotRegularFile;
    if ((try file.stat()).kind != .file) return error.NotRegularFile;
    return file;
}

pub const Preview = struct {
    arena: Arena,
    lines: []const Text,
    truncated: bool,

    pub fn read(a: Allocator, path: Text) !Preview {
        const file = try openRegular(a, path);
        defer file.close();
        const buf = try a.alloc(u8, max_bytes + 1);
        defer a.free(buf);
        const n = try file.readAll(buf);
        return parse(a, buf[0..n]);
    }

    fn parse(a: Allocator, bytes: Text) !Preview {
        var truncated = bytes.len > max_bytes;
        var end = @min(bytes.len, max_bytes);
        // If the first omitted byte continues a scalar, discard its prefix.
        if (truncated) {
            while (end > 0 and bytes[end] & 0xc0 == 0x80 and end > max_bytes - 3) end -= 1;
        }
        const raw = bytes[0..end];
        if (std.mem.indexOfScalar(u8, raw, 0) != null or !std.unicode.utf8ValidateSlice(raw)) return error.BinaryFile;
        var arena = Arena.init(a);
        errdefer arena.deinit();
        const alloc = arena.allocator();
        var lines = std.ArrayList(Text).init(alloc);
        var it = std.mem.splitScalar(u8, raw, '\n');
        while (it.next()) |line| {
            if (line.len == 0 and it.index == null) break;
            if (lines.items.len == max_lines) {
                truncated = true;
                break;
            }
            const content = if (std.mem.endsWith(u8, line, "\r")) line[0 .. line.len - 1] else line;
            const safe = try clean(alloc, content, true);
            try lines.append(safe);
        }
        return .{ .arena = arena, .lines = lines.items, .truncated = truncated };
    }

    pub fn deinit(self: *Preview) void {
        self.arena.deinit();
    }
};

/// Limit work even when most entries are hidden. Reaching the scan limit
/// counts as truncated because determining EOF would require another read.
pub fn sample(a: Allocator, path: Text, hidden: bool) !Preview {
    var dir = try std.fs.cwd().openDir(path, .{ .iterate = true, .no_follow = true });
    defer dir.close();
    if (windows and (try dir.stat()).kind != .directory) return error.NotDir;
    var arena = Arena.init(a);
    errdefer arena.deinit();
    const alloc = arena.allocator();
    var entries: [max_sample]Entry = undefined;
    var count: usize = 0;
    var scanned: usize = 0;
    var it = dir.iterate();
    while (scanned < max_sample) : (scanned += 1) {
        const item = try it.next() orelse break;
        if (!hidden and item.name[0] == '.') continue;
        var kind = item.kind;
        if (kind == .unknown) {
            if (statEntry(dir, item.name)) |stat| kind = stat.kind else |_| {}
        }
        const name = try alloc.dupe(u8, item.name);
        const display = try label(alloc, name);
        entries[count] = .{ .name = name, .display = display, .kind = kind, .size = null };
        count += 1;
    }
    std.mem.sortUnstable(Entry, entries[0..count], {}, Entry.before);
    const lines = try alloc.alloc(Text, count);
    for (entries[0..count], lines) |entry, *line| {
        line.* = if (entry.kind == .directory) try std.mem.concat(alloc, u8, &.{ entry.display, "/" }) else entry.display;
    }
    return .{ .arena = arena, .lines = lines, .truncated = scanned == max_sample };
}

const testing = std.testing;
const ta = testing.allocator;

test "directory snapshot keeps raw names and sorts directories first, including hidden files" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makeDir("z");
    try tmp.dir.writeFile(.{ .sub_path = "a", .data = "one\r\n二\n" });
    try tmp.dir.writeFile(.{ .sub_path = ".hidden", .data = "" });
    const path = try tmp.dir.realpathAlloc(ta, ".");
    defer ta.free(path);
    var dir = try Directory.open(ta, path);
    defer dir.deinit();
    try testing.expect(std.fs.path.isAbsolute(dir.path));
    try testing.expectEqual(3, dir.entries.len);
    try testing.expectEqualStrings("z", dir.entries[0].name);
    try testing.expectEqualStrings(".hidden", dir.entries[1].name);
    try testing.expectEqualStrings("a", dir.entries[2].name);
    try testing.expectEqual(@as(?u64, 9), dir.entries[2].size);
    const full = try std.fs.path.join(ta, &.{ dir.path, dir.entries[2].name });
    defer ta.free(full);
    var preview = try Preview.read(ta, full);
    defer preview.deinit();
    try testing.expectEqual(2, preview.lines.len);
    try testing.expectEqualStrings("one", preview.lines[0]);
    try testing.expectEqualStrings("二", preview.lines[1]);
    try testing.expect(!preview.truncated);
}

test "UTF-8 controls and invalid filename bytes never reach the terminal" {
    const safe = try sanitize(ta, "二\x1b[31m\n\x7f\u{9b}\u{202e}\xff\x80\xc2");
    defer ta.free(safe);
    try testing.expectEqualStrings("二?[31m???????", safe);
}

test "preview rejects binary, distinguishes empty files and bounds lines and bytes" {
    try testing.expectError(error.BinaryFile, Preview.parse(ta, "ab\x00c"));
    try testing.expectError(error.BinaryFile, Preview.parse(ta, "\xff"));
    var empty = try Preview.parse(ta, "");
    defer empty.deinit();
    try testing.expectEqual(0, empty.lines.len);
    var many = try Preview.parse(ta, "\n" ** (max_lines + 1));
    defer many.deinit();
    try testing.expect(many.truncated);
    try testing.expectEqual(max_lines, many.lines.len);
    var long = try Preview.parse(ta, "a" ** (max_bytes - 1) ++ "二");
    defer long.deinit();
    try testing.expect(long.truncated);
    try testing.expectEqual(max_bytes - 1, long.lines[0].len);
}

test "preview rejects a symlink and FIFO without reading" {
    if (windows) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(.{ .sub_path = "target", .data = "text" });
    try tmp.dir.symLink("target", "link", .{});
    const path = try tmp.dir.realpathAlloc(ta, ".");
    defer ta.free(path);
    const link = try std.fs.path.join(ta, &.{ path, "link" });
    defer ta.free(link);
    try testing.expectError(error.NotRegularFile, Preview.read(ta, link));
    if (builtin.os.tag == .linux) {
        const linux = std.os.linux;
        try testing.expectEqual(0, linux.mknodat(tmp.dir.fd, "fifo", linux.S.IFIFO | 0o600, 0));
        const fifo = try std.fs.path.join(ta, &.{ path, "fifo" });
        defer ta.free(fifo);
        try testing.expectError(error.NotRegularFile, Preview.read(ta, fifo));
    }
}

test "preview tabs align to four terminal cells" {
    var preview = try Preview.parse(ta, "二\tx\ty\n\tword\tz");
    defer preview.deinit();
    try testing.expectEqualStrings("二  x   y", preview.lines[0]);
    try testing.expectEqualStrings("    word    z", preview.lines[1]);
}

test "directory sample sorts folders first, filters hidden names and caps scanning" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try tmp.dir.realpathAlloc(ta, ".");
    defer ta.free(path);
    try tmp.dir.makeDir("z");
    try tmp.dir.makeDir(".hidden");
    try tmp.dir.writeFile(.{ .sub_path = "a", .data = "" });
    var visible = try sample(ta, path, false);
    defer visible.deinit();
    try testing.expect(!visible.truncated);
    try testing.expectEqual(2, visible.lines.len);
    try testing.expectEqualStrings("z/", visible.lines[0]);
    try testing.expectEqualStrings("a", visible.lines[1]);
    var all = try sample(ta, path, true);
    defer all.deinit();
    try testing.expectEqualStrings(".hidden/", all.lines[0]);
    for (0..max_sample) |i| {
        var buf: [16]u8 = undefined;
        try tmp.dir.writeFile(.{ .sub_path = try std.fmt.bufPrint(&buf, "{d}", .{i}), .data = "" });
    }
    var bounded = try sample(ta, path, true);
    defer bounded.deinit();
    try testing.expectEqual(max_sample, bounded.lines.len);
    try testing.expect(bounded.truncated);
}

test "directory sample sanitizes names and does not descend through links" {
    if (windows) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const path = try tmp.dir.realpathAlloc(ta, ".");
    defer ta.free(path);
    try tmp.dir.symLink(".", "link", .{});
    try tmp.dir.writeFile(.{ .sub_path = "a\nb", .data = "" });
    var result = try sample(ta, path, true);
    defer result.deinit();
    try testing.expectEqualStrings("a\\nb", result.lines[0]);
    try testing.expectEqualStrings("link", result.lines[1]);
    const link = try std.fs.path.join(ta, &.{ path, "link" });
    defer ta.free(link);
    if (sample(ta, link, true)) |unexpected| {
        var p = unexpected;
        defer p.deinit();
        return error.UnexpectedSymlinkTraversal;
    } else |_| {}
}

test "filename escapes are distinct and preserve visible Unicode" {
    for ([_][2]Text{
        .{ "東京👩🏽‍💻e\u{301}", "東京👩🏽‍💻e\u{301}" },
        .{ "\n\\n\xff\x1b\"\t", "\\n\\\\n\\xff\\x1b\\\"\\t" },
        .{ "  ", "\\x20\\x20" },
        .{ "\u{3000}", "\\xe3\\x80\\x80" },
        .{ "\u{202e}", "\\xe2\\x80\\xae" },
    }) |pair| {
        const encoded = try label(ta, pair[0]);
        defer ta.free(encoded);
        try testing.expectEqualStrings(pair[1], encoded);
    }
}
