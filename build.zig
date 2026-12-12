const std = @import("std");
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const opt = b.standardOptimizeOption(.{});
    const windows = target.result.os.tag == .windows;
    const macos = target.result.os.tag == .macos;
    const mod = b.addModule("tidal", .{ .root_source_file = b.path("src/root.zig"), .target = target, .optimize = opt });
    if (macos) mod.link_libc = true;
    const tests = b.addTest(.{ .root_module = mod });
    const check = b.step("test", "Run library tests");
    check.dependOn(&b.addRunArtifact(tests).step);
    const api = b.addObject(.{ .name = "tidal-api", .root_module = mod });
    const docs = b.addInstallDirectory(.{ .source_dir = api.getEmittedDocs(), .install_dir = .prefix, .install_subdir = "docs" });
    b.step("docs", "Generate searchable Zig API documentation").dependOn(&docs.step);
    const lib = b.addSharedLibrary(.{ .name = "tidal", .root_source_file = b.path("src/ffi.zig"), .target = target, .optimize = opt, .strip = opt != .Debug });
    lib.installHeader(b.path("include/tidal.h"), "tidal.h");
    const native = b.addInstallArtifact(lib, .{});
    b.getInstallStep().dependOn(&native.step);
    b.step("native", "Build shared library and C header").dependOn(&native.step);
    const wasm = b.addExecutable(.{ .name = "tidal", .root_source_file = b.path("src/ffi.zig"), .target = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .freestanding }), .optimize = .ReleaseSafe, .strip = true });
    wasm.entry = .disabled;
    wasm.rdynamic = true;
    const wasm_file = b.addInstallFile(wasm.getEmittedBin(), "lib/tidal.wasm");
    b.getInstallStep().dependOn(&wasm_file.step);
    b.step("wasm", "Build the portable renderer").dependOn(&wasm_file.step);
    const px = b.addSharedLibrary(.{ .name = "tidal_pixels", .root_source_file = b.path("src/pixel_ffi.zig"), .target = target, .optimize = opt, .strip = opt != .Debug });
    px.installHeader(b.path("include/tidal_pixels.h"), "tidal_pixels.h");
    const pixel = b.step("pixels", "Build optional native and WebAssembly pixel renderers");
    pixel.dependOn(&b.addInstallArtifact(px, .{}).step);
    const web = b.resolveTargetQuery(.{ .cpu_arch = .wasm32, .os_tag = .freestanding });
    const surf = b.addExecutable(.{ .name = "pixel", .root_source_file = b.path("src/pixel_ffi.zig"), .target = web, .optimize = .ReleaseSafe, .strip = true });
    surf.entry = .disabled;
    surf.rdynamic = true;
    pixel.dependOn(&b.addInstallFile(surf.getEmittedBin(), "lib/pixel.wasm").step);
    const studio = b.addExecutable(.{ .name = "studio", .root_source_file = b.path("examples/studio_web.zig"), .target = web, .optimize = .ReleaseSafe, .strip = true });
    studio.entry = .disabled;
    studio.rdynamic = true;
    studio.stack_size = 1024 * 1024;
    studio.root_module.addImport("tidal", b.createModule(.{ .root_source_file = b.path("src/root.zig"), .target = web, .optimize = .ReleaseSafe }));
    b.step("studio-web", "Build the Studio Wasm demo").dependOn(&b.addInstallFile(studio.getEmittedBin(), "lib/studio.wasm").step);
    const check_apps = b.step("test-apps", "Run standalone application tests");
    const apps = b.step("apps", "Build all standalone applications");
    inline for (.{ .{ "demo", "examples/demo.zig", true }, .{ "studio", "examples/studio.zig", true }, .{ "film", "examples/studio_film.zig", false }, .{ "hybrid", "examples/hybrid.zig", true }, .{ "hello", "examples/hello.zig", false }, .{ "bench", "bench/main.zig", false }, .{ "soak", "bench/soak.zig", false }, .{ "editor", "examples/editor.zig", true }, .{ "monitor", "examples/monitor.zig", true }, .{ "gallery", "examples/gallery.zig", true }, .{ "momus", "examples/momus.zig", true } }) |entry| {
        const exe = b.addExecutable(.{ .name = entry[0], .root_source_file = b.path(entry[1]), .target = target, .optimize = opt, .strip = opt != .Debug });
        exe.root_module.addImport("tidal", mod);
        if (macos) exe.linkLibC();
        if (windows) exe.linkSystemLibrary("kernel32");
        if (entry[2]) {
            const cases = b.addTest(.{ .name = "test-" ++ entry[0], .root_module = exe.root_module });
            check_apps.dependOn(&b.addRunArtifact(cases).step);
            const install = b.addInstallArtifact(exe, .{});
            apps.dependOn(&install.step);
            if (comptime std.mem.eql(u8, entry[0], "demo")) b.getInstallStep().dependOn(&install.step);
        }
        const run = b.addRunArtifact(exe);
        if (b.args) |args| run.addArgs(args);
        b.step(entry[0], "Run " ++ entry[0]).dependOn(&run.step);
    }
}
