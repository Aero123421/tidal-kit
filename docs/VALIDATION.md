# Tidal Kit 2.0.0 validation

[Tidal Kit 2.0.0](https://github.com/Aero123421/tidal-kit/releases/tag/v2.0.0) targets **Linux x86-64** for interactive cell applications and headless rendering. Linux arm64, macOS arm64 and Windows x64 builds are previews. The SDK is unsigned.

In the [release rehearsal for `632a5b5`](https://github.com/Aero123421/tidal-kit/actions/runs/49320317437), four GitHub runners extracted the same SDK ZIP. All four passed the manifest, native API, private console, compatibility and Node session checks. Windows also built and ran the C starters from the ZIP with MSVC. The full SDK and eight Rust and Go archives matched the local build byte for byte. The measurements below come from separate development runs on Linux through 14 December 2026.

For the published build, download the [validation archive](https://github.com/Aero123421/tidal-kit/releases/download/v2.0.0/TidalKit-2.0.0-validation.zip) and check `revision.txt` against the release commit. Extract its files into a directory named `validation` beside the unpacked `tidal-kit` directory. Run this from `tidal-kit` to compare the four reports with your SDK's manifest.

```sh
python3 -I tools/host_check.py --compare ../validation/linux-x64.json ../validation/linux-arm64.json ../validation/macos-arm64.json ../validation/windows-x64.json --require-all
```

This checks the recorded results. To exercise your own terminal, follow [Check a downloaded SDK](#check-a-downloaded-sdk).

## Compatibility in 2.x

We plan to ship compatible fixes in patch releases and compatible additions in minor releases. Changes that require application edits or drop a supported toolchain belong in a major release with migration examples and tests for existing callers. [Upgrading from 1.x](PORTING.md) explains which packages need to move together.

- **Zig** uses 0.14.1 for the source framework. Our compatibility tests exercise the event loop, public input events, canvas, renderer and the documented controls, data views, worker notifications and test screens. Avoid depending on internal fields, binary cell layouts or the colors of a demo. The [0.17.1 adapter](../bindings/zig17/README.md) has a smaller interface.
- **Rust and Go** own application state and concurrency. Both expose interactive and headless screens, event routing, drawing, search, editing, data grids and wakeups. The [API map](API.en.md) covers the differences, including Zig-specific forms and mailboxes. Check the [Rust](../bindings/rust/README.md) and [Go](../bindings/go/README.md) guides for target and linker requirements.
- **C and WebAssembly** keep ABI 1. New native exports can require a newer library, so ship matching headers, libraries and bindings. **JavaScript** compatibility covers public ES modules and type declarations. Use the 2.x core with the corresponding React and Solid adapters.

## Launch time and memory

These figures describe the published SDK. To compare builds from source, use the [paired launch test](PERFORMANCE.en.md#compare-two-revisions).

How quickly can you open a list of 100,000 jobs? [Jobs](JOBS.md) generates labels for just the visible rows. [Inspect](INSPECT.md) does more work before drawing. It computes a terrain map, draws two revisions and indexes their differences. Both examples run locally without downloading data.

| Linux x86-64 program | Executable bytes | Median ms | p95 ms | Median RSS (KiB) |
| --- | ---: | ---: | ---: | ---: |
| Jobs | 212,304 | 2.06 | 2.85 | 404 |
| Projects | 352,416 | 2.08 | 3.62 | 560 |
| Compose | 288,088 | 2.05 | 3.32 | 560 |
| Plot | 546,720 | 2.75 | 8.61 | 948 |
| Inspect | 611,728 | 70.17 | 85.26 | 5,096 |
| Studio | 753,216 | 2.88 | 6.00 | 1,184 |

The [runner](../bench/launch.py) opened a fresh 96 × 24 pseudo-terminal for each launch. It timed Python's process creation through receipt of the complete first frame and then read the child's resident memory from `smaps_rollup`. Every frame had to match a reference byte for byte. Ctrl+C had to restore the terminal settings.

Each program ran once to warm the cache, then 60 times in rotating order on a shared Linux host with a four-CPU quota. The apps used cells and reduced motion. This excludes terminal display time, cold storage and image protocols. The RSS sample captures memory just after the frame arrives. Peak memory can be higher. See the [360 trials and executable hashes](../reports/launch-2.0.0.json). To reproduce with the full SDK on Linux x86-64, run `python3 -I bench/launch.py --prefix dist/linux-x64 --rounds 60`.

## Rendering endurance

The [one-hour run](../reports/soak-2.0.0.txt) completed 77,105,152 frames in 75,298 batches on Linux x86-64. A separate [five-hour run](../reports/soak-5h-2.0.0.txt) at `a4850d5` completed 295,129,984 frames in 288,213 batches. Both used the same renderer benchmark binary. Each batch created a renderer, resized it twice and drew up to 1,024 frames of multilingual text and Braille graphics. Every immediate repeat emitted zero bytes. The fixed allocator stayed at the same offset during each steady-state loop and peaked at 695,040 bytes in both runs.

The [workload](../bench/soak.zig) discards output. The counts describe the renderer and exclude terminal display speed and process RSS. To repeat the one-hour run with Zig 0.14.1, use `zig build soak -j1 -Doptimize=ReleaseSafe -- 3600`. See [how to record a run](../CONTRIBUTING.md#record-an-endurance-run) and the [parallel image and session results](SESSION-PERFORMANCE.md#sustained-image-and-text-output).

## Editing over a long session

The [12-hour test](../reports/interactive-2.0.0.json) completed 172,426 edits and 8,621 resizes. In each cycle the Python app searched a multiline paste, edited a match, received a worker’s save confirmation for the previous revision and checked the dirty flag before and after undo. A mouse click, Down and Enter had to activate the expected row in a 100,000-item list. Every seventh paste split a UTF-8 character across two writes.

The [driver](../bench/interactive.py) measured two round trips together, from the final paste write to the acknowledgement of the list choice. The p95 was 6.8 ms and the maximum was 264.489 ms. The timer excludes the deliberate input gap, resize handshake, pacing and terminal display. All 145 samples showed five open file descriptors. RSS ranged from 28.0 to 28.3 MiB. Ctrl+C restored the original terminal settings.

This run used development revision `1d85ee9` on Linux x86-64 and Python 3.12.14. Its report identifies the exact binding, library and runner by hash. To try a minute on your build, run `python3 -I bench/interactive.py --prefix dist/linux-x64 --seconds 60 --rate 4`. Use `--seconds 43200` for the full workload.

### Editing under faster input

Each row links to the samples for a single run. One cycle includes an edit, a delayed save acknowledgement, an undo and a list choice. The driver waits for the app and never sends a burst to make up for lost time. Latencies cover the two round trips described above. The driver groups durations into 0.1 ms buckets and reports the upper edge for each percentile, capped at the measured maximum. It sampled RSS and open file descriptors after the first cycle, every five minutes and before exit.

| Revision | Hours | Target/s | Actual/s | Cycles | Resizes | p50 ms | p95 ms | p99 ms | Max ms | RSS MiB | FDs |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| [1d85ee9](../reports/interactive-2.0.0.json) | 12 | 4 | 3.99 | 172,426 | 8,621 | 1.5 | 6.8 | 16.9 | 264.489 | 28.02–28.33 | 5 |
| [5f70bf3](../reports/interactive-target25-2.0.0.json) | 2 | 25 | 23.19 | 166,958 | 8,347 | 1.4 | 7.9 | 25.1 | 410.221 | 34.73–35.04 | 6 |
| [558d814](../reports/interactive-target50-2.0.0.json) | 2 | 50 | 45.85 | 330,107 | 16,505 | 1.2 | 6.2 | 21.6 | 368.961 | 34.73–35.10 | 6 |

The last run used the Python binding and Linux shared library in this SDK. The two earlier runs used the same driver with earlier libraries. Builds and other tests ran on the same host, so these rows describe completed work under load. All three apps restored terminal settings. To repeat the last run, use `--seconds 7200 --rate 50 --progress`.

## What passed

| Area | Evidence |
| --- | --- |
| Zig 0.14.1 | 844 library tests and 170 application tests passed in both Debug and ReleaseSafe. All 1,014 tests passed again from the [extracted source archive](../tests/zig_package.py). We generated and moved [four standalone apps](STARTERS.md), ran their 15 tests and compared output from the build command and the installed binary after relocation. The [embedding guide](EMBED.md) also ran outside the repository. |
| Zig 0.17.1 | The [separate adapter](../bindings/zig17/README.md) and four examples (Counter, Projects, Compose and Jobs) built against an extracted native SDK, including interactive Linux x86-64 checks, Linux arm64 under QEMU and a cross-link for macOS arm64. |
| Git review | [Eleven cases](../tests/git_review.py) on Linux x86-64 and arm64 under QEMU covered tracked changes before the first commit, staged and unstaged views, branch comparisons, binary files, unusual paths and terminal interaction. The interactive test checked the Git index and working file after exit. [Layout tests](../examples/review/model.zig) exercise widths from 1 to 160 cells and the file map through 161 columns. A [50,000-file test](../examples/review/map.zig) checks grouping and zoom. |
| Terminal graphics | [Eight reference frames](../tests/showcase.py) come directly from the programs. [Horizon, Orbit and Type](GRAPHICS.md#horizon) produced identical SVGs on Linux x86-64, Linux arm64 under QEMU and Windows x64 under Wine. The three scenes, review, Changes and Projects also ran inside kitty 0.41.1 on a private Xvfb display. |
| Terminal behavior | [15 integration cases](../tests/integration.py), [32 terminal I/O cases](../tests/terminal_io.py) and [69 libvterm comparisons](VTERM.md) covered resize, paste, cursor placement, output backpressure, cancellation and restoration. All 23 interactive programs returned to their original screen after a resize down to 1×1 and back in both color modes. Across 478 resizes, we cleared the emulator after each update and compared the full repaint with the saved rows. The [style test](VTERM.md#check-colors-and-text-styles) checked 256 frames per link mode, including changes between RGB, indexed color and monochrome. [tmux](TMUX.md) and a [local SSH channel](SSH.md) exercised multiplexing and remote input. The paused demo wrote no bytes in five seconds. |
| xterm and Japanese IME | Six [xterm 398 checks](XTERM.md) ran on a private virtual display. Changes switched between split and unified views during 288 resize requests per color mode. The initial and restored images matched pixel for pixel. The [Fcitx 5 and Anthy run](IME.md) covered cancelling a preedit, converting `にほんご` into `日本語`, submitting a multiline draft and checking the original terminal settings. |
| Unicode | The [Unicode 17 audit](TEXT-WIDTH.md#verify-the-policy) checked 766 official grapheme cases in both directions and at every byte offset. Of 3,944 fully qualified emoji, 3,941 round-tripped and edited as one two-column glyph. Tidal filters the tags in three regional flags. |
| Image protocols | Ran Review on [kitty 0.41.1](KITTY-JS.md) and [xterm 398 with SIXEL](SIXEL.md) under Xvfb. Checked restored image regions and terminal settings after resizing and switching views. |
| Standalone dependencies | [Eight Rust and Go archives](INSTALL-NATIVE.md#choose-a-package) matched the files produced by the local generator. Each host package supplied the example from its own README. Linux x86-64 consumers built with ordinary Cargo and Go commands, with the full SDK removed. The Go example also built from a vendor tree after removing the original dependency. |
| Native starters | [Eight Rust and Go projects](../tests/native_starters.py) moved to new paths containing spaces and Japanese text. Each tested and built offline. All four Go apps also passed after `go mod vendor` and removal of the generated `sdk/`. A checkout with `*.a` and `dist/` ignored retained the required static archives. The Rust and Go Projects, Jobs and Compose snapshots agreed after removing the SDK. The [local dependency tests](../tests/native_library.py) cover a Rust workspace, Go vendoring and moving the dependency. Both C starters include callback tests that ran on Linux, QEMU and Wine. Python starters ran with site packages disabled. [Setup diagnostics](../tests/doctor.py) check for incomplete SDKs. |
| Read-only installation | On Linux we extracted an SDK under a path containing Japanese text and spaces, removed write access and ran the host checks, CLI help, C, Rust and Go starters, Python wheel tests and npm consumers. The [Zig generator](STARTERS.md#use-a-read-only-sdk) initially copied read-only permissions. After the fix we tested a read-only Zig archive with umasks `027` and `077`, edited Projects and ran its nine tests. The generator produced identical contents for all 259 files in Projects on Linux x86-64, Linux arm64 under QEMU and Windows x64 under Wine. |
| Rust 1.74.0 | Shared and static, with and without pixels, in Debug and Release. With pixels enabled, each configuration passed 2 unit tests, 230 integration tests and 65 doctests. |
| Go | Go 1.24.4 passed the race detector, `go vet` and `GOEXPERIMENT=cgocheck2` checks with shared and static links, with and without pixels. We also tested Go 1.20.14. |
| Native applications | [Separate Rust and Go consumers](../tests/widgets_parity.py) agreed at 400 sizes. Each link mode passed 27 [app tests](../tests/native_apps.py), 60 [Compose](../tests/compose.py), 41 [Jobs](../tests/jobs.py) and 16 [worker](../tests/workers.py) cases. [Palette, diff and chart clients](../tests/review_parity.py) matched across 18 text and RGB ANSI frames in Zig, Rust and Go. |
| C and Wasm | [ABI 1](../tests/compat.c) covers 299 native exports including pixels, 12 inline helpers and 216 typed Wasm imports. [Three C clients](../reports/c-client-linux-2.0.0.json) ran on Linux x86-64. [13 shared client links](../reports/c-client-links-2.0.0.json) and [static clients on four targets](../tests/static_clients.py) passed. |
| Equivalent output | [17 scenarios](../tests/cross_language.py) ran twice, using shared and static links where available. Cases include layout, document navigation, charts, selection, editing, SVG, PNG and live output. The set spans Zig, C, C++, Rust, Go, Python, JS and compiled TypeScript. Native and Wasm rendering agreed on [183 ANSI frames](../tests/parity.py). |
| JavaScript and TypeScript | Node.js 20.20.2, 22.24.0 and 24.22.3 each passed 39 repository tests, 552 core tests, 37 React tests and 31 Solid tests. [Package tests](../tests/packages.sh) install the tarballs and compile consumers. [Guide and skill tests](../tests/documentation.py) run code from both READMEs, the coding skill and the guides. |
| Python | The [wheel test](../tests/compat_wheel.py) ran 290 tests in isolation with Python 3.12.14. Additional checks covered type annotations, 34 app cases, 13 widget cases and 13 CLI cases. Installation and starter checks also covered Python 3.9 and 3.15. |
| Browser | The four self-contained HTML pages ran offline in Chromium in English and Japanese. The [terminal preview](../playground/demo_check.py) passed touch, resize and text entry checks. Four exported SVGs [matched the native frames](../tests/demo_web.mjs) byte for byte. Checks included viewports from 270 to 1440 pixels, WebAssembly unavailable, keyboard image navigation, PNG output and changes to the reduced motion preference. Studio exports matched the visible frame byte for byte from keyboard and touch, including a retry after an encoding failure. The environment blocked direct `file://` navigation, so these runs loaded the file contents in memory. The [Coast and Projects replays](../playground/tour_check.py) each showed four distinct captures, returned to frame one and stayed still with reduced motion. |
| Performance | Grid rendering, image output on a PTY and session replay ran for one hour each with the [SDK inputs](../reports/endurance-2.0.0.sha256). The [five-hour results](SESSION-PERFORMANCE.md#sustained-image-and-text-output) cover an earlier build. The [repeated capture test](SESSION-PERFORMANCE.md#repeated-screenshots) checks that digest-based reuse keeps the same frames and memory limits. The [live typing check](SESSION-PERFORMANCE.md#choosing-a-redraw-limit) measures 864 keystrokes across three preview and redraw settings. A [separate PTY test](../tests/node_terminal.py) sends input during an active Kitty transfer. Read the [terminal typing measurement](TYPING.md) and [JS workload and timing limits](COMPARISON.md) before comparing JS buffers. |

## Rebuilding from source

We [rebuilt from a Git archive](../CONTRIBUTING.md#compare-a-clean-build-with-the-sdk) at revision `7fdd153` in a separate directory on Linux x86-64 with Zig 0.14.1. Both Zig caches started empty. We excluded the checked-in HTML and Wasm outputs from the archive. All **135 files** matched the working build byte for byte. That covers 96 executables, 17 library files and 12 installed headers for four targets, plus the two Wasm modules, four additional copies of the pixel module in native build directories and four offline HTML pages.

An earlier check found that seven executables could differ across builds with the same compiler. We traced it to a change in LLVM inlining and specified inlining at the Unicode call sites. Five clean compilations of each affected example then agreed. Different toolchains can still produce different bytes.

## Runtime dependencies

We inspected the executable headers of all 24 programs and both shared
libraries on each target. The table lists their direct library imports.

| Target | Imports | Check an example |
| --- | --- | --- |
| Linux x86-64 and arm64 | No ELF interpreter or `DT_NEEDED` entries | `readelf -Wld dist/linux-x64/bin/inspect` |
| macOS arm64 | `/usr/lib/libSystem.B.dylib`. The minimum deployment version is macOS 13. | `otool -l dist/macos-arm64/bin/inspect` |
| Windows x64 | `KERNEL32.dll` and `ntdll.dll`. Editor also imports `ADVAPI32.dll`. | `objdump -p dist/windows-x64/bin/editor.exe` |

These checks cover the packaged binaries. Your host application can have
additional dependencies. For example, the Python wheel needs a matching
Python interpreter and [Git review](GIT-REVIEW.md) runs the `git` command.
Inspect your own final executable after linking.

## Preview targets

These local checks supplement the hosted runner results. Wine tests of static clients predate the change to the Windows compiler runtime archive. The MSVC starter check above uses the updated archive.

- [Linux arm64](ARM64.md) ran under QEMU with the Linux host kernel. All 24 packaged applications, 844 Zig core tests, C clients, 290 Python 3.13.5 wheel tests and the Rust and Go checks passed. Nine C clients in each link mode matched the x86-64 host’s JS/Wasm output byte for byte.
- [Windows x64](WINDOWS-QA.md) ran under Wine 10. We checked 24 help screens, 18 exports and private Win32 consoles. We ran 25 C programs and both C starter tests. The Rust suite passed 258 cases per link mode. Go passed 279 top-level cases per mode (282 including the three Compose subtests) with both Zig cc and MinGW-w64 GCC 14. The installed Windows wheel passed 282 tests in a virtual environment and skipped eight POSIX cases. Console tests exercise input, redirection and settings restoration. Wine displayed replacement characters for some emoji. Testing on Windows with a desktop terminal and IME remains open.
- The packaged macOS arm64 binaries require macOS 13 or later. We cross-built the apps and libraries, then linked the Rust suite and [nine C clients](../tests/portable_outputs.py) in both modes. The Go package compiled to an archive with cgo in each mode. Final linking needed Apple SDK libraries and frameworks unavailable here. The hosted macOS 15 runner exercised the packaged build on Apple silicon. Desktop terminal and IME testing remain open.

These checks do not cover a physical keyboard, other input methods, all font stacks, a physical display or a remote SSH service. The terminal can disagree with a grid about cell widths. Keep a text fallback. The [full verification log](VERIFICATION.md) gives individual counts and caveats in Japanese.

## Check a downloaded SDK

On Linux x86-64, extract the full SDK with `unzip` to preserve executable permissions. Run these checks from the extracted `tidal-kit` directory with Python 3.9+. They do not install dependencies or send reports to the project.

```sh
python3 tools/verify.py --terminal --expect-host linux-x64
python3 -I tools/host_check.py --require-all
python3 tests/bundles.py --reports
```

- [Verify](../tools/verify.py) checks the manifest and runs the native API and sample programs. `--terminal` adds private terminal sessions. Use `--files-only` to skip execution.
- [Host check](../tools/host_check.py) writes a JSON report to stdout or to a new file with `--out ../tidal-host.json`. It checks the manifest before running the native samples, private console, ABI checks and Node session example. For all five checks, put Node 20+ and Zig 0.14.1 on PATH. Without them the report can say `partial`. The `--require-all` flag makes a partial result exit with status 1. Use [`--compare`](../CONTRIBUTING.md#compare-host-reports) to check results from several machines against this SDK.
- [Bundle tests](../tests/bundles.py) check the nine inner packages against the SDK. `--reports` also checks launch binaries, C clients, interactive and rendering workloads, and the inputs to the JavaScript and Zig Compose benchmarks. Omit this option when checking a build of your own.

Use a trusted distribution channel. The included SHA-256 manifest can detect a mismatch with packaged files. Authentication of the publisher requires a separate trusted source. See [migration](PORTING.md), [local release steps](../CONTRIBUTING.md) and [reporting a problem](../SECURITY.md).
