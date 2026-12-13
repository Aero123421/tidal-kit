# Linux ARM64 runtime checks

The 2.0.0 candidate passed the following checks under QEMU user-mode on Linux x86-64. The host supplied the kernel and pseudo-terminals. These results do not establish behavior on physical ARM hardware, performance, glyph rendering or Japanese IME composition.

## Packaged applications

The [runner](../tests/arm64.py) executed ten ReleaseSafe binaries directly from `dist/linux-arm64/bin`.

| Binary | Observed result |
| --- | --- |
| `demo` | Two sizes of [Horizon](horizon.svg), [Orbit](orbit.svg) and [Type](type.svg) matched all four README exports byte for byte. |
| `projects` | Text and SVG exports passed at thirteen sizes from 1×1 through 120×36. The default SVG matched [projects.svg](projects.svg) byte for byte. The 60×17 snapshot matched [the published frame](COMPONENTS.md) after trimming trailing spaces. Invalid arguments failed without writing to stdout. |
| `compose` | A 60 × 12 UTF-8 draft showed the expected two lines, Japanese text and submit hint without any terminal escapes. |
| `jobs`, `commands`, `worker` | The virtual queue, command dashboard and initial file hash prompt produced their expected snapshots. Jobs accepted a UTF-8 row and reported the bad ID on line 2 without opening the terminal. |
| `changes` | Piped input and the sample produced the expected counts with `--once`. Empty input returned zero counts. Malformed and oversized inputs failed. |
| `logs` | `--once` reported the warning, first error and missing file without echoing log text. |
| `stream` | `--once` reported three lines, one error, one clipped line and one repaired line for mixed CRLF, long and invalid UTF-8 input. |
| `choose` | Typing `京` and Enter on the controlling terminal selected `東京` from piped input. stdout preserved both surrounding spaces and the newline. The process restored the terminal settings. |

## Programs built from source

| AArch64 program | Observed result |
| --- | --- |
| Zig Debug core tests | 323 passed |
| Three C11 clients of the packaged shared libraries | 106 ABI references linked, both version calls passed, grid and pixel smoke tests passed |
| Go 1.24.4 with cgo | 43 binding tests and 7 Jobs tests passed for each of the shared and static builds |
| Rust 1.74.0 on `aarch64-unknown-linux-gnu` | 34 integration tests, 5 Jobs tests and 9 PTY cases per link mode. Projects and Compose snapshots matched their Linux x86-64 Rust equivalents. Cross-target doctests were skipped. |
| Static C11 client | The grid smoke test ran on QEMU with no shared library search path set |
| `hello` | The terminal stream contained `こんにちは、世界！`. Escape left the alternate screen and the process restored the terminal settings. |

The [Zig 0.17.1 adapter test](../tests/zig17.py) also ran the Linux ARM64 examples under QEMU.

The Rust run used a separate cross-toolchain. With a matching AArch64 Rust standard library, a cross linker and a QEMU runner configured for Cargo, set `TIDAL_LIB_DIR` to the absolute path of `dist/linux-arm64/lib`. Make the shared libraries available to the guest loader. From `bindings/rust`, run `cargo test --locked --offline --target aarch64-unknown-linux-gnu` and repeat with `--features static`. Pass the same target and feature options to `cargo run --example compose -- --snapshot` and `cargo run --example projects -- --snapshot`, before the `--` separator. The Rust tests below the ABI boundary and the separate PTY cases use different harnesses. The Python runner below covers the Zig, C and Go checks.

## Reproduce from the source tree

The run used Zig 0.14.1, Python 3.12.14, Debian 13's `qemu-user` 1:10.0.13+ds-0+deb13u1 and `libc6-arm64-cross` 2.41-11cross1. Put `zig` and `qemu-aarch64` on PATH. The default sysroot is `/usr/aarch64-linux-gnu`. For locally extracted packages, pass the directory containing `lib/ld-linux-aarch64.so.1` via `--sysroot`.

Run the full checks against a staged distribution with the following command.

```sh
python3 tests/arm64.py --prefix dist/linux-arm64 --apps --go
```

The C and Go clients use the supplied headers and shared libraries. When the SDK includes `libtidal_static.a`, the runner also links and executes a C client and the Go suite with the archive. The runner checks the packaged applications whenever the prefix contains a `bin` directory. Use `--apps` to require them even if the directory is missing.

Without a staged distribution, run `python3 tests/arm64.py --go`. This builds the SDK, core tests, clients, `hello` and `choose` in a temporary directory and skips the packaged export and summary checks. Both modes invoke QEMU directly without binfmt registration. Omit `--go` to run without a Go toolchain.
