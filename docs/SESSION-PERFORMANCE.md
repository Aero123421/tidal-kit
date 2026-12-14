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
| Default | 30 fps | 33.96 ms | 153.48 ms | 8,095,749 |
| 480×360 | 30 fps | 34.00 ms | 36.31 ms | 1,405,904 |
| 480×360 | 120 fps | 8.89 ms | 11.44 ms | 1,406,282 |

The timer starts as each character is sent and stops when its bytes return. The test requests an image update before each group of eight characters. In a fast trial, all eight can return before the upload starts. The wait for any remaining image data is separate and does not count toward key delay. These numbers describe this interaction pattern. A redraw limit cannot guarantee the same latency during an active transfer.

## Repeated screenshots

For review logs, include the full PNG's `imageSHA256` with each event. A capture gets its own history key even when the browser has stayed on the same screen. The worker hashes the new bytes on every load. If another entry still holds the verified PNG, Tidal copies its thumbnail into the new entry. A mismatch fails the load. A cache miss requires decoding again.

Run `node bench/captures.mjs` from the SDK or repository root to repeat this [local measurement](../reports/captures-2.0.0.json). Two images alternate between fresh history keys. The thumbnail cache holds three entries. The counts include two warmups and the timings cover the next 60 calls to `CaptureStore.loadPNG` on Linux x86-64 with Node 24.22.3.

| History mode | PNG decodes | Reuses | Median | p95 |
| --- | ---: | ---: | ---: | ---: |
| Without a digest | 62 | 0 | 31.50 ms | 40.29 ms |
| With a verified digest | 2 | 60 | 0.90 ms | 1.71 ms |

Both runs produced the same ANSI frames, evicted 59 entries and retained 506,880 RGB bytes. This measures repeated PNGs already in memory. It excludes file reads, drawing and terminal I/O. A stream of unique screenshots cannot benefit from this reuse.

## Sustained image and text output

We ran Studio and a Node.js session replay alongside the [grid test](VALIDATION.md#rendering-endurance) on Linux x86-64. The one-hour run used the SDK's Studio binary, Zig sources, JS modules, Wasm and fixtures. The [input hashes](../reports/endurance-2.0.0.sha256) were recorded before the run and checked again afterward. The five-hour run used an earlier build. Other builds and tests shared the host.

| Revision | Hours | PTY frames | Tiles | PTY resizes | Replay frames | Missed slots | Stable frames | Replay peak RSS (KiB) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `2b893e0` | 1 | [7,245](../reports/images-pty-2.0.0.txt) | 50,934 | 119 | [104,513](../reports/session-2.0.0.json) | 3,487 | 94,714 | 242,972 |
| `a4850d5` | 5 | [36,214](../reports/images-pty-5h-2.0.0.txt) | 255,103 | 599 | [521,029](../reports/session-5h-2.0.0.json) | 18,971 | 472,182 | 252,840 |

Studio sent Kitty images to a pseudo-terminal. A bounded reader decoded the packets and checked compressed lengths, dimensions and removals. Both runs restored the original terminal settings. The reader measures the protocol stream, excluding display time.

The Node 24.22.3 replay counted emitted bytes in memory. In both runs the stable frames sent **zero additional image bytes**, including frames with hidden previews. During the one-hour run the transcript peaked at 49,152 bytes and retained RGB images at 714,240 bytes. The image cache returned to zero on destruction. Process RSS includes the decode worker.

The replay targeted 30 fps and waited for a fresh PNG every 32 frames. When work ran late the driver skipped elapsed slots. During the one-hour run it drew 29.031 frames per second. The 95th percentile was 1.245 ms for text frames and 115.540 ms for frames that waited for PNGs. In an interactive app, decode outside the draw callback and request a redraw when the result is ready.

To repeat the one-hour checks in the extracted Linux x86-64 SDK, run the commands in separate shells. Use `30` seconds for a short check.

```sh
python3 -I tests/platform_images.py --prefix dist/linux-x64 --seconds 3600
node bench/session.mjs --seconds 3600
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
