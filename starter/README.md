# Tidal for Zig

Use Zig 0.14.1. This source dependency includes the rendering engine, the native examples, a counter project and the standard-library tests. It has no runtime package manager dependencies.

From the extracted package directory, run `zig build test test-apps` or `zig build docs`. In the `starter` directory run `zig build run -Doptimize=ReleaseSafe`. Press Enter or click to increment, Esc to leave.

For an existing project, unpack the package into `vendor/tidal` (with `build.zig` directly inside). Add `.tidal = .{ .path = "vendor/tidal" }` to the dependencies in your `build.zig.zon`. Use the following in your build function.

```zig
const dep = b.dependency("tidal", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("tidal", dep.module("tidal"));
```

Import with `const ui = @import("tidal");`. See `starter/main.zig` and `starter/build.zig`. Use `.standalone = true` only when your application owns the process and terminal. The plain renderer does not require a TTY.

Tidal is MIT licensed. Retain LICENSE and NOTICE when redistributing. Inter font data has a separate license under src/fonts.
