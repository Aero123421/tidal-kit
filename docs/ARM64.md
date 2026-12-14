# Linux ARM64 runtime checks

A 2.0.0 preview build passed the following checks under QEMU user-mode on Linux x86-64. The host supplied the kernel and pseudo-terminals. These results do not establish behavior on physical ARM hardware, performance, glyph rendering or Japanese IME composition.

## Packaged applications

The [runner](../tests/arm64.py) ran all 24 ReleaseSafe binaries from `dist/linux-arm64/bin`. Every command printed the same help for `-h` and `--help` on redirected streams. The [SDK checks](../tools/verify.py) covered 18 programs with actual inputs or exports. The [terminal suite](../tests/integration.py), [Git tests](../tests/git_review.py) and additional fixtures exercised the remaining programs.

| Binary | Observed result |
| --- | --- |
| `demo` | Two sizes of [Horizon](horizon.svg), [Orbit](orbit.svg) and [Type](type.svg) matched all four reference exports byte for byte. The PTY test exercised the probe, drag rotation and glyph inspector. |
| `editor`, `gallery`, `hybrid` | Saved a draft with a UTF-8 BOM and CRLF line endings, edited a file named `--help`, reached row 1,000,000 in the gallery and kept the wind setting after resizing the cell view. |
| `tidal-review` | Eleven cases used temporary repositories with the host's Git executable. They included staged and unstaged changes, unusual paths, binary files, the file map and interactive navigation. The test verified that leaving the review preserved the index and working files. |
| `projects` | Text and SVG exports passed at thirteen sizes from 1×1 through 120×36. The default SVG matched [projects.svg](projects.svg) byte for byte. The 60×17 snapshot matched [the published frame](COMPONENTS.md) after trimming trailing spaces. Invalid arguments failed without writing to stdout. |
| `compose` | A 60 × 12 UTF-8 draft showed the expected two lines, Japanese text and submit hint without any terminal escapes. |
| `jobs`, `worker` | The virtual queue and initial file hash prompt produced their expected snapshots. Jobs accepted a UTF-8 row and reported the bad ID on line 2 without opening the terminal. |
| `changes` | Piped input and the sample produced the expected counts with `--once`. Empty input returned zero counts. Malformed and oversized inputs failed. |
| `logs` | `--once` reported the warning, first error and missing file without echoing log text. |
| `stream` | `--once` reported three lines, one error, one clipped line and one repaired line for mixed CRLF, long and invalid UTF-8 input. |
| `choose` | Typing `京` and Enter on the controlling terminal selected `東京` from piped input. stdout preserved both surrounding spaces and the newline. The process restored the terminal settings. |
| `studio`, `inspect`, `contact-sheet` | Checked a 400 × 280 RGB frame. Ten [Inspect cases](../tests/inspect_cli.py) covered maps, PNG differences, navigation and exit during a stalled transfer. Twelve [contact sheet cases](../tests/contact_sheet.py) covered rapid marking, narrow pages and paths through a pipe. |
| `commands` | Three [PTY tests](../tests/commands.py) handled command aliases, disabled actions, paste, resizing and contrast settings on a monochrome screen. |
| `sheet`, `plot`, `timings` | Verified the selected CSV record after sorting, a logarithmic chart with a missing sample and the summary of a selected time range. |
| `palette`, `easing`, `meter`, `scroll-form` | Exported a high-contrast theme and a CSS timing curve, copied arbitrary bytes while reporting progress separately, and tested settings, cancellation and saving. |

## Programs built from source

| AArch64 program | Observed result |
| --- | --- |
| Zig Debug core tests | 844 passed |
| Three C11 clients of the packaged shared libraries | 299 ABI references linked, both version calls passed, grid and pixel smoke tests passed |
| [C and Wasm](../tests/portable_outputs.py) | Nine C programs ran under QEMU in both link modes. Each set produced 60,015 bytes identical to the host Node/Wasm output, including editor, SVG, RGB and PNG results |
| [Generated C apps](C.md) | Counter and Queue tests passed. Help text and snapshots matched Linux x86-64 |
| Go 1.24.4 with cgo | 219 binding tests and examples plus 8 Jobs tests passed in each link mode |
| Rust 1.74.0 on `aarch64-unknown-linux-gnu` | With `pixels` enabled, 2 unit tests, 230 integration tests and 26 example tests passed in each link mode. Standalone clients passed 13 PTY cases per mode. Projects and Compose snapshots matched their Linux x86-64 Rust equivalents. Cross-target doctests were skipped. |
| CPython 3.13.5 and the Linux AArch64 wheel | All 290 [binding tests](../bindings/python/test_tidal.py) passed, including PTY, paste recovery, keyboard input and pipes. |
| Static C11 client | The grid smoke test ran on QEMU with no shared library search path set |
| `hello` | The terminal stream contained `こんにちは、世界！`. Escape left the alternate screen and the process restored the terminal settings. |

The [Zig 0.17.1 adapter test](../tests/zig17.py) also ran the Linux ARM64 examples under QEMU. Set `QEMU_AARCH64` to the emulator path and `QEMU_LD_PREFIX` to the guest sysroot to include this check.

The Rust run used a separate cross-toolchain. With a matching AArch64 Rust standard library, a cross linker and a QEMU runner configured for Cargo, set `TIDAL_LIB_DIR` to the absolute path of `dist/linux-arm64/lib`. Make the shared libraries available to the guest loader. From `bindings/rust`, run `cargo test --locked --offline --target aarch64-unknown-linux-gnu --features pixels` and repeat with `--features static,pixels`. Add `--examples` in each mode to test the examples. Pass the same target and feature options to `cargo run --example compose -- --snapshot` and `cargo run --example projects -- --snapshot`, before the `--` separator. The Rust tests below the ABI boundary and the separate PTY cases use different harnesses. The Python runner below covers the Zig, C and Go checks.

The Python run used the AArch64 interpreter and libraries from Debian 13. We installed the wheel with `pip install --no-deps --no-index --platform linux_aarch64 --target <directory> <wheel>` and exposed the resulting package to the guest interpreter. With no system-wide binfmt registration, we pointed `sys.executable` at a launcher for the same interpreter under QEMU. That kept subprocesses on ARM64. We imported the package twice to warm the guest bytecode cache before running `test_tidal.py`. Cold startup under emulation had exceeded the five-second timeout in three prompt tests. The pass count is for the warm run. On the target machine use [the isolated wheel test](../tests/compat_wheel.py) with `--wheel` instead.

## Reproduce from the source tree

The run used Zig 0.14.1, Python 3.12.14, Debian 13's `qemu-user` 1:10.0.13+ds-0+deb13u1 and `libc6-arm64-cross` 2.41-11cross1. Put `zig` and `qemu-aarch64` on PATH. The default sysroot is `/usr/aarch64-linux-gnu`. For locally extracted packages, pass the directory containing `lib/ld-linux-aarch64.so.1` via `--sysroot`.

Run the checks against a staged distribution with the following command. Install Git on the host to include repository tests. The runner skips those tests if it cannot find Git.

```sh
python3 tests/arm64.py --prefix dist/linux-arm64 --apps --go
python3 tests/portable_outputs.py --prefix dist/linux-arm64 --qemu-sysroot /usr/aarch64-linux-gnu
python3 tests/portable_outputs.py --prefix dist/linux-arm64 --qemu-sysroot /usr/aarch64-linux-gnu --static
```

The C and Go clients use the supplied headers and shared libraries. When the SDK includes `libtidal_static.a`, the runner also links and executes a C client and the Go suite with the archive. The runner checks the packaged applications whenever the prefix contains a `bin` directory. Use `--apps` to require them even if the directory is missing.

Without a staged distribution, run `python3 tests/arm64.py --go`. This builds the SDK, core tests, clients, `hello` and `choose` in a temporary directory and skips the packaged export and summary checks. Both modes invoke QEMU directly without binfmt registration. Omit `--go` to run without a Go toolchain.
