"""Portable CSS, CSV and snapshot exports plus POSIX easing editor sessions."""
import argparse
import os
from pathlib import Path
import subprocess
import sys
import unittest
from xml.etree import ElementTree

sys.path.insert(0, str(Path(__file__).resolve().parent))
from integration import ROOT, TIMEOUT, TerminalTest, paste

NAME = "easing.exe" if os.name == "nt" else "easing"
binary = ROOT / "zig-out" / "bin" / NAME
EASE = "480ms cubic-bezier(0.25, 0.1, 0.25, 1)"
BACK = "480ms cubic-bezier(0.33, -0.37, 0.67, 1.37)"


class Exports(unittest.TestCase):
    def cli(self, *args, status=0):
        p = subprocess.run([binary, *args], input=b"", capture_output=True, timeout=TIMEOUT,
                           env=dict(os.environ, NO_COLOR=""), start_new_session=os.name == "posix",
                           creationflags=subprocess.DETACHED_PROCESS if os.name == "nt" else 0)
        self.assertNotIn(b"\x1b", p.stdout + p.stderr)
        self.assertEqual(p.returncode, status, (args, p.stderr))
        if status:
            self.assertFalse(p.stdout)
            self.assertTrue(p.stderr.startswith(b"easing: "), p.stderr)
        else:
            self.assertFalse(p.stderr)
        return p.stdout.decode()

    def test_pipe_css_round_trip(self):
        self.assertIn("--curve", self.cli("-h"))
        self.assertEqual(self.cli(), BACK + "\n")
        for curve, duration, expected in (
            ("ease", 480, EASE),
            ("linear", 50, "50ms cubic-bezier(0, 0, 1, 1)"),
            ("ease-in-out", 2500, "2500ms cubic-bezier(0.42, 0, 0.58, 1)"),
            ("1, -.500, .001, 1.500", 501, "501ms cubic-bezier(1, -0.5, 0.001, 1.5)"),
        ):
            with self.subTest(curve=curve):
                css = self.cli("--curve", curve, "--duration", str(duration))
                self.assertEqual(css, expected + "\n")
                ms, function = css.rstrip().split("ms ", 1)
                self.assertEqual(self.cli("--css", "--duration", ms, "--curve", function), css)

    def test_samples_invert_time_and_preserve_overshoot(self):
        # For x(t)=t^3, the y coordinate at elapsed fraction p is
        # 3t^2 - 2t^3 with t = cube_root(p). Equal parameter steps differ.
        csv = self.cli("--curve", "0,0,0,1", "--samples", "17", "--duration", "501")
        header, *rows = csv.splitlines()
        self.assertEqual((header, len(rows)), ("time_ms,progress,value", 17))
        for i, row in enumerate(rows):
            ms, progress, value = map(float, row.split(","))
            t = (i / 16) ** (1 / 3)
            self.assertAlmostEqual(ms, 501 * i / 16, delta=.00051)
            self.assertEqual(progress, i / 16)
            self.assertAlmostEqual(value, 3 * t**2 - 2 * t**3, delta=.00000051)
        values = [float(row.split(",")[2]) for row in self.cli("--samples", "9").splitlines()[1:]]
        self.assertLess(min(values), 0)
        self.assertGreater(max(values), 1)
        self.assertEqual(len(self.cli("--samples", "10001").splitlines()), 10002)

    def test_bad_input_never_emits_a_partial_result(self):
        for curve in ("other", "1,1,0", "0,0,1,1,2", "0,,0,1", ".0001,0,1,1", "0,NaN,1,1",
                      "0,-.501,1,1", "0,0,1,1.501", "-.001,0,1,1", "0,0,1.001,1",
                      "cubic-bezier(0.,0,0,1)", "cubic-bezier(0,0,1,1", "0,\x1b[31m,1,1"):
            with self.subTest(curve=curve):
                self.cli("--curve", curve, status=2)
        for args in (("--duration", "49"), ("--duration", "2501"), ("--duration", "5_0"),
                     ("--samples", "1"), ("--samples", "10002"), ("--samples", "2", "--css"),
                     ("--tty", "--svg"), ("--width", "72"), ("--snapshot", "--height", "0"),
                     ("--svg", "--width", "2048", "--height", "2048"),
                     ("--images=bad",), ("--curve",), ("--unknown", "1")):
            with self.subTest(args=args):
                self.cli(*args, status=2)
        self.cli("--tty", status=1)  # Child has no controlling terminal.

    def test_clipped_text_and_vector_graph(self):
        for w, h in [(1, 1), (33, 9), (34, 10), (96, 24)]:
            args = ("--curve", "ease", "--mono", "--width", str(w), "--height", str(h))
            rows = self.cli("--snapshot", *args).splitlines()
            self.assertEqual([len(row) for row in rows], [w] * h)
            svg = ElementTree.fromstring(self.cli("--svg", *args))
            self.assertEqual(svg.get("viewBox"), f"0 0 {10*w} {20*h}")
            if w == 33:
                self.assertIn("Grow", rows[1])
            if w >= 34:
                self.assertIn("Play", "".join(rows))
                self.assertTrue(any("\u2800" <= c <= "\u28ff" for c in "".join(rows)))
                self.assertFalse(any("\u2800" <= c <= "\u28ff" for c in "".join(svg.itertext())))
            if w == 96:
                self.assertIn(EASE, rows[0])
                self.assertIn(EASE, "".join(svg.itertext()))
                self.assertIn("Position  68.3%", "".join(rows))


# At 96×24 the cell graph shows the ease preset's A at column 20, row 14.
DRAG = b"\x1b[<0;20;14M\x1b[<32;28;14M\x1b[<32;77;14M"
RELEASE = b"\x1b[<0;96;1m"
PREVIEW = "480ms cubic-bezier(1, 0.1, 0.25, 1)"


@unittest.skipUnless(sys.platform in ("linux", "darwin"), "requires POSIX PTY")
class Edit(TerminalTest):
    def launch(self, *, reduced=False):
        from tty_session import attached
        self.resize(96, 24)
        self.proc = subprocess.Popen(
            attached([binary, "--tty", "--curve", "ease"], self.slave), cwd=self.cwd,
            pass_fds=(self.slave,), start_new_session=True, stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            env=dict(os.environ, TERM="xterm-256color", NO_COLOR="1",
                     TIDAL_REDUCED_MOTION="1" if reduced else "0", REDUCE_MOTION="0"))
        self.addCleanup(self.proc.stdout.close)
        self.addCleanup(self.proc.stderr.close)
        self.addCleanup(self.reap)
        self.expect(EASE)

    def result(self, keys, expected=EASE):
        # tty_session checks termios before the macOS session leader exits.
        self.assertEqual(os.write(self.master, keys), len(keys))
        self.expect("\x1b[?1049l")
        out, err = self.proc.communicate(timeout=TIMEOUT)
        self.assertEqual((self.proc.returncode, err), (0, b""))
        self.assertEqual(out, (expected + "\n").encode() if expected else b"")
        self.assertNotIn(b"\x1b_G", self.output)

    def test_click_export_in_header_or_compact_footer(self):
        self.launch()
        self.expect("Enter  export CSS")
        # Leaving the heading cancels even if released over the original key.
        self.command(b"\x1b[<0;78;1M\x1b[<32;72;1M\x1b[<0;78;1m", EASE)
        self.resize(34, 10)
        # "Enter" also occurs in the previous header. Wait for the key on
        # the compact footer, where the key and its label have separate styles.
        self.expect("\x1b[10;1H")
        self.expect("Enter")
        self.expect(" CSS")
        self.result(b"\x1b[<0;13;10M\x1b[<0;21;10m")

    def test_click_header_export(self):
        self.launch()
        self.result(b"\x1b[<0;78;1M\x1b[<0;94;1m")

    def test_keyboard_precision_history_and_duration(self):
        self.launch()
        # Shift+Right, Alt+Down, Tab to B, Left, duration PageUp, undo.
        edited = "cubic-bezier(0.35, 0.099, 0.24, 1)"
        self.command(b"\x1b[1;2C\x1b[1;3B\t\x1b[Dd\x1b[5~u", "480ms " + edited)
        self.result(b"U\r", "580ms " + edited)

    def test_preset_reset_and_undo(self):
        self.launch()
        self.command(b"6", BACK)
        self.command(b"r", EASE)
        self.result(b"u\r", BACK)

    def test_release_outside_and_undo_whole_drag(self):
        self.launch()
        self.command(DRAG + RELEASE, "480ms cubic-bezier(1, 1.5, 0.25, 1)")
        self.result(b"u\r")

    def test_escape_cancels_drag_and_late_release(self):
        self.launch()
        self.command(DRAG, PREVIEW)
        self.command(b"\x1b", EASE)
        self.result(RELEASE + b"\r")

    def test_blur_cancels_drag_without_adding_undo_history(self):
        self.launch()
        self.command(b"d\x1b[C", "481ms cubic-bezier")
        self.command(DRAG, "481ms cubic-bezier(1, 0.1, 0.25, 1)")
        self.command(b"\x1b[O", "481ms cubic-bezier(0.25, 0.1, 0.25, 1)")
        self.result(RELEASE + b"u\r")

    def test_resize_rolls_back_heading_and_panel(self):
        self.launch()
        self.command(DRAG, PREVIEW)
        self.resize(100, 24)
        self.expect(EASE)
        start = self.cursor
        self.expect("undo/redo")
        self.assertEqual(self.output[start:self.cursor].count(b"0.250"), 2)
        self.result(RELEASE + b"\r")

    def test_duration_rail_release_and_undo(self):
        self.launch()
        self.command(b"\x1b[<0;67;8M\x1b[<32;80;8M" + RELEASE, "2500ms cubic-bezier")
        self.result(b"u\r")

    def test_help_and_tiny_layout_block_submission(self):
        self.launch()
        self.command(b"?", "Edit a CSS timing curve")
        self.command(b"\r", EASE)
        self.resize(25, 6)
        self.expect("Grow")
        self.command(b"6\r", "Grow")
        self.resize(96, 24)
        self.expect(EASE)
        self.result(b"\r")

    def test_reduced_motion_finishes_preview_without_editing(self):
        self.launch(reduced=True)
        self.command(b" ", "100.0%")
        self.result(b"\r")

    def test_quit_discards_edits(self):
        self.launch()
        self.result(b"1q", None)

    def direct(self, *args):
        self.color = True
        self.resize(96, 24)
        self.proc = subprocess.Popen(
            [binary, *args], cwd=self.cwd, stdin=self.slave, stdout=self.slave, stderr=subprocess.PIPE,
            env=dict(os.environ, TERM="xterm-kitty", KITTY_WINDOW_ID="1", TMUX="1",
                     COLORTERM="truecolor", NO_COLOR=""))
        self.addCleanup(self.proc.stderr.close)
        self.addCleanup(self.reap)
        self.expect(BACK)

    def test_auto_tty_multiplexer_uses_cells(self):
        self.direct()
        self.command(paste("1q\r"), BACK)
        self.finish()
        self.assertNotIn(b"\x1b_G", self.output)
        self.assertEqual(self.proc.stderr.read(), b"")

    def test_forced_graphics_retire_on_exit(self):
        self.direct("--images=kitty")
        self.expect("\x1b_Ga=T")
        self.expect("\x1b[?2026l")
        self.finish()
        self.assertIn(b"\x1b_Ga=d", self.output)
        self.assertEqual(self.proc.stderr.read(), b"")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--prefix", type=Path, default=ROOT / "zig-out")
    options, rest = parser.parse_known_args()
    binary = options.prefix.resolve() / "bin" / NAME
    unittest.main(argv=[sys.argv[0], *rest])
