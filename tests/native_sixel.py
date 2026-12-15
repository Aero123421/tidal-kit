"""Check native SIXEL bytes on private PTYs. Run after zig build apps."""
import argparse
import os
from pathlib import Path
import re
import struct
import subprocess
import sys
import unittest

if sys.platform in ("linux", "darwin"):
    import fcntl
    import termios

sys.path.insert(0, str(Path(__file__).resolve().parent))
from inspect_cli import png
from integration import ROOT, TerminalTest

prefix = ROOT / "zig-out"

# Each pane is 30 × 10 cells at 4 × 7 pixels. Match the PNGs exactly so
# there is no scaling oracle. Edges cross six-row bands and the last is partial.
W, H = 120, 70
COLORS = list(map(bytes.fromhex, ("122a56", "e7b72f", "22a494", "f35c61", "000000", "ffffff")))
FIRST = b"".join(COLORS[(x // 23 + y // 11) % len(COLORS)] for y in range(H) for x in range(W))
SECOND = bytes(255 - c for c in FIRST)

# CUP followed by transparent SIXEL with square pixels and explicit dimensions.
IMAGE = re.compile(rb'\x1b\[(\d+);(\d+)H\x1bP[07];1;0q"1;1;(\d+);(\d+)([^\x1b]*)\x1b\\')
TOKEN = re.compile(rb'#(\d{1,3})(?:;2;(\d{1,3});(\d{1,3});(\d{1,3}))?|(?:!(\d{1,5}))?([?-~])|([$-])')


def decode(data, width=W, height=H):
    """Decode the emitted subset into RGB percentages. Leave holes as 255."""
    pixels = bytearray([255]) * (width * height * 3)
    palette = {}
    x = y = pos = 0
    index = None
    while pos < len(data):
        token = TOKEN.match(data, pos)
        if not token:
            raise ValueError(f"unexpected SIXEL data at {pos}: {data[pos:pos+20]!r}")
        pos = token.end()
        number, r, g, b, repeat, glyph, move = token.groups()
        if number:
            index = int(number)
            if index > 255:
                raise ValueError(f"invalid register {index}")
            if r:
                rgb = bytes(map(int, (r, g, b)))
                if max(rgb) > 100:
                    raise ValueError(f"invalid RGB percentage {rgb}")
                palette[index] = rgb
        elif move:
            x = 0
            if move == b"-":
                y += 6
        else:
            count = int(repeat or 1)
            bits = glyph[0] - ord("?")
            if count == 0 or x + count > width or y + bits.bit_length() > height:
                raise ValueError(f"out-of-bounds run at ({x}, {y})")
            for bit in range(6):
                if bits & (1 << bit):
                    start = ((y + bit) * width + x) * 3
                    pixels[start:start + count * 3] = palette[index] * count
            x += count
    return pixels


@unittest.skipUnless(sys.platform in ("linux", "darwin"), "requires POSIX PTYs")
class Sixel(TerminalTest):
    def geometry(self, cols, rows, pixels):
        size = struct.pack("HHHH", rows, cols, *pixels)
        fcntl.ioctl(self.slave, termios.TIOCSWINSZ, size)

    def launch(self, app, *args, cols=63, rows=14, pixels=(252, 98), protocol="sixel", mono=False):
        self.geometry(cols, rows, pixels)
        for name, rgb in (("first.png", FIRST), ("second.png", SECOND)):
            (self.cwd / name).write_bytes(png(W, H, rgb))
        self.color = not mono
        env = dict(os.environ, TERM="xterm-sixel", COLORTERM="truecolor", NO_COLOR="1" if mono else "")
        for key in ("TERM_PROGRAM", "KITTY_WINDOW_ID", "TMUX", "STY", "ZELLIJ"):
            env.pop(key, None)
        self.proc = subprocess.Popen(
            [prefix / "bin" / app, "--images=" + protocol, *args], cwd=self.cwd, env=env,
            stdin=self.slave, stdout=self.slave, stderr=self.slave,
        )
        self.addCleanup(self.reap)
        self.expect("\033[?1049h")

    def send(self, keys):
        # TerminalTest.command would force a full repaint via a focus report.
        self.assertEqual(os.write(self.master, keys), len(keys))

    def image(self):
        self.expect("\033P")
        self.expect("\033\\")

    def check_images(self, *expected):
        self.finish()  # includes termios and paired terminal mode assertions
        self.assertEqual(self.output.count(b"\033_G"), 0)
        self.assertEqual(self.output.count(b"\033P"), len(expected))
        packets = IMAGE.findall(self.output)
        self.assertEqual(len(packets), len(expected))
        for (row, col, width, height, data), (r, c, original) in zip(packets, expected):
            self.assertEqual(tuple(map(int, (row, col, width, height))), (r, c, W, H))
            for i, (actual, source) in enumerate(zip(decode(data), original)):
                # Compare in integer units, allowing half a percentage point.
                if abs(actual * 255 - source * 100) > 127:
                    self.fail(f"pane {r},{c} pixel {i//3%W},{i//3//W} channel {i%3}: "
                              f"expected {source}/255, got {actual}%")

    def test_adjacent_cards_and_selection(self):
        self.launch("contact-sheet", "first.png", "second.png")
        self.image()
        self.image()
        self.send(b"\033[C")
        self.expect("second.png")
        self.send(b" ")
        self.expect("Unmark")
        self.check_images((2, 2, FIRST), (2, 33, SECOND))

    def test_resize_hides_then_restores_cards(self):
        self.launch("contact-sheet", "first.png", "second.png")
        self.image()
        self.image()
        self.geometry(19, 5, (76, 35))
        self.send(b"z")
        self.expect("Resize")
        self.geometry(63, 14, (252, 98))
        self.send(b"z")
        self.expect("Contact sheet")
        self.image()
        self.image()
        self.check_images((2, 2, FIRST), (2, 33, SECOND), (2, 2, FIRST), (2, 33, SECOND))

    def test_inspect_changes_and_help(self):
        self.launch("inspect", "--mode", "before", "first.png", "second.png", cols=30, pixels=(120, 98))
        self.image()
        self.send(b"b")
        self.image()
        self.send(b"?")
        self.expect("Compare images")
        self.send(b"?")
        self.image()
        self.check_images((3, 1, FIRST), (3, 1, SECOND), (3, 1, SECOND))

    def test_lost_measurement(self):
        # The cell grid stays fixed. Returning to the original pixels still
        # requires a new DCS because the interim cell frame erased the image.
        self.launch("inspect", "--mode", "before", "first.png", "second.png", cols=30, pixels=(120, 98))
        self.image()
        self.geometry(30, 14, (0, 0))
        self.send(b"b")
        self.expect("▀")
        self.geometry(30, 14, (120, 98))
        self.send(b"a")
        self.image()
        self.check_images((3, 1, FIRST), (3, 1, FIRST))

    def test_help_preserves_every_uncovered_pixel(self):
        self.check_help_pixels(26, 1, 20, 4)

    def test_help_leaves_only_a_single_bottom_row(self):
        self.check_help_pixels(24, 0, 19, 3)

    def test_help_covers_the_full_image_height(self):
        self.check_help_pixels(17, 0, 13, 2)

    def check_help_pixels(self, rows, top, bottom, strips):
        # The pane starts on terminal row 3. The centered 40-column guide
        # covers x in [12, 52) and can reach one or both vertical edges.
        pane_rows = rows - 4
        self.launch("inspect", cols=64, rows=rows, pixels=(256, 7 * rows))
        self.image()
        self.send(b"?")
        self.expect("Compare images")
        for _ in range(strips):
            self.image()
        self.send(b"?")
        self.image()
        self.finish()
        packets = IMAGE.findall(self.output)
        self.assertEqual(len(packets), strips + 2)
        # The 7-pixel cells ensure the cuts cross SIXEL band boundaries.
        self.assertEqual(packets[0][:4], (b"3", b"1", b"256", str(7 * pane_rows).encode()))
        self.assertTrue(packets[0] == packets[-1])
        full = decode(packets[0][4], 256, 7 * pane_rows)
        self.assertNotIn(255, full)
        cells = set()
        for row, col, width, height, data in packets[1:-1]:
            x, y = int(col) - 1, int(row) - 3
            w, h = int(width), int(height)
            self.assertEqual((w % 4, h % 7), (0, 0))
            piece = decode(data, w, h)
            for dy in range(h):
                start = ((y * 7 + dy) * 256 + x * 4) * 3
                self.assertTrue(full[start:start + 3 * w] == piece[dy * 3 * w:(dy + 1) * 3 * w])
            area = {(x + i, y + j) for i in range(w // 4) for j in range(h // 7)}
            self.assertTrue(area.isdisjoint(cells))
            cells.update(area)
        self.assertEqual(cells, {(x, y) for x in range(64) for y in range(pane_rows)
                                 if not (12 <= x < 52 and top <= y < bottom)})

    def cells(self, **options):
        self.launch("contact-sheet", "first.png", **options)
        self.expect("120×70")
        self.check_images()
        glyphs = "[\u2580-\u259f]" if self.color else "[@#%*=+]{2,}"
        self.assertRegex(self.output.decode(), glyphs)

    def test_no_measurement(self):
        self.cells(pixels=(0, 0))

    def test_fractional_cells(self):
        self.cells(pixels=(253, 98))

    def test_explicit_cell_with_window_border(self):
        self.launch("contact-sheet", "first.png", "second.png",
                    protocol="sixel:4x7", pixels=(256, 102))
        self.image()
        self.image()
        self.send(b"\033[C")
        self.expect("second.png")
        self.check_images((2, 2, FIRST), (2, 33, SECOND))

    def test_explicit_cell_without_measurement(self):
        self.launch("inspect", "--mode", "before", "first.png", "second.png",
                    protocol="sixel:4x7", cols=30, pixels=(0, 0))
        self.image()
        self.check_images((3, 1, FIRST))

    def test_oversized_grid_with_explicit_cell(self):
        self.cells(protocol="sixel:256x7", cols=256)

    def test_invalid_cell_rejected_before_terminal_setup(self):
        for value in ("0x20", "4x257", "4x7x9", "2_0x9", "12", "12x", "x7"):
            with self.subTest(value=value):
                proc = subprocess.run([prefix / "bin" / "inspect", "--images=sixel:" + value],
                                      stdin=self.slave, capture_output=True, timeout=5)
                self.assertNotEqual(proc.returncode, 0)
                self.assertNotIn(b"\033", proc.stderr + proc.stdout)

    def test_cell_height_limit(self):
        self.cells(pixels=(252, 14 * 257))

    def test_pane_width_limit(self):
        self.cells(pixels=(63 * 68, 98))  # 61 * 68 > 4096

    def test_pane_area_limit(self):
        self.cells(pixels=(63 * 64, 14 * 32))  # 3904 × 320

    def test_bottom_clearance(self):
        self.cells(pixels=(252, 14))

    def test_no_color(self):
        self.cells(mono=True)

    def test_auto(self):
        self.cells(protocol="auto")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument("--prefix", type=Path, default=prefix)
    args, rest = parser.parse_known_args()
    prefix = args.prefix.resolve()
    unittest.main(argv=[sys.argv[0], *rest])
