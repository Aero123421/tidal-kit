const std = @import("std");
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const dep = b.dependency("tidal", .{ .target = target, .optimize = optimize });
    const exe = b.addExecutable(.{ .name = "counter", .root_source_file = b.path("main.zig"), .target = target, .optimize = optimize, .strip = optimize != .Debug });
    exe.root_module.addImport("tidal", dep.module("tidal"));
    if (target.result.os.tag == .macos) exe.linkLibC();
    b.installArtifact(exe);
    b.step("run", "Run counter").dependOn(&b.addRunArtifact(exe).step);
}
