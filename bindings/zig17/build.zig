const std = @import("std");

fn sdkDirectory(target: std.Target) []const u8 {
    const arch = target.cpu.arch;
    const os = target.os.tag;
    if (os == .linux and target.abi == .gnu) {
        if (arch == .x86_64) return "../../dist/linux-x64";
        if (arch == .aarch64) return "../../dist/linux-arm64";
    }
    if (os == .macos and arch == .aarch64) return "../../dist/macos-arm64";
    std.process.fatal("unsupported Tidal SDK target {t}-{t}-{t}. Use x86_64-linux-gnu, aarch64-linux-gnu or aarch64-macos.", .{ arch, os, target.abi });
}

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const sdk = b.option(std.Build.LazyPath, "sdk", "Native SDK containing include/ and lib/") orelse
        b.path(sdkDirectory(target.result));

    const header = b.addTranslateC(.{
        .root_source_file = sdk.path(b, "include/tidal.h"),
        .target = target,
        .optimize = optimize,
    });
    const tidal = b.addModule("tidal", .{
        .root_source_file = b.path("tidal.zig"),
        .target = target,
        .optimize = optimize,
    });
    tidal.addImport("c", header.createModule());
    tidal.addObjectFile(sdk.path(b, "lib/libtidal_static.a"));

    const test_step = b.step("test", "Run headless tests");
    for ([_]struct { name: []const u8, file: []const u8, step: []const u8, help: []const u8 }{
        .{ .name = "counter", .file = "main.zig", .step = "run", .help = "Run the counter in a terminal" },
        .{ .name = "projects", .file = "projects.zig", .step = "projects", .help = "Search for a project" },
        .{ .name = "compose", .file = "compose.zig", .step = "compose", .help = "Edit a multiline draft" },
        .{ .name = "jobs", .file = "jobs.zig", .step = "jobs", .help = "Browse a virtual list" },
    }) |example| {
        const main = b.createModule(.{
            .root_source_file = b.path(example.file),
            .target = target,
            .optimize = optimize,
        });
        main.addImport("tidal", tidal);
        const exe = b.addExecutable(.{ .name = example.name, .root_module = main });
        b.installArtifact(exe);

        const tests = b.addTest(.{ .root_module = main });
        test_step.dependOn(&b.addRunArtifact(tests).step);
        const run = b.addRunArtifact(exe);
        run.stdio = .inherit;
        if (!std.mem.eql(u8, example.step, "run")) run.addPassthruArgs();
        const step = b.step(example.step, example.help);
        step.dependOn(&run.step);
    }
}
