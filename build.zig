const std = @import("std");
pub fn build(b: *std.Build) void {
    // These releases have different build and I/O APIs. Give a useful
    // diagnostic before trying to instantiate the build graph.
    const builtin = @import("builtin");
    const version = builtin.zig_version;
    if (comptime version.major != 0 or version.minor != 14 or version.patch < 1)
        @compileError("Tidal Kit 2.0 targets Zig 0.14.1. Found " ++ builtin.zig_version_string ++ ". Select Zig 0.14.1 and check zig version.");
    const target = b.standardTargetOptions(.{});
    const opt = b.standardOptimizeOption(.{});
    const windows = target.result.os.tag == .windows;
    const macos = target.result.os.tag == .macos;
    const mod = b.addModule("tidal", .{ .root_source_file = b.path("src/root.zig"), .target = target, .optimize = opt });
    if (macos) mod.link_libc = true;
    const scaffold = b.addExecutable(.{ .name = "tidal-new", .root_source_file = b.path("tools/new.zig"), .target = b.graph.host, .optimize = .Debug });
    const create = b.addRunArtifact(scaffold);
    create.setCwd(b.path("."));
    if (b.args) |args| create.addArgs(args);
    b.step("new", "Create an offline Zig app with NAME [--template counter|projects|compose|jobs]").dependOn(&create.step);

    const filters = b.option([]const []const u8, "test-filter", "Run tests matching any substring (repeatable)") orelse &.{};
    const tests = b.addTest(.{ .root_module = mod, .filters = filters });
    const check = b.step("test", "Run library tests");
    addTestRun(b, check, tests, filters);
    const api = b.addObject(.{ .name = "tidal-api", .root_module = mod });
    // Zig 0.14.1 can start collecting documentation sources before it has
    // written this target's builtin.zig on a cold cache. Check the same
    // object module first, without emitting a binary.
    const api_check = b.addObject(.{ .name = "tidal-api-check", .root_module = mod });
    api.step.dependOn(&api_check.step);
    const docs = b.addInstallDirectory(.{ .source_dir = api.getEmittedDocs(), .install_dir = .prefix, .install_subdir = "docs" });
    b.step("docs", "Generate searchable Zig API documentation").dependOn(&docs.step);
    const native = b.step("native", "Build shared library and C header");
    const pixel = b.step("pixels", "Build optional native and WebAssembly pixel renderers");
    b.getInstallStep().dependOn(native);
    native.dependOn(&b.addInstallHeaderFile(b.path("include/tidal.h"), "tidal.h").step);
    native.dependOn(&b.addInstallHeaderFile(b.path("include/tidal_app.h"), "tidal_app.h").step);
    pixel.dependOn(&b.addInstallHeaderFile(b.path("include/tidal_pixels.h"), "tidal_pixels.h").step);
    if (target.result.os.tag == .linux) {
        installLinuxShared(b, native, target, opt, "tidal", "src/ffi.zig");
        installLinuxShared(b, pixel, target, opt, "tidal_pixels", "src/pixel_ffi.zig");
    } else {
        const lib = b.addSharedLibrary(.{ .name = "tidal", .root_source_file = b.path("src/ffi.zig"), .target = target, .optimize = opt, .strip = opt != .Debug });
        if (macos) lib.linkLibC();
        if (windows) lib.linkSystemLibrary("kernel32");
        native.dependOn(&b.addInstallArtifact(lib, .{}).step);
        const px = b.addSharedLibrary(.{ .name = "tidal_pixels", .root_source_file = b.path("src/pixel_ffi.zig"), .target = target, .optimize = opt, .strip = opt != .Debug });
        pixel.dependOn(&b.addInstallArtifact(px, .{}).step);
    }
    staticLibraries(b, target, opt);

    const wasm = b.addExecutable(.{ .name = "tidal", .root_source_file = b.path("src/ffi.zig"), .target = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .freestanding }), .optimize = .ReleaseSafe, .strip = true });
    wasm.entry = .disabled;
    wasm.rdynamic = true;
    const wasm_file = b.addInstallFile(wasm.getEmittedBin(), "lib/tidal.wasm");
    b.getInstallStep().dependOn(&wasm_file.step);
    b.step("wasm", "Build the portable renderer").dependOn(&wasm_file.step);
    const web = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .freestanding });
    const surf = b.addExecutable(.{ .name = "pixel", .root_source_file = b.path("src/pixel_ffi.zig"), .target = web, .optimize = .ReleaseSafe, .strip = true });
    surf.entry = .disabled;
    surf.rdynamic = true;
    pixel.dependOn(&b.addInstallFile(surf.getEmittedBin(), "lib/pixel.wasm").step);
    inline for (.{ "studio", "demo", "inspect" }) |name| {
        const player = b.addExecutable(.{
            .name = name,
            .root_source_file = b.path("examples/" ++ name ++ "_web.zig"),
            .target = web,
            .optimize = .ReleaseSafe,
            .strip = true,
        });
        player.entry = .disabled;
        player.rdynamic = true;
        player.stack_size = 1024 * 1024;
        player.root_module.addImport("tidal", b.createModule(.{ .root_source_file = b.path("src/root.zig"), .target = web, .optimize = .ReleaseSafe }));
        b.step(name ++ "-web", "Build the offline " ++ name ++ " player").dependOn(&b.addInstallFile(player.getEmittedBin(), "lib/" ++ name ++ ".wasm").step);
    }
    // Step name, source, installed by apps, help text.
    const examples = .{
        .{ "hello", "examples/hello.zig", false, "Draw text and a progress bar" },
        .{ "projects", "examples/projects.zig", true, "Search projects and browse a responsive detail view" },
        .{ "coast", "examples/coast.zig", false, "Inspect an animated half-block seascape" },
        .{ "tour", "examples/tour.zig", false, "Replay the Projects example as a self-contained SVG" },
        .{ "commands", "examples/commands.zig", true, "Find and preview actions in a command palette" },
        .{ "jobs", "examples/jobs.zig", true, "Pick from 100,000 jobs with a virtual list" },
        .{ "preferences", "examples/preferences.zig", true, "Edit a JSON notification profile and review before printing" },
        .{ "scroll-form", "examples/scroll_form.zig", true, "Edit a short form with a pinned action row" },
        .{ "gallery", "examples/gallery.zig", true, "Explore widgets, forms and virtual lists" },
        .{ "files", "examples/files.zig", true, "Browse files and directories" },
        .{ "editor", "examples/editor.zig", true, "Edit a UTF-8 file" },
        .{ "logs", "examples/logs.zig", true, "Filter log files and inspect error summaries" },
        .{ "sheet", "examples/sheet.zig", true, "Browse and select CSV or TSV ranges" },
        .{ "timings", "examples/timings.zig", true, "Find slow frames and inspect a selected time range" },
        .{ "plot", "examples/plot.zig", true, "Plot irregular CSV measurements and export a zoomed range" },
        .{ "meter", "examples/meter.zig", true, "Copy a pipeline unchanged and meter progress on stderr" },
        .{ "easing", "examples/easing.zig", true, "Drag timing curve handles, preview motion and export CSS" },
        .{ "palette", "examples/palette.zig", true, "Edit and export a theme with RGB and xterm contrast checks" },
        .{ "changes", "examples/changes.zig", true, "Review a unified patch from a pipe or a sample" },
        .{ "review", "examples/review.zig", true, "Review changes in a Git repository" },
        .{ "compose", "examples/compose.zig", true, "Edit a multiline message and return it to a pipeline" },
        .{ "choose", "examples/choose.zig", true, "Select a line interactively from piped UTF-8 input" },
        .{ "worker", "examples/worker.zig", true, "Hash a file in the background with wake notifications" },
        .{ "stream", "examples/stream.zig", true, "Follow streaming input with bounded background work" },
        .{ "demo", "examples/demo.zig", true, "Try animation and text input" },
        .{ "studio", "examples/studio.zig", true, "Adjust a live animated landscape" },
        .{ "inspect", "examples/inspect.zig", true, "Compare PNG screenshots, zoom into changes and export a difference mask" },
        .{ "contact-sheet", "examples/contact.zig", true, "Browse PNG thumbnails and print selected paths" },
        .{ "hybrid", "examples/hybrid.zig", true, "Switch between cell and pixel rendering" },
        .{ "film", "examples/studio_film.zig", false, "Export landscape frames" },
        .{ "bench", "bench/main.zig", false, "Measure cell renderer performance" },
        .{ "bench-data", "bench/data.zig", false, "Measure virtualized data views on large inputs" },
        .{ "bench-layers", "bench/layers.zig", false, "Compare image resampling with a frozen cell layer" },
        .{ "soak", "bench/soak.zig", false, "Stress test resizing and rendering" },
    };
    const check_apps = b.step("test-apps", "Run standalone application tests");
    const apps = b.step("apps", "Install standalone applications (all by default)");
    const run_tests = selectApps(b, check_apps, "test-app", examples);
    const install_apps = selectApps(b, apps, "app", examples);
    inline for (examples, 0..) |entry, i| {
        const review = comptime std.mem.eql(u8, entry[0], "review");
        const exe = b.addExecutable(.{ .name = if (review) "tidal-review" else entry[0], .root_source_file = b.path(entry[1]), .target = target, .optimize = opt, .strip = opt != .Debug });
        exe.root_module.addImport("tidal", mod);
        if (macos) exe.linkLibC();
        if (windows) exe.linkSystemLibrary("kernel32");
        if (run_tests[i]) {
            const cases = b.addTest(.{ .name = "test-" ++ entry[0], .root_module = exe.root_module, .filters = filters });
            addTestRun(b, check_apps, cases, filters);
        }
        if (entry[2]) {
            const install = b.addInstallArtifact(exe, .{});
            if (install_apps[i]) apps.dependOn(&install.step);
            if (review) b.step("install-review", "Install only tidal-review").dependOn(&install.step);
            if (comptime std.mem.eql(u8, entry[0], "demo")) b.getInstallStep().dependOn(&install.step);
        }
        const run = b.addRunArtifact(exe);
        if (b.args) |args| run.addArgs(args);
        b.step(entry[0], entry[3]).dependOn(&run.step);
    }
}

// Validate the whole list before wiring any selected dependencies. An invalid
// option fails only its own step and cannot leave a partial installation.
fn selectApps(b: *std.Build, step: *std.Build.Step, comptime option: []const u8, comptime examples: anytype) [examples.len]bool {
    const testing = comptime std.mem.eql(u8, option, "test-app");
    const requested = b.option([]const []const u8, option, if (testing)
        "Limit test-apps to these application steps (repeatable)"
    else
        "Limit apps to these application steps (repeatable)") orelse &.{};
    const matched = b.allocator.alloc(bool, requested.len) catch @panic("OOM");
    @memset(matched, false);
    var selected: [examples.len]bool = @splat(false);
    comptime var choices: []const u8 = "";
    inline for (examples, 0..) |entry, i| {
        if (comptime entry[2] or (testing and std.mem.eql(u8, entry[0], "coast"))) {
            choices = choices ++ " " ++ entry[0];
            selected[i] = requested.len == 0;
            for (requested, matched) |name, *found| {
                if (std.mem.eql(u8, name, entry[0])) {
                    found.* = true;
                    selected[i] = true;
                }
            }
        }
    }
    for (requested, matched) |name, found| {
        if (found) continue;
        const reason = if (!testing and std.mem.eql(u8, name, "coast"))
            "-Dapp=coast is not installable. Use zig build coast or zig build test-apps -Dtest-app=coast."
        else
            b.fmt("Unknown -D" ++ option ++ "={s}. Choose from:" ++ choices, .{name});
        step.dependOn(&b.addFail(reason).step);
        @memset(&selected, false);
    }
    return selected;
}

fn addTestRun(b: *std.Build, suite: *std.Build.Step, artifact: *std.Build.Step.Compile, filters: []const []const u8) void {
    const run = b.addRunArtifact(artifact);
    if (filters.len != 0) {
        // Zig keeps anonymous import tests even if a filter matches no
        // names. Always query the filtered runner, including on cache hits.
        // Compilation and all unfiltered runs keep their normal cache.
        run.has_side_effects = true;
        suite.makeFn = requireNamedTest;
    }
    suite.dependOn(&run.step);
}

fn requireNamedTest(suite: *std.Build.Step, _: std.Build.Step.MakeOptions) !void {
    for (suite.dependencies.items) |step| {
        const run = step.cast(std.Build.Step.Run) orelse continue;
        const meta = run.cached_test_metadata orelse continue;
        for (0..meta.names.len) |i| {
            const name = meta.testName(@intCast(i));
            if (std.mem.indexOf(u8, name, ".test.") != null) return;
        }
    }
    return suite.fail("{s}: no named tests matched -Dtest-filter. Try a shorter substring or omit the filter.", .{suite.name});
}

fn staticLibraries(b: *std.Build, target: std.Build.ResolvedTarget, opt: std.builtin.OptimizeMode) void {
    const static = b.step("native-static", "Build static terminal and pixel libraries with C headers");
    const core = b.addStaticLibrary(.{
        .name = "tidal_static",
        .root_module = picModule(b, target, opt, "src/ffi.zig"),
    });
    core.bundle_compiler_rt = true;
    core.installHeader(b.path("include/tidal.h"), "tidal.h");
    core.installHeader(b.path("include/tidal_app.h"), "tidal_app.h");

    // Keep the rasterizer and fonts out of cell-only binaries.
    const pixels = picModule(b, target, opt, "src/pixel_ffi.zig");
    if (target.result.os.tag == .windows) {
        // Zig 0.14.1's bundled compiler_rt has keyless .xdata COMDATs
        // rejected by MSVC (LNK1143). Compile the same runtime as one
        // ordinary object without per-function sections. Keep only one
        // copy in the archive for MinGW clients using both APIs.
        const rt_path = b.graph.zig_lib_directory.join(b.allocator, &.{"compiler_rt.zig"}) catch @panic("OOM");
        const runtime = b.addObject(.{
            .name = "compiler_rt",
            .root_module = b.createModule(.{
                .root_source_file = .{ .cwd_relative = rt_path },
                .target = target,
                .optimize = .ReleaseSmall,
                .strip = true,
            }),
        });
        runtime.bundle_compiler_rt = false;
        core.bundle_compiler_rt = false;
        core.addObject(runtime);
        const raster = b.addObject(.{ .name = "tidal_pixels", .root_module = pixels });
        raster.bundle_compiler_rt = false;
        core.addObject(raster);
        core.linkSystemLibrary("kernel32");
        core.installHeader(b.path("include/tidal_pixels.h"), "tidal_pixels.h");
    } else {
        const raster = b.addStaticLibrary(.{ .name = "tidal_pixels_static", .root_module = pixels });
        raster.bundle_compiler_rt = true;
        if (target.result.os.tag == .macos) {
            core.linkLibC();
            raster.linkLibC();
        }
        raster.installHeader(b.path("include/tidal_pixels.h"), "tidal_pixels.h");
        static.dependOn(&b.addInstallArtifact(raster, .{}).step);
    }
    static.dependOn(&b.addInstallArtifact(core, .{}).step);
}

fn picModule(b: *std.Build, target: std.Build.ResolvedTarget, opt: std.builtin.OptimizeMode, path: []const u8) *std.Build.Module {
    return b.createModule(.{
        .root_source_file = b.path(path),
        .target = target,
        .optimize = opt,
        .strip = opt != .Debug,
        .pic = true,
    });
}

// v2.0.0 clients may import Zig's weak runtime symbols (floor, __udivti3,
// etc.) without an explicit dependency on a system library. Keep them
// linkable, but bind calls inside each DSO locally. Otherwise glibc can
// resolve calls to unrelocated libm IFUNCs before main. Protected symbols
// also break non-PIE clients taking &floor. Zig 0.14.1's Compile step
// doesn't expose -Bsymbolic-functions, so pass a PIC archive to Zig's LLD.
fn installLinuxShared(
    b: *std.Build,
    step: *std.Build.Step,
    target: std.Build.ResolvedTarget,
    opt: std.builtin.OptimizeMode,
    base: []const u8,
    source: []const u8,
) void {
    // Keep .Lib mode for the host environment in src/environment.zig.
    const archive = b.addStaticLibrary(.{ .name = base, .root_module = picModule(b, target, opt, source) });
    archive.bundle_compiler_rt = true;
    archive.bundle_ubsan_rt = true;
    const name = b.fmt("lib{s}.so", .{base});
    const link = b.addSystemCommand(&.{ b.graph.zig_exe, "ld.lld", "-shared", "-soname", name });
    link.addArgs(&.{ "--gc-sections", "--eh-frame-hdr", "--hash-style=both", "-z", "now", "-z", "relro", "-Bsymbolic-functions" });
    if (opt != .Debug) link.addArg("--strip-all");
    link.addArg("--whole-archive");
    link.addFileArg(archive.getEmittedBin());
    link.addArg("-o");
    step.dependOn(&b.addInstallLibFile(link.addOutputFileArg(name), name).step);
}
