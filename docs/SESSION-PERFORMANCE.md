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

The worker still reads and decodes the original PNG. A smaller preview reduces the pixels Kitty must receive, but compression, link speed and terminal rendering affect the result. Session writes text and graphics in order, so an image already in flight can delay a later redraw. The current redraw ceiling defaults to 120 fps. If your SSH or multiplexer setup cannot pass Kitty graphics, try `--cells`. The cap does not control the number of terminal cells or set a bandwidth limit.

## Choosing a redraw limit

`--max-fps N` caps event-driven redraws at 1 to 240 per second. The current session and review starters default to 120. They accept input between draws and do not schedule idle frames. A higher ceiling can reduce the time to see a new character. It can also cost more CPU and bandwidth when many events arrive. On a slow link start with smaller images. On a fast local terminal try both controls together.

```sh
node examples/session.mjs --kitty --preview-max 480x360 --max-fps 120
```

In the [2.0.0 release measurement on Linux x86-64](../reports/session-typing-2.0.0.json) with Node 24.22.3, each configuration ran three times. Each number below is the median of the three per-run results. The 864 keystrokes were measured at the pseudo-terminal. The image changed every eight keystrokes.

| Preview limit | Redraw limit | Median key delay | p95 key delay | Bytes on the PTY |
| --- | ---: | ---: | ---: | ---: |
| Default | 30 fps | 33.96 ms | 153.48 ms | 8,095,749 |
| 480×360 | 30 fps | 34.00 ms | 36.31 ms | 1,405,904 |
| 480×360 | 120 fps | 8.89 ms | 11.44 ms | 1,406,282 |

The timer starts as each character is sent and stops when its bytes return. The test requests an image update before each group of eight characters. In a fast trial, all eight can return before the upload starts. The wait for any remaining image data is separate and does not count toward key delay. These numbers describe this interaction pattern. A redraw limit cannot guarantee the same latency during an active transfer.

## Measuring input and image completion separately

A file picker can display a selection before decoding finishes. The CLI prioritizes the selected live preview, checks for cancellation during decoding and resumes unfinished Kitty tiles after an input repaint. A history entry still completes its verified capture. See [the Node example](../bindings/js/README.md#keep-typing-during-a-png-change) for the two loading policies.

Use these commands from a checkout with Node 20.15+ and Python 3.9+ on a POSIX host.

```sh
python3 bench/png_typing.py 4k --max-fps 120
python3 bench/png_typing.py limit
python3 bench/png_typing.py tall
python3 bench/png_typing.py 4k --cells --max-fps 120
python3 bench/png_typing.py 4k --cells --max-fps 120 --reader-kib 512
python3 bench/png_typing.py 4k --max-fps 120 --reader-kib 512 --period-ms 60 --keys-per-update 36
python3 bench/session_typing.py
node bench/image-input.mjs cells
node bench/image-input.mjs kitty
node bench/image-input.mjs kitty --full
```

By default, `png_typing.py` sends 48 CJK characters every time the PNG changes in a 120 × 32 pseudo-terminal. The sender maintains a 20 ms interval independently of the receiver. Ctrl+A selects the previous query between groups so the next character replaces it. The fixtures cover a tiled 3840 × 2160 screenshot, a 4096 × 4096 PNG near the encoded limit and a 512 × 32768 page. Every replacement inverts all pixels. The receiver checks the transmitted pixel count and the end of each Kitty packet chain. With `--cells` the fixture includes a colored strip that must appear in the terminal output for each update. The optional reader limit adds a delay proportional to each PTY read and includes that delay in the echo times. It simulates a slow consumer without modeling network round trips.

- `echoMs` measures actual send to echoed UTF-8. `dueToEchoMs` includes the sender's scheduling delay. `afterTransmitMs` selects echoes with a Kitty image command since the preceding echo.
- `settledMs` measures the entire interaction from publishing the update until all keys have echoed and the Kitty upload finishes or the new cell swatch appears. It includes the time spent typing. The cell swatch can appear in a draft.
- `session_typing.py` waits for each echo, rotates through four configurations and checks that all transfer chains finish. Its reader only searches newly received bytes and the overlap needed for a split marker. Rerun both revisions with the same reader when comparing timings.
- `image-input.mjs` exercises 120 unique PNG selections and 40 zooms in a headless screen. It normally decodes to 960 × 540. Add `--full` to keep all 3840 × 2160 pixels in memory and raise the RGB cache budget from 5 to 72 MiB. Each sample includes full rendering and encoding to a counting sink. It reports the delay to a complete frame, including work a live screen can defer. No terminal or OS paint latency is included.

On a slow output, `runApp` estimates the next Kitty transfer from its encoded length and the most recent tile of at least 16 KiB. If a tile would take 32 ms or longer, it can wait for a break of up to 180 ms after the last key or paste. Continuous typing can postpone the upload and leave a region blank. A timer resumes the latest frame when typing stops. The first upload has no estimate, and an upload already inside a tile still blocks the writer.

The RGB cache limit excludes Wasm staging, worker storage and the terminal's image cache. In a graphics frame one large deck source can reuse its Wasm upload buffer, up to 24 MiB. The renderer samples the original for a text fallback only if needed. A transfer can pause before its first tile or between complete tiles. A single large tile, terminal backpressure and CPU contention can still delay the next visible character.

## PNG interaction on Linux

We compared `a106474` and `bae52ca` on shared Linux x86-64 hosts with a four-CPU quota, Node 24.22.3 and other long-running image tests active. The [12 runs per configuration](../reports/png-interaction-bae52ca.json) used identical drivers and input hashes on both revisions. Each run started a fresh process. The revision that ran first alternated each round.

The table covers 109,440 keystrokes across both revisions. Times are in milliseconds from sending a key to seeing its UTF-8 echo on the local PTY. Each p95 or p99 is the median of 12 separate percentiles. Each maximum is the slowest individual echo across those 12 runs. The test excludes IME composition, network round trips and painting on a physical display.

| Mode and PNG | Old p95 | New p95 | Old p99 | New p99 | Old max | New max |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Kitty, 4K, default redraw limit | 34.70 | 13.94 | 68.07 | 31.56 | 302.07 | 149.98 |
| Kitty, 4K, 120 fps | 31.17 | 12.07 | 75.62 | 29.01 | 196.91 | 152.13 |
| Kitty, 4096 × 4096 | 24.77 | 5.72 | 65.06 | 14.15 | 250.95 | 144.35 |
| Kitty, 512 × 32768 | 5.03 | 4.37 | 14.44 | 15.48 | 351.81 | 756.40 |
| Cells, 4K | 7.44 | 7.69 | 24.34 | 18.81 | 118.16 | 2092.98 |
| Cells, 4096 × 4096 | 6.60 | 6.18 | 21.22 | 14.33 | 1019.74 | 617.66 |
| Cells, 512 × 32768 | 7.48 | 4.43 | 50.20 | 14.88 | 608.09 | 2480.39 |
| Cells, 4K, 512 KiB/s | 21.84 | 13.48 | 53.75 | 39.37 | 618.14 | 568.76 |
| Kitty, 4K, 512 KiB/s | 1750.81 | 6.97 | 1877.55 | 17.51 | 3189.29 | 160.41 |
| Kitty, 4096 × 4096, 512 KiB/s | 1683.34 | 4.91 | 1779.28 | 20.10 | 2369.31 | 1139.33 |

The default redraw limit changed from 30 to 120 fps. All other rows use 120 fps on both revisions. Each run replaces one slot ten times. The last two rows send 36 characters per update at 60 ms intervals. All other rows send 48 at 20 ms intervals. Compare revisions within the same row.

**Waiting for a pause in typing can delay the picture.** With the 512 KiB/s reader and a 4K Kitty image, the median time for both typing and image output to finish rose from 2.11 to 4.06 seconds, including 2.10 seconds of typing. For a faster picture on a slow connection, reduce `--preview-max` or use `--cells`.

**Long pauses still occurred.** The slowest echo on the new revision took 2.48 seconds in the tall cell test. In the same run, the process sending the keys fell up to 2.22 seconds behind schedule. The two maxima may come from different keys. We kept both in the report. A host restart interrupted one pair and the old revision timed out once waiting 12 seconds for a tall Kitty upload. We repeated both affected pairs and used the completed runs for timings.

**Navigating full-resolution files also costs memory.** In the headless 4K Kitty run with `--full`, the p95 time from the final selection in a burst to the complete encoded frame fell from 744 to 246 ms. Median process peak RSS rose from 291 to 299 MiB. At the 960 × 540 preview limit the new run took 159 ms and peaked at 144 MiB. For full-resolution cells, the same completion metric fell from 555 to 328 ms. Exact headless cell filtering can still block its caller. Use the progressive live view for interactive navigation.

To repeat a comparison, use the benchmark files from `bae52ca` in both checkouts, including `tests/session_view.py`. Use the runtime and Wasm files from each checkout. Set `--max-fps 120` for the fixed-ceiling trials. For the two paced Kitty trials, run the 512 KiB/s Kitty command above with `4k` and `limit`.

## When a key arrives inside a Kitty transfer

If typing feels fast until you pause and start again, try the following commands with the current benchmark. Each sends one key as soon as the reader sees the first Kitty image command for a replacement. The first command uses the default preview size. The second limits the preview to 480 × 360.

```sh
python3 bench/png_typing.py 4k --on-transmit --reader-kib 512 --keys-per-update 1
python3 bench/png_typing.py 4k --on-transmit --reader-kib 512 --keys-per-update 1 --preview-max 480x360
```

With `--on-transmit`, the key schedule starts at the first upload command. `settledMs` still includes the wait for that command. Even a responsive application cannot insert the echo inside a tile's packet chain. The first tile can take longer than all the keys in a typing burst.

In a separate [1,920-frame test](../reports/png-inflight-bae52ca.json) we alternated 4K and 4096 × 4096 images, sent one character in two writes at that same point and compared every RGB byte with the original decoder. The table shows median key delay in ms over 48 observations per cell at 512 KiB/s. Both revisions used their default redraw limit.

| Preview ceiling | 4K, 120 × 32, old | 4K, 120 × 32, new | 4K, 126 × 37, new | 4096 × 4096, 120 × 32, new |
| --- | ---: | ---: | ---: | ---: |
| 1280 × 960 | 1744.73 | 816.80 | 175.66 | 342.57 |
| 800 × 600 | 695.94 | 327.65 | 63.40 | 140.24 |
| 480 × 360 | 104.42 | 47.74 | 55.70 | 39.88 |
| 320 × 240 | 139.18 | 60.69 | 39.91 | 31.96 |
| 240 × 180 | 27.42 | 27.25 | 39.98 | 39.06 |

The 4K image at the default ceiling fit into two tiles on the 120 × 32 grid and twelve on the 126 × 37 grid. Tile boundaries must align with both pixels and cells. Compression also depends on the image, so a smaller preview can take longer to send. Measure at the terminal size you use. For typing over a slow link, start at 480 × 360 and try 240 × 180 if detail matters less than response time.

## Repeated screenshots

For review logs, include the full PNG's `imageSHA256` with each event. A capture gets its own history key even when the browser has stayed on the same screen. The worker hashes the new bytes on every load. If another entry still holds the verified PNG, Tidal registers the verified pixels under the new entry. Large immutable thumbnails share storage across verified keys. Each entry counts against both cache limits. A mismatch fails the load. A cache miss requires decoding again.

For a live feed, `--live-images` keeps the previous image in the same slot under an **Updating** label until its replacement arrives. A byte-identical preview requires no image upload. A one-pixel change at the same placement only replaces the affected tile. A failed refresh clears that slot. Live mode does not verify history digests.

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
| `d15f6ea` | 1 | [7,252](../reports/images-pty-2.0.0.txt) | 51,029 | 119 | [105,533](../reports/session-2.0.0.json) | 2,467 | 95,640 | 243,328 |
| `a4850d5` | 5 | [36,214](../reports/images-pty-5h-2.0.0.txt) | 255,103 | 599 | [521,029](../reports/session-5h-2.0.0.json) | 18,971 | 472,182 | 252,840 |

Studio sent Kitty images to a pseudo-terminal. A bounded reader decoded the packets and checked compressed lengths, dimensions and removals. Both runs restored the original terminal settings. The reader measures the protocol stream, excluding display time.

The Node 24.22.3 replay counted emitted bytes in memory. In both runs the stable frames sent **zero additional image bytes**, including frames with hidden previews. During the one-hour run the transcript peaked at 49,152 bytes and retained RGB images at 714,240 bytes. The image cache returned to zero on destruction. Process RSS includes the decode worker.

The replay targeted 30 fps and waited for a fresh PNG every 32 frames. When work ran late the driver skipped elapsed slots. During the one-hour run it drew 29.315 frames per second. The 95th percentile was 0.780 ms for text frames and 69.730 ms for frames that waited for PNGs. In an interactive app, decode outside the draw callback and request a redraw when the result is ready.

To repeat the one-hour checks in the extracted Linux x86-64 SDK, run the commands in separate shells. Use `30` seconds for a short check.

```sh
python3 -I tests/platform_images.py --prefix dist/linux-x64 --seconds 3600
node bench/session.mjs --seconds 3600
```

## Keystrokes during a transfer

A separate [Linux regression test](../tests/node_terminal.py) waits for the first Kitty packet of each replacement image, then sends a multibyte character in two writes. It checks that the current tile finishes before the text appears, that all remaining tiles arrive without duplicates and that exit restores the original terminal settings. This checks ordering and delivery without imposing a deadline on a single keystroke.

## Reproducing the typing measurement

Run with Python 3 and Node.js 20 or later on POSIX.

```sh
python3 tests/session_view.py
python3 tests/node_terminal.py  # Linux only
python3 bench/session_typing.py
```

The benchmark runs the Node CLI on a 120×32 pseudo-terminal. It rotates four configurations across four rounds so that each runs once in each position. Every trial starts a fresh process. It opens Find, replaces one live slot 12 times with alternating mobile and desktop PNGs, and sends eight distinct CJK characters per replacement. It waits for each character in the output before sending the next one and checks the transmitted pixel count before replacing the slot again.

Compare `ptyBytes` for the whole session and `p95ms` for the slower keystrokes. The timer runs from writing a character to observing its UTF-8 bytes on the local PTY. It excludes network transit, IME composition and painting on a real display. Repeat on the target host to assess scheduling variability.
