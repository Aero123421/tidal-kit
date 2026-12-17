#!/usr/bin/env python3
"""Count an actual Review process's PTY output for two fixed PNGs on POSIX."""

import argparse
import fcntl
import json
import os
from pathlib import Path
import pty
import re
import select
import struct
import subprocess
import tempfile
import termios
import time

ROOT = Path(__file__).resolve().parents[1]
SIZES = [(120, 33), (140, 36), (190, 38)]
PNGS = [ROOT / "examples/review" / name for name in ("desktop.png", "mobile.png")]
SYNC_END = b"\x1b[?2026l"
UPLOAD = re.compile(rb"\x1b_Ga=T,f=24,s=(\d+),v=(\d+),[^;\x1b]*;")
IDLE_MS = 300
LIMIT = 1_300_000


def capture(fd, proc, marker, count=1):
    """Wait for complete output and a quiet interval, even on slow runners."""
    data = bytearray()
    deadline = time.monotonic() + 20
    while time.monotonic() < deadline:
        if proc.poll() is not None:
            raise RuntimeError(f"Review exited early with status {proc.returncode}")
        if select.select([fd], [], [], IDLE_MS / 1000)[0]:
            block = os.read(fd, 65536)
            if not block:
                raise RuntimeError("Review exited before completing the frame")
            data.extend(block)
            if len(data) > 16 * 1024 * 1024:
                raise RuntimeError("Unexpectedly large Review output")
        elif data.count(marker) >= count:
            return data
    raise TimeoutError(f"Review failed to settle after {len(data)} bytes")


def measure(root, cols, rows, legacy, events):
    command = ["node", "bindings/js/cli.js", "review", "--kitty", "--compare", "--events", events, *PNGS]
    # Mono deliberately renders cell previews, even for a Kitty deck.
    env = dict(os.environ, TERM="xterm-kitty", COLORTERM="truecolor")
    for key in ("COLUMNS", "LINES", "NO_COLOR", "FORCE_COLOR"):
        env.pop(key, None)
    master, slave = pty.openpty()
    try:
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))
        with subprocess.Popen(command, cwd=root, stdin=slave, stdout=slave, env=env) as proc:
            try:
                # 1.x sends source-sized panels independently. 2.x composites
                # both into a single update at the PTY's default 8x16 cell size.
                count = 2 if legacy else 1
                data = capture(master, proc, SYNC_END, count)
                *frames, idle = data.split(SYNC_END, count)
                first = SYNC_END.join(frames) + SYNC_END
                headers = list(UPLOAD.finditer(first))
                tiles = len(headers)
                compressed = sum(b",o=z," in m[0] for m in headers)
                if first.count(b"m=0;") != tiles or first.count(b"\x1b_Ga=T") != tiles:
                    raise RuntimeError("Incomplete RGB24 upload")
                if legacy:
                    for pane, path in zip(frames, PNGS):
                        with path.open("rb") as png:
                            width, height = struct.unpack(">II", png.read(24)[16:24])
                        if sum(int(w) * int(h) for w, h in UPLOAD.findall(pane)) != width * height:
                            raise RuntimeError(f"Incomplete Kitty upload for {path.name}")
                else:
                    # Each presenter reserves a separate block of 256 tile IDs.
                    areas = {}
                    for header in headers:
                        tile = int(re.search(rb",i=(\d+),", header[0])[1])
                        if tile in areas:
                            raise RuntimeError("Repeated image tile")
                        areas[tile] = int(header[1]) * int(header[2])
                    sidebar = min(38, cols // 3) if cols >= 128 else 0
                    cells = (cols - sidebar - 4) * (rows - 9)
                    if len({tile // 256 for tile in areas}) != 2 or sum(areas.values()) != cells * 8 * 16:
                        raise RuntimeError("Expected two full-resolution preview panes")

                # Trigger a real text redraw while both image placements stay fixed.
                if b"Following" not in data:
                    raise RuntimeError("Review must be following the event log before pinning")
                os.write(master, b"f")
                redraw = capture(master, proc, b"Pinned")
                if b"\x1b_G" in idle or b"\x1b_G" in redraw:
                    raise RuntimeError(f"Unchanged images retransmitted at {cols}x{rows}")
                os.write(master, b"q")
                if proc.wait(timeout=5):
                    raise RuntimeError(f"Review exited with status {proc.returncode}")
                return {
                    "cols": cols, "rows": rows,
                    "firstBytes": len(first),
                    "tiles": tiles, "compressedTiles": compressed,
                    "idleBytes": len(idle), "idleUploads": idle.count(b"\x1b_Ga=T"),
                    "textRedrawBytes": len(redraw), "textRedrawUploads": redraw.count(b"\x1b_Ga=T"),
                }
            finally:
                if proc.poll() is None:
                    proc.kill()
    finally:
        os.close(slave)
        os.close(master)


def run(root):
    version = json.loads((root / "bindings/js/package.json").read_text(encoding="utf-8"))["version"]
    # Only live reviews expose the pin toggle. An empty regular log enables
    # it without introducing any image refreshes or activity during capture.
    with tempfile.NamedTemporaryFile(suffix=".jsonl") as events:
        samples = [measure(root, *size, version.startswith("1."), events.name) for size in SIZES]
    return {"version": version, "samples": samples}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", type=Path, help="Also run Review from another Tidal Kit root")
    args = parser.parse_args()
    environment = subprocess.check_output([
        "node", "-p", "JSON.stringify({node:process.version,platform:process.platform,"
        "arch:process.arch,zlib:process.versions.zlib})"
    ])
    report = {"environment": json.loads(environment), "idleMs": IDLE_MS,
              "textColor": "rgb", "imageFormat": "RGB24", "current": run(ROOT)}
    if args.baseline is not None:
        report["baseline"] = run(args.baseline.resolve())
    print(json.dumps(report, indent=2))
    for sample in report["current"]["samples"]:
        if (sample["cols"], sample["rows"]) == (190, 38) and sample["firstBytes"] >= LIMIT:
            raise SystemExit(f"190x38 startup must stay below {LIMIT:,} bytes")


if __name__ == "__main__":
    main()
