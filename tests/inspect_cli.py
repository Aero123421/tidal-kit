"""Public inspector CLI and POSIX terminal checks. Run after zig build apps."""
import argparse
import json
import os
from pathlib import Path
import platform
import random
import re
import select
import struct
import subprocess
import sys
import tempfile
import unittest
from xml.etree import ElementTree
import zlib

sys.path.insert(0, str(Path(__file__).resolve().parent))
from integration import ROOT, TIMEOUT, TerminalTest
from png_reference import PNG, decode_rgb

NAME = "inspect.exe" if os.name == "nt" else "inspect"
binary = ROOT / "zig-out/bin" / NAME
BLACK, WHITE = bytes(3), b"\xff" * 3
BACKGROUND, DIM, CHANGED, ADDED, REMOVED = map(
    bytes.fromhex, ("121923", "526174", "ffd54a", "48e4c2", "ff607a"))


def png(w, h, pixels, rgba=False):
    def chunk(name, data):
        return struct.pack(">I", len(data)) + name + data + struct.pack(">I", zlib.crc32(name + data))

    header = struct.pack(">IIBBBBB", w, h, 8, 6 if rgba else 2, 0, 0, 0)
    stride = w * (4 if rgba else 3)
    rows = b"".join(b"\0" + pixels[i:i + stride] for i in range(0, len(pixels), stride))
    return PNG + chunk(b"IHDR", header) + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b"")


class Inspect(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory(prefix="Inspect test ")
        self.addCleanup(folder.cleanup)
        self.cwd = Path(folder.name)
        self.a, self.b = self.cwd / "a.png", self.cwd / "b.png"
        self.a.write_bytes(png(1, 1, BLACK))
        self.b.write_bytes(png(1, 1, WHITE))

    def cli(self, *args, status=0):
        result = subprocess.run([binary, *args], cwd=self.cwd, input=b"", capture_output=True,
                                timeout=TIMEOUT, env=dict(os.environ, NO_COLOR=""))
        self.assertEqual(result.returncode, status, (args, result.stderr[:200]))
        if status == 2:
            self.assertEqual(result.stdout, b"")
            self.assertTrue(result.stderr.startswith(b"inspect: "), result.stderr)
            self.assertNotIn(b"\x1b", result.stderr)
            return result.stderr
        self.assertEqual(result.stderr, b"")
        return result.stdout

    def mask(self, w, h, *args):
        return decode_rgb(self.cli("--diff-png", *args), w, h)

    def test_sample(self):
        report = json.loads(self.cli())
        self.assertEqual(report, json.loads(self.cli("--check", status=1)))
        size = report["before"]
        self.assertEqual(size, report["after"])
        self.assertEqual(report["pixels"], size["width"] * size["height"])
        self.assertGreater(report["changed"], 0)
        mask = self.mask(size["width"], size["height"])
        self.assertEqual(mask.count(CHANGED), report["changed"])
        self.assertEqual(json.loads(self.cli("--check", "--threshold", "255"))["changed"], 0)

    def test_single_pixel_and_white_matte(self):
        self.a.write_bytes(png(3, 2, WHITE * 6))
        self.b.write_bytes(png(3, 2, (BLACK + b"\0") * 5 + b"\xff\xf8\xfe\xff", rgba=True))
        size = dict(width=3, height=2)
        for threshold, changed in ((6, 1), (7, 0)):
            args = ("--threshold", str(threshold), self.a, self.b)
            bounds = dict(x=2, y=1, w=1, h=1) if changed else None
            self.assertEqual(json.loads(self.cli("--check", *args, status=changed)), dict(
                before=size, after=size, pixels=6, unpaired=0, max_delta=7,
                threshold=threshold, changed=changed, bounds=bounds))
            self.assertEqual(self.mask(3, 2, *args), DIM * 5 + (CHANGED if changed else DIM))
        self.assertEqual(json.loads(self.cli("--check", self.a, self.a))["max_delta"], 0)

    def test_equal_basenames_are_identifiable_without_repeating_the_whole_path(self):
        for name, data in (("before", BLACK), ("after", WHITE)):
            folder = self.cwd / name / "shared"
            folder.mkdir(parents=True)
            (folder / "海辺.png").write_bytes(png(1, 1, data))
        args = ("before/shared/海辺.png", "after/shared/海辺.png")
        for mode in ([], ["--mono"]):
            text = self.cli("--snapshot", "--width", "96", "--height", "8", *mode, *args).decode()
            self.assertIn("A before  B after  海辺.png", text.splitlines()[0])
            self.assertEqual(text.count("海辺.png"), 1)
            self.assertNotIn("shared", text)

    def test_max_width_is_not_downsampled(self):
        # The final pixel is in a second IDAT block, beyond the first 65535 bytes.
        self.a.write_bytes(png(8192, 3, BLACK * (8192 * 3)))
        self.b.write_bytes(png(8192, 3, BLACK * (8192 * 3 - 1) + b"\x00\x00\x01"))
        stats = json.loads(self.cli("--check", self.a, self.b, status=1))
        self.assertEqual(stats["changed"], 1)
        self.assertEqual(stats["bounds"], dict(x=8191, y=2, w=1, h=1))
        self.assertEqual(self.mask(8192, 3, self.a, self.b), BACKGROUND * (8192 * 3 - 1) + CHANGED)

    def test_unpaired_and_empty_corner(self):
        self.a.write_bytes(png(2, 1, BLACK * 2))
        self.b.write_bytes(png(1, 2, WHITE + BLACK))
        for threshold, changed in ((254, 3), (255, 2)):
            args = ("--threshold", str(threshold), self.a, self.b)
            self.assertEqual(json.loads(self.cli("--check", *args, status=1)), dict(
                before=dict(width=2, height=1), after=dict(width=1, height=2),
                threshold=threshold, pixels=3, changed=changed, unpaired=2,
                max_delta=255, bounds=dict(x=0, y=0, w=2, h=2)))
            first = CHANGED if changed == 3 else BACKGROUND
            self.assertEqual(self.mask(2, 2, *args), first + REMOVED + ADDED + BACKGROUND)

    def test_usage_and_dash_paths(self):
        self.assertIn(b"--diff-png", self.cli("--help"))
        for flags in ("--unknown", "one.png", "a b c", "--mode bad", "--images=bad",
                      "--threshold", "--threshold -1", "--threshold 256", "--threshold 1.0",
                      "--snapshot --svg", "--check --diff-png", "--width 20", "--svg --width 0",
                      "--snapshot --height 8193", "--snapshot --width 8192 --height 129"):
            with self.subTest(flags=flags):
                self.assertIn(b"--help", self.cli(*flags.split(), status=2))
        self.a.rename(self.cwd / "-a.png")
        self.assertEqual(self.mask(1, 1, "--", "-a.png", self.b), CHANGED)

    def test_input_errors_do_not_emit_png_or_modify_sources(self):
        original = self.a.read_bytes()
        self.assertIn(b"A (before)", self.cli("--check", "missing.png", self.a, status=2))
        for malformed, message in ((b"", b"invalid PNG"), (b"not a png", b"invalid PNG"),
                                   (original[:-3], b"invalid PNG"), (original[:-1] + b"x", b"invalid PNG"),
                                   (png(8193, 1, BLACK), b"8192"), (png(4096, 2049, BLACK), b"8388608")):
            self.b.write_bytes(malformed)
            error = self.cli("--diff-png", self.a, self.b, status=2)
            self.assertIn(message, error)
            self.assertIn(b"B (after)", error)
            self.assertEqual(self.b.read_bytes(), malformed)
        with self.b.open("wb") as file:
            file.truncate(16 * 1024 * 1024 + 1)
        self.assertIn(b"16 MiB", self.cli("--diff-png", self.b, self.a, status=2))
        self.assertEqual(self.a.read_bytes(), original)
        self.assertCountEqual(self.cwd.iterdir(), [self.a, self.b])

    def test_two_screenshot_inputs_keep_order_on_success_and_failure(self):
        # Large enough to exercise the worker on multi-core hosts. The same
        # assertions apply to sequential builds and a single available CPU.
        pixels = random.Random(7).randbytes(256 * 128 * 3)
        good = png(256, 128, pixels)
        self.assertGreater(len(good), 64 * 1024)
        self.a.write_bytes(good)
        self.b.write_bytes(good)
        self.assertEqual(json.loads(self.cli("--check", self.a, self.b))["changed"], 0)
        self.b.write_bytes(png(256, 128, bytes([pixels[0] ^ 255]) + pixels[1:]))
        self.assertEqual(json.loads(self.cli("--check", self.a, self.b, status=1))["changed"], 1)
        self.a.write_bytes(good[:-1])
        self.assertIn(b"A (before)", self.cli("--diff-png", self.a, self.b, status=2))
        self.assertIn(b"B (after)", self.cli("--diff-png", self.b, self.a, status=2))
        self.b.write_bytes(bytes(len(good)))
        self.assertIn(b"A (before)", self.cli("--check", self.a, self.b, status=2))

    def test_portable_exports(self):
        for width, height in ((1, 1), (12, 3), (48, 7), (96, 10)):
            text = self.cli("--snapshot", "--mono", "--width", str(width), "--height",
                            str(height), "--mode", "difference", self.a, self.b).decode()
            self.assertNotIn("\x1b", text)
            rows = text.split("\n")
            self.assertEqual([len(line) for line in rows], [width] * height)
            if height >= 3:
                self.assertIn("q Quit", rows[-1])
            if width == 96:
                self.assertIn("1 px changed", rows[0])
                self.assertIn("Diff 255", rows[-2])
        views = {self.cli("--snapshot", "--mono", "--mode", mode, self.a, self.b)
                 for mode in ("before", "after", "wipe", "difference")}
        self.assertEqual(len(views), 4)
        special = self.a.rename(self.cwd / "a&b.png")
        svg = self.cli("--svg", "--images=kitty", "--width", "96", "--height", "9", special, self.b)
        self.assertNotIn(b"\x1b", svg)
        root = ElementTree.fromstring(svg)
        self.assertEqual(root.tag, "{http://www.w3.org/2000/svg}svg")
        self.assertEqual(root.get("viewBox"), "0 0 960 180")
        self.assertIn("a&b.png", "".join(root.itertext()))


@unittest.skipUnless(sys.platform in ("linux", "darwin"), "requires POSIX PTY")
class Viewer(TerminalTest):
    def test_sample_threshold_can_be_reused_in_ci(self):
        # The sample draws terrain with sinf/cosf/expf. Rounding in the host
        # math library can move a contour across the integer threshold. Count
        # pixels in the exported mask independently of --check and the viewer.
        def sample_count(threshold):
            flags = ["--threshold", str(threshold)]
            check = subprocess.run([binary, "--check", *flags], cwd=self.cwd,
                                   capture_output=True, timeout=TIMEOUT)
            report = json.loads(check.stdout)
            self.assertEqual(report["threshold"], threshold)
            self.assertEqual(report["max_delta"], 199)
            self.assertEqual(check.returncode, int(report["changed"] != 0))
            if threshold in (121, 122):
                mask = subprocess.check_output([binary, "--diff-png", *flags],
                                               cwd=self.cwd, timeout=TIMEOUT)
                rgb = decode_rgb(mask, 1280, 544)
                self.assertEqual(rgb.count(CHANGED), report["changed"])
                cursor = (161 * 1280 + 640) * 3
                # At equality the pixel no longer counts. The mask dims #FFF9DF.
                self.assertEqual(rgb[cursor:cursor + 3], CHANGED if threshold == 121 else bytes.fromhex("505f72"))
                if sys.platform == "linux" and platform.machine() == "x86_64":
                    self.assertEqual(report["changed"], 5362 if threshold == 121 else 4989)
            return report["changed"]

        initial = sample_count(121)
        self.color = False
        self.resize(96, 24)
        self.proc = subprocess.Popen(
            [binary, "--images=cells", "--threshold", "121"], cwd=self.cwd,
            env=dict(os.environ, TERM="xterm-256color", NO_COLOR="1"),
            stdin=self.slave, stdout=self.slave, stderr=self.slave)
        self.addCleanup(self.reap)
        self.expect(f"{initial:,} px changed")
        self.expect("Threshold 121")
        self.expect("Diff 122")
        for key, threshold in ((b".", 122), (b",", 121), (b">"*7+b"."*7, 198),
                               (b".", 199), (b">"*6, 255), (b"<"*26, 0)):
            with self.subTest(threshold=threshold):
                changed = sample_count(threshold)
                if threshold == 122:
                    self.assertLess(changed, initial)
                elif threshold == 121:
                    self.assertEqual(changed, initial)
                self.command(key, f"{changed:,} px changed")
                self.expect(f"Threshold {threshold}")
                self.expect("640, 161")
                self.expect("Diff 122")
                self.command(b"?", f"--check --threshold {threshold}")
                self.command(b"\x1b", "Wipe 50%")
        self.finish()

    def test_shortcut_row_under_a_stationary_pointer(self):
        self.color = False
        self.resize(96, 24)
        self.proc = subprocess.Popen(
            [binary, "--images=cells"], cwd=self.cwd,
            env=dict(os.environ, TERM="xterm-256color", NO_COLOR="1"),
            stdin=self.slave, stdout=self.slave, stderr=self.slave)
        self.addCleanup(self.reap)
        self.expect("Slide")
        self.expect("Quit")

        def click(column, row):
            # SGR coordinates start at one. Press and release can share a read.
            return f"\x1b[<0;{column};{row}M\x1b[<0;{column};{row}m".encode()

        # The pointer stays still while the label changes. The space that
        # belonged to Changes is inert once the shorter Wipe takes its place.
        for cols, rows, column in ((96, 24, 18), (57, 16, 17), (36, 12, 14)):
            if cols != 96:
                self.resize(cols, rows)
                self.expect("Slide")
                self.expect("Quit")
            toggle = click(column, rows)
            self.command(toggle, "↑↓←→")
            self.expect("Quit")
            self.command(click(column + 8, rows), "↑↓←→")
            self.expect("Quit")
            self.command(toggle, "Slide")
            self.expect("Quit")

        self.command(click(26, 12), "Close")
        self.expect("Quit")
        self.finish(click(30, 12))

    def test_quit_behind_motion_in_a_blocked_transfer(self):
        import termios
        self.resize(96, 24)
        self.proc = subprocess.Popen(
            [binary, "--images=kitty", "--hover"], cwd=self.cwd,
            env=dict(os.environ, TERM="xterm-kitty", NO_COLOR="", COLORTERM="truecolor"),
            stdin=self.slave, stdout=self.slave, stderr=self.slave)
        self.addCleanup(self.reap)
        self.expect("\x1b[?1003h")
        self.expect("\x1b_G")
        # Stop reading halfway through the image. The batch spans more
        # events than the entire read-ahead buffer and includes a drag.
        motion = b"".join(f"\x1b[<35;{i % 90 + 1};12M".encode() for i in range(144))
        drag = b"".join(f"\x1b[<32;{i % 90 + 1};12M".encode() for i in range(144))
        packet = motion + b"\x1b[<0;1;12M" + drag + b"\x1b[<0;54;12mq"
        self.assertEqual(os.write(self.master, packet), len(packet))
        self.assertEqual(self.proc.wait(timeout=TIMEOUT), 0)
        self.assertEqual(termios.tcgetattr(self.slave), self.before)

    def test_reject_binary_terminal(self):
        import termios
        result = subprocess.run([binary, "--diff-png"], stdin=self.slave, stdout=self.slave,
                                stderr=subprocess.PIPE, timeout=TIMEOUT)
        self.assertEqual(result.returncode, 2)
        self.assertIn(b"redirect", result.stderr)
        self.assertFalse(select.select([self.master], [], [], 0)[0])
        self.assertEqual(termios.tcgetattr(self.slave), self.before)

    def test_navigation(self):
        self.color = True
        self.resize(100, 20)
        rgb = bytearray(80 * 20 * 3)
        (self.cwd / "a.png").write_bytes(png(80, 20, rgb))
        rgb[(3 * 80 + 7) * 3] = 255
        rgb[(18 * 80 + 76) * 3 + 2] = 255
        (self.cwd / "b.png").write_bytes(png(80, 20, rgb))
        # A local Kitty hint behind a multiplexer must fall back to cells.
        env = dict(os.environ, TERM="xterm-kitty", TMUX="1", NO_COLOR="", COLORTERM="truecolor")
        self.proc = subprocess.Popen([binary, "a.png", "b.png"], cwd=self.cwd, env=env,
                                     stdin=self.slave, stdout=self.slave, stderr=self.slave)
        self.addCleanup(self.reap)
        self.expect("2 px changed")
        self.expect("Threshold 0")
        self.expect("Wipe 50%")
        self.command(b"\x1b[C", "Wipe 51%")
        self.command(b"\x1b[<0;20;8M\x1b[<32;70;8M\x1b[<0;70;8m", "Wipe 70%")
        click = b"\x1b[<0;50;8M\x1b[<0;50;8m"
        self.command(click * 2, "80x20   2x")
        self.command(click * 2, "80x20   1x")
        self.command(b"\x1b[<64;50;8M", "80x20   2x")
        self.command(b"0]", "80x20   4x")
        self.expect("7, 3")
        self.expect("#FF0000")
        self.command(b"]", "76, 18")
        self.expect("#0000FF")
        self.command(b"[", "7, 3")
        self.command(b"?", "Compare images")
        self.command(b"\x1b[<0;15;5M", "80x20   4x")
        self.command(b"+", "80x20   8x")
        self.expect("\x1b[0m")  # Drain the old footer before waiting for the compact one.
        start = self.cursor
        self.resize(12, 3)
        self.expect("Quit")
        # The key is now bold. Verify the same visible phrase with SGR removed.
        self.assertIn(b"q Quit", re.sub(rb"\x1b\[[0-9;]*m", b"", self.output[start:self.cursor]))
        self.resize(100, 20)
        self.expect("2 px changed")
        self.expect("Threshold 0")
        self.expect("80x20   8x")
        self.finish()
        self.assertNotIn(b"\x1b_G", self.output)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--prefix", type=Path, default=ROOT / "zig-out")
    options, rest = parser.parse_known_args()
    binary = options.prefix.resolve() / "bin" / NAME
    unittest.main(argv=[sys.argv[0], *rest])
