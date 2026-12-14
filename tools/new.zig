//! Create a relocatable app from a checkout or the Zig tarball.
//! Only copy SDK sources. Never traverse build caches or node_modules.
const std = @import("std");
const Dir = std.fs.Dir;

// Match files created with writeFile, including the caller's umask. The
// source SDK may be installed in a read-only package store.
const copy_options: Dir.CopyFileOptions = .{ .override_mode = std.fs.File.default_mode };

const sdk_files = [_][]const u8{
    "skills/tidal-kit/SKILL.md",
    "build.zig",
    "build.zig.zon",
    "LICENSE",
    "NOTICE",
    "src/fonts/LICENSE-Inter.txt",
    "tools/new.zig",
    "examples/session.ms",
    "starter/build.zig",
    "starter/main.zig",
    "starter/build.zig.zon",
    "starter/README.md",
};

// Directory copies below would silently skip missing source files.
const required_files = sdk_files ++ [_][]const u8{
    "src/root.zig",
    "src/fonts/ui-400.bin",
    "src/fonts/ui-600.bin",
    "src/fonts/mono-400.bin",
    "src/fonts/mono-700.bin",
    "include/tidal.h",
    "include/tidal_app.h",
    "include/tidal_pixels.h",
    "bench/main.zig",
    "examples/review/model.zig",
};

// Git skips an ignored directory before it sees any rules inside it.
const gitignore =
    \\!/vendor/
    \\!/vendor/tidal/
    \\!/vendor/tidal/**/
    \\!/vendor/tidal/**/*.zig
    \\!/vendor/tidal/**/*.zig.zon
    \\!/vendor/tidal/**/*.md
    \\!/vendor/tidal/include/*.h
    \\!/vendor/tidal/examples/session.ms
    \\!/vendor/tidal/src/fonts/ui-400.bin
    \\!/vendor/tidal/src/fonts/ui-600.bin
    \\!/vendor/tidal/src/fonts/mono-400.bin
    \\!/vendor/tidal/src/fonts/mono-700.bin
    \\!/vendor/tidal/src/fonts/LICENSE-Inter.txt
    \\!/vendor/tidal/LICENSE
    \\!/vendor/tidal/NOTICE
    \\.zig-cache/
    \\zig-out/
    \\
;

fn invalidInput(path: []const u8, reason: []const u8) noreturn {
    std.debug.print("Cannot read {s} ({s}). Restore the SDK files.\n", .{ path, reason });
    std.process.exit(1);
}

fn requireFile(root: Dir, path: []const u8) void {
    const stat = root.statFile(path) catch |err| invalidInput(path, @errorName(err));
    if (stat.kind != .file) invalidInput(path, "expected a regular file");
    const file = root.openFile(path, .{}) catch |err| invalidInput(path, @errorName(err));
    file.close();
}

const source_dirs = [_]struct { path: []const u8, suffix: []const u8 }{
    .{ .path = "src", .suffix = ".zig" },
    .{ .path = "src/fonts", .suffix = ".bin" },
    .{ .path = "include", .suffix = ".h" },
    .{ .path = "bench", .suffix = ".zig" },
    .{ .path = "examples", .suffix = ".zig" },
    .{ .path = "examples/review", .suffix = ".zig" },
};

// Check the exact files we'll copy before reserving the project name.
// As in tools/zig_package.py, report links instead of silently omitting modules.
fn collectSources(arena: std.mem.Allocator, root: Dir) ![]const []const u8 {
    var paths = std.ArrayList([]const u8).init(arena);
    for (source_dirs) |group| {
        var dir = root.openDir(group.path, .{ .iterate = true }) catch |err| invalidInput(group.path, @errorName(err));
        defer dir.close();
        var it = dir.iterate();
        while (try it.next()) |entry| {
            if (!std.mem.endsWith(u8, entry.name, group.suffix)) continue;
            const name = try std.fmt.allocPrint(arena, "{s}/{s}", .{ group.path, entry.name });
            if (entry.kind == .sym_link) invalidInput(name, "expected a regular file, found a symbolic link");
            requireFile(root, name);
            try paths.append(name);
        }
    }
    return paths.items;
}

const Template = enum { counter, projects, compose, jobs };
const usage =
    \\Usage: zig build new -- NAME [--template counter|projects|compose|jobs]
    \\
    \\  counter   Tiny click and keyboard counter (default)
    \\  projects  Searchable project queue with a review dialog
    \\  jobs      Virtual list with 100,000 jobs and selection output
    \\  compose   Multiline editor with explicit submit and cancel
    \\
    \\NAME must be a new directory with an existing parent.
    \\Example: zig build new -- --template projects my-app
    \\
;

fn guide(template: Template) []const u8 {
    const body =
        \\Use Zig 0.14.1 in this directory. The first command tests the app
        \\without a terminal. The second starts the interactive UI.
        \\
        \\```sh
        \\zig build test
        \\zig build run
        \\```
        \\
        \\Edit [main.zig](main.zig) and its tests. Change `app_name` in
        \\[build.zig](build.zig) to rename the executable. Keep `vendor/tidal`
        \\with the project when moving it or sharing it. It contains the
        \\[offline SDK](vendor/tidal/README.md), [license](vendor/tidal/LICENSE),
        \\[notices](vendor/tidal/NOTICE) and
        \\[coding skill](vendor/tidal/skills/tidal-kit/SKILL.md).
        \\
    ;
    return switch (template) {
        .counter => "# Counter\n\nPress Enter or click to increment. Esc quits. Preview without a terminal\n" ++
            "with `zig build run -- --snapshot`.\n\n" ++ body,
        .projects => "# Projects\n\nType `invoice` and press Enter to review. Press Enter again to mark the\n" ++
            "item complete. Ctrl+Q quits and discards the changes. Preview without a\n" ++
            "terminal with `zig build run -- --snapshot 60 17` or export an SVG with\n" ++
            "`zig build run -- --svg 84 20 > projects.svg`.\n\n" ++ body,
        .jobs => "# Jobs\n\nJump to the last of 100,000 jobs with End. Enter prints its ID.\n" ++
            "Esc cancels. Preview the first page with `zig build run -- --snapshot`.\n" ++
            "For your own data, pipe ID, name and status separated by tabs to\n" ++
            "`zig build run -- --tsv`. Omit the header. Add `--snapshot` for CI.\n\n" ++ body,
        .compose => "# Compose\n\nEnter inserts a line. Ctrl+S submits the draft to stdout. Esc cancels.\n" ++
            "Preview a sample draft with `zig build run -- --snapshot`. Long lines\n" ++
            "scroll horizontally by default. Compare `zig build run -- --wrap=word --snapshot`\n" ++
            "with `zig build run -- --wrap=glyph --snapshot`. Omit `--snapshot` to edit.\n" ++
            "Soft wrapping adds no newlines to the submitted draft.\n\n" ++ body,
    };
}

fn fail(message: []const u8) noreturn {
    std.debug.print("{s}\n{s}", .{ message, usage });
    std.process.exit(1);
}

pub fn main() !void {
    const alloc = std.heap.page_allocator;
    const args = try std.process.argsAlloc(alloc);
    defer std.process.argsFree(alloc, args);
    var directory: ?[]const u8 = null;
    var choice: ?Template = null;
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        if (std.mem.eql(u8, arg, "--help") or std.mem.eql(u8, arg, "-h")) {
            try std.io.getStdOut().writeAll(usage);
            return;
        } else if (std.mem.eql(u8, arg, "--template")) {
            if (choice != null) fail("Specify --template only once.");
            i += 1;
            if (i == args.len) fail("Missing template name.");
            choice = std.meta.stringToEnum(Template, args[i]) orelse fail("Unknown template.");
        } else if (std.mem.startsWith(u8, arg, "-")) {
            fail("Unknown option. Prefix directory names starting with '-' with './'.");
        } else {
            if (directory != null or arg.len == 0) fail("Expected one directory.");
            directory = arg;
        }
    }
    const dest = directory orelse fail("Missing directory.");
    const template = choice orelse .counter;
    const root = std.fs.cwd();
    const source = switch (template) {
        .counter => "starter/main.zig",
        .projects => "examples/projects.zig",
        .jobs => "examples/jobs.zig",
        .compose => "examples/compose.zig",
    };
    // Check fixed inputs and source directories before making the destination.
    // An incomplete SDK should leave the name available for a retry.
    requireFile(root, source);
    for (required_files) |file| requireFile(root, file);
    var arena = std.heap.ArenaAllocator.init(alloc);
    defer arena.deinit();
    const files = try collectSources(arena.allocator(), root);

    // Keep destination paths out of Zig source, including mixed case and spaces.
    const build = try root.readFileAlloc(alloc, "starter/build.zig", 8192);
    defer alloc.free(build);
    const script = try std.mem.replaceOwned(u8, alloc, build, "counter", @tagName(template));
    defer alloc.free(script);
    if (template != .counter and std.mem.eql(u8, script, build)) return error.InvalidTemplate;
    const zon = try root.readFileAlloc(alloc, "starter/build.zig.zon", 8192);
    defer alloc.free(zon);
    const local = try std.mem.replaceOwned(u8, alloc, zon, ".path = \"..\"", ".path = \"vendor/tidal\"");
    defer alloc.free(local);
    if (std.mem.eql(u8, local, zon)) return error.InvalidTemplate;
    const manifest = try std.mem.replaceOwned(u8, alloc, local, "\"main.zig\"", "\"main.zig\", \"vendor/tidal\", \"README.md\", \".gitignore\"");
    defer alloc.free(manifest);
    if (std.mem.eql(u8, manifest, local)) return error.InvalidTemplate;
    // Exclusive creation also rejects an existing empty directory.
    root.makeDir(dest) catch |err| switch (err) {
        error.PathAlreadyExists => fail("Destination already exists."),
        error.FileNotFound => fail("Parent directory does not exist."),
        else => return err,
    };
    var project = try root.openDir(dest, .{});
    defer project.close();
    try root.copyFile(source, project, "main.zig", copy_options);
    try project.writeFile(.{ .sub_path = "README.md", .data = guide(template) });
    try project.writeFile(.{ .sub_path = "build.zig", .data = script });
    try project.writeFile(.{ .sub_path = "build.zig.zon", .data = manifest });
    try project.writeFile(.{ .sub_path = ".gitignore", .data = gitignore });

    try project.makePath("vendor/tidal");
    var sdk = try project.openDir("vendor/tidal", .{});
    defer sdk.close();
    for (source_dirs) |group| try sdk.makePath(group.path);
    for (files) |file| try root.copyFile(file, sdk, file, copy_options);
    try sdk.makeDir("starter");
    try sdk.makeDir("tools");
    try sdk.makePath("skills/tidal-kit");
    for (sdk_files) |file| try root.copyFile(file, sdk, file, copy_options);
    try root.copyFile("starter/README.md", sdk, "README.md", copy_options);
    std.debug.print("Created {s} in {s}. From that directory run zig build test, then zig build run. Edit main.zig to customize the app.\n", .{ @tagName(template), dest });
}
