"""Fixed-rate key echo during PNG replacement in the real Node CLI on a POSIX PTY."""
import argparse
from hashlib import sha256
import json
import math
from pathlib import Path
import random
import re
import struct
import subprocess
import sys
import tempfile
import threading
import time
import zlib

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tests"))
from session_view import ROOT, SYNC_END, TRANSMIT, area, record, session

CASES = {"4k": (3840, 2160), "limit": (4096, 4096), "tall": (512, 32768)}
SWATCH = bytes((12, 158, 215))


def chunk(name, data):
    return struct.pack(">I", len(data)) + name + data + struct.pack(">I", zlib.crc32(data, zlib.crc32(name)))


def pages(case, cells=False):
    # Do all fixture generation outside the terminal measurement. Invert the
    # second capture to force every tile to change, including the bottom row.
    w, h = CASES[case]
    header = chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
    if case != "limit":
        shot = subprocess.check_output(["node", "--input-type=module", "-e", """
          import {readFileSync} from "node:fs";
          import {PixelSurface} from "./bindings/js/pixels.js";
          const s = await PixelSurface.create(1, 1);
          s.loadPNGExact(readFileSync("examples/review/desktop.png"));
          process.stdout.write(s.rgb());
          s.destroy();
        """], cwd=ROOT)
        assert len(shot) == 1280 * 820 * 3
    for transform in (bytes(range(256)), bytes(reversed(range(256)))):
        rng = random.Random(14)
        compressor = zlib.compressobj()
        body = bytearray()
        for y in range(h):
            if case == "limit":
                # Near the 16 MiB encoded limit and exactly 2^24 source pixels.
                row = rng.randbytes(3 * 1248) + bytes((y % 251, 99, 33)) * (w - 1248)
            else:
                start = y % 820 * 1280 * 3
                row = (shot[start:start + 1280 * 3] * 3)[:w * 3]
            if cells and y < h // 8:
                # A flat strip survives both the draft and the exact filter.
                # Its inverse identifies the other page in the ANSI stream.
                row = SWATCH * w
            body.extend(compressor.compress(b"\0" + row.translate(transform)))
        body.extend(compressor.flush())
        png = b"\x89PNG\r\n\x1a\n" + header + chunk(b"IDAT", bytes(body)) + chunk(b"IEND", b"")
        assert len(png) <= 16 * 1024 * 1024
        yield png


def summary(values):
    values = sorted(values)
    return {"count": len(values), **{key: round(values[math.ceil(len(values) * p) - 1] / 1e6, 3)
            for key, p in (("p50", .5), ("p95", .95), ("p99", .99), ("max", 1))}}


def preview_limit(value):
    match = re.fullmatch(r"([1-9][0-9]{0,3})[xX]([1-9][0-9]{0,3})", value)
    if not match or int(match[1]) > 1280 or int(match[2]) > 960:
        raise argparse.ArgumentTypeError("expected WIDTHxHEIGHT in pixels, up to 1280x960")
    return int(match[1]), int(match[2])


def measure(folder, case, updates, fps, cells=False, reader_kib=None, keys=48, period_ms=20,
            *, preview_max=None, on_transmit=False):
    images = list(pages(case, cells))
    period = period_ms * 1_000_000
    width, height = CASES[case]
    # All fixtures exceed the single-slot ceiling. Match the decoder's
    # aspect-preserving integer fit, including a one-pixel minimum.
    w, h = preview_max or (1280, 960)
    cols = max(1, min(w, width * h // height))
    rows = max(1, min(h, height * w // width))
    log, slot = folder / "events.jsonl", folder / "live.png"
    slot.write_bytes(images[0])
    log.write_bytes(record(agent="Browser", text="Initial", image=1))
    cmd = ["node", "bindings/js/cli.js", "session", "--cells" if cells else "--kitty",
           "--live-images", "--events", log, slot]
    if fps is not None:
        cmd.extend(["--max-fps", str(fps)])
    if preview_max:
        cmd.extend(["--preview-max", f"{w}x{h}"])
    echo, slip, due_to_echo, on_wire, worst, settled = [], [], [], [], [], []
    clock = time.monotonic_ns
    swatches = [b";2;" + b";".join(str(c ^ mask).encode() for c in SWATCH) for mask in (0, 255)]

    def run(size, wait, send, append, output):
        if cells:
            wait(swatches[0])
        else:
            assert area(wait(TRANSMIT, SYNC_END)) == cols * rows
        send(b"/")
        wait(b"Enter confirm")
        for i in range(updates):
            # Replace the previous query on the next keystroke. Appending
            # all 480 UTF-8 markers would exceed Find's 1024-byte limit.
            if i:
                send(b"\x01")  # Ctrl+A
            slot.write_bytes(images[1 - i % 2])
            markers = [chr(0x6000 + i * keys + j).encode() for j in range(keys)]
            sent = []
            start = clock()
            append(record(agent="Browser", text=f"Frame {i}", image=1))
            # Preserve the start of the first tile for coverage checks.
            # Only the key schedule moves. settledMs still starts at publication.
            frame = wait(TRANSMIT) if on_transmit else bytearray()
            first_due = clock() if on_transmit else start

            # Keep sending even when the previous echo is late. A blocked
            # receiver must not silently reduce the number of measured keys.
            def type_keys():
                for j, marker in enumerate(markers):
                    due = first_due + j * period
                    time.sleep(max(0, (due - clock()) / 1e9))
                    sent.append(clock())
                    slip.append(sent[-1] - due)
                    send(marker)

            writer = threading.Thread(target=type_keys)
            writer.start()
            try:
                for j, marker in enumerate(markers):
                    part = wait(marker)
                    now = clock()
                    echo.append(now - sent[j])
                    if TRANSMIT in part or (on_transmit and j == 0):
                        on_wire.append(echo[-1])
                    due_to_echo.append(now - (first_due + j * period))
                    frame.extend(part)
            finally:
                writer.join()
            worst.append(max(echo[-keys:]))
            if cells:
                color = swatches[1 - i % 2]
                if color not in frame:
                    wait(color)
                assert TRANSMIT not in output
            else:
                # One update may span several sync blocks. Verify every tile
                # finishes before publishing the next PNG to the same slot.
                while area(frame) < cols * rows:
                    frame.extend(wait(TRANSMIT, SYNC_END))
                assert area(frame) == cols * rows
                assert frame.count(TRANSMIT) == frame.count(b"m=0;")
            # Keep time spent waiting for the picture after typing stops.
            # Cells checks the first visible swatch, Kitty the whole upload.
            settled.append(clock() - start)
        send(b"\x03")

    wire = session(log, cmd, run, reader_bytes_per_second=reader_kib * 1024 if reader_kib else None)
    assert len(echo) == len(slip) == updates * keys
    return dict(case=case, mode="cells" if cells else "kitty", width=width, height=height,
                inputStart="transmit" if on_transmit else "publish",
                updates=updates, preview=[cols, rows], readerKiBps=reader_kib,
                node=subprocess.check_output(["node", "-v"], text=True).strip(), maxFps=fps or "default",
                png=[dict(bytes=len(im), sha256=sha256(im).hexdigest()) for im in images],
                keysPerUpdate=keys, periodMs=period_ms, ptyBytes=len(wire), settledMs=summary(settled),
                echoMs=summary(echo), sendLagMs=summary(slip), dueToEchoMs=summary(due_to_echo),
                worstPerUpdateMs=summary(worst), afterTransmitMs=summary(on_wire) if on_wire else None)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("case", choices=CASES)
    parser.add_argument("--max-fps", type=int)
    parser.add_argument("--cells", action="store_true", help="verify a changing RGB swatch in the text fallback")
    parser.add_argument("--preview-max", type=preview_limit, metavar="WIDTHxHEIGHT",
                        help="cap the Kitty preview in pixels")
    parser.add_argument("--on-transmit", action="store_true",
                        help="start typing when the first Kitty upload command arrives")
    parser.add_argument("--reader-kib", type=int, help="pace PTY reads in KiB/s to exercise backpressure")
    parser.add_argument("--updates", type=int, default=10)
    parser.add_argument("--keys-per-update", type=int, default=48)
    parser.add_argument("--period-ms", type=int, default=20, help="interval between keystrokes")
    options = parser.parse_args()
    if options.cells and (options.on_transmit or options.preview_max):
        parser.error("--on-transmit and --preview-max require Kitty output")
    if options.max_fps is not None and not 1 <= options.max_fps <= 240:
        parser.error("expected 1..240 fps")
    if not 1 <= options.updates <= 40:
        parser.error("expected 1..40 updates")
    if not 1 <= options.keys_per_update <= 128 or not 1 <= options.period_ms <= 500:
        parser.error("expected 1..128 keys per update and 1..500 ms between keys")
    if options.reader_kib is not None and options.reader_kib < 1:
        parser.error("expected a positive read rate in KiB/s")
    with tempfile.TemporaryDirectory() as directory:
        result = measure(Path(directory), options.case, options.updates, options.max_fps,
                         options.cells, options.reader_kib, options.keys_per_update, options.period_ms,
                         preview_max=options.preview_max, on_transmit=options.on_transmit)
        print(json.dumps(result, indent=2))
