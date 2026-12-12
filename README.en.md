# Tidal Kit

**Build terminal interfaces in Zig with text, images and animation in the same view.** The renderer updates only changed cells. Use the Zig standard library alone or run the same core through WebAssembly in JavaScript.

[日本語](README.md) · [Download v1.2.0](https://github.com/Aero123421/tidal-kit/releases/download/v1.2.0/TidalKit-1.2.0.zip) · [API](docs/API.md) · [Examples](examples/) · [MIT](LICENSE)

![Tidal Kit Gallery running in a terminal](docs/gallery.png)

## Try Tidal Kit

- **Browser** — Extract the [release ZIP](https://github.com/Aero123421/tidal-kit/releases/download/v1.2.0/TidalKit-1.2.0.zip), open `TidalSession.html` and press Play to replay a conversation with code changes and screenshots. It works offline.
- **Terminal** — Run `node examples/session.mjs` from the project root with Node.js 20 or later. Use the arrow keys to select a record, Enter to expand it and Q to quit.
- **Zig** — With Zig 0.14.1, run `zig build gallery -Doptimize=ReleaseSafe` to explore the widgets.

The release ZIP includes native demos, npm tarballs and Python wheels under `dist/`. Git checkouts and GitHub’s automatic source archives omit that directory.

## Build an app against the SDK

Use Node 20 or later. The following creates a standalone screenshot notebook with a test that uses the same application callbacks and Wasm as the interactive UI.

```sh
node bindings/js/cli.js init notebook --embed
cd notebook
npm install --offline --ignore-scripts --no-audit --no-fund
npm test
npm start -- ../examples/review/desktop.png ../examples/review/mobile.png
```

Select a screenshot, type `:` and a note, then press Enter. Q exits and prints the latest 512 notes as JSON lines. Replace `onNote` in `main.js` with your product's integration. The UI and headless tests live in `review.js` and `review.test.js`. For an existing app, install `dist/npm/tidal-kit-1.2.0.tgz`. The [Zig source package](https://github.com/Aero123421/tidal-kit/releases/download/v1.2.0/tidal-1.2.0.tar.gz) also builds independently with Zig 0.14.1. See the [Zig integration](starter/README.md).

Use `view(controller, {id: "log"})` or the React `View` to embed a session. The `tidal-kit/testing` entry point accepts normalized input, steps a manual clock and measures ANSI and graphics output. Use `tidal-kit/captures` to pin thumbnails to specific records. The `session --events` CLI defaults to capture mode. Pass `--live-images` for mutable slots. Keep the originals in your application if a previous version must remain available. Update older adapters together with the core.

## Try the session viewer

Open [TidalSession.html](TidalSession.html) locally for an offline replay with original screenshots, or run `node examples/session.mjs` on Node.js 20+. This sample uses the same Zig/Wasm renderer, transcript and controller in the browser and terminal. Use the arrows to select, Enter to fold, `/` to find, End to follow, Z to focus the image, T to switch themes and Q to quit.

`node bindings/js/cli.js session --events log.jsonl before.png after.png` follows UTF-8 JSON lines. Append `{"id":"a","text":"Reading","image":1}` and then `{"id":"a","delta":" the first capture"}`. Slots refer only to paths supplied on the command line. Notes stay local. Clipboard export requires both `--clipboard` and Y. [Controller](docs/SESSION.md) · [Markdown](docs/MARKDOWN.md) · [Line editing](docs/LINE-EDITOR.md) · [SIXEL](docs/SIXEL.md) · [Local checks](docs/HOST-CHECK.md)

## Review agent output

Run `node examples/review.mjs --compare` in an interactive terminal with Node 20+. The offline example replays a short log alongside two screenshots of Tidal Proof. Press C for comparison, Z to focus, arrow keys to pin an image, F to follow and Q to quit.

The `Cell preview` indicator means the terminal is showing an approximation in text cells. Run `node examples/review.mjs --html review.html` and open the result offline for full-resolution comparison. Press 1 for original size and 2 to zoom. The export embeds original PNG bytes, including metadata. It leaves the event log out.

For live input, run `node bindings/js/cli.js review --events run.jsonl before.png after.png`. Append a UTF-8 JSON line like `{"agent":"Browser","text":"Mobile layout","image":2}`. The number selects an explicit local file. Use `tidal init my-app --agent` for a starter. See [ImageDeck](bindings/js/attachments.d.ts) and the [usage guide](docs/ATTACHMENTS.md). The decoder accepts non-interlaced 8-bit PNG. Await each load to retain every result. In a burst only the active and most recent waiting request are kept.

## Animation

![Tidal Studio](docs/studio.jpg)


Open [TidalStudio.html](TidalStudio.html) offline or run `sh demo.sh studio`. Keys 1–3 select a scene, Space pauses, A adjusts lighting and H hides the controls. In the browser use S for PNG export. In a recognized local Kitty or Ghostty terminal, M switches between RGB and cells in the same terminal session. Use --cells for classic terminals or --eco to limit the periodic refresh to 12 fps and resolution to 640 × 400.

[Paper Tide](examples/hybrid.zig) is a small example of one Zig model rendering two views. Build with `zig build hybrid -Doptimize=ReleaseSafe` or run `sh demo.sh hybrid`. The optional RGB24 engine has a [C interface](include/tidal_pixels.h) and [TypeScript interface](bindings/js/pixels.d.ts). To start a Node app with pixel drawing, add --pixels after the project name in the init command below.

## Try it locally

Open TidalKit.html in a WebAssembly-capable browser. This self-contained playground lets you change colors, step through an animation, and copy a working Node.js example.

For a terminal session, use a 120 × 36 UTF-8 true-color terminal. From the extracted bundle, run `sh demo.sh gallery` on Apple Silicon macOS or Linux x86-64 / arm64. On Windows x64 run `.\dist\windows-x64\bin\gallery.exe`. Press 1–5 for scenes, t for colors, ? for help and q to exit. Choose **5** and press **End** to jump to row 1,000,000 without generating all preceding rows.

You can also run `sh demo.sh editor notes.txt`, `sh demo.sh monitor`, or `sh demo.sh momus session.jsonl`. A missing path in Momus selects an embedded, fictional replay. The editor writes only on request. Use Ctrl+S to save and Ctrl+Q to exit.

## Build with Zig

```sh
zig build gallery -Doptimize=ReleaseSafe
zig build test test-apps --summary all
zig build apps native wasm pixels studio-web -Doptimize=ReleaseSafe
zig build docs
```

See the [standalone package](starter/) and the [animated hello example](examples/hello.zig). Use `ui.run` for an event loop or `ui.Renderer` to embed the engine. After presenting, flush any buffered writer. Call invalidate if a committed frame was dropped. Borrowed canvases expire when the grid moves, resizes or is released.

## Start a Node app

Run the following from the kit with Node 20 or later. The starter vendors the core, so it also runs offline.

```sh
node bindings/js/cli.js init my-app
cd my-app
npm install --offline --ignore-scripts --no-audit --no-fund
npm test
npm start
```

Existing apps can install the tarballs under dist/npm. Use the core on its own or pair it with the [React adapter](bindings/react/) or [Solid signals](bindings/solid/). See the [TypeScript declarations](bindings/js/index.d.ts). For other hosts see the [C ABI](include/tidal.h), [Python](bindings/python/), [Rust](bindings/rust/) and [Go](bindings/go/) bindings. The host owns terminal setup and input polling when using the C ABI.

## Status

Linux x86-64 has runtime coverage. The Linux arm64 build has partial runtime coverage under QEMU. The Windows x64 and macOS arm64 targets are cross-built and still need native terminal testing. Native binaries are unsigned development builds. Review [verification notes](docs/VERIFICATION.md) and [security boundaries](SECURITY.md) before distribution. The optional font outlines ship under the SIL OFL 1.1. No package registry or remote repository is required for the core.

## Contributing

[Build and test](CONTRIBUTING.md) · [Report a bug](https://github.com/Aero123421/tidal-kit/issues) · [Security policy](SECURITY.md) · [Changelog](CHANGELOG.md) · [Third-party notices](NOTICE)
