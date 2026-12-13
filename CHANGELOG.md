# Changes

## 2.0.0 (unreleased)

### Build a terminal app

- Explore a wave, a rotating trefoil and an editable Unicode cell map with [the terminal demo](docs/GRAPHICS.md#horizon). Export any scene to SVG. The [Projects starter](docs/STARTERS.md) now includes weekly activity and queue progress.
- Open a [Git file map](docs/GIT-REVIEW.md) with `zig build review -- --base HEAD~1 --map`. Zoom from a group to a file, then click a hunk or a source line. The sidebar illustration tracks review progress.
- Use [diverging bar charts](docs/CHARTS.md) and [Dusk diff views](docs/DIFF.md#make-changes-stand-out) with inline edits, syntax colors and mouse selection in Zig, C, Rust and Go. ABI 1 adds five native functions. Existing themes keep their defaults.
- Indexed color now uses the xterm grayscale ramp as well as the color cube. Check a palette with `ui.testing.contrastRatio`. SVG draws block elements with exact geometry.
- Review tracked changes, staged files or a branch with [`tidal-review`](docs/GIT-REVIEW.md). Search paths and patches, mark files as viewed and export a screen for a code review. Install just the executable with `zig build install-review`.
- [Find a source line](docs/DIFF.md#jump-to-a-row-or-search-source-text) and restore either side of a split replacement from Zig, C, Rust and Go. Matching uses Unicode simple case folding.
- Generate an offline Zig 0.14.1 app with `zig build new -- my-app`. Add `--template projects` for a searchable review queue, `--template compose` for a multiline draft or `--template jobs` for a virtual list. Each [starter](docs/STARTERS.md) includes a local SDK and tests.
- Use `python3 tools/new.py rust my-app` or `python3 tools/new.py go my-app` for the same four templates with a local static SDK, headless tests and the implementation skill.
- Combine typed [form controls](docs/COMPONENTS.md), responsive layouts, keyboard shortcuts, mouse capture, dialogs and light or dark high-contrast themes. Export plain grids or static SVG previews without opening a terminal.
- Embed a searchable `Picker` or a multiline [TextArea](docs/TEXTAREA.md) in Zig, Rust and Go. Test input, paste, resize and the passage of time on a manual clock. Keep CLI output separate from the interactive screen with [controlling-terminal and inline modes](docs/TERMINAL.md).
- Filter [commands](docs/COMMANDS.md) by title or alias, review [split patches](docs/DIFF.md) with automatic narrow-screen fallback and [pick from 100,000 jobs](docs/JOBS.md) in Zig, Rust or Go. The Jobs example can return IDs from a tab-separated stream. It identifies the row and field of malformed input without printing the supplied values.
- Deliver [worker notifications](docs/WORKERS.md) while unfocused without a polling timer, including Go context cancellation. Reproduce worker signals, raw input and inline geometry on [test screens](docs/TEST-SCREEN.md).
- Browse [tables, trees and bounded logs](docs/DATA.md), [inspect unified patches](docs/DIFF.md) and [consume streams](docs/STREAMING.md) with cancellation and backpressure. Data ticks pause on blur, skip missed intervals and keep working with reduced motion.
- Standalone pickers accept a full 4,096-byte clipboard line. Rejected edits display a warning and block accidental confirmation. Log search reveals matches beyond the right edge, and arrow keys pan through long lines.
- Search with Unicode simple case folding. Keep decomposed Hangul and longer joined emoji together in the grid and editor within the [documented limits](docs/TEXT-WIDTH.md).
- Align the terminal cursor with focused text inputs so [Japanese IME composition](docs/IME.md) follows the caret. Preserve non-ASCII results after restoring a Windows console code page.
- Keep full-screen Kitty images seamless when the terminal enlarges a limited-resolution raster. At native resolution the hybrid backend still transmits only changed tiles.
- Adjust the Session CLI redraw ceiling independently of preview dimensions with `--max-fps N`. The default remains 30. Faster redraws can [reduce input delay](docs/SESSION-PERFORMANCE.md) on a local terminal.
- Keep individual history entries for [repeated screenshots](docs/SESSION-PERFORMANCE.md#repeated-screenshots). Supplying `imageSHA256` lets the worker verify the input and reuse a matching thumbnail from another capture.

### Integrate and upgrade

- [Rust and Go](docs/INSTALL-NATIVE.md) gain the native application loop, layout and widgets, a test screen and optional static linking on the three supported POSIX targets. The Go module path now ends in `/bindings/go/v2`.
- Check local prerequisites with `python3 tools/doctor.py`, create standalone Rust or Go path dependencies with `tools/new.py --library`, or use the [Zig 0.17.1 adapter](bindings/zig17/README.md) with a matching static SDK. Generated Rust and Go dependencies select their static libraries automatically. The adapter includes a picker, a multiline editor, a virtual list and a test screen.
- The native interface adds 55 functions for a total of 106 grid and pixel exports. The 51-function Wasm surface and ABI version 1 are unchanged. React and Solid now require `tidal-kit@^2.0.0`. See [migration](docs/MIGRATION.md) for the optional Zig callbacks `tickIntervalMs` and `onTick`.
- Removed the standalone Monitor and Momus demos and dedicated fixtures. Reusable metrics and text APIs remain available.

### Verify and distribute

- Open [TidalDemo.html](TidalDemo.html) from disk to try the same Zig scenes and export the current frame as SVG. Resize the grid down to 36 × 12 cells or insert text in Type with a mobile keyboard.
- The [offline browser demos](playground/README.md) switch between English and Japanese. The Node session viewer can cap [image preview size](docs/SESSION-PERFORMANCE.md) on slow connections.
- Added an English [implementation skill](docs/AI.md), runnable guides, relocated SDK checks, cross-language PTY tests, static and shared consumer checks and [reproducible measurements](docs/COMPARISON.md).
- The local release process builds an unsigned SDK ZIP with checksums, a Zig source archive, an installable skill, npm tarballs and Python wheels. It also builds [standalone Rust and Go packages](docs/INSTALL-NATIVE.md#choose-a-package) for each static target. Publication is separate.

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
