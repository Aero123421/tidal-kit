# Tidal Kit

A terminal UI framework written in Zig. Build and test interactive tools in **Zig, Rust or Go**.

[日本語](README.ja.md) · [Documentation](docs/README.md) · [Zig](docs/EMBED.md) · [Rust](bindings/rust/README.md) · [Go](bindings/go/README.md) · [TypeScript](bindings/js/README.md) · [AI coding guide](docs/AI.md) · [MIT](LICENSE)

<picture>
  <source media="(max-width: 700px)" srcset="docs/horizon-narrow.svg">
  <img src="docs/horizon.svg" alt="Horizon at two seconds. A white diamond picks a point on a wave. The graph below shows its height over time.">
</picture>

**Click the water in the running demo.** The diamond follows one wave at the column you pick. The curve below shows its height twelve seconds into the past and future. [Horizon](examples/demo.zig) draws the water with Braille dots and the sun with block characters.

Try it offline in a browser. Open [TidalDemo.html](TidalDemo.html) on GitHub, choose **Download raw file**, then open the saved file. It runs [the same Zig demo](examples/demo_web.zig) with no install. Change the terminal size or save a frame as SVG.

Run it from a checkout with [Zig 0.14.1](https://ziglang.org/download/) in a truecolor terminal at least 36 columns wide and 12 rows tall. The Zig core has no third-party dependencies.

```sh
zig build demo
```

Drag the probe or use **A** and **D** to move it. Press **Space** to pause and **[** or **]** to step by a quarter second. **T** changes the palette. Press **Tab** to rotate a [trefoil knot](docs/GRAPHICS.md#orbit) with the mouse or **WASD**. Press it again to [inspect the bytes of a glyph](docs/GRAPHICS.md#type). **Ctrl+C** quits. [Explore the drawing code](examples/ocean.zig) · [Export this frame](docs/GRAPHICS.md#horizon)

## Find the change that matters

This is [Tidal reviewing its own history](docs/GIT-REVIEW.md). Each column represents a file. Additions rise above the line and deletions fall below it. On a small screen, neighboring files share a column. Select a group and press **Enter** to zoom in.

<picture>
  <source media="(max-width: 700px)" srcset="docs/git-review-map-narrow.svg">
  <img src="docs/git-review-map.svg" alt="File map of 57 changed files in Tidal Kit. The amber marker locates src/diff.zig or its group on a narrow screen.">
</picture>

Try the latest commit in a clone with at least two commits and Git on your path.

```sh
zig build review -- --base HEAD~1 --map
```

Open a file with **Enter**. Click a bar above the code to jump to a hunk, press **/** to search, or **m** to return to the map. **Space** marks a file viewed and opens the next unread file. In color at 100 × 20 or larger, the boat in the sidebar tracks your progress. Press **v** to hide it or **q** to quit. [The reviewer](examples/review.zig) never stages or edits your files.

<picture>
  <source media="(max-width: 700px)" srcset="docs/git-review-narrow.svg">
  <img src="docs/git-review.svg" alt="The same file open in Tidal, with a hunk overview, syntax coloring and a changed part of a Zig declaration highlighted.">
</picture>

The [chart](docs/CHARTS.md) and [diff view](docs/DIFF.md) are reusable in Zig, Rust and Go. [Cross-language tests](tests/review_parity.py) compare the characters and the RGB terminal output for the same interactions.

<details>
<summary>Keep your place when a split diff becomes unified</summary>

<picture>
  <source media="(max-width: 700px)" srcset="docs/changes-narrow.svg">
  <img src="docs/changes.svg" alt="Changes shows a two-file patch side by side in wide windows and as unified lines in narrow ones.">
</picture>

Run `zig build changes -- --sample --split`. Press **n** to jump to the next hunk, then shrink the terminal below 72 columns. The [diff viewer](examples/changes.zig) switches to unified lines and keeps your place. Widen it to bring the two sides back. Compare the [48-column](docs/changes-narrow.svg) and [96-column](docs/changes.svg) captures.

</details>

### Use a pipe

In a foreground Linux or macOS terminal, you can also feed a patch to `changes` or put a picker in a pipeline. The picker draws on the controlling terminal and writes just the chosen line to stdout.

```sh
zig build apps
git diff --no-color | zig-out/bin/changes --split
printf '%s\n' London 東京 Lima | zig-out/bin/choose
```

## Paint a coastline with one character

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/coast-still.svg">
  <img src="docs/coast.svg" alt="Tidal Kit at sunset. Gulls cross the sky above a sailboat and light ripples on the water below the lighthouse.">
</picture>

**Every character in this picture is `▀`.** The foreground paints the top half of a cell and the background paints the bottom. That gives the [scene](examples/coast_art.zig) 160 × 72 color samples in a 160 × 36 terminal.

```sh
zig build coast
```

Click a wave or press **I** to freeze the scene and see both RGB values. Move with the arrow keys, tap **Space** to step one frame and press **I** again to resume. **T** hides the lettering. **Q** quits.

The [replay above](examples/coast_svg.zig) comes from 48 frames of the [running app](examples/coast.zig). The renderer skips unchanged cells. It writes **5,760 glyphs** on the first frame and a median of **294** on the next 47. Run `zig build coast -- --stats` to measure it yourself without opening a terminal.

<details>
<summary>Draw one glint of sunlight in Zig</summary>

This is [Coast](examples/coast.zig) running in kitty at 160 × 36 with `TIDAL_REDUCED_MOTION=1`. Press **I** on the first frame. The crosshair lands on cell `(80, 28)`, right where the gold of the reflection meets the blue of the sea.

![The inspector in kitty shows #ffce6d above #416a92 in the selected cell.](docs/coast-inspect.png)

Given a `ui.Canvas` named `c` in your `draw` method, the top of row 28 is at `2 × 28`. The next sample fills the bottom of the same cell.

```zig
const pixels = ui.graphics.Pixels.half(c);
pixels.plot(80, 56, 0xffce6d);
pixels.plot(80, 57, 0x416a92);
```

</details>

## One landscape, two renderers

<table>
  <tr><th width="50%">120 × 36 cells</th><th width="50%">960 × 576 pixels</th></tr>
  <tr>
    <td><img src="docs/cells.jpg" width="100%" alt="Alpine rendered in terminal cells, with stepped mountain ridges and a control strip."></td>
    <td><img src="docs/alpine.jpg" width="100%" alt="Alpine rendered as an RGB image, with fine contours and reflected light."></td>
  </tr>
</table>

Run `zig build studio -- --auto --scene 3`. On a supported local terminal, [Studio](examples/studio.zig) uses Kitty graphics. Pause with **Space** and press **M** to see the same moment in cells. For the cell version on its own, use `zig build studio -- --cells --scene 3`. [How graphics work](docs/GRAPHICS.md)

You can also open [Studio](TidalStudio.html), the [widget gallery](TidalKit.html) and the [session viewer](TidalSession.html) from disk. They run offline in a browser with English and Japanese controls.

## Build a tool you already need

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

## Start an app

![Projects shows an editable queue, a progress indicator and seven days of activity for the selected project.](docs/projects.svg)

The [Projects starter](docs/STARTERS.md) gives you a searchable list, a detail pane and a confirmation dialog. Generate a directory with its own build file, source dependency and tests. Other templates include `counter`, `compose` and `jobs`.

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
