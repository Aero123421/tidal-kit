# Changes

## 2.1.0

Use Zig 0.14.1 to build the framework. Keep the bindings, headers, native libraries and Wasm files from the same revision. New functions extend ABI 1 and require a library that exports them. The [2.0.0 SDK](#200) retains its original examples and APIs.

### Install and distribute

- [Install the SDK command](docs/INSTALL.md) in your user directory and run `tidal dev`, `tidal test` and `tidal package` from a generated project. The SDK includes a Windows launcher. Linux installers and Homebrew and WinGet definitions pin the SDK checksum.
- [Create JavaScript and TypeScript projects](bindings/create-tidal-kit/README.md) with npm. [Cargo and Go packages](docs/REGISTRY-NATIVE.md) carry the static libraries for four targets.
- Explore four interactive examples in the bilingual [Wasm playground](docs/WEBSITE.md). Look up an API, resize a pane or export a frame as SVG.
- [Publish from a verified tag](docs/PUBLISHING.md). Public indexes have independent approval and propagation times. Use the SDK when a registry is unavailable.
- Choose a language and project with [`tidal new`](docs/NEW-PROJECT.md), or use [`tidal vendor`](docs/DISTRIBUTION.md#add-the-framework-to-existing-code) in an existing app. The npm CLI also creates offline JS and TS projects.
- [Build, package and verify](docs/DISTRIBUTION.md) generated apps. Ship a native executable, Python folder or Node bundle with runtime files and notices.
- Prepare [CMake and pkg-config SDKs](docs/C-INSTALL.md), [multi-target Rust and Go dependencies](docs/PORTABLE-DEPS.md) and [audited Linux wheels](docs/WHEELS.md). The [local release builder](docs/RELEASE-INTEGRITY.md) verifies a checksum list and generates a CycloneDX inventory.

### Build a screen

- A [project launcher](docs/PROJECT-CLI.md) creates, tests and previews apps in seven languages from the checkout. Use `./tidal dev APP --fit` to see the effect of an edit or resize. Replay a file with `--stdin-file` and pass app arguments after `--`.
- [Flow layout](docs/FLOW.md) wraps controls and returns click targets. [Text fitting](docs/READABLE-LABELS.md) preserves glyph boundaries and keeps a match visible. [Status lines](docs/DESIGN.md#keep-status-phrases-whole) shorten whole phrases by priority.
- [Shortcut scopes](docs/SHORTCUTS.md) switch the commands active in a dialog. Zig and JavaScript views can underline a button on hover. [Redraw limits](docs/MOTION.md#limit-redraws-during-a-drag) let a drag update state more often than it paints.
- The [design system](docs/DESIGN.md) shares styles across typed views and custom drawing. Scope a theme to one subtree, override an individual part and draw a disabled editor without leaving it interactive.
- [Shortcut bars](docs/HINT_BARS.md) measure, paint and route clicks from the same layout. Reserve space for a changing label, keep a trailing group visible or draw a high-resolution overlay. A [keyboard guide](docs/HINT_BARS.md#give-omitted-actions-a-place-in-help) can show the omitted actions as a scrollable page.
- [Nested dialogs](docs/DIALOGS.md) restore focus to the control that opened them. The [layout inspector](docs/LAYOUT-INSPECTION.md) shows which region received a click, which control has focus and where a parent clipped its contents.
- [Indexed ANSI lines](docs/LOGS.md) keep formatting across horizontal pans. Find the last occurrence of a field across color changes, then use its display columns to scroll and highlight it. [Diff rows](docs/DIFF.md) expose the source path, side, line number and text.

### Try the applications

- [Session and Review](docs/SESSION-PERFORMANCE.md) prioritize visible PNGs. Both accept `--preview-max` and `--max-fps`. The default redraw ceiling is now 120 fps. Live slots keep the last image visible while refreshing, and Kitty uploads can yield between tiles for input.
- [ImageDeck](bindings/js/README.md#keep-typing-during-a-png-change) supports cancellable loads, transferable input and progressive cell previews. Zig applications can [step through PNG scanlines](docs/ATTACHMENTS.md) and stop work after a page change, as in the contact sheet.
- [Approvals](docs/APPROVALS.md) keeps requests available after a stream ends and emits one JSON record per confirmed decision. The [Python Git reviewer](docs/GIT-REVIEW-STAGE.md) previews selected hunks before staging them.
- [Logs](docs/LOGS.md) can return a selected path and line with `--pick`. A short pane shows the end of a clipped search result above the log rows.
- [Files](docs/FILES.md) browses a directory, previews text and prints one absolute path by default. With `--multi`, mark paths across directories and review them with **F3**. Reload with **Ctrl+R**, inspect the exact filename with **F2** and use `--print0` for arbitrary path bytes. [Preferences](docs/PREFERENCES.md) edits a JSON document, confirms the result and prints it to stdout. Both run at 24 columns.
- [Changes](docs/DIFF.md) can return a selected line as JSON with `--pick`. [Choose](docs/CHOOSE.md) lets you review checked items with **F3** even when the current filter hides them.
- [Sheet](docs/SHEET.md) searches beyond the visible cells in the background. [Logs](docs/LOGS.md) preserves the search across files and reloads. [Inspect](docs/INSPECT.md) changes the comparison threshold in place and accepts clicks on the one-row legend.
- The [offline playground](TidalKit.html) lets you change the key guide and copy the matching Node example. The [manual](docs/MANUAL.md) opens a single section by file and heading.

### Test and upgrade

- The [test screen](docs/TEST-SCREEN.md) replays raw input in addition to decoded events. Focus-aware input can discard an incomplete paste on a window switch. Stale presses and hidden grid cursors cannot activate a new target after a resize.
- Fixed [Linux shared-library startup](docs/C.md) when the system math library loads first. Existing v2.0.0 binaries can still resolve the runtime functions they linked from Tidal. Fixed Windows console handling of focus records during a paste. See [platform coverage](docs/VALIDATION.md) before choosing a target.
- [Check your toolchain](docs/DOCTOR.md) before generating a starter. [Rust and Go starters](docs/STARTERS.md#try-a-starter-inside-a-parent-workspace) can run independently in a parent workspace. Source builds can select one app or test with [build filters](CONTRIBUTING.md#run-a-focused-test).
- Run `zig build bench-data -Doptimize=ReleaseSafe` to measure long log lines, editor reflow, virtual data and the cost of drawing a clickable guide as the viewport changes.

## 2.0.0

[Tidal Kit 2.0.0](https://github.com/Aero123421/tidal-kit/releases/tag/v2.0.0) includes a Zig framework, native and WebAssembly libraries, and [starters](docs/STARTERS.md) for Zig, Rust, Go, C, Python, JavaScript and TypeScript. See [platform validation](docs/VALIDATION.md) before deploying. Linux x86-64 is the primary runtime target. Linux ARM64, macOS ARM64 and Windows x64 builds are previews.

### Upgrade from 1.x

- Use [Zig 0.14.1](docs/EMBED.md) for the source framework. A [separate Zig 0.17.1 adapter](bindings/zig17/README.md) uses a smaller API with native archives. Review the optional callbacks and event handling in the [migration guide](docs/PORTING.md).
- The Go module path ends in `/bindings/go/v2`. Rust and Go support shared and static linking. Keep native libraries, headers and bindings together when upgrading.
- The C interface retains ABI 1. The [signature checks](tests/compat.c) cover 299 native exports across the core and pixel libraries. Of these, 216 are available in WebAssembly. Check for required functions when loading an older ABI 1 library.
- Save a standalone SVG from all seven languages. Plain and SVG snapshots in the bindings preview pending pictures as cells and keep the original transfers available for the terminal.
- React and Solid require `tidal-kit@^2.0.0`. Browser applications can use the [Canvas renderer](bindings/js/README.md) and the bundled Wasm files. Standalone terminal sessions use Node.js 20+.
- Removed the standalone Monitor and Momus demos and their dedicated fixtures. The metrics and text APIs remain available.

### Build a command or an interactive app

- Keep records on stdin and stdout while a [picker](docs/CHOOSE.md) uses the controlling terminal. Select across searches, handle NUL-delimited filenames and return original indices. Show [live progress](docs/LIVE.md) on stderr without reading keys.
- Compose [typed forms](docs/COMPONENTS.md), [responsive tracks](docs/ARRANGE.md), [split panes](docs/SPLIT.md), [dialogs](docs/POPOVERS.md) and [clickable key hints](docs/HINTS.md). Route focus by stable IDs, support [directional navigation](docs/NAVIGATION.md) and distinguish a click from a drag with [gestures](docs/GESTURES.md).
- Edit drafts with [TextArea](docs/TEXTAREA.md). Preserve source bytes through soft wrapping. Search, undo and track the revision saved by a worker. Reject a truncated paste as one operation. A resize retires stale pointer presses and a paste that loses its tracked destination.
- Use Unicode 17 grapheme boundaries and simple case folding within the [documented limits](docs/TEXT-WIDTH.md). Align [IME composition](docs/IME.md) with the caret and check [contrast and keyboard focus](docs/ACCESSIBILITY.md) in RGB, indexed and monochrome modes.
- Display [virtual lists](docs/JOBS.md), [selectable grids](docs/DATA-GRID.md), [long documents](docs/DOCUMENT.md), [logs](docs/LOGS.md) and [read-only patch views](docs/DIFF.md). Wake a waiting UI with [worker notifications](docs/WORKERS.md) and bound [streams](docs/STREAMING.md) during bursts.
- Run native callbacks in [C](docs/C.md), [Rust](docs/RUST-COMPONENTS.md), [Go](docs/GO-COMPONENTS.md) or [Python](bindings/python/README.md). Python includes typed wheels and an asyncio bridge. JavaScript and TypeScript share the [Node and browser package](bindings/js/README.md).

### Combine cells and pixels

- Draw [image panes](docs/PANES.md) next to editable text. Support Kitty graphics, [opt-in SIXEL](docs/SIXEL-PANES.md) and a cell preview. Map input through the fitted image. Reuse [cell layers](docs/LAYERS.md) behind controls.
- Fill and hit-test [vector paths](docs/VECTOR.md), paint [gradients and arcs](docs/PAINTS.md), measure [font masks](docs/LABELS.md) and export RGB surfaces as PNG. Use [scales](docs/SCALES.md) for irregular observations and [traces](docs/TRACE.md) for sampled data.
- Try [an image comparison](docs/INSPECT.md), [a selection of CSV rows](docs/PLOT.md), [a daylight spreadsheet](docs/SHEET.md), [a gallery of PNGs](docs/TILES.md), [a theme editor](docs/PALETTE.md), [a Bézier editor](docs/MOTION.md) or [a daily time picker](docs/QUIET-HOURS.md). The [terminal capture guide](docs/TERMINAL-CAPTURES.md) lists the steps behind each screenshot.
- Open the [Git file map](docs/GIT-REVIEW.md) and navigate to a hunk. In a [session transcript](docs/AGENT-UI.md), keep separate entries for repeated screenshots, reuse a thumbnail by verified digest and limit the redraw rate with `--max-fps`.

### Verify and distribute

- Generate a testable project and [check its prerequisites](docs/DOCTOR.md). Use [screen tests](docs/TEST-SCREEN.md) to replay events, inspect individual cells and detect unexpected redraws. [Cross-language checks](tests/cross_language.py) exercise shared and static builds.
- Search the [offline manual](docs/MANUAL.md) in English or Japanese. Open the [browser demos](playground/README.md) locally or try [Horizon, Orbit and Type](docs/GRAPHICS.md#horizon). The SDK also includes an [implementation skill](docs/AI.md) with runnable Zig tests.
- The [local packaging process](CONTRIBUTING.md#rehearse-a-release) produces an unsigned SDK ZIP, checksums, a Zig source archive, a skill archive, npm tarballs, Python wheels and [standalone Rust and Go dependencies](docs/INSTALL-NATIVE.md#choose-a-package) for all four targets.

## 1.2.0

- Added a standalone Zig source archive and `tidal init PROJECT --embed`. The notebook includes a working PNG integration and an offline test.
- Added non-consuming plain text snapshots in Zig, C, Wasm, JS, Python, Rust and Go. `tidal-kit/testing` runs the actual interactive draw and event callbacks on a manually stepped clock.
- Added `view` and React `View` for embedding a custom painter or SessionView. Covered buttons lose their input target. React and Solid support the image overlay, signal and output options.
- Fixed latest-update tracking, copy after a model change, repeated search, large diff line numbers and final tool status after a long stream. Incremental wrapping limits repeated layout work.
- Added `tidal-kit/captures` and optional PNG digest checks. Historical captures are the default for `session --events`. Use `--live-images` for mutable paths. Tall source PNGs are opt-in at the low level.
- Added opt-in standalone POSIX signal handling, improved Linux terminal shutdown when an image write stalls, and corrected the cursor position after joined emoji.
- ABI 1 has two new functions. Review [migration notes](docs/MIGRATION.md), [adoption](docs/ADOPTION.md) and [verification](docs/VERIFICATION.md) before upgrading.

## 1.1.0 · local release candidate

- Added `tidal session` and `tidal init PROJECT --session` for bounded JSONL streams, per-ID updates, Japanese search and editing, collapsible tool output, numbered unified diffs and screenshot review. The new ESM entry points are `tidal-kit/session`, `tidal-kit/markdown` and `tidal-kit/line-editor`.
- Added a self-contained browser replay with the original PNGs, an explicit clipboard writer and an opt-in SIXEL backend for terminals with known cell metrics. An optional overlay `prepare(ui)` runs before ANSI rendering.
- Kept Kitty compression active for large placements and improved tile selection. ImageDeck reuses an unchanged PNG for the same ID and tracks this in `stats.reused`. The worker compares the input digest before decoding.
- Added opt-in Zig `Image.drawQuadrants` and made split-tile compression work in a smaller workspace. The C and Wasm ABI version stays at 1.
- Added native client link checks, per-host installation reports and regression tests covering streaming, image output and package installation. See [verification](docs/VERIFICATION.md) for scope.

## 1.0.2

- Review displays the active rendering mode and distinguishes the original PNG dimensions from the space reserved in terminal cells. Refreshing a file no longer repeats its name in Activity.
- ImageDeck now uses area filtering, two-color quadrant blocks and a bounded preview cache in color cell mode. Direct PixelSurface.drawTo and the monochrome path keep their existing behavior.
- Added `tidal review --html FILE.html` for offline comparison of the original PNG files, with drag-to-pan and three zoom settings. The CLI can now retain up to 1280 × 960 pixels per preview for up to four images.
- Native binaries and both rendering Wasm modules are unchanged from 1.0.1.

## 1.0.1

- Added bounded PNG decoding in Zig, the optional pixel ABI and Wasm. PNG input can be downsampled without a full-sized decoded buffer.
- Added the Node ImageDeck worker, asynchronous Kitty tile presenter, review CLI and an agent starter. The new comparison example replays local desktop and mobile captures.
- Added origin offsets, optional lossless compression and adaptive animation pacing for native image sessions. Text and image sessions can coalesce input-driven redraws.
- Improved split UTF-8 input, kana and emoji editing, Windows console events and POSIX terminal restoration.
- Added Linux arm64 builds, wheel packages, ABI checks and terminal endurance tests. See [verification scope](docs/VERIFICATION.md) for native and emulated coverage.

## 1.0.0

- Added an optional CPU drawing surface, vector paths, font outlines, grayscale masks, compositing, backdrop blur and immediate pixel controls.
- Added Kitty tile updates, a shared event loop and opt-in live switching between text and pixel views. Image.drawMono maps luminance to text.
- Added a separate Tidal Pixels ABI 1 and tidal-kit/pixels for Node and browsers. The regular text entry point still loads just the core Wasm.
- Added Studio for native terminals and offline browsers, the Paper Tide hybrid example, a reproducible animation capture and a pixel starter.

- Added a native Windows console path, focus handling, motion preferences, and monochrome and 256-color options for host applications.
- Added RGB24 half-block images, direct Kitty and Sixel encoders, grid layout, wrapping, nested modal focus, capture and virtual lists.
- Added a multiline editor with history and search, streaming Markdown, lexical coloring, bounded logs and system metrics.
- Added Gallery, Monitor, Editor and Momus alongside the original animated demo. The offline playground now has three scenes and runnable Node.js examples.
- Added a JS starter CLI and layout inspection, React and Solid integrations, native Python wheels, Go and Rust wrappers.
- Preserved ABI 1 and added tidal_set_mode and tidal_batch. New bindings should use the shared library or Wasm from this release. A matching major ABI version alone cannot establish that these new symbols exist.
- Compressed common ZWJ chains into the existing 24-byte cell. Code inspecting continuation tokens should use unicode.unpack. The renderer skips untouched row ranges.
- Added package installation checks, PTY tests, native and Wasm output parity, a timed soak and a separate frame-volume test.

## 0.1.0

First local kit with a Zig canvas, animation primitives, input parser, renderer, JS/Wasm and Python examples.
