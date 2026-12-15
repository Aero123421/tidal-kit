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

## A measured source build

We compared `c5393f8` with `58d9169` on Linux x86-64. Both used Zig 0.14.1, `ReleaseSafe` and stripped binaries. The driver at `58d9169` ran 100 pairs per app with warm caches and two logical CPUs available to the driver and its children. Background endurance tests shared the machine. The [record of all 1,200 trials](../reports/launch-58d9169.json) includes a first-frame hash and size for each executable.

| App | First frame | Earlier p50 / p95 (ms) | Later p50 / p95 (ms) | Median RSS (KiB) |
| --- | --- | ---: | ---: | ---: |
| Jobs | Identical | 2.084 / 2.986 | 2.111 / 2.927 | 408 → 384 |
| Projects | Changed | 2.042 / 2.969 | 2.155 / 3.251 | 624 → 652 |
| Compose | Changed | 2.092 / 3.600 | 2.032 / 3.475 | 568 → 504 |
| Plot | Identical | 2.847 / 4.451 | 2.857 / 4.047 | 956 → 888 |
| Inspect | Changed | 104.451 / 126.888 | 105.775 / 134.899 | 5,244 → 5,148 |
| Studio | Identical | 3.063 / 4.376 | 3.185 / 4.913 | 1,180 → 1,176 |

The later build used less resident memory in five apps. Projects grew by 28 KiB. Studio produced the same frame and took 0.122 ms longer at the median. Small timing differences on a shared machine can come from scheduling. Startup times went up in five of the six examples.

For the [input measurements](TYPING.md#source-build-58d9169), we waited for each character before sending the next. A slow first frame and slow editing can have different causes.

## Isolate the cost of a redraw

```sh
zig build bench-data -Doptimize=ReleaseSafe
zig build bench -Doptimize=ReleaseSafe
zig build bench-layers -Doptimize=ReleaseSafe
```

In [the data benchmark](../bench/data.zig), start with the count of records fetched per frame. A 100,000-row table should only ask for the rows it shows. Compare the direct and indexed log pans alongside the cost of building the index. For a one-off preview, a single scan may be cheaper. Keep the index when the user pans across the same line repeatedly.

The shortcut sweep verifies each visible action’s bounds and checks that hidden actions have no pointer target. It then times drawing four actions from 24 through 120 columns. The result is the median per-bar cost across 17 sweeps. For output size, the [renderer benchmark](../bench/main.zig) records bytes per frame and glyphs sent. An unchanged frame can send zero bytes even when application code redraws every cell.

In [the same build](../reports/bench-data-58d9169.txt), the log case drew 80 columns at 17 offsets near the end of a 786,437-byte colored line of repeated `東京,data,`. The median draw took 12.20 ms from the beginning and 0.036 ms from an index. Building that index took 14.49 ms once. For a single draw, scanning cost less than building the index. Repeated pans could reuse it. The four-action shortcut bar took 1.74 µs per draw across the width sweep, including registration of visible pointer targets. These measurements stop at the cell grid.

## Keep one session open

Build the native library, then run the [interactive driver](../bench/interactive.py) from the same tree. Start with a minute.

```sh
zig build native -Doptimize=ReleaseSafe
python3 -I bench/interactive.py --prefix zig-out --seconds 60 --rate 25 > interactive.json
```

This exercises multilingual paste, undo, a background save and selection from a virtual list as the terminal changes size. Compare completed cycles with the requested rate. Read the resident-memory and open-descriptor samples over time, including after repeated resizes. The driver also checks terminal settings after exit.

For the renderer alone, `zig build soak -Doptimize=ReleaseSafe -- 60` exercises resize and repeated drawing against a fixed arena. Its frame count measures work done in memory. Use a real terminal for scrolling, clipboard handling, input methods and perceived latency.

## Three hours of rendering, editing and image traffic

These were separate source builds on Linux x86-64. Each driver ran for three hours while other builds and tests shared the machine. The first two used Zig 0.14.1 at `56c0fcc`. The image runs used `d24222f`.

| Workload | What the driver checked | Result |
| --- | --- | --- |
| [Renderer](../reports/soak-56c0fcc.txt) | Draw text and Braille lines at different sizes. Present each frame twice. | 193,962,752 frames. The second present always wrote zero bytes. Peak use of the fixed buffer was 695,040 bytes. |
| [Interactive editing](../reports/interactive-56c0fcc.json) | Send input to a Python process through a pseudo-terminal. Wait for each edit and selection. | 493,140 cycles and 24,656 resizes. The driver requested 50 cycles/s and completed 45.66/s. Two round trips took 8.8 ms at p95. |
| [Studio](../reports/images-pty-d24222f.txt) | Decode Kitty image packets from a pseudo-terminal, including compressed tiles and removals. | 21,699 frames, 152,949 image tiles and 359 resizes. |
| [Session replay](../reports/session-d24222f.json) | Count output bytes from a Node 24 transcript with new PNGs, searches, folds and zooms. | 303,178 frames at 28.072 fps. The driver skipped 20,822 scheduled frames at a target of 30 fps. All 274,755 stable frames sent zero additional image bytes. |

The same two round trips took 28.2 ms at p99 and 536.1 ms in the slowest cycle. The editor process used 17.86 MiB of resident memory at the first sample and 17.83 MiB at the last. The highest of 37 samples was 18.07 MiB. Every sample showed six open file descriptors. Terminal settings were restored on exit.

The renderer discards output and pauses between batches. Its frame count cannot predict display speed. The session replay uses an in-memory sink. Its stable frames include frames with a hidden preview. See [image traffic](SESSION-PERFORMANCE.md) for the difference between the two image tests.

To try each driver for ten seconds in a checkout, run the commands below. A full run uses `10800` in place of `10`.

```sh
zig build native apps -Dapp=studio -Doptimize=ReleaseSafe
zig build soak -Doptimize=ReleaseSafe -- 10
python3 -I bench/interactive.py --prefix zig-out --seconds 10 --rate 50
python3 -I tests/platform_images.py --prefix zig-out --seconds 10
node bench/session.mjs --seconds 10
```
