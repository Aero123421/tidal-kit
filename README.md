# Tidal Kit

[日本語](README.ja.md) · [Live demos](https://aero123421.github.io/tidal-kit/?lang=en) · [Install](docs/INSTALL.md) · [SDK v2.1.0](https://github.com/Aero123421/tidal-kit/releases/tag/v2.1.0) · [Starters](#start-with-your-language) · [Ship an app](docs/DISTRIBUTION.md) · [Docs](docs/README.md)

Tidal Kit is a **terminal UI framework written in Zig**. Build a prompt that returns one path, a live log explorer or a pixel inspector in Zig, Rust, Go, C, Python, JavaScript or TypeScript.

Extract the [SDK](docs/INSTALL.md) and open Logs from its `tidal-kit` directory with `sh demo.sh logs` or `.\demo.ps1 logs` on Windows. From this checkout, run `zig build logs` with [Zig 0.14.1](https://ziglang.org/download/). Press **Ctrl+F**, type **S19** and press **Enter**.

<picture>
  <source media="(max-width: 700px)" srcset="docs/logs-compact.png">
  <img src="docs/logs.png" alt="The selected error on line 20 says stop S19 is absent from stops.txt.">
</picture>

**Where did the timetable break?** Line 20 names the missing stop. In [Logs](docs/LOGS.md) at [36 columns](docs/logs-compact.png), press **↓** once and **→** three times to [read the source location](docs/logs-reference.png) on line 21. Press **n** for the next match or **Ctrl+C** to quit.

[Offline playground](https://github.com/Aero123421/tidal-kit/releases/download/v2.1.0/tidal-kit-site-2.1.0.tar.gz) · [Create an app](docs/PROJECT-CLI.md) · [Compare two images](#run-inspect) · [Design for a narrow pane](docs/DESIGN.md) · [Test without a terminal](docs/TEST-SCREEN.md)

## Start with your language

Use a [starter with tests](docs/STARTERS.md) or [compare the APIs](docs/API.en.md) for an existing project. The Zig core has no third-party runtime dependencies. Native bindings share a [C ABI](include/tidal.h). JavaScript and TypeScript use the bundled WebAssembly module.

| Language | First project |
| --- | --- |
| [Zig 0.14.1](docs/EMBED.md) | [Review a project](docs/STARTERS.md#build-a-project-review-app-with-zig) |
| [Rust 1.74+](bindings/rust/README.md) | [Pick a project](docs/STARTERS.md#start-with-rust-or-go) |
| [Go 1.20+ with cgo](bindings/go/README.md) | [Pick a project](docs/STARTERS.md#start-with-rust-or-go) |
| [C11](docs/C.md) | [Run a counter](docs/STARTERS.md#start-with-c-or-python) |
| [Python 3.9+](bindings/python/README.md) | [Edit a draft](docs/STARTERS.md#edit-a-draft-in-python) |
| [JavaScript on Node.js 20+](bindings/js/README.md) | [Browse a file](docs/STARTERS.md#start-with-javascript-or-typescript) |
| [TypeScript](bindings/js/README.md#build-a-typescript-color-picker) | [Pick a color](docs/STARTERS.md#typescript-color-picker) |

[Check your setup](docs/DOCTOR.md) · [React](bindings/react/README.md) · [Solid](bindings/solid/README.md) · [Zig 0.17.1 adapter and limits](bindings/zig17/README.md)

**New here?** [Choose an installation path](docs/INSTALL.md) or [try the renderer in your browser](https://aero123421.github.io/tidal-kit/?lang=en). Drag a wave, compare two trail maps in pixels and text cells, or search a patch. [Build the playground locally](docs/WEBSITE.md).

**Build a working file viewer.** From the v2.1.0 full SDK or this checkout, use Python 3.9+, Node.js 20+ and npm. Setup works offline. On Windows replace `./tidal` with `python tidal`.

```sh
./tidal new js viewer
./tidal test viewer
./tidal inspect viewer --size 36 8
./tidal dev viewer --fit
```

Edit `viewer/main.js` and save. The preview follows the terminal size. Press **Ctrl+C** to stop, then run `./tidal run viewer -- README.md` to read the generated project's own README. To choose a language and template interactively, start a new project with [`./tidal new my-app`](docs/NEW-PROJECT.md). Run `./tidal list` for the full list.

**Hand the viewer to someone else.** Run `./tidal package viewer` and send the ZIP and checksum in `viewer/dist/`. After extraction, they can run `node main.js` with Node.js 20+. The ZIP includes Wasm and local modules. See [what each language ships](docs/DISTRIBUTION.md) or [add Tidal to an existing app](docs/DISTRIBUTION.md#add-the-framework-to-existing-code).

## Review a request after the stream ends

![The second request changes a Japanese heading. The input has ended and the choice is still open.](docs/approvals-narrow.png)

In the [Node.js reviewer](docs/APPROVALS.md), **→** selects the second edit. Press **D** for a [confirmation with the request ID](docs/approvals-confirm.png). **Esc** cancels. The UI runs on stderr. Only confirmed decisions reach stdout as JSON Lines.

The [Python Git reviewer](docs/GIT-REVIEW-STAGE.md) uses the same idea for a local repository. Mark hunks, inspect the resulting patch and press **Y** to stage only those edits.

## Run Inspect

<picture>
  <source media="(max-width: 700px)" srcset="docs/inspect-narrow.png">
  <img src="docs/inspect.png" alt="The red trail moves inland at the divider. Inspect compares two versions of a walking map and reads both colors at the same coordinate.">
</picture>

**The trail moves inland at the divider.** Drag it across [the two maps](examples/inspect_map.zig), then press **d** to see [all 16,735 changed pixels](docs/inspect-difference.png). Press **]** to jump to the next change or **q** to quit. [Compare your own PNGs in CI](docs/INSPECT.md#use-the-result-in-ci).

[Inspect](docs/INSPECT.md) uses Kitty graphics here. [Terminal cells](docs/inspect-cells.png) and [SIXEL in xterm](docs/inspect-sixel.png) read the same source pixels. The [shortcut bar](docs/HINT_BARS.md) adapts to the width. In a source build, click **d Changes** to highlight the edits. Use the arrow keys to inspect neighboring pixels.

- **From source** with [Zig 0.14.1](https://ziglang.org/download/), run `zig build inspect -Doptimize=ReleaseSafe` at the repository root.
- **From the [full SDK](https://github.com/Aero123421/tidal-kit/releases)**, extract the ZIP and run `sh demo.sh inspect` or `.\demo.ps1 inspect` in PowerShell inside `tidal-kit`. The v2.1.0 SDK includes 26 prebuilt apps.

Linux x86-64 is the primary target. Linux arm64, macOS 13+ on Apple silicon and Windows x64 are [preview targets](docs/VALIDATION.md). The binaries are unsigned.

<details>
<summary>Download, verify and run v2.1.0 on Linux x86-64</summary>

Run in an empty directory. On macOS, replace `sha256sum -c` with `shasum -a 256 -c`.

```sh
base=https://github.com/Aero123421/tidal-kit/releases/download/v2.1.0
curl -fLO "$base/TidalKit-2.1.0.zip" &&
curl -fLO "$base/TidalKit-2.1.0.zip.sha256" &&
sha256sum -c TidalKit-2.1.0.zip.sha256 &&
unzip -q TidalKit-2.1.0.zip &&
cd tidal-kit &&
sh demo.sh inspect
```

</details>

The `sh demo.sh` examples below use the extracted SDK. From source, build the two programs once with `zig build apps -Dapp=choose -Dapp=plot`. If you also have an SDK in `dist/`, use `sh demo.sh --local` in place of `sh demo.sh` below.

For a smaller example, pipe a few lines into [Choose](docs/CHOOSE.md) in a foreground POSIX shell. Press **Enter** and only the selected line goes to stdout.

```sh
printf '%s\n' London 東京 Lima |
  sh demo.sh choose
```

## Build and test an app

Generate a [Zig project review app](examples/projects.zig) in a new directory, run its tests and print a 60 × 17 snapshot.

```sh
zig build new -- review \
  --template projects && (
  cd review && zig build test &&
  zig build run -- --snapshot 60 17
)
```

<picture>
  <source media="(max-width: 700px)" srcset="docs/projects-compact.png">
  <img src="docs/projects.png" alt="Project review with Release notes selected. The review is at 85% and the next step is to check the upgrade on a fresh install.">
</picture>

Run `zig build run` inside `review`. Shrink the window from [80 columns](docs/projects.png) to [36](docs/projects-compact.png). Below 60 columns the details move under the list. At eight rows the chart disappears and the next task stays visible.

Type `invoice` and press **Enter** twice to [mark Invoice export complete](docs/tour.svg). **Ctrl+Q** quits. A [test screen](docs/TEST-SCREEN.md) sends keys, clicks and resizes through the same [event and draw methods](docs/ARCHITECTURE.en.md). You can also [save a frame as SVG](docs/SNAPSHOTS.md).

Use [flow layout](docs/FLOW.md) for variable-width controls, [fit a label around its match](docs/READABLE-LABELS.md) and [bind keys and clicks](docs/SHORTCUTS.md) to the same action. The [design guide](docs/DESIGN.md) shows how to replace a theme, change spacing and keep essential status text visible.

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
<summary>Build a prompt that prints a path or just the filename</summary>

In this checkout, run `zig build new -- paths`. Replace `paths/main.zig` with this code and run `zig build run` inside `paths`. Type `notes/海辺.md`. Press **Tab**, **Enter** to select **Name only**, then **Tab**, **Enter** to print `海辺.md`. **Esc** cancels without output.

```zig
const std = @import("std");
const ui = @import("tidal");
const V = ui.view.UI(enum { path, short, print });

const App = struct {
    view: V = .{},
    path: ui.Field,
    short: bool = false,
    accepted: bool = false,

    fn result(self: *const App) []const u8 {
        const path = self.path.submission() orelse return "";
        return if (self.short) std.fs.path.basename(path) else path;
    }

    pub fn event(self: *App, ev: ui.input.Event) ui.app.Action {
        const r = self.view.handle(self, ev);
        if (r.activated == .print) {
            self.accepted = self.result().len != 0;
            if (!self.accepted) {
                _ = self.view.focusForEvent(ev, .path);
                return .redraw;
            }
        }
        if (r.cancelled or self.accepted) return .quit;
        return r.action;
    }

    pub fn draw(self: *App, c: ui.Canvas, _: ui.app.Frame) void {
        const value = self.result();
        const hint = if (self.path.submission() == null) "Edit to retry" else "Enter a file path";
        self.view.draw(self, c, V.panel("Print a path", &.{
            V.field(.path, "Path"),
            V.checkbox(.short, "Name only").onRelease(),
            V.text(if (value.len != 0) value else hint),
            V.button(.print, "Print").onRelease(),
        }));
    }
};

pub fn main() !void {
    var bytes: [2 * 512]u8 = undefined; // Value and paste buffer
    var app = App{ .path = ui.Field.init(&bytes) };
    try ui.run(std.heap.page_allocator, &app, .{
        .focused_input = true,
        .terminal = .{
            .standalone = true,
            .focus = true,
            .mouse = true,
            .controlling_tty = true,
        },
    });
    if (app.accepted) {
        const out = std.io.getStdOut();
        try ui.terminal.writeUtf8(out, app.result());
        try out.writeAll("\n");
    }
}
```

The field reserves 512 bytes each for text and an incoming paste. If an edit fails, `submission()` blocks the previous value until the user edits again. The UI uses the controlling terminal so the result can go through a pipe.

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
    try screen.expectContains("Mark complete?");

    try screen.resize(59, 17);
    _ = screen.step(0);
    try screen.expectContains("Mark complete?");
    screen.feed("\r");
    _ = screen.step(0);
    try screen.expectContains("Invoice export");
    try screen.expectContains("Complete  100%");
}
```

</details>

## Find a file without leaving the terminal

<picture>
  <source media="(max-width: 700px)" srcset="docs/files-list.png">
  <img src="docs/files.png" alt="Files in Kitty. The selected design.zig row on the left opens its source on the right, with line numbers in the gutter.">
</picture>

Run `zig build files -- src` in this checkout. Type **/design** to filter, then **Tab** to read the source. At 56 columns, Tab switches between the [list](docs/files-list.png) and the [preview](docs/files-preview.png). **Enter** prints the absolute path. **Esc** steps back.

[Files](docs/FILES.md) shares one [design system](docs/DESIGN.md) across both panes. Try [a lighter theme and more space](docs/files-paper.png), change the style of one control or [paint a preview yourself](examples/files_preview.zig). The second command [freezes a 38-column layout](docs/layout-viewer.png). [Inspect clipping and contrast](docs/LAYOUT-INSPECTION.md) and press **F12** to return to the live view. Files requires the source tree after v2.0.0.

```sh
zig build files -- --theme paper \
  --density spacious src
zig build files -- --inspect-layout 38 14 \
  --filter target reports
```

## Select data with a graph

<picture>
  <source media="(max-width: 700px)" srcset="docs/plot-narrow.png">
  <img src="docs/plot.png" alt="Three blackbody spectra with a probe at 502 nm, near the peak of the 5,772 K curve.">
</picture>

Run `sh demo.sh plot`. Press **2** to follow the [5,772 K spectrum](docs/PLOT.md), then **← →** to find its peak at 502 nm. Plot fits the graph to the window and keeps every sample, even in the [cell view](docs/plot-cells.png).

Try your own CSV in a foreground POSIX shell. The missing measurement at four seconds leaves a gap. Drag across the graph and press **Enter** to send the header and visible rows to `cat`. Press **e** to keep just one sample.

```sh
printf '%s\n' seconds,ms 0,6 \
  1,9 4, 10,85 16,8 |
  sh demo.sh plot --tty - | cat
```

## Explore the examples

[Browse the screenshots](docs/contact-sheet.png) with [Contact sheet](docs/TILES.md), a Tidal app that loads PNGs in the background and prints the paths you mark. [Reproduce the captures](docs/TERMINAL-CAPTURES.md).

| Try from the repository | Look for |
| --- | --- |
| [`zig build preferences`](docs/PREFERENCES.md) | Edit a JSON profile, review the changes and pipe the result to another command. |
| [`zig build easing`](docs/MOTION.md) | Drag a Bézier handle and export the curve as CSS. |
| [`zig build palette`](docs/PALETTE.md) | Check contrast after reducing a theme to 256 colors. |
| [`zig build timings`](docs/TRACE.md) | Find a slow frame and select the interval around it. |
| [`zig build sheet`](docs/SHEET.md) | Select a rectangle of daylight hours with the keyboard. |
| [`zig build logs`](docs/LOGS.md) | Find an error across files and drag the divider for context. |
| [`zig build jobs`](docs/JOBS.md) | Jump to the last of 100,000 jobs with End. Only visible rows need labels. |
| [`zig build demo`](docs/GRAPHICS.md#horizon) | Sample a wave, rotate a knot and inspect a Unicode glyph. |

Use [Changes](docs/DIFF.md) to select a line on either side of a patch and return its path and line number. In a Git checkout with at least two commits, [Review](docs/GIT-REVIEW.md) opens a [map of the last commit](docs/git-review-map.svg).

```sh
zig build changes -- \
  --sample --split --pick
zig build review -- \
  --base HEAD~1 --map
```

For Python, [measure a translated label to the pixel](docs/LABELS.md). For a non-interactive pipeline, [Meter](docs/LIVE.md) reports progress on stderr and leaves the data on stdout untouched.

The v2.0.0 Jobs executable for Linux x86-64 is 207 KiB. Its first frame reached a pseudo-terminal in a median of **2.06 ms** across 60 warm starts. [Startup time and memory for six apps](docs/VALIDATION.md#launch-time-and-memory)

For a browser preview, download a raw HTML file and open it locally. [Horizon](TidalDemo.html) · [Widget gallery](TidalKit.html) · [Studio](TidalStudio.html) · [Session viewer](TidalSession.html)

## Before you ship

- Design for [keyboard and color accessibility](docs/ACCESSIBILITY.md), [IME input](docs/IME.md), [text width](docs/TEXT-WIDTH.md) and [small windows](docs/ARRANGE.md).
- Check [performance measurements](docs/PERFORMANCE.en.md), [typing latency](docs/TYPING.md), [design choices](docs/ECOSYSTEM.md) and the [migration guide](docs/PORTING.md).
- Run `zig build test test-apps` before [contributing](CONTRIBUTING.md). See the [AI coding guide](docs/AI.md), [agent skill](skills/tidal-kit/SKILL.md), [changelog](CHANGELOG.md) and [security policy](SECURITY.md).

[MIT license](LICENSE) · [Third-party notices](NOTICE)
