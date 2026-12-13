//! Read-only access to local Git worktrees. Pass an arena for each operation.
//! Paths and patches are raw Git bytes and must be rendered as untrusted text.
//! Use trusted repositories: Git may apply configured clean filters.
const std = @import("std");
const Allocator = std.mem.Allocator;
const Text = []const u8;

pub const Source = union(enum) {
    /// All tracked changes, including the index, relative to HEAD.
    worktree,
    unstaged,
    staged,
    /// Only commits from the merge base with this revision to HEAD.
    branch: Text,
};

pub const File = struct {
    path: Text,
    status: u8 = 'M',
    /// Both counts are null for binary files. Mode-only changes have two zeros.
    added: ?usize,
    removed: ?usize,
};

const max_output = 8 * 1024 * 1024;
const max_files = 50_000;

pub const Repo = struct {
    root: Text,

    pub fn open(arena: Allocator, dir: Text) !Repo {
        if (dir.len == 0 or std.mem.indexOfScalar(u8, dir, 0) != null) return error.NotRepository;
        const out = try git(arena, dir, &.{ "rev-parse", "--show-toplevel" }, 64 * 1024, error.NotRepository);
        // Only drop the record terminator. Newlines and spaces can belong to the path.
        if (out.len < 2 or out[out.len - 1] != '\n') return error.InvalidGitOutput;
        return .{ .root = out[0 .. out.len - 1] };
    }

    pub fn list(self: Repo, arena: Allocator, source: Source) ![]const File {
        return parseFiles(arena, try self.diff(arena, source, null));
    }

    /// Pass a repository-relative path from list(), never a quoted patch header.
    pub fn patch(self: Repo, arena: Allocator, source: Source, path: Text) !Text {
        if (path.len == 0 or std.mem.indexOfScalar(u8, path, 0) != null) return error.InvalidPath;
        return self.diff(arena, source, path);
    }

    fn revision(self: Repo, arena: Allocator, name: Text, failure: anyerror) !Text {
        if (name.len == 0 or name[0] == '-' or std.mem.indexOfScalar(u8, name, 0) != null)
            return failure;
        const commit = try std.mem.concat(arena, u8, &.{ name, "^{commit}" });
        const out = try git(arena, self.root, &.{
            "rev-parse", "--verify", "--quiet", "--end-of-options", commit,
        }, 4096, failure);
        return oid(out);
    }

    fn diff(self: Repo, arena: Allocator, source: Source, path: ?Text) !Text {
        // Disabling rename detection keeps a per-path patch consistent with the
        // complete list, including moves across directory boundaries.
        const flags = [_]Text{
            "diff",          "--no-color",                "--no-ext-diff",     "--no-textconv", "--no-renames",
            "--no-relative", "--ignore-submodules=dirty", "--submodule=short",
        };
        const output: []const Text = if (path != null)
            &.{ "--patch", "--unified=3", "--src-prefix=a/", "--dst-prefix=b/" }
        else
            &.{ "--raw", "--numstat", "-z" };
        var args = std.ArrayList(Text).init(arena);
        // Keep UTF-8 source readable even when the path itself is raw bytes.
        if (path) |p| if (!std.unicode.utf8ValidateSlice(p)) {
            try args.appendSlice(&.{ "-c", "core.quotePath=true" });
        };
        try args.appendSlice(&flags);
        try args.appendSlice(output);
        switch (source) {
            .worktree => {
                const head = self.revision(arena, "HEAD", error.NoHead) catch |err| switch (err) {
                    // Hash the empty tree without writing it, also in SHA-256 repositories.
                    error.NoHead => try oid(try git(arena, self.root, &.{
                        "hash-object", "-t", "tree", "--stdin",
                    }, 4096, error.GitFailed)),
                    else => return err,
                };
                try args.append(head);
            },
            // Use stage 2 on conflicts so the preview is a two-sided patch.
            .unstaged => try args.append("--ours"),
            // Git itself falls back to the empty tree for an unborn branch.
            .staged => try args.append("--cached"),
            .branch => |ref| {
                const head = try self.revision(arena, "HEAD", error.NoHead);
                const other = try self.revision(arena, ref, error.InvalidRevision);
                const base = try oid(try git(arena, self.root, &.{
                    "merge-base", other, head,
                }, 4096, error.NoMergeBase));
                try args.appendSlice(&.{ base, head });
            },
        }
        try args.append("--");
        if (path) |p| {
            try args.append(try std.mem.concat(arena, u8, &.{ ":(literal)", p }));
            // A literal path also selects its descendants. Within that set,
            // exclude anything deeper, e.g. */*/** for "src/foo". This keeps
            // gitlinks and avoids backslash escapes that Git for Windows
            // interprets as path separators.
            var exclude = std.ArrayList(u8).init(arena);
            try exclude.appendSlice(":(exclude,glob)");
            for (0..std.mem.count(u8, p, "/") + 1) |_| try exclude.appendSlice("*/");
            try exclude.appendSlice("**");
            try args.append(exclude.items);
        }
        return git(arena, self.root, args.items, max_output, error.GitFailed);
    }
};

fn oid(out: Text) !Text {
    const id = std.mem.trimRight(u8, out, "\n");
    if (id.len != 40 and id.len != 64) return error.InvalidGitOutput;
    for (id) |b| if (!std.ascii.isHex(b)) return error.InvalidGitOutput;
    return id;
}

fn git(arena: Allocator, dir: Text, args: []const Text, limit: usize, failure: anyerror) !Text {
    const argv = try std.mem.concat(arena, Text, &.{ &.{
        "git",                         "--no-pager",                    "--no-optional-locks",
        "-c",                          "core.fsmonitor=false",          "-c",
        "diff.autoRefreshIndex=false", "-c",                            "core.quotePath=false",
        "-c",                          "diff.suppressBlankEmpty=false", "-C",
        dir,
    }, args });
    var env = try std.process.getEnvMap(arena);
    defer env.deinit();
    // Resolve the requested worktree even when invoked inside another Git process.
    for ([_]Text{
        "GIT_DIR",              "GIT_WORK_TREE",                    "GIT_INDEX_FILE",        "GIT_COMMON_DIR",
        "GIT_OBJECT_DIRECTORY", "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_DIFF_OPTS",         "GIT_GLOB_PATHSPECS",
        "GIT_NOGLOB_PATHSPECS", "GIT_ICASE_PATHSPECS",              "GIT_LITERAL_PATHSPECS",
    }) |key| env.remove(key);
    try env.put("GIT_NO_LAZY_FETCH", "1");
    try env.put("GIT_ALLOW_PROTOCOL", "");
    try env.put("GIT_TERMINAL_PROMPT", "0");
    try env.put("LC_ALL", "C");
    const result = std.process.Child.run(.{
        .allocator = arena,
        .argv = argv,
        .env_map = &env,
        .max_output_bytes = limit,
    }) catch |err| switch (err) {
        error.FileNotFound => return error.GitNotFound,
        error.StdoutStreamTooLong, error.StderrStreamTooLong => return error.GitOutputTooLarge,
        else => return err,
    };
    defer arena.free(result.stderr);
    if (result.term != .Exited) return error.GitFailed;
    if (result.term.Exited != 0) return failure;
    if (result.stdout.len > limit) return error.GitOutputTooLarge;
    return result.stdout;
}

fn parseStat(record: ?Text) !?File {
    var fields = std.mem.splitScalar(u8, record orelse return null, '\t');
    const added = fields.first();
    const removed = fields.next() orelse return error.InvalidGitOutput;
    const path = fields.rest(); // Keep any tabs in the path.
    if (path.len == 0) return error.InvalidGitOutput;
    if (std.mem.eql(u8, added, "-") and std.mem.eql(u8, removed, "-"))
        return .{ .path = path, .added = null, .removed = null };
    return .{
        .path = path,
        .added = std.fmt.parseUnsigned(usize, added, 10) catch return error.InvalidGitOutput,
        .removed = std.fmt.parseUnsigned(usize, removed, 10) catch return error.InvalidGitOutput,
    };
}

// --raw --numstat -z emits two ordered streams. With index refresh disabled,
// raw can flag a timestamp change before numstat discovers identical content.
fn parseFiles(arena: Allocator, out: Text) ![]const File {
    if (out.len == 0) return &.{};
    if (out[out.len - 1] != 0) return error.InvalidGitOutput;
    var raw = std.mem.splitScalar(u8, out[0 .. out.len - 1], 0);
    var stats = raw;
    var pairs: usize = 0;
    while (stats.peek()) |header| {
        if (!std.mem.startsWith(u8, header, ":")) break;
        _ = stats.next();
        _ = stats.next() orelse return error.InvalidGitOutput;
        pairs += 1;
    }

    var files = std.ArrayList(File).init(arena);
    var stat = try parseStat(stats.next());
    for (0..pairs) |_| {
        var header = std.mem.splitScalar(u8, raw.next().?[1..], ' ');
        const old_mode = header.first();
        const new_mode = header.next() orelse return error.InvalidGitOutput;
        const old_id = header.next() orelse return error.InvalidGitOutput;
        const new_id = header.next() orelse return error.InvalidGitOutput;
        const status = header.rest();
        const path = raw.next().?;
        if (old_mode.len != 6 or new_mode.len != 6 or old_id.len < 4 or new_id.len < 4 or
            status.len != 1 or std.mem.indexOfScalar(u8, "AMDTU", status[0]) == null or path.len == 0)
            return error.InvalidGitOutput;
        if (stat == null or !std.mem.eql(u8, stat.?.path, path)) {
            // Only an unresolved worktree M with no mode change may disappear.
            if (status[0] == 'M' and std.mem.eql(u8, old_mode, new_mode) and
                std.mem.allEqual(u8, new_id, '0')) continue;
            return error.InvalidGitOutput;
        }
        var file = stat.?;
        stat = try parseStat(stats.next());
        file.status = status[0];
        // An unstaged conflict can produce U and M (or D) for one path.
        if (files.getLastOrNull()) |prev| {
            if (prev.status == 'U' and std.mem.eql(u8, prev.path, path)) {
                _ = files.pop();
                file.status = 'U';
            }
        }
        if (files.items.len >= max_files) return error.TooManyFiles;
        try files.append(file);
    }
    if (stat != null) return error.InvalidGitOutput;
    return files.items;
}

test "raw paths survive tabs, newlines, pathspec magic and option prefixes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const files = try parseFiles(arena.allocator(), ":000000 100644 0000000 8302012 A\x00:海 *\t[]\n\x00" ++
        ":100644 100644 e1edfe4 0000000 M\x00--binary\x00" ++
        "2\t0\t:海 *\t[]\n\x00-\t-\t--binary\x00");
    try std.testing.expectEqual(2, files.len);
    try std.testing.expectEqualStrings(":海 *\t[]\n", files[0].path);
    try std.testing.expectEqual(2, files[0].added.?);
    try std.testing.expectEqual('A', files[0].status);
    try std.testing.expectEqualStrings("--binary", files[1].path);
    try std.testing.expect(files[1].added == null and files[1].removed == null);
}

test "unmerged paths are counted once and malformed listings are rejected" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const row = ":000000 100644 0000000 0000000 U\x00x\x00";
    const files = try parseFiles(a, row ++ ":100644 100644 0828915 0000000 M\x00x\x000\t0\tx\x004\t1\tx\x00");
    try std.testing.expectEqual(1, files.len);
    try std.testing.expectEqual('U', files[0].status);
    try std.testing.expectEqual(4, files[0].added.?);
    const conflict = try parseFiles(a, row ++ ":100644 100644 0828915 0000000 M\x00x\x00" ++
        ":100644 000000 0123456 0000000 D\x00y\x00" ++ "0\t0\tx\x001\t2\ty\x00");
    try std.testing.expectEqual(2, conflict.len);
    try std.testing.expectEqual('U', conflict[0].status);
    try std.testing.expectEqual('D', conflict[1].status);
    try std.testing.expectEqual(2, conflict[1].removed.?);
    try std.testing.expectError(error.InvalidGitOutput, parseFiles(a, ":100644 100755 0828915 0000000 M\x00x\x00"));
    try std.testing.expectError(error.InvalidGitOutput, parseFiles(a, ":100644 100644 0828915 1234567 M\x00x\x00"));
    try std.testing.expectError(error.InvalidGitOutput, parseFiles(a, ":bogus M\x00x\x00"));
    try std.testing.expectError(error.InvalidGitOutput, parseFiles(a, "1\t2\tx\x00"));
    try std.testing.expectError(error.InvalidGitOutput, parseFiles(a, row));
    try std.testing.expectError(error.InvalidGitOutput, parseFiles(a, row ++ "2\t0\ty\x00"));
    try std.testing.expectError(error.InvalidGitOutput, parseFiles(a, row ++ "-\t0\tx\x00"));
    try std.testing.expectError(error.InvalidGitOutput, parseFiles(a, row ++ "2\t0\tx"));
}

test "unborn worktree, literal paths, lazy patches and output limit" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const repo = try initTestRepo(a, tmp.dir);
    const root = repo.root;
    try std.testing.expectEqual(0, (try repo.list(a, .worktree)).len);
    try std.testing.expectError(error.NoHead, repo.list(a, .{ .branch = "HEAD" }));
    const name = if (@import("builtin").os.tag == .windows) "-海 [x]" else ":(exclude)海 *";
    try tmp.dir.writeFile(.{ .sub_path = name, .data = "original\n" });
    try tmp.dir.writeFile(.{ .sub_path = "--patch", .data = "other\n" });
    _ = try git(a, root, &.{ "add", "--", "." }, 4096, error.GitFailed);
    try tmp.dir.writeFile(.{ .sub_path = name, .data = "worktree\n" });
    try tmp.dir.writeFile(.{ .sub_path = "untracked", .data = "ignored\n" });
    try std.testing.expectEqual(2, (try repo.list(a, .worktree)).len);
    try std.testing.expectEqual(1, (try repo.list(a, .unstaged)).len);
    const staged = try repo.patch(a, .staged, name);
    try std.testing.expect(std.mem.indexOf(u8, staged, "+original") != null);
    try std.testing.expect(std.mem.indexOf(u8, staged, "+other") == null);
    const all = try repo.patch(a, .worktree, "--patch");
    try std.testing.expect(std.mem.indexOf(u8, all, "+other") != null);
    try std.testing.expect(std.mem.indexOf(u8, all, "+worktree") == null);
    try std.testing.expectError(error.GitOutputTooLarge, git(a, root, &.{"--version"}, 1, error.GitFailed));

    _ = try git(a, root, &.{
        "-c",      "user.name=Test",               "-c",     "user.email=test@example.invalid",
        "-c",      "core.hooksPath=.git/no-hooks", "commit", "-qm",
        "initial", "--no-gpg-sign",
    }, 4096, error.GitFailed);
    // Force a stale timestamp without changing any content.
    {
        const file = try tmp.dir.openFile("--patch", .{ .mode = .read_write });
        defer file.close();
        const past = 1_600_000_000 * std.time.ns_per_s;
        try file.updateTimes(past, past);
    }
    const index = try tmp.dir.readFileAlloc(a, ".git/index", 1024 * 1024);
    for ([_]Source{ .worktree, .unstaged }) |source| {
        const changed = try repo.list(a, source);
        try std.testing.expectEqual(1, changed.len);
        try std.testing.expectEqualStrings(name, changed[0].path);
        try std.testing.expectEqual(0, (try repo.patch(a, source, "--patch")).len);
    }
    try std.testing.expectEqualSlices(u8, index, try tmp.dir.readFileAlloc(a, ".git/index", 1024 * 1024));

    try tmp.dir.deleteFile(name);
    try tmp.dir.makeDir(name);
    try tmp.dir.writeFile(.{ .sub_path = name ++ "/child", .data = "nested\n" });
    _ = try git(a, root, &.{ "add", "-A", "--", "." }, 4096, error.GitFailed);
    try std.testing.expectEqual(0, (try repo.list(a, .{ .branch = "HEAD" })).len);
    try std.testing.expectError(error.InvalidRevision, repo.list(a, .{ .branch = "--help" }));
    const deletion = try repo.patch(a, .staged, name);
    try std.testing.expect(std.mem.indexOf(u8, deletion, "-original") != null);
    try std.testing.expect(std.mem.indexOf(u8, deletion, "+nested") == null);
    const child = try repo.patch(a, .staged, name ++ "/child");
    try std.testing.expect(std.mem.indexOf(u8, child, "+nested") != null);
    try std.testing.expect(std.mem.indexOf(u8, child, "-original") == null);

    // An exclusion ending in a literal "/" would hide a gitlink as well.
    const module = "deps/lib [z]";
    const head = try repo.revision(a, "HEAD", error.NoHead);
    _ = try git(a, root, &.{ "update-index", "--add", "--cacheinfo", "160000", head, module }, 4096, error.GitFailed);
    const submodule = try repo.patch(a, .staged, module);
    try std.testing.expect(std.mem.indexOf(u8, submodule, "+Subproject commit") != null);
}

fn initTestRepo(a: Allocator, dir: std.fs.Dir) !Repo {
    const root = try dir.realpathAlloc(a, ".");
    _ = git(a, root, &.{ "init", "-q", "--template=" }, 4096, error.GitFailed) catch |err| switch (err) {
        error.GitNotFound => return error.SkipZigTest,
        else => return err,
    };
    return Repo.open(a, root);
}

test "modify/delete conflict survives a missing duplicate stat and leaves index intact" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = std.testing.tmpDir(.{});
    defer tmp.cleanup();
    const repo = try initTestRepo(a, tmp.dir);
    // Merge a modification against a deletion in the fixture's index.
    const empty = try oid(try git(a, repo.root, &.{"mktree"}, 4096, error.GitFailed));
    var trees: [2]Text = undefined;
    for ([_]Text{ "base\n", "ours\n" }, &trees) |data, *tree| {
        try tmp.dir.writeFile(.{ .sub_path = "conflict.txt", .data = data });
        _ = try git(a, repo.root, &.{ "add", "conflict.txt" }, 4096, error.GitFailed);
        tree.* = try oid(try git(a, repo.root, &.{"write-tree"}, 4096, error.GitFailed));
    }
    _ = try git(a, repo.root, &.{ "read-tree", "-m", trees[0], trees[1], empty }, 4096, error.GitFailed);
    const index = try tmp.dir.readFileAlloc(a, ".git/index", 1024 * 1024);
    const files = try repo.list(a, .unstaged);
    try std.testing.expectEqual(1, files.len);
    try std.testing.expectEqualStrings("conflict.txt", files[0].path);
    try std.testing.expectEqual('U', files[0].status);
    try std.testing.expectEqual(0, files[0].added.?);
    try std.testing.expectEqualSlices(u8, index, try tmp.dir.readFileAlloc(a, ".git/index", 1024 * 1024));
}
