# Changes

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
