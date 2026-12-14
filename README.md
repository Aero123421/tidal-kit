# Tidal Kit

[日本語](README.ja.md) · [Download v2.0.0](https://github.com/Aero123421/tidal-kit/releases/download/v2.0.0/TidalKit-2.0.0.zip) · [Offline guide](https://github.com/Aero123421/tidal-kit/releases/download/v2.0.0/TidalKit-2.0.0-Guide.html) · [Languages](#start-with-your-language) · [Zig app and tests](#build-and-test-an-app) · [Documentation](docs/README.md) · [Terminal support](docs/TERMINAL.md) · [MIT](LICENSE)

Tidal Kit is a **Zig framework for terminal user interfaces**. Draw a map beneath a keyboard menu, drag a cursor across a graph, or put a picker in a shell pipeline. The Zig core has no third-party runtime dependencies.

<picture>
  <source media="(max-width: 700px)" srcset="docs/inspect-narrow.png">
  <img src="docs/inspect.png" alt="The red trail moves inland at the divider. Inspect compares two versions of a walking map and reads both colors at the same coordinate.">
</picture>

**Rerouting the trail changed 16,735 pixels.** [Inspect](docs/INSPECT.md) draws [two versions of this map](examples/inspect_map.zig) in memory and compares them at full resolution. Drag the divider, press **d** to [see the difference](docs/inspect-difference.png), then **]** to jump to a changed pixel. Zoom with **+**, open [help](docs/inspect-help.png) with **?** or quit with **q**.

The last row is a [customizable shortcut bar](docs/HINT_BARS.md). In this checkout, click **d Changes** or **Space A/B** without taking keyboard focus away from the map. At [57 columns](docs/inspect-narrow.png), Help and Quit stay on the right. Try other layouts in the local [playground](TidalKit.html). The v2.0.0 binaries below have the earlier keyboard guide.

## Run Inspect

The [full SDK](https://github.com/Aero123421/tidal-kit/releases/download/v2.0.0/TidalKit-2.0.0.zip) includes 24 prebuilt examples. On **Linux x86-64**, the primary target, run this in an empty directory to download the SDK, verify its [SHA-256 checksum](https://github.com/Aero123421/tidal-kit/releases/download/v2.0.0/TidalKit-2.0.0.zip.sha256) and open the map.

```sh
base=https://github.com/Aero123421/tidal-kit/releases/download/v2.0.0
curl -fLO "$base/TidalKit-2.0.0.zip" &&
curl -fLO "$base/TidalKit-2.0.0.zip.sha256" &&
sha256sum -c TidalKit-2.0.0.zip.sha256 &&
unzip -q TidalKit-2.0.0.zip &&
cd tidal-kit &&
sh demo.sh inspect
```

Run `sh demo.sh help` to list the examples.

Linux arm64, macOS 13+ on Apple silicon and Windows x64 are **preview** targets. On macOS use `shasum -a 256 -c` in place of `sha256sum -c`. On Windows, extract the ZIP and run `.\demo.ps1 inspect` in PowerShell from the `tidal-kit` folder. The binaries are unsigned. [Platform checks](docs/VALIDATION.md)

**Building from source?** Run `zig build inspect -Doptimize=ReleaseSafe` at the repository root with [Zig 0.14.1](https://ziglang.org/download/). Run `zig build apps -Doptimize=ReleaseSafe` once to use the demo commands below.

The [image pane](docs/PANES.md) uses Kitty graphics on compatible local terminals. Compare [text cells](docs/inspect-cells.png) and [opt-in SIXEL in xterm](docs/inspect-sixel.png). All three views sample the same source pixels.

<details>
<summary>How many pixels have the largest color difference?</summary>

Run these separately in the SDK. Each prints JSON. The first deliberately returns exit status 1.

```sh
sh demo.sh inspect --check --threshold 198
sh demo.sh inspect --check --threshold 199
```

Inspect counts a pixel if any RGB channel differs by **more than** the threshold. At 198, 72 pixels qualify. At 199, zero qualify and the command exits with status 0. Append `before.png after.png` to [check your own screenshots in CI](docs/INSPECT.md#use-the-result-in-ci).

</details>

## Start with your language

Generate an app with tests from a [starter](docs/STARTERS.md), or [compare APIs across languages](docs/API.en.md) to add Tidal to an existing project. The native bindings use the Zig core through a [C ABI](include/tidal.h). The JavaScript package includes WebAssembly. [Check your setup](docs/DOCTOR.md) before building for a new target.

| Language | First project | Where to look next |
| --- | --- | --- |
| [Zig 0.14.1](docs/EMBED.md) | [Review a project](docs/STARTERS.md#build-a-project-review-app-with-zig) | [Typed controls](docs/COMPONENTS.md) · [Zig 0.17.1 adapter](bindings/zig17/README.md) |
| [Rust 1.74+](bindings/rust/README.md) | [Pick a project](docs/STARTERS.md#start-with-rust-or-go) | [Compose a view](docs/RUST-COMPONENTS.md) |
| [Go 1.20+ with cgo](bindings/go/README.md) | [Pick a project](docs/STARTERS.md#start-with-rust-or-go) | [Compose a view](docs/GO-COMPONENTS.md) |
| [C11](docs/C.md) | [Run a counter](docs/STARTERS.md#start-with-c-or-python) | [Print queue](examples/queue.c) · [Callback runner](include/tidal_app.h) |
| [Python 3.9+](bindings/python/README.md) | [Edit a draft](docs/STARTERS.md#edit-a-draft-in-python) | [Async dashboard](bindings/python/async_dashboard.py) · [Measure labels](docs/LABELS.md) |
| [JavaScript on Node.js 20+](bindings/js/README.md) | [Browse a file](docs/STARTERS.md#start-with-javascript-or-typescript) | [Review a session](docs/AGENT-UI.md) · [React](bindings/react/README.md) · [Solid](bindings/solid/README.md) |
| [TypeScript](bindings/js/README.md#build-a-typescript-color-picker) | [Pick a color](docs/STARTERS.md#start-with-javascript-or-typescript) | [Prompt from a CLI](bindings/js/README.md#add-a-prompt-to-a-typescript-cli) |

**Using Node.js 20+?** Run either example from the repository. The first opens a time picker. The second searches the local manual in English and Japanese. Both work offline.

```sh
node examples/quiet-hours.mjs
node tools/help.mjs python pick_many
```

<table>
  <tr><th width="50%"><a href="docs/QUIET-HOURS.md">Choose quiet hours in JavaScript</a></th><th width="50%"><a href="docs/LABELS.md">Check a translation in Python</a></th></tr>
  <tr>
    <td><img src="docs/quiet-hours.png" width="100%" alt="A 24-hour dial with handles at 22:30 and 07:15, spanning midnight."></td>
    <td><img src="docs/labels.png" width="100%" alt="A ruler cuts through the k in Shin-Osaka. The last 78 pixels extend past the 760 pixel limit."></td>
  </tr>
  <tr>
    <td>Drag either end of the arc or paste <code>23:15-06:40</code>. Enter prints a JSON record. <a href="examples/quiet-hours/dial.mjs">Draw the dial</a></td>
    <td>Move the guide one pixel at a time. Press <b>f</b> to fit every label. The Japanese text uses a <a href="docs/LABELS.md#add-the-characters-your-app-needs">local font atlas</a>.</td>
  </tr>
</table>

## Find a file without leaving the terminal

<picture>
  <source media="(max-width: 700px)" srcset="docs/files-list.png">
  <img src="docs/files.png" alt="Files in Kitty. The selected design.zig row on the left opens its source on the right, with line numbers in the gutter.">
</picture>

Run `zig build files -- src` from this checkout with Zig 0.14.1. Type **/design** to filter the directory, then **Tab** to read the source. At 56 columns, Tab switches between the [list](docs/files-list.png) and the [preview](docs/files-preview.png). Press **Enter** to send the absolute path to stdout or **Esc** to step back.

[Files](docs/FILES.md) shares a [design system](docs/DESIGN.md) across both panes. Try [a light background and wider spacing](docs/files-paper.png) with `zig build files -- --theme paper --density spacious src`. In your own app, change a single part, apply a theme to a subtree or [draw the preview yourself](examples/files_preview.zig). Files and these Zig APIs are available in source after v2.0.0.

## Select data with a graph

<picture>
  <source media="(max-width: 700px)" srcset="docs/plot-narrow.png">
  <img src="docs/plot.png" alt="Three blackbody spectra with a probe at 502 nm, near the peak of the 5,772 K curve.">
</picture>

Open the [spectra](docs/PLOT.md) with `sh demo.sh plot`. Press **2** to follow the 5,772 K curve and **← →** to probe it. The peak looks flat at this scale. Plot draws fewer points to fit the screen, but keeps every sample. [Compare the cell view](docs/plot-cells.png).

Where is the highest sample? Search the third column of the same data from your shell.

```sh
sh demo.sh plot --print | awk -F, '
  NR > 1 && $3 + 0 > peak { peak = $3; nm = $1 }
  END { print nm, peak }
'
```

The result is `502 99.99999850673777`. The first number gives the wavelength in nanometres, the second the radiance as a percentage of the theoretical maximum.

To select your own measurements in a foreground POSIX shell, drag across the graph and press **Enter**. Only the visible CSV rows and header reach `cat`. Press **e** instead to keep a single row. The blank at four seconds leaves a gap.

```sh
printf 'seconds,ms\n0,6\n1,9\n4,\n10,85\n16,8\n' | sh demo.sh plot --tty - | cat
printf '%s\n' London 東京 Lima | sh demo.sh choose
printf 'abc' | sh demo.sh meter --label Index --total 3 | wc -c
```

[Choose](docs/CHOOSE.md) returns one selected line. [Meter](docs/LIVE.md) sends progress to stderr, so `wc` counts exactly three bytes.

## Build and test an app

The [Projects starter](examples/projects.zig) has a filter, a detail pane and a confirmation dialog. At 59 columns the details move below the list. [Watch the review workflow](docs/tour.svg).

```sh
zig build new -- review --template projects
(cd review && zig build test && zig build run -- --snapshot 60 17)
```

Run `zig build run` inside `review`. Type `invoice` and press **Enter** twice. [Follow the keypress](docs/ARCHITECTURE.en.md) from `event`, which updates the model, to `draw`, which paints the view. [Test screens](docs/TEST-SCREEN.md) drive those same methods with key sequences, clicks, resizes and a clock you control. [Save a frame as SVG](docs/SNAPSHOTS.md) to review a layout change.

<details>
<summary>Paint two colors in a single cell</summary>

[Coast](examples/coast.zig) paints the sea with `▀`. One character holds two samples. Given a `ui.Canvas` named `c`, these lines set the top and bottom of cell `(80, 28)` in a 160 × 36 window.

```zig
const pixels = ui.graphics.Pixels.half(c);
pixels.plot(80, 56, 0xffce6d);
pixels.plot(80, 57, 0x416a92);
```

Run `zig build coast` and press **i** to [inspect a cell](docs/coast-inspect.png). [Watch the replay](docs/coast.svg).

</details>

<details>
<summary>Build a complete Zig app with a checkbox and a button</summary>

Run `zig build new -- build-view` at the repository root. Replace `build-view/main.zig` with this code and run `zig build run` inside `build-view`. Enter toggles the bound field. Tab moves focus to Close. Esc quits.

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

<details>
<summary>Test a resize halfway through confirming an invoice</summary>

Shrink the screen with the confirmation dialog open. The second Enter should still complete Invoice export. Append this test to `review/main.zig` and run `zig build test` inside `review`.

```zig
test "complete the invoice project" {
    var storage: Storage = undefined;
    var model = try init(&storage);
    var screen = try ui.testing.init(std.testing.allocator, &model, 60, 17, .{});
    defer screen.deinit();

    _ = screen.step(0);
    screen.feed("invoice\r");
    _ = screen.step(0);
    try screen.expectContains("Update project");

    try screen.resize(59, 17);
    _ = screen.step(0);
    try screen.expectContains("Update project");
    screen.feed("\r");
    _ = screen.step(0);
    try screen.expectContains("Invoice export");
    try screen.expectContains("Complete  100%");
}
```

</details>

## Explore the examples

<picture>
  <source media="(max-width: 700px)" srcset="docs/contact-sheet-narrow.png">
  <img src="docs/contact-sheet.png" alt="Tidal’s contact sheet browsing screenshots of a map, a curve editor, a color picker, a timing trace, a daylight spreadsheet and a log viewer.">
</picture>

[Contact sheet](docs/TILES.md) is itself a Tidal app. It loads PNGs in the background, keeps marked files across resizes and prints the chosen paths. [Reproduce this screen](docs/TERMINAL-CAPTURES.md).

| Try from the repository | Look for |
| --- | --- |
| [`zig build easing`](docs/MOTION.md) | Drag a Bézier handle and export the curve as CSS. |
| [`zig build palette`](docs/PALETTE.md) | Check contrast after reducing a theme to 256 colors. |
| [`zig build timings`](docs/TRACE.md) | Find a slow frame and select the interval around it. |
| [`zig build sheet`](docs/SHEET.md) | Select a rectangle of daylight hours with the keyboard. |
| [`zig build logs`](docs/LOGS.md) | Find an error across files and drag the divider for context. |
| [`zig build review -- --base HEAD~1 --map`](docs/GIT-REVIEW.md) | Open a changed file from a [map of a commit](docs/git-review-map.svg). Requires Git and two commits. |
| [`zig build jobs`](docs/JOBS.md) | Jump to the last of 100,000 jobs with End. Only visible rows need labels. |
| [`zig build demo`](docs/GRAPHICS.md#horizon) | Sample a wave, rotate a knot and inspect a Unicode glyph. |

On Linux x86-64 the Jobs executable is 207 KiB. Its first frame reached a pseudo-terminal in a median of **2.06 ms** across 60 warm starts. [See startup time and memory for six apps](docs/VALIDATION.md#launch-time-and-memory).

For a browser preview, download a raw HTML file and open it locally. [Horizon](TidalDemo.html) · [Widget gallery](TidalKit.html) · [Studio](TidalStudio.html) · [Session viewer](TidalSession.html)

## Before you ship

- Design for [keyboard and color accessibility](docs/ACCESSIBILITY.md), [IME input](docs/IME.md), [text width](docs/TEXT-WIDTH.md) and [small windows](docs/ARRANGE.md).
- Check [measurements](docs/PERFORMANCE.md), [typing latency](docs/TYPING.md), [design choices](docs/ECOSYSTEM.md) and the [migration guide](docs/PORTING.md).
- Run `zig build test test-apps` before [contributing](CONTRIBUTING.md). See the [AI coding guide](docs/AI.md), [agent skill](skills/tidal-kit/SKILL.md), [changelog](CHANGELOG.md) and [security policy](SECURITY.md).

[MIT license](LICENSE) · [Third-party notices](NOTICE)
