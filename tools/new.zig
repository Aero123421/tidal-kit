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
    \\/dist/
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

fn collectDir(paths: *std.ArrayList([]const u8), root: Dir, path: []const u8, suffix: []const u8, recursive: bool) !void {
    var dir = root.openDir(path, .{ .iterate = true }) catch |err| invalidInput(path, @errorName(err));
    defer dir.close();
    var it = dir.iterate();
    while (try it.next()) |entry| {
        const nested = recursive and entry.kind == .directory;
        if (nested) {
            if (entry.name[0] == '.' or std.mem.eql(u8, entry.name, "node_modules") or std.mem.eql(u8, entry.name, "zig-out")) continue;
        } else if (!std.mem.endsWith(u8, entry.name, suffix)) continue;
        const name = try std.fmt.allocPrint(paths.allocator, "{s}/{s}", .{ path, entry.name });
        if (nested) {
            try collectDir(paths, root, name, suffix, true);
            continue;
        }
        if (entry.kind == .sym_link) invalidInput(name, "expected a regular file, found a symbolic link");
        requireFile(root, name);
        try paths.append(name);
    }
}

// Validate the collected set, not just the checkout. A directory walk alone
// cannot tell us if a module imported by another module has gone missing.
fn checkModules(arena: std.mem.Allocator, root: Dir, paths: []const []const u8) !void {
    var included = std.StringHashMap(void).init(arena);
    for (paths) |path| try included.put(path, {});
    for (paths) |path| {
        if (!std.mem.startsWith(u8, path, "src/") or !std.mem.endsWith(u8, path, ".zig")) continue;
        const text = root.readFileAllocOptions(arena, path, std.math.maxInt(usize), null, 1, 0) catch |err| invalidInput(path, @errorName(err));
        var tokens = std.zig.Tokenizer.init(text);
        while (true) {
            const token = tokens.next();
            if (token.tag == .eof) break;
            if (token.tag != .builtin) continue;
            const builtin = text[token.loc.start..token.loc.end];
            const embed = std.mem.eql(u8, builtin, "@embedFile");
            if (!embed and !std.mem.eql(u8, builtin, "@import")) continue;
            if (tokens.next().tag != .l_paren) continue;
            const arg = tokens.next();
            if (arg.tag != .string_literal or tokens.next().tag != .r_paren) continue;
            const file = text[arg.loc.start + 1 .. arg.loc.end - 1];
            if (!embed and !std.mem.endsWith(u8, file, ".zig")) continue;
            const name = try std.fs.path.resolvePosix(arena, &.{ std.fs.path.dirnamePosix(path).?, file });
            if (!included.contains(name)) invalidInput(name, try std.fmt.allocPrint(arena, "required by {s}", .{path}));
        }
    }
}

fn collectSources(arena: std.mem.Allocator, root: Dir) ![]const []const u8 {
    var paths = std.ArrayList([]const u8).init(arena);
    for (source_dirs) |group| {
        try collectDir(&paths, root, group.path, group.suffix, std.mem.eql(u8, group.path, "src"));
    }
    try checkModules(arena, root, paths.items);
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
    const start =
        \\Use Zig 0.14.1 in this directory. Run these checks without a terminal.
        \\
        \\```sh
        \\zig build test
        \\zig build run -- --snapshot
    ;
    const edit =
        \\
        \\```
        \\
        \\## Make a first change
        \\
        \\
    ;
    const shell =
        \\
        \\
        \\## Capture an ID in a shell
        \\
        \\Run this in a foreground terminal on Linux or macOS. Enter prints the selected ID.
        \\Esc leaves the variable empty.
        \\
        \\```sh
        \\zig build install
        \\if picked=$(printf 'ci.84\tBuild\tready\n' | ./zig-out/bin/jobs --tsv) && [ -n "$picked" ]; then
        \\    printf 'Picked %s\n' "$picked"
        \\fi
        \\```
        \\
        \\Use the explicit path because Bash has a built-in `jobs` command.
        \\To run the picker by name on `PATH`, set `app_name` in `build.zig` to `"pick-ci"` and run
        \\`zig build install` again. Check the new name with `./zig-out/bin/pick-ci --help`.
    ;
    const finish =
        \\
        \\
        \\Repeat both commands to check your edit. Run `zig build run` in a terminal
        \\to interact. Change `app_name` in [build.zig](build.zig) to rename the executable.
        \\Keep `vendor/tidal` with the project when moving it or sharing it. It contains
        \\the [offline SDK](vendor/tidal/README.md), [license](vendor/tidal/LICENSE),
        \\[notices](vendor/tidal/NOTICE) and [coding skill](vendor/tidal/skills/tidal-kit/SKILL.md).
        \\
        \\If you split `main.zig` into files, add each new source file or directory
        \\to `.paths` in [build.zig.zon](build.zig.zon). For example, include
        \\`"theme.zig"` or `"src"` so that `zig fetch` keeps those imports.
        \\
    ;
    return switch (template) {
        .counter => "# Counter\n\nPress Enter or click to increment. Esc quits.\n\n" ++ start ++ edit ++
            "In [main.zig](main.zig), replace `カウント` with `Attempts` in the label and\n" ++
            "all three test expectations. Keep the spaces before the number.\n\n" ++
            "For a light background, replace `ui.widgets.Theme{}` with `ui.design.preset(.paper)`.\n" ++
            "The text preview stays the same. Run `zig build run` to see the colors." ++ finish,
        .projects => "# Projects\n\nType `invoice` and press Enter to review. Press Enter again to mark the\n" ++
            "item complete. Ctrl+Q quits and discards the changes. Export an SVG with\n" ++
            "`zig build run -- --svg 84 20 > projects.svg`.\n\n" ++ start ++ " 60 17" ++ edit ++
            "In [main.zig](main.zig), change `.percent = 85` for Release notes to\n" ++
            "`.percent = 75`. Change the test expectation from `In review  85%` to `In review  75%`." ++ finish,
        .jobs => "# Jobs\n\nJump to the last of 100,000 jobs with End. Enter prints its ID.\n" ++
            "Esc cancels. For your own data, pipe ID, name and status separated by tabs to\n" ++
            "`zig build run -- --tsv`. Omit the header. Add `--snapshot` for CI.\n\n" ++ start ++ edit ++
            "In [main.zig](main.zig), replace `Build API` with `Build CLI` in the sample names\n" ++
            "and in the test for the first row. The preview should show `#000001 Build CLI`." ++ finish ++ shell ++ "\n",
        .compose => "# Compose\n\nEnter inserts a line. Ctrl+S submits the draft. Esc cancels.\n" ++
            "Long lines scroll horizontally by default. Compare `zig build run -- --wrap=word --snapshot`\n" ++
            "with `zig build run -- --wrap=glyph --snapshot`. Soft wrapping adds no newlines.\n\n" ++ start ++ edit ++
            "In [main.zig](main.zig), change the panel title from `Compose` to `Draft` and\n" ++
            "update `screen.expectContains(\"Compose\")` to check for `Draft`." ++ finish,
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
    for (files) |file| {
        try sdk.makePath(std.fs.path.dirnamePosix(file).?);
        try root.copyFile(file, sdk, file, copy_options);
    }
    try sdk.makeDir("starter");
    try sdk.makeDir("tools");
    try sdk.makePath("skills/tidal-kit");
    for (sdk_files) |file| try root.copyFile(file, sdk, file, copy_options);
    try root.copyFile("starter/README.md", sdk, "README.md", copy_options);
    std.debug.print("Created {s} in {s}. From that directory run zig build test, then zig build run. Edit main.zig to customize the app.\n", .{ @tagName(template), dest });
}
