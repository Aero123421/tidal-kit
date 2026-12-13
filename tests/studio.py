"""Studio smoke tests. Run python3 tests/studio.py [executable] [-v].

Optional --capture PATH saves the first live RGB frame as terminal bytes for
an independent emulator. Grid 80 x 24, cell 10 x 20 px, time zero.
"""
import argparse
import base64
from pathlib import Path
import os
import re
import subprocess
import sys
import time
import unittest

if os.name == "posix":
    import fcntl
    import pty
    import select
    import struct
    import termios

ROOT = Path(__file__).resolve().parents[1]
EXE = ROOT / "dist/linux-x64/bin/studio"
CAPTURE = None
TIMEOUT = 12
GRID = (80, 24)
SYNC = b"\x1b[?2026l"
KITTY = b"\x1b_G"
DELETE = KITTY + b"a=d,d=I,"
RESTORE = b"\x1b[?1049l"


def frame(w, h, seconds, scene=1):
    return subprocess.run(
        [str(EXE), "--scene", str(scene), "--frame", str(w), str(h), str(seconds)],
        stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        timeout=TIMEOUT,
    )


class FrameTests(unittest.TestCase):
    def test_binary_ppm(self):
        header = b"P6\n320 180\n255\n"
        scenes = set()
        for n in (1, 2, 3):
            result = frame(320, 180, 0.5, n)
            self.assertEqual(result.returncode, 0, result.stderr[:200])
            self.assertEqual(result.stderr, b"")
            self.assertTrue(result.stdout.startswith(header))
            self.assertEqual(len(result.stdout), len(header) + 320 * 180 * 3)
            scenes.add(result.stdout)
        self.assertEqual(len(scenes), 3)

    def test_invalid_frame_has_no_partial_output(self):
        for w, h, seconds, n in [(0, 180, 0, 1), (5000, 20, 0, 1),
                                (64, 64, "nan", 1), (64, 64, 0, 4)]:
            result = frame(w, h, seconds, n)
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(result.stdout, b"")


@unittest.skipUnless(os.name == "posix", "requires a POSIX pseudo-terminal")
class TerminalTests(unittest.TestCase):
    def resize(self, cols, rows, pixels=True):
        size = struct.pack("HHHH", rows, cols, cols * 10 if pixels else 0,
                           rows * 20 if pixels else 0)
        fcntl.ioctl(self.slave, termios.TIOCSWINSZ, size)

    def start(self, *args, pixels=True, executable=None, **hints):
        self.master, self.slave = pty.openpty()
        self.addCleanup(os.close, self.master)
        self.addCleanup(os.close, self.slave)
        self.resize(*GRID, pixels=pixels)
        self.before = termios.tcgetattr(self.slave)
        # Exclude the test runner's SSH, multiplexer and motion preferences.
        env = {"TERM": "xterm-kitty", "COLORTERM": "truecolor", **hints}
        self.output = bytearray()
        self.pos = 0
        self.proc = subprocess.Popen([str(executable or EXE), *args], env=env,
                                     stdin=self.slave, stdout=self.slave, stderr=self.slave)
        self.addCleanup(self.reap)
        self.until(b"\x1b[?1049h")
        self.assertFalse(termios.tcgetattr(self.slave)[3] &
                         (termios.ECHO | termios.ISIG | termios.ICANON))

    def reap(self):
        if self.proc.poll() is None:
            self.proc.kill()
        self.proc.wait(timeout=TIMEOUT)

    def send(self, packet):
        self.assertEqual(os.write(self.master, packet), len(packet))

    def until(self, marker):
        # A full pixel frame can exceed 1 MB. Only rescan enough bytes at the
        # end of the previous read to cover a marker split across two reads.
        deadline = time.monotonic() + TIMEOUT
        cursor = self.pos
        while True:
            found = self.output.find(marker, cursor)
            if found >= 0:
                self.pos = found + len(marker)
                return
            left = deadline - time.monotonic()
            if left <= 0 or not select.select([self.master], [], [], min(.1, left))[0]:
                if left > 0 and self.proc.poll() is None:
                    continue
                trace = self.output.rfind(b"panic:")
                sample = self.output[trace:trace + 320] if trace >= 0 else self.output[-160:]
                self.fail(f"waiting for {marker!r}, exit {self.proc.poll()}, "
                          f"output {bytes(sample)!r}")
            cursor = max(self.pos, len(self.output) - len(marker) + 1)
            self.output.extend(os.read(self.master, 65536))
            self.assertLess(len(self.output), 24 * 1024 * 1024)

    def quiet(self, duration=.35):
        self.assertEqual(len(self.output), self.pos, "extra data after frame")
        self.assertFalse(select.select([self.master], [], [], duration)[0],
                         "idle terminal emitted bytes")
        self.assertIsNone(self.proc.poll())

    def finish(self, key=b"q", kitty=False):
        self.send(key)
        if kitty:
            self.until(DELETE)
        self.until(RESTORE)
        self.assertEqual(self.proc.wait(timeout=TIMEOUT), 0)
        self.assertEqual(termios.tcgetattr(self.slave), self.before)
        for mode, flags in [(1049, "hl"), (25, "lh"), (7, "lh"), (1002, "hl"),
                            (1004, "hl"), (1006, "hl"), (2004, "hl")]:
            start, stop = [self.output.find(f"\033[?{mode}{flag}".encode()) for flag in flags]
            self.assertTrue(0 <= start < stop, f"terminal mode {mode} not restored")
        self.assertEqual(self.output.count(SYNC), self.output.count(b"\x1b[?2026h"))
        if not kitty:
            self.assertEqual(self.output.find(KITTY), -1)

    def verify_pixels(self, wire):
        # Decode standard direct Kitty commands independently of the Zig encoder.
        pattern = rb"(?:\x1b\[(\d+);(\d+)H)?\x1b_G([^;]+);([A-Za-z0-9+/=]+)\x1b\\"
        rows = [bytearray() for _ in range(480)]
        tile = None
        ids = set()
        for y, x, control, data in re.findall(pattern, wire):
            fields = dict(part.split(b"=", 1) for part in control.split(b","))
            self.assertEqual(fields[b"q"], b"2")
            self.assertLessEqual(len(data), 4096)
            if fields.get(b"a") == b"T":
                self.assertIsNone(tile)
                self.assertEqual(fields[b"f"], b"24")
                self.assertEqual(fields[b"C"], b"1")
                self.assertNotIn(fields[b"i"], ids)
                ids.add(fields[b"i"])
                left, top = (int(x) - 1) * 10, (int(y) - 1) * 20
                w, h = int(fields[b"s"]), int(fields[b"v"])
                self.assertEqual((w, h), (int(fields[b"c"]) * 10, int(fields[b"r"]) * 20))
                self.assertLessEqual(left + w, 800)
                self.assertLessEqual(top + h, 480)
                tile = bytearray()
            self.assertIsNotNone(tile)
            tile.extend(base64.b64decode(data, validate=True))
            if fields[b"m"] == b"0":
                self.assertEqual(len(tile), w * h * 3)
                for j in range(h):
                    self.assertEqual(len(rows[top + j]), left * 3)
                    rows[top + j].extend(tile[j*w*3:(j+1)*w*3])
                tile = None
        self.assertIsNone(tile)
        self.assertGreater(len(ids), 1)
        self.assertTrue(all(len(row) == 800 * 3 for row in rows))
        result = frame(800, 480, 0)
        self.assertEqual(result.returncode, 0)
        self.assertTrue(b"P6\n800 480\n255\n" + b"".join(rows) == result.stdout,
                        "terminal pixels differ from --frame at time zero")

    def test_auto_kitty_pause_resize(self):
        self.start("--auto", "--fps", "1")
        self.until(SYNC)
        first = bytes(self.output[:self.pos])
        self.send(b" ")
        self.until(SYNC)
        self.quiet(1.2)
        if CAPTURE is not None:
            CAPTURE.write_bytes(first)
        self.verify_pixels(first)
        self.send(b"h")
        self.until(SYNC)
        # A click on a hidden UI restores it using the mapped pixel coordinates.
        self.send(b"\x1b[<0;10;10M\x1b[<0;10;10m")
        self.until(SYNC)
        self.resize(64, 18)
        self.until(DELETE)
        self.until(KITTY + b"a=T,")
        self.until(SYNC)
        self.quiet()
        self.finish(kitty=True)

    def test_scaled_raster_has_no_interior_tile_edges(self):
        # A terminal can change its pixel dimensions without changing the
        # number of cells. Tiled images interpolate against their own borders
        # when Kitty enlarges them, leaving dark lines inside a smooth image.
        self.start("--kitty", "--still", "--scene", "3")
        self.until(SYNC)
        self.assertGreater(self.output.count(KITTY + b"a=T,"), 1)
        self.resize(96, 27)  # 960 x 540 exactly fits the default raster cap
        self.until(SYNC)

        def redraw(width, height):
            previous = self.pos
            size = struct.pack("HHHH", 27, 96, width, height)
            fcntl.ioctl(self.slave, termios.TIOCSWINSZ, size)
            self.until(SYNC)
            return self.output[previous:self.pos]

        enlarged = redraw(1440, 810)
        self.assertEqual(enlarged.count(KITTY + b"a=T,"), 1)
        self.assertIn(b"s=960,v=540", enlarged)
        self.assertIn(DELETE, enlarged)
        normal = redraw(960, 540)
        self.assertGreater(normal.count(KITTY + b"a=T,"), 1)
        self.assertIn(DELETE, normal)
        self.quiet()
        self.finish(kitty=True)

    def test_live_switch_keeps_state_and_recomputes_geometry(self):
        self.start("--auto", "--still", "--eco")
        self.until(SYNC)
        self.assertLess(self.pos, 1_020_000)
        self.send(b"m")
        self.until(DELETE)
        self.until(b"Tidal Studio")
        self.until(b"Q quit")
        self.resize(90, 28)
        self.until(b"Q quit")
        self.send(b"3a")
        self.until(b"Appearance")
        self.send(b"M")
        self.until(KITTY + b"a=T,")
        self.until(SYNC)
        self.send(b"m")
        self.until(DELETE)
        self.until(b"Appearance")
        self.send(b"m")
        self.until(KITTY + b"a=T,")
        self.until(SYNC)
        self.finish(kitty=True)
        self.assertEqual(self.output.count(b"\x1b[?1049h"), 1)

    def test_paper_tide_wind_survives_mode_change(self):
        hybrid = EXE.with_name("hybrid")
        if not hybrid.is_file():
            self.skipTest("Build the hybrid sample with zig build apps")
        self.start("--kitty", executable=hybrid, TIDAL_REDUCED_MOTION="1")
        self.until(SYNC)
        self.send(b"\x1b[C")
        self.until(SYNC)
        self.send(b"m")
        self.until(DELETE)
        self.until(b"Paper Tide")
        self.until(b"65%")
        self.send(b"m")
        self.until(KITTY + b"a=T,")
        self.until(SYNC)
        self.resize(1, 1)
        self.until(KITTY + b"a=T,")
        self.until(SYNC)
        self.finish(kitty=True)

    def test_explicit_kitty_without_pixel_metrics(self):
        self.start("--kitty", "--still", TERM="xterm-256color", pixels=False)
        self.until(SYNC)
        self.assertEqual(self.output.count(KITTY + b"a=T,"), 1)
        self.send(b"\x1b[C")
        self.until(SYNC)
        self.quiet()
        self.finish(b"\x03", kitty=True)

    def test_forced_cells_animated(self):
        self.start("--cells", "--fps", "10")
        self.until(b"LIVE")
        self.until(b"\x1b[0m")
        self.until(b"\x1b[0m")
        self.send(b" ")
        self.until(b"HOLD")
        self.until(b"\x1b[0m")
        self.quiet()
        self.send(b"\x1b[200~q\x03\x1b[201~a")
        self.until(b"Appearance")
        self.resize(28, 8)
        self.until(b"36 x 13")
        # Exceed both fallback raster caps, then return to the original size.
        self.resize(272, 96)
        self.until(b"Appearance")
        self.resize(*GRID)
        self.until(b"Appearance")
        self.send(b"a ")
        self.until(b"LIVE")
        self.assertIn(b"38;2;", self.output)
        self.finish()

    def test_auto_no_color(self):
        self.start("--auto", "--still", NO_COLOR="1")
        self.until(b"STEP")
        self.until(b"Q quit")
        self.until(b"\x1b[0m")
        self.quiet()
        self.finish(b"\x03")
        for attrs in re.findall(rb"\x1b\[([0-9;]*)m", self.output):
            for value in attrs.split(b";"):
                self.assertLess(int(value or 0), 30, f"color in NO_COLOR mode: {attrs!r}")

    def test_auto_remote_fallback(self):
        self.start("--auto", "--still", SSH_TTY="/dev/pts/example")
        self.until(b"STEP")
        self.until(b"Q quit")
        self.finish()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("executable", nargs="?", type=Path, default=EXE)
    parser.add_argument("--capture", type=Path, help="save the initial 800x480 Kitty frame")
    parser.add_argument("-v", "--verbose", action="store_true")
    args = parser.parse_args()
    EXE = args.executable.resolve()
    CAPTURE = args.capture
    unittest.main(argv=[sys.argv[0]], verbosity=2 if args.verbose else 1)
