"""POSIX image stream endurance test using a private PTY and a bounded reader."""
import argparse
import base64
import fcntl
import os
from pathlib import Path
import pty
import re
import select
import struct
import subprocess
import termios
import time
import zlib

ROOT = Path(__file__).resolve().parents[1]
END = b"\x1b[?2026l"
TILE = re.compile(rb"\x1b_G([^;\x1b]+);([^\x1b]*)\x1b\\")
RESTORED = b"\x1b[?1049l"


def require(ok, reason):
    if not ok:
        raise RuntimeError(reason)


def frame(wire):
    """Decode each tile independently, discarding the RGB before the next tile."""
    active = None
    tiles = compressed = deletes = commands = 0
    for control, payload in TILE.findall(wire):
        commands += 1
        fields = dict(field.split(b"=", 1) for field in control.split(b","))
        if fields.get(b"a") == b"d":
            require(active is None and not payload, "Malformed image removal")
            deletes += 1
            continue
        if fields.get(b"a") == b"T":
            require(active is None and fields[b"f"] == b"24", "Invalid RGB tile start")
            size = int(fields[b"s"]) * int(fields[b"v"]) * 3
            require(0 < size <= 640 * 400 * 3, "Tile exceeds the eco viewport")
            zipped = fields.get(b"o") == b"z"
            active = bytearray()
        require(active is not None and 0 < len(payload) <= 4096, "Invalid image chunk")
        active.extend(base64.b64decode(payload, validate=True))
        if fields[b"m"] == b"0":
            if zipped:
                decoder = zlib.decompressobj()
                active = decoder.decompress(active, size + 1)
                require(decoder.eof and not decoder.unused_data, "Invalid zlib framing")
                compressed += 1
            require(len(active) == size, "Invalid RGB24 size")
            active = None
            tiles += 1
        else:
            require(fields[b"m"] == b"1", "Invalid continuation")
    require(active is None and commands == wire.count(b"\x1b_G"), "Incomplete Kitty stream")
    return tiles, compressed, deletes


def run(master, slave, proc, seconds, before, resize):
    started = last_frame = time.monotonic()
    interval = min(30, seconds / 3)
    change = interval
    report = 60
    wire = bytearray()
    received = updates = frames = tiles = compressed = removals = 0
    scaled = 0
    while True:
        now = time.monotonic()
        elapsed = now - started
        if elapsed >= seconds:
            break
        require(proc.poll() is None, f"Early application exit after {elapsed:.2f} seconds")
        require(now - last_frame < 10, "No RGB updates for 10 seconds")
        if elapsed >= report:
            print(f"elapsed={elapsed:.1f}s frames={frames} tiles={tiles} zlib={compressed} "
                  f"wire_bytes={received} resizes={updates}", flush=True)
            report += 60
        if elapsed >= change:
            updates += 1
            resize(updates)
            os.write(master, str(1 + updates % 3).encode())
            change += interval
        if not select.select([master], [], [], .25)[0]:
            continue
        chunk = os.read(master, 65536)
        received += len(chunk)
        start = max(0, len(wire) - len(END) + 1)
        wire.extend(chunk)
        require(len(wire) < 2 * 1024 * 1024, "Frame exceeds PTY budget")
        while (end := wire.find(END, start)) != -1:
            sent, zipped, deleted = frame(wire[:end])
            # 64 × 20 cells on the large display exceed both --eco caps.
            # Interpolation cannot create an interior edge in one placement.
            if wire.find(b",s=640,v=400,", 0, end) != -1:
                require(sent == 1, "Enlarged frame contains multiple placements")
                scaled += 1
            if sent:
                frames += 1
                last_frame = time.monotonic()
            tiles += sent
            compressed += zipped
            removals += deleted
            del wire[:end + len(END)]
            start = 0
    require(frames >= seconds / 3 and compressed and removals and updates, "Missing image or resize work")
    require(scaled, "Did not receive a full image on the larger display")
    print(f"scaled_frames={scaled}", flush=True)
    os.write(master, b"q")
    end = time.monotonic() + 10
    while RESTORED not in wire:
        wait = end - time.monotonic()
        if wait <= 0 or not select.select([master], [], [], wait)[0]:
            raise TimeoutError("Terminal restoration timed out")
        wire.extend(os.read(master, 65536))
        require(len(wire) < 4 * 1024 * 1024, "Excessive output during shutdown")
    require(proc.wait(timeout=5) == 0 and termios.tcgetattr(slave) == before, "Terminal not restored")
    print(f"PASS {elapsed:.2f}s frames={frames} tiles={tiles} zlib={compressed} "
          f"wire_bytes={received} resizes={updates} removed={removals}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prefix", type=Path, default=ROOT / "zig-out")
    parser.add_argument("--seconds", type=int, default=8)
    args = parser.parse_args()
    if not 6 <= args.seconds <= 14 * 86400:
        parser.error("duration must be 6 seconds to 14 days")
    exe = (args.prefix / "bin/studio").resolve(strict=True)
    master, slave = pty.openpty()

    def resize(step):
        # Last to first simulates a change in pixel density at the same grid.
        cols, rows, scale = ((64, 20, 1), (48, 14, 1), (64, 20, 2))[step % 3]
        dimensions = struct.pack("HHHH", rows, cols, cols * 8 * scale, rows * 16 * scale)
        fcntl.ioctl(slave, termios.TIOCSWINSZ, dimensions)

    try:
        resize(0)
        before = termios.tcgetattr(slave)
        with subprocess.Popen([exe, "--kitty", "--compress", "--eco", "--fps", "2"],
                              stdin=slave, stdout=slave, stderr=slave,
                              env={"TERM": "xterm-kitty", "COLORTERM": "truecolor"}) as proc:
            try:
                run(master, slave, proc, args.seconds, before, resize)
            finally:
                if proc.poll() is None:
                    proc.kill()
    finally:
        os.close(master)
        os.close(slave)


if __name__ == "__main__":
    main()
