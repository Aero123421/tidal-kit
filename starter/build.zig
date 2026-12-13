const std = @import("std");
const app_name = "counter";

pub fn build(b: *std.Build) void {
    // These releases have different build and I/O APIs. Give a useful
    // diagnostic before trying to instantiate the build graph.
    const builtin = @import("builtin");
    const version = builtin.zig_version;
    if (comptime version.major != 0 or version.minor != 14 or version.patch < 1)
        @compileError("Tidal Kit 2.0 targets Zig 0.14.1. Found " ++ builtin.zig_version_string ++ ". Select Zig 0.14.1 and check zig version.");
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const dep = b.dependency("tidal", .{ .target = target, .optimize = optimize });
    const exe = b.addExecutable(.{ .name = app_name, .root_source_file = b.path("main.zig"), .target = target, .optimize = optimize, .strip = optimize != .Debug });
    exe.root_module.addImport("tidal", dep.module("tidal"));
    if (target.result.os.tag == .macos) exe.linkLibC();
    const tests = b.addTest(.{ .root_module = exe.root_module });
    b.step("test", "Check the app without opening a terminal").dependOn(&b.addRunArtifact(tests).step);
    b.installArtifact(exe);
    const run = b.addRunArtifact(exe);
    if (b.args) |args| run.addArgs(args);
    b.step("run", "Run " ++ app_name).dependOn(&run.step);
}
