# Tidal Kit 2.0.0 validation

The release candidate targets **Linux x86-64** for interactive cell applications and headless rendering. It is unsigned and unpublished. The results below were collected in a Linux development environment. Separately, [the hosted run for `fd93e85`](https://github.com/Aero123421/tidal-kit/actions/runs/49080814631) passed all eight jobs, including macOS arm64, Windows x64 and both Linux targets. That run predates `tidal-review`. See the [latest checks](https://github.com/Aero123421/tidal-kit/actions/workflows/ci.yml) for newer commits.

## Compatibility in 2.x

We plan to ship compatible fixes in patch releases and compatible additions in minor releases. Changes that require application edits or drop a supported toolchain belong in a major release with migration examples and tests for existing callers. [Upgrading from 1.x](PORTING.md) explains which packages need to move together.

- **Zig** uses 0.14.1 for the source framework. Our compatibility tests exercise the event loop, public input events, canvas, renderer and the documented controls, data views, worker notifications and test screens. Avoid depending on internal fields, binary cell layouts or the colors of a demo. The [0.17.1 adapter](../bindings/zig17/README.md) has a smaller interface.
- **Rust and Go** own their app state and concurrency. Both expose interactive and headless screens, input, layout, Markdown, search, multiline editing, lists, commands, patch views and wakeups. Typed Zig forms, data views and `Mailbox` are Zig APIs. Check the [Rust](../bindings/rust/README.md) and [Go](../bindings/go/README.md) guides for target and linker requirements.
- **C and WebAssembly** keep ABI 1. New native exports can require a newer library, so ship matching headers, libraries and bindings. **JavaScript** compatibility covers public ES modules and type declarations. Use the 2.x core with the corresponding React and Solid adapters.

## What passed

| Area | Evidence |
| --- | --- |
| Zig 0.14.1 | 294 library tests and 38 application tests passed in both Debug and ReleaseSafe, plus the standalone starter test. The [four templates](STARTERS.md) include their own SDK and tests. The [Zig embedding examples](EMBED.md) also run outside the repository. |
| Zig 0.17.1 | The [separate adapter](../bindings/zig17/README.md) and four examples (Counter, Projects, Compose and Jobs) built against an extracted native SDK, including interactive Linux x86-64 checks, Linux arm64 under QEMU and a cross-link for macOS arm64. |
| Git review | [Eight cases](../tests/git_review.py) on Linux x86-64 covered tracked changes before the first commit, staged and unstaged views, branch comparisons, binary files, unusual paths and terminal interaction. The interactive test checked the Git index and working file after exit. [Layout tests](../examples/review/model.zig) exercise widths from 1 to 160 cells. |
| Terminal behavior | [PTYs](../tests/integration.py), [libvterm](VTERM.md), [tmux](TMUX.md) and a [local SSH channel](SSH.md) exercised resizing, Japanese text, cancellation and terminal restoration. The paused demo emitted no bytes during five seconds. |
| xterm and Japanese IME | Four [xterm 398 checks](XTERM.md) ran on a private virtual display. The [Fcitx 5 and Anthy run](IME.md) covered cancelling a preedit, converting `にほんご` into `日本語`, submitting a multiline draft and checking the original terminal settings. |
| Unicode | [Emoji 15.0](TEXT-WIDTH.md) tested 3,655 fully qualified entries. Of those, 3,652 occupied two columns, round-tripped and edited as one unit. Three flags with invisible tags are deliberately filtered. |
| Image protocols | Ran Review on [kitty 0.41.1](KITTY-JS.md) and [xterm 398 with SIXEL](SIXEL.md) under Xvfb. Checked restored image regions and terminal settings after resizing and switching views. |
| Standalone dependencies | [Six Rust and Go archives](INSTALL-NATIVE.md#choose-a-package) matched the files produced by the local generator. Each host package supplied the example from its own README. Linux x86-64 consumers built with ordinary Cargo and Go commands, with the full SDK removed. The Go example also built from a vendor tree after removing the original dependency. |
| Native starters | [Eight generated projects](../tests/native_starters.py) moved to new paths containing spaces and Japanese text. Each tested and built offline. All four Go apps also passed after `go mod vendor` and removal of the generated `sdk/`. A checkout with `*.a` and `dist/` ignored retained the required static archives. The Rust and Go Projects, Jobs and Compose snapshots agreed after removing the SDK. The [local dependency tests](../tests/native_library.py) cover a Rust workspace, Go vendoring and moving the dependency. [Setup diagnostics](../tests/doctor.py) check for incomplete SDKs. |
| Rust and Go | Linux x86-64, Rust 1.74.0, 1.85.1 and 1.100.1, Go 1.20, 1.24.4 and 1.27.5, shared and static. [Separate consumers](../tests/widgets_parity.py) produced the same text in 400 sizes. For each link mode the cross-language suites passed 36 [Compose](../tests/compose.py), 29 [Jobs](../tests/jobs.py) and 16 [worker](../tests/workers.py) cases. The [palette and diff clients](../tests/review_parity.py) produced 12 identical frames across Zig, Rust and Go. Static examples run after removing the SDK from the runtime environment. |
| C and Wasm | ABI 1, 101 native functions including pixels and 51 Wasm functions. [Three C clients ran on Linux x86-64](../reports/c-client-linux-2.0.0.json). Native and Wasm output agreed on 183 ANSI frames and 172,800 RGB bytes. [13 cross-target links](../reports/c-client-links-2.0.0.json) plus [three static links](../tests/static_clients.py) passed. |
| Other hosts | Node.js 20, 22 and 24, the React and Solid adapters, an installed JS consumer, Python 3.9.25, 3.12.14 and 3.15.2. Tested the standalone wheel, environment checks and generation of Rust and Go projects on all three Python versions. [Guide and skill tests](../tests/documentation.py) compile examples extracted from both READMEs, the skill and the source guides. |
| Browser | The three self-contained HTML pages ran offline in Chromium in English and Japanese. Checks included viewports from 320 to 1440 pixels, WebAssembly unavailable, PNG output and reduced motion. Studio exports matched the visible frame byte for byte from keyboard and touch, including a retry after an encoding failure. The environment blocked direct `file://` navigation, so these runs loaded the file contents in memory. The [Coast and Projects replays](../playground/tour_check.py) each showed four distinct captures, returned to frame one and stayed still with reduced motion. |
| Performance | Three one-hour exercises covered [grid rendering](../reports/soak-2.0.0.txt), [image output on a PTY](../reports/images-pty-2.0.0.txt) and [session replay](../reports/session-2.0.0.json). The [repeated capture test](SESSION-PERFORMANCE.md#repeated-screenshots) checks that digest-based reuse keeps the same frames and memory limits. The [live typing check](SESSION-PERFORMANCE.md#choosing-a-redraw-limit) measures 864 keystrokes across three preview and redraw settings. A [separate PTY test](../tests/node_terminal.py) sends input during an active Kitty transfer. Read the [terminal typing measurement](TYPING.md) and [JS workload and timing limits](COMPARISON.md) before comparing JS buffers. |

## Rebuilding from source

Before adding `tidal-review`, we rebuilt in a different directory with an empty Zig cache and only source files. An initial check on Linux found identical libraries, headers, Wasm modules and offline HTML pages. Seven of 56 example executables differed. Repeated compilations of Compose produced identical input IR but two different optimized versions of the same code with Zig 0.14.1. We pinned inlining at the Unicode call sites while preserving the public function type. Five independent builds of each of the seven affected examples then agreed within each group. A fresh build of the complete distribution matched all 81 native files across four targets, both Wasm libraries and all three offline HTML pages. This is evidence for the tested Linux host and toolchain. Other compiler or packager versions can produce different bytes.

## Preview targets

- [Linux arm64](ARM64.md) ran under QEMU with the Linux host kernel. The library tests, nine packaged applications, C clients and Rust and Go tests passed.
- [Windows x64](WINDOWS-QA.md) ran under Wine 10. Seventeen successful CLI outputs matched Linux, including three Studio frames. Four DLL clients and a separate command and diff client passed. The latter produced identical snapshots and ANSI (13,065 bytes). The Windows checks exercised 39 private console sessions, including 12 word-selection cases with Japanese text under code pages 437 and 65001. After the TSV diagnostics changed, the Jobs application passed four console sessions and matched Linux on all three snapshots and twelve malformed input cases. The tests also sent 12,000 DLL notifications. Console contents and settings were checked independently of font rendering. Wine displayed replacement characters for some emoji. The hosted Windows runner exercises a private console. Desktop terminal emulators and IMEs still need manual testing.
- macOS arm64 has application and library cross-builds plus shared and static C link checks. The hosted macOS 15 run above also exercised the native terminal and bindings.

These checks do not cover a physical keyboard, other input methods, all font stacks, a physical display or a remote SSH service. The terminal can disagree with a grid about cell widths. Keep a text fallback. The [full verification log](VERIFICATION.md) gives individual counts and caveats in Japanese.

## Check a downloaded SDK

On Linux x86-64, extract the full SDK with `unzip` to preserve executable permissions. Run these checks from the extracted `tidal-kit` directory with Python 3.9+. They do not install dependencies or send reports to the project.

```sh
python3 tools/verify.py --terminal --expect-host linux-x64
python3 -I tools/host_check.py --require-all
python3 tests/bundles.py --reports
```

- [Verify](../tools/verify.py) checks the manifest and runs the native API and sample programs. `--terminal` adds private terminal sessions. Use `--files-only` to skip execution.
- [Host check](../tools/host_check.py) writes a JSON report to stdout or to a new file with `--out ../tidal-host.json`. It checks the manifest before running the native samples, private console, ABI checks and Node session example. For all five checks, put Node 20+ and Zig 0.14.1 on PATH. Without them the report can say `partial`. The `--require-all` flag makes a partial result exit with status 1. Compare `manifest_sha256` across machines to check whether they tested the same file list and hashes.
- [Bundle tests](../tests/bundles.py) check the nine inner packages against the SDK. `--reports` also checks recorded C client, JavaScript benchmark and Zig Compose input hashes. Omit this option when checking a build of your own.

Use a trusted distribution channel. The included SHA-256 manifest can detect a mismatch with packaged files. Authentication of the publisher requires a separate trusted source. See [migration](PORTING.md), [local release steps](../CONTRIBUTING.md) and [reporting a problem](../SECURITY.md).
