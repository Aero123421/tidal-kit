# Tidal Kit for Zig

Use Zig 0.14.1. Run these commands from the SDK root in a checkout or an extracted Zig source archive. No external dependencies or network access are required.

```sh
zig build new -- my-app --template projects
cd my-app
zig build test
zig build run
```

Type `invoice` to filter the projects. Press Enter to review the selection, then Enter again to mark it complete. Esc cancels a review or clears a filter. Uppercase Q quits. Changes last for this session. Edit the `projects` array and the matching tests in `main.zig`. Run `zig build test install` without a terminal to check the app and produce `zig-out/bin/projects` (`.exe` on Windows).

For offline previews, use `zig build run -- --snapshot 60 17` or `zig build run -- --svg 84 20 > projects.svg` in your new Projects app. Both commands read the same initial cell grid as the interactive app.

For a multiline input example use `zig build new -- notes --template compose`. Enter adds a line. Ctrl+S outputs the text after the terminal closes. Esc cancels. Run `zig build run -- --snapshot` to read a sample draft without a terminal.

For a large queue use `zig build new -- queue --template jobs`. In the new app, run `zig build run -- --snapshot` for an 80 × 12 preview or `zig build run` to browse 100,000 sample jobs. End moves to the last row. Enter returns the selected ID and Esc cancels. On Linux and macOS a foreground terminal can also read a bounded file of tab-separated ID, name and status fields with `--tsv`.

For a smaller app, run `zig build new -- my-counter` from the SDK root. Enter or left click increments the counter. Esc quits. Run `zig build new -- --help` to see all choices.

The generator requires a new directory with an existing parent. It copies the SDK into `vendor/tidal`. Move the project anywhere, keeping that directory. It will not automatically track upstream changes. To update, replace the vendored directory with an unpacked, compatible Zig SDK and repeat the tests.

## Use a coding assistant

The implementation skill in `skills/tidal-kit/SKILL.md` at the SDK root includes runnable tests for Zig 0.14.1. In a generated app, open `vendor/tidal/skills/tidal-kit/SKILL.md`. Share it with the assistant together with your app's `main.zig` and the local SDK path. No installation is required for the Zig build.

## Choose an example

Run from the SDK root. The same examples are in the generated project's `vendor/tidal`.

| Command | Starting point |
| --- | --- |
| `zig build compose` | Write a multiline draft and submit it to stdout |
| `zig build jobs` | Choose a job from a virtual list |
| `zig build commands` | Open the command palette with Ctrl+P and search by name or alias |
| `zig build worker -- --sample` | Hash a sample on a worker thread and notify the UI |
| `zig build tour > tour.svg` | Replay the Projects example without a terminal |
| `zig build projects` | Preview the project review queue |
| `zig build hello` | The smallest animated application |
| `zig build logs` | Search sample reports, optionally pass local paths after `--` |
| `zig build changes -- --sample --split` | Compare changes side by side. Press s for unified lines |
| `zig build stream -- --sample` | Follow a log, pause and scroll back |
| `printf 'Build\nTest\n' \| zig build choose` | Filter piped lines in a foreground POSIX terminal |
| `zig build logs -- --once` | Three embedded sample logs, plain output suitable for CI |
| `zig build gallery` | Widgets, text editing, motion and virtualized lists |
| `zig build test test-apps` | Library and application tests |
| `zig build docs` | Generate the Zig API reference |

## Bring your own build

Add `.tidal = .{ .path = "vendor/tidal" }` to the dependencies in your `build.zig.zon` with the SDK's `build.zig` directly inside that directory. Use the following in your build function.

```zig
const dep = b.dependency("tidal", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("tidal", dep.module("tidal"));
```

Import with `const ui = @import("tidal");`. See `starter/main.zig` and `starter/build.zig`. Use `.standalone = true` only when your application owns the process and terminal. The plain renderer does not require a TTY.

## Application contract

- `ui.run` takes a model pointer. Implement `event(input.Event) app.Action` and `draw(Canvas, app.Frame) void`. Use `.redraw`, `.ignore` or `.quit`. Canvas views expire on resize or destruction.
- For periodic data implement both `tickIntervalMs() ?u32` and `onTick(app.Frame) app.Action`. Return null to pause. The first tick is immediate. Missed ticks coalesce. Ticks pause on focus loss and continue under reduced motion. Animation uses `fps` separately.
- Use `ui.Mailbox(T, capacity)` for bounded worker results. Never wait for space on the UI thread. Drain a limited batch using `tryReceive`. Close before joining workers. The queue copies values, including pointers, so prefer inline payloads.
- `ui.Picker.Storage(64, 128)` holds 64 match indices and up to 128 query bytes plus paste space. Its `init(labels)` borrows stable storage and immutable labels. Forward events to `handle`, draw with `draw(canvas, theme)`. The chosen index refers to the original array. Search uses Unicode 15.0 simple case folding for substrings, without normalization.
- `ui.testing.init(allocator, &model, width, height, options)` drives the same cell UI with a manual clock. Call `step(0)` to draw, then `press`, `dispatch`, `paste` or `resize` and `step(elapsed_ms)`. A null result means no draw. Zero bytes indicates an unchanged draw. Use `expectContains` or `expectText` in tests and call `deinit` when done.

Tidal is MIT licensed. Retain LICENSE and NOTICE when redistributing. Inter font data has a separate license under src/fonts.
