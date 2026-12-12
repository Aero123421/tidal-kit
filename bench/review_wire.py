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


def measure(root, cols, rows):
    command = ["node", "bindings/js/cli.js", "review", "--kitty", "--compare", *PNGS]
    # Pin the labels to mono as in the original measurement. --kitty still
    # transmits RGB24 for both images, independent of text color support.
    env = dict(os.environ, TERM="xterm-kitty", NO_COLOR="1")
    for key in ("COLUMNS", "LINES", "COLORTERM", "FORCE_COLOR"):
        env.pop(key, None)
    master, slave = pty.openpty()
    try:
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))
        with subprocess.Popen(command, cwd=root, stdin=slave, stdout=slave, env=env) as proc:
            try:
                # Review ends each pane with a synchronized-update terminator.
                desktop, mobile, idle = capture(master, proc, SYNC_END, 2).split(SYNC_END, 2)
                tiles = compressed = 0
                for pane, path in zip((desktop, mobile), PNGS):
                    with path.open("rb") as png:
                        width, height = struct.unpack(">II", png.read(24)[16:24])
                    headers = list(UPLOAD.finditer(pane))
                    area = sum(int(m[1]) * int(m[2]) for m in headers)
                    if area != width * height or pane.count(b"m=0;") != len(headers):
                        raise RuntimeError(f"Incomplete Kitty upload for {path.name}")
                    tiles += len(headers)
                    compressed += sum(b",o=z," in m[0] for m in headers)

                # Trigger a real text redraw while both image placements stay fixed.
                os.write(master, b"f")
                redraw = capture(master, proc, b"Pinned")
                if b"\x1b_G" in idle or b"\x1b_G" in redraw:
                    raise RuntimeError(f"Unchanged images retransmitted at {cols}x{rows}")
                os.write(master, b"q")
                if proc.wait(timeout=5):
                    raise RuntimeError(f"Review exited with status {proc.returncode}")
                return {
                    "cols": cols, "rows": rows,
                    "firstBytes": len(desktop) + len(mobile) + 2 * len(SYNC_END),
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
    return {"version": version, "samples": [measure(root, *size) for size in SIZES]}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--baseline", type=Path, help="Also run Review from another Tidal Kit root")
    args = parser.parse_args()
    environment = subprocess.check_output([
        "node", "-p", "JSON.stringify({node:process.version,platform:process.platform,"
        "arch:process.arch,zlib:process.versions.zlib})"
    ])
    report = {"environment": json.loads(environment), "idleMs": IDLE_MS,
              "textColor": "mono", "imageFormat": "RGB24", "current": run(ROOT)}
    if args.baseline is not None:
        report["baseline"] = run(args.baseline.resolve())
    print(json.dumps(report, indent=2))
    for sample in report["current"]["samples"]:
        if (sample["cols"], sample["rows"]) == (190, 38) and sample["firstBytes"] >= LIMIT:
            raise SystemExit(f"190x38 startup must stay below {LIMIT:,} bytes")


if __name__ == "__main__":
    main()
