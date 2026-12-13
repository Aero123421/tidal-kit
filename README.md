# Tidal Kit

**A terminal UI (TUI) framework written in Zig.** Build an inline picker or a full-screen app in Zig, Rust or Go. Replay keystrokes, clicks and resizes in a test without opening a terminal. JavaScript uses the same renderer through WebAssembly.

[日本語](README.ja.md) · [Documentation](docs/README.md) · [Zig](docs/EMBED.md) · [Rust](bindings/rust/README.md) · [Go](bindings/go/README.md) · [TypeScript](bindings/js/README.md) · [AI coding guide](docs/AI.md) · [MIT](LICENSE)

![Project review in Tidal Kit. Filtering for invoice opens a confirmation dialog and marks Invoice export complete.](docs/tour.svg)

[Projects](examples/projects.zig) at 84 × 20 cells. The [replay](examples/tour.zig) captures four frames from the app. [Static view](docs/projects.svg)

## Try it

Run this from the repository root with **[Zig 0.14.1](https://ziglang.org/download/)**. The Zig core has no third-party dependencies. For a native app in another language, [start with Rust or Go](#use-rust-or-go).

```sh
zig build projects
```

Type `invoice`, press **Enter** to review the change, then **Enter** to confirm. Narrow the window to stack the panels. **Esc** clears the filter and uppercase **Q** quits. Changes stay in memory.

With the full SDK on Linux or macOS, extract the ZIP with `unzip` to preserve executable permissions. Run `sh demo.sh projects` from the extracted `tidal-kit` directory. In Windows PowerShell, run `.\demo.ps1 projects`.

For a browser preview, open a local copy of [TidalKit.html](TidalKit.html) for an offline gallery. The [session viewer](TidalSession.html) and [animation studio](TidalStudio.html) also run locally in a browser. All three include English and Japanese controls.

## Start an app

Create a movable project with its own source dependency, tests and build file. Use `projects` for the example above, `counter` for a minimal app, `compose` for a multiline editor or `jobs` for a virtual list.

```sh
zig build new -- review --template projects
cd review
zig build test
zig build run -- --snapshot 60 17
```

Run `zig build run` to interact. Edit `main.zig` to change the data, controls and layout. For an existing codebase, [add the Zig module](docs/EMBED.md) or use the [Zig 0.17.1 native adapter](bindings/zig17/README.md).

<details>
<summary>See a complete Zig app with a checkbox and a button</summary>

From the repository root, run `zig build new -- build-view`. Replace `build-view/main.zig` with this code. Run `zig build run` in `build-view`. Enter toggles the checkbox, Tab moves to Close and Esc quits. The `.details` tag binds the checkbox to the model’s `details` field.

```zig
const std = @import("std");
const ui = @import("tidal");
const V = ui.view.UI(enum { details, close });

const App = struct {
    view: V = .{},
    details: bool = false,

    pub fn event(self: *App, ev: ui.input.Event) ui.app.Action {
        const r = self.view.handle(self, ev);
        if (r.cancelled or r.activated == .close) return .quit;
        return r.action;
    }

    pub fn draw(self: *App, c: ui.Canvas, _: ui.app.Frame) void {
        self.view.draw(self, c, V.panel("Build", &.{
            V.checkbox(.details, "Show details"),
            V.text(if (self.details) "3 passed, 0 failed" else "Ready"),
            V.button(.close, "Close"),
        }));
    }
};

pub fn main() !void {
    var app = App{};
    try ui.run(std.heap.page_allocator, &app, .{
        .terminal = .{ .standalone = true, .focus = true, .mouse = true },
    });
}
```

</details>

### Test what the user sees

The app owns its state. Its `event` method handles input and requests a redraw. Its `draw` method builds a screen with [typed controls](docs/COMPONENTS.md) or paints directly on a `Canvas`. Tests can drive both methods using terminal bytes and a clock you control.

Append this test to `review/main.zig` and run `zig build test` from `review`.

```zig
test "complete the invoice project" {
    var storage: Storage = undefined;
    var model = try init(&storage);
    var screen = try ui.testing.init(std.testing.allocator, &model, 84, 20, .{});
    defer screen.deinit();

    _ = screen.step(0);
    screen.feed("invoice\r");
    _ = screen.step(0);
    try screen.expectContains("Update project");

    screen.feed("\r");
    _ = screen.step(0);
    try screen.expectContains("Complete  100%");
}
```

[Screen tests](docs/TEST-SCREEN.md) can also resize the viewport, split a key sequence across reads, send clicks, inspect the text cursor and capture ANSI output or SVG. No terminal or wall-clock delays are required.

## Build a tool you already need

In a foreground Linux or macOS terminal, run these from the repository root. Pick a city, then review your working tree.

```sh
zig build apps
printf '%s\n' London 東京 Lima | zig-out/bin/choose
git diff --no-color | zig-out/bin/changes --split
```

The picker reads stdin, draws on the controlling terminal and writes only the selected line to stdout. The viewer keeps the selected source line as you switch layouts with **s**. To try a built-in patch, run `zig build changes -- --sample --split`.

![The Changes example aligns removed and added lines with their original line numbers across two files.](docs/changes.svg)

| Use case | Try it from the repository root | What to look for |
| --- | --- | --- |
| [Search commands](docs/COMMANDS.md) | `zig build commands` | Press Ctrl+P and type `show log` to match a title and an alias. |
| [Browse 100,000 jobs](docs/JOBS.md) | `zig build jobs` | End jumps to the last job. Only visible rows need labels. |
| [Compose a draft](docs/TEXTAREA.md) | `zig build compose` | Enter inserts a line. Ctrl+S returns the draft to the caller. |
| [Follow a build log](docs/STREAMING.md) | `zig build stream -- --sample` | Scroll back while a worker adds lines to a bounded log. |
| [Run background work](docs/WORKERS.md) | `zig build worker -- --sample` | Enter starts a hash. The worker wakes an idle UI. |
| [Draw a live scene](docs/GRAPHICS.md) | `zig build hybrid` | Control the wind and pause the scene in a cell grid or a Kitty graphics image. |
| [Review an agent session](docs/AGENT-UI.md) | `node examples/session.mjs` | Inspect a transcript and compare linked screenshots locally. |

For production tools, check [keyboard and color behavior](docs/ACCESSIBILITY.md), [multilingual input](docs/IME.md), [text width limits](docs/TEXT-WIDTH.md) and [terminal I/O](docs/TERMINAL.md).

## Use Rust or Go

The native bindings include pickers, text areas, virtual lists, command palettes, patch views, worker notifications and headless screens. For an existing CLI, [unpack a standalone Rust or Go archive](docs/INSTALL-NATIVE.md#add-tidal-to-an-existing-cli) and point Cargo or Go at that directory. You can build offline without Zig or Python.

For a new app, use Python 3.9+ and a supported static target. From a checkout, first run `zig build native-static -Doptimize=ReleaseSafe`. The full SDK includes the archive. To [check your setup](docs/DOCTOR.md), run `python3 tools/doctor.py rust --template jobs` or `python3 tools/doctor.py go --template jobs`.

**Rust 1.74+** with Cargo and a native linker

```sh
python3 tools/new.py rust rust-jobs --template jobs
(cd rust-jobs && cargo test --offline && cargo run --offline -- --snapshot)
```

**Go 1.20+** with cgo and a C compiler

```sh
python3 tools/new.py go go-jobs --template jobs
(cd go-jobs && go test ./... && go run . --snapshot)
```

Both commands render the same 80 × 12 grid. For the interactive app, remove `-- --snapshot` from the Cargo command or `--snapshot` from the Go command. Keep the generated `sdk/` directory with your source.

Other entry points include [C](include/tidal.h), [Node.js 20+](bindings/js/README.md), [React](bindings/react/README.md), [Solid](bindings/solid/README.md) and [Python](bindings/python/README.md). See the [documentation map](docs/README.md) for the scope of each binding.

## Release status and contributing

**2.0.0 is an unpublished release candidate.** Linux x86-64 is the primary runtime target. Linux arm64, macOS arm64 and Windows x64 are previews with [different levels of verification](docs/VALIDATION.md). The local binaries are unsigned.

Upgrading from 1.x? Read the [migration guide](docs/PORTING.md) and [changelog](CHANGELOG.md). To evaluate Tidal for your project, see [design choices](docs/ECOSYSTEM.md), [terminal latency](docs/TYPING.md) and [JavaScript rendering measurements](docs/COMPARISON.md).

Run `zig build test test-apps` before sending a change. [Contributions](CONTRIBUTING.md) and reproducible terminal reports are welcome. Use the [security policy](SECURITY.md) for private reports.

[MIT license](LICENSE) · [Third-party notices](NOTICE)
