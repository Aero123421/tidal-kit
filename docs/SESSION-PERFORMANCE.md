# Typing while screenshots update

If a live screenshot delays the next character over SSH, try a smaller preview. From the repository root, use this sample in a terminal that supports Kitty graphics.

```sh
node examples/session.mjs --kitty --preview-max 480x360
```

For a producer that replaces one PNG and then appends a JSONL record with `"image":1`, run the following command on the host that has both files.

```sh
node bindings/js/cli.js session --events run.jsonl --live-images --kitty --preview-max 480x360 live.png
```

Use `--live-images` only when older entries should show the latest contents of the slot. Omit it to keep separate captures and verify any supplied PNG digests. The size limit works either way.

## Choosing a size

`--preview-max WIDTHxHEIGHT` limits the decoded preview in pixels across all session output modes. Use positive integers up to 1280×960. The default ceiling is 1280×960 for one to four paths and 800×540 for five to twelve paths. The smaller limit on each axis wins. The worker uses the PNG decoder's box filter to fit the image within both limits, preserving its proportions to whole pixels. It leaves smaller images and the source file alone.

| Sample PNG | Default with two paths | With `--preview-max 480x360` |
| --- | ---: | ---: |
| Desktop | 1280×820 | 480×307 |
| Mobile | 390×790 | 177×360 |

**Z enlarges the pane and reuses the same pixels.** Small lettering can look soft. For detailed inspection, restart with a larger limit or omit the option. On screens narrower than 100 columns, Z also opens the hidden image pane. Press I to hide previews or omit the PNG paths to avoid loading them entirely.

The worker still reads and decodes the original PNG. A smaller preview reduces the pixels Kitty must receive, but compression, link speed and terminal rendering affect the result. Session writes text and graphics in order, so an image already in flight can delay a later redraw. The default redraw ceiling is 30 fps. If your SSH or multiplexer setup cannot pass Kitty graphics, try `--cells`. The cap does not control the number of terminal cells or set a bandwidth limit.

## Choosing a redraw limit

`--max-fps N` caps event-driven redraws at 1 to 240 per second. It still accepts input between draws and does not schedule idle frames. A higher ceiling can reduce the time to see a new character. It can also cost more CPU and bandwidth when many events arrive. On a slow link start with smaller images. On a fast local terminal try both controls together.

```sh
node examples/session.mjs --kitty --preview-max 480x360 --max-fps 120
```

In a [Linux x86-64 measurement](../reports/session-typing-2.0.0.json) with Node 24.22.3, each configuration ran three times. Each number below is the median of the three per-run results. The 864 keystrokes were measured at the pseudo-terminal. The image changed every eight keystrokes.

| Preview limit | Redraw limit | Median key delay | p95 key delay | Bytes on the PTY |
| --- | ---: | ---: | ---: | ---: |
| Default | 30 fps | 33.82 ms | 143.32 ms | 8,094,603 |
| 480×360 | 30 fps | 33.88 ms | 35.21 ms | 1,404,910 |
| 480×360 | 120 fps | 8.85 ms | 10.23 ms | 1,405,289 |

The timer starts as each character is sent and stops when its bytes return. The test requests an image update before each group of eight characters. In a fast trial, all eight can return before the upload starts. The wait for any remaining image data is separate and does not count toward key delay. These numbers describe this interaction pattern. A redraw limit cannot guarantee the same latency during an active transfer.

## Repeated screenshots

For review logs, include the full PNG's `imageSHA256` with each event. A capture gets its own history key even when the browser has stayed on the same screen. The worker hashes the new bytes on every load. If another entry still holds the verified PNG, Tidal copies its thumbnail into the new entry. A mismatch fails the load. A cache miss requires decoding again.

Run `node bench/captures.mjs` from the SDK or repository root to repeat this [local measurement](../reports/captures-2.0.0.json). Two images alternate between fresh history keys. The thumbnail cache holds three entries. The counts include two warmups and the timings cover the next 60 calls to `CaptureStore.loadPNG` on Linux x86-64 with Node 24.22.3.

| History mode | PNG decodes | Reuses | Median | p95 |
| --- | ---: | ---: | ---: | ---: |
| Without a digest | 62 | 0 | 18.79 ms | 51.03 ms |
| With a verified digest | 2 | 60 | 0.94 ms | 1.80 ms |

Both runs produced the same ANSI frames, evicted 59 entries and retained 506,880 RGB bytes. This measures repeated PNGs already in memory. It excludes file reads, drawing and terminal I/O. A stream of unique screenshots cannot benefit from this reuse.

## Four hours of screenshots and terminal output

Two workloads ran concurrently on Linux x86-64 with other builds in progress. The measured snapshot was `289ae5b`, using Zig 0.14.1 and Node 24.22.3. These runs check long sessions and resource limits. For latency on your own machine, repeat the shorter typing measurement below.

- The [Studio PTY run](../reports/images-pty-2.0.0.txt) checked 28,959 frames and 203,726 RGB tiles through 479 geometry changes. A bounded reader decoded the Kitty chunks and checked compressed lengths, dimensions and removals. The process restored the original terminal settings.
- The [session replay](../reports/session-2.0.0.json) produced 420,397 frames and resized 3,284 times. Across 380,985 frames with unchanged placements, additional image traffic was zero bytes. The transcript topped out at 49,152 bytes and retained RGB images at 714,240 bytes. Peak process RSS, including the worker, was 233,684 KiB.
- Replay counted emitted bytes in memory. It waited for a fresh PNG every 32 frames and skipped 11,603 target slots at 30 fps. The 95th percentile was 1.061 ms on text frames and 92.209 ms when waiting for PNGs. In an interactive app, start decoding outside the draw callback and request a redraw when the result is ready.

After building `zig build apps -Doptimize=ReleaseSafe`, run the two commands in separate shells. Replace `14400` with `30` for a short check.

```sh
python3 tests/platform_images.py --prefix zig-out --seconds 14400
node bench/session.mjs --seconds 14400
```

## Keystrokes during a transfer

A separate [Linux regression test](../tests/node_terminal.py) waits for the first Kitty packet of each replacement image, then sends a multibyte character in two writes. It checks that the image finishes before the text appears, that typing does not upload the image again and that exit restores the original terminal settings. This checks ordering and delivery without imposing a deadline on a single keystroke.

## Reproducing the typing measurement

Run with Python 3 and Node.js 20 or later on POSIX.

```sh
python3 tests/session_view.py
python3 tests/node_terminal.py  # Linux only
python3 bench/session_typing.py
```

The benchmark runs the Node CLI on a 120×32 pseudo-terminal. It rotates three configurations across three rounds so that each runs once in each position. Every trial starts a fresh process. It opens Find, replaces one live slot 12 times with alternating mobile and desktop PNGs, and sends eight distinct CJK characters per replacement. It waits for each character in the output before sending the next one and checks the transmitted pixel count before replacing the slot again.

Compare `ptyBytes` for the whole session and `p95ms` for the slower keystrokes. The timer runs from writing a character to observing its UTF-8 bytes on the local PTY. It excludes network transit, IME composition and painting on a real display. Repeat on the target host to assess scheduling variability.
