# Measuring typing through the terminal loop

How long does it take a running application to read a keystroke and write the corresponding character back to a terminal? [This benchmark](../bench/typing.py) drives the [Compose examples](TEXTAREA.md) through private Linux pseudo-terminals. It also checks that the submitted draft still matches every byte typed and that the application restores the terminal on exit.

## Run it

Use Linux x86-64 and Python 3.11 or later. Close other CPU-intensive workloads before recording timings. In an extracted SDK, run `python3 bench/typing.py`. To test a source change, build just Compose and point the driver at that binary.

```sh
zig build apps -Dapp=compose -Doptimize=ReleaseSafe
python3 -I bench/typing.py --zig zig-out/bin/compose
```

To include Rust and Go with static linkage, use the same SDK archive for both. Use a freshly extracted copy without `zig-out` so cgo links the shipped archive. Empty build caches keep Cargo and Go from reusing an earlier library.

```sh
scratch=$(mktemp -d)
export TIDAL_LIB_DIR="$PWD/dist/linux-x64/lib"
export CARGO_TARGET_DIR="$scratch/cargo" GOCACHE="$scratch/go-cache"
cargo build --manifest-path bindings/rust/Cargo.toml --offline --locked --release --features static --example compose
(cd bindings/go && CGO_ENABLED=1 go build -trimpath -buildvcs=false -tags tidal_static -o "$scratch/compose" ./cmd/compose)
python3 bench/typing.py --rust "$scratch/cargo/release/examples/compose" --go "$scratch/compose" --rounds 3
```

## Read the results

Each run starts an 80 × 24 terminal with `NO_COLOR=1`. The test disables timing until it has verified that input echo is off and seen the last character of an initial bracketed paste. It measures three starting documents.

| Case | Before the final marker |
| --- | --- |
| `short` | Six ASCII bytes |
| `many_lines` | 960 lines of 63 ASCII bytes plus an LF each |
| `single_line` | 60 KiB of ASCII on one line |

Each input is a different CJK ideograph. The observer starts its clock before writing the UTF-8 bytes and stops as soon as the complete character appears in the response. It sends the next key only after that response. New characters have never appeared in the earlier output. A late byte from a previous response cannot satisfy the next check.

The first 16 keys warm up the application. The next 256 supply samples. Each round uses a fresh process for each application and document, rotating the order of the languages. With the default three rounds, the JSON reports nearest-rank percentiles across 768 measured inputs per case. `p100` is the maximum. The [recorded results](../reports/typing-2.0.0.json) include executable hashes and Python and kernel versions.

These times include process scheduling and the Python observer. They exclude application launch, initial paste, IME composition and terminal drawing on a display. A stream of events sent without waiting can have different latency. Treat the results as measurements of the named commands on one host. Compare runs under similar host load.

## Source build 58d9169

The [source results](../reports/typing-58d9169.json) use seven rounds. Each entry is **p50 / p95 in microseconds** over 1,792 measured inputs. The nine cases cover 16,128 inputs. The largest delay was 2.33 ms in the short Rust draft.

| Compose | Short | 960 lines | 60 KiB on one line |
| --- | ---: | ---: | ---: |
| Zig | 55.05 / 159.62 | 58.24 / 160.31 | 54.79 / 158.94 |
| Rust | 57.38 / 194.19 | 63.01 / 182.12 | 57.85 / 174.86 |
| Go | 57.47 / 147.25 | 61.06 / 197.73 | 42.21 / 157.73 |

The examples ran on Linux x86-64 with Zig 0.14.1, Rust 1.74.0 and Go 1.24.4. The observer and the examples shared two logical CPUs. Endurance tests were running on the same host. All nine p95 values stayed below 200 µs in this run. The test waits for each character, so it cannot predict queueing during a burst of input.

To measure a checkout, build the native archive and Zig executable together. Start with a clean checkout so that no bundled library takes precedence. On the measurement host we prefixed the last command with `taskset -c 3,4`.

```sh
zig build native-static apps -Dapp=compose -Doptimize=ReleaseSafe
scratch=$(mktemp -d)
export TIDAL_LIB_DIR="$PWD/zig-out/lib"
export CARGO_TARGET_DIR="$scratch/cargo" GOCACHE="$scratch/go-cache"
cargo build --manifest-path bindings/rust/Cargo.toml --offline --locked --release --features static --example compose
(cd bindings/go && CGO_ENABLED=1 go build -trimpath -buildvcs=false -tags tidal_static -o "$scratch/compose" ./cmd/compose)
python3 -I bench/typing.py --zig zig-out/bin/compose --rust "$scratch/cargo/release/examples/compose" --go "$scratch/compose" --rounds 7
```

## Recorded latency

The packaged Zig app and the statically linked Rust 1.74.0 and Go 1.24.4 examples ran on Linux x86-64. Each entry is **p50 / p95 in microseconds**, from sending one character to observing its UTF-8 bytes on the PTY. There were 6,912 measured inputs across the nine combinations. The examples used clean build caches and the `dist/linux-x64` archive. Low-rate endurance checks were running during measurement.

| Compose | Short | 960 lines | 60 KiB on one line |
| --- | ---: | ---: | ---: |
| Zig | 52.98 / 136.06 | 65.75 / 150.20 | 53.73 / 133.35 |
| Rust | 66.87 / 165.35 | 59.97 / 207.24 | 56.23 / 160.16 |
| Go | 56.11 / 173.06 | 68.87 / 168.98 | 59.88 / 212.32 |

On the long single line, Go's p99 rose to 1.72 ms. The slowest sample across the nine cases took 4.78 ms. The [complete report](../reports/typing-2.0.0.json) includes the p99 and maximum for each case. For actual text conversion and caret placement, see the separate [IME checks](IME.md).

## How the editor handles long lines

The [Zig editor](../src/editor.zig) remembers one glyph boundary near the horizontal viewport of the active line. It records the line start, byte position, cell column and tab width. Cursor queries and drawing can resume from that boundary. Edits too close to the boundary, including undo and redo, invalidate it because adjacent Unicode characters can become part of one displayed glyph. The editor retains no borrowed pointer into the growable text buffer.

A deterministic regression test compares cached and full scans across 500 mixed operations, including wide characters, tabs, combining marks, emoji, line changes, undo and resize. A first visit to a distant column still needs to scan the prefix. Syntax highlighting can separately require lexing from the beginning of a line.
