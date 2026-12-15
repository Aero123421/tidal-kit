# Measuring a terminal application

[日本語](PERFORMANCE.md) · [2.0.0 SDK results](VALIDATION.md#launch-time-and-memory) · [Input latency](TYPING.md) · [Image traffic](SESSION-PERFORMANCE.md)

A slow first frame, a missed keystroke and a sluggish redraw call for different tests. Pick the interaction your users are waiting for.

| Question | Measure | Scope |
| --- | --- | --- |
| How quickly can I open a picker? | [Launch time and memory](#compare-two-revisions) | Starting a process through receiving the last byte of the first frame |
| Does typing get slower as my draft grows? | [Compose](TYPING.md) | Writing each new UTF-8 character through reading that character back |
| What makes scrolling expensive? | [Data views](#isolate-the-cost-of-a-redraw) | Reading visible rows, laying out text and painting cells |
| Does moving the cursor resend an image? | [Image reuse](SESSION-PERFORMANCE.md) | Bytes sent to a pseudo-terminal, including image data |
| Does memory grow during an editing session? | [Repeated editing](#keep-one-session-open) | Memory and open descriptors in the app process, including its Python runtime and worker |

## Compare two revisions

On Linux x86-64, start at the source root with Zig 0.14.1 and Python 3.11 or later. Build the same six examples with the same optimization settings in both checkouts. Give each checkout its own output directory.

```sh
zig build apps -Doptimize=ReleaseSafe
python3 -I bench/launch.py --prefix zig-out --rounds 60
```

To compare with an earlier build, keep the earlier checkout beside this one as `previous`. Run the current driver once for both builds.

```sh
python3 -I bench/launch.py --prefix zig-out --baseline ../previous/zig-out --rounds 60 > launch.json
```

The runner opens a fresh 96 × 24 pseudo-terminal for each process. It records one untimed frame per executable, checks every timed frame byte for byte against its own reference and verifies terminal restoration on exit. It rotates the programs and reverses the order of the pair each round. Choose an even round count to give both versions the same number of first turns.

Read `apps` and `baseline` side by side. `p50ms` is the median launch time and `p95ms` shows slower starts. `p50rssKiB` measures resident memory after the first frame. Each trial stores nanoseconds and KiB. If `sameFirstFrame` is false, inspect both screens before attributing a change to the renderer. A new label, a different color or more visible data can change the work.

These are warm-cache measurements. They include the observer and the OS scheduler. They stop before the terminal emulator displays the pixels. Inspect generates a terrain map before its first draw, so its startup time also includes that computation.

## Isolate the cost of a redraw

```sh
zig build bench-data -Doptimize=ReleaseSafe
zig build bench -Doptimize=ReleaseSafe
zig build bench-layers -Doptimize=ReleaseSafe
```

In [the data benchmark](../bench/data.zig), start with the count of records fetched per frame. A 100,000-row table should only ask for the rows it shows. Compare the direct and indexed log pans alongside the cost of building the index. For a one-off preview, a single scan may be cheaper. Keep the index when the user pans across the same line repeatedly.

The shortcut sweep verifies each visible action’s bounds and checks that hidden actions have no pointer target. It then times drawing four actions from 24 through 120 columns. The result is the median per-bar cost across 17 sweeps. For output size, the [renderer benchmark](../bench/main.zig) records bytes per frame and glyphs sent. An unchanged frame can send zero bytes even when application code redraws every cell.

## Keep one session open

Build the native library, then run the [interactive driver](../bench/interactive.py) from the same tree. Start with a minute.

```sh
zig build native -Doptimize=ReleaseSafe
python3 -I bench/interactive.py --prefix zig-out --seconds 60 --rate 25 > interactive.json
```

This exercises multilingual paste, undo, a background save and selection from a virtual list as the terminal changes size. Compare completed cycles with the requested rate. Read the resident-memory and open-descriptor samples over time, including after repeated resizes. The driver also checks terminal settings after exit.

For the renderer alone, `zig build soak -Doptimize=ReleaseSafe -- 60` exercises resize and repeated drawing against a fixed arena. Its frame count measures work done in memory. Use a real terminal for scrolling, clipboard handling, input methods and perceived latency.
