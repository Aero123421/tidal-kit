"""Portable frame timing exports and POSIX terminal interaction."""
import argparse
import json
import math
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import unittest
from xml.etree import ElementTree

sys.path.insert(0, str(Path(__file__).resolve().parent))
from integration import ROOT, TIMEOUT, TerminalTest, paste

NAME = "timings.exe" if os.name == "nt" else "timings"
binary = ROOT / "zig-out" / "bin" / NAME


def f32(value):
    return struct.unpack("f", struct.pack("f", value))[0]


def check_summary(test, output, frames, first=1, budget=1000 / 30):
    """Compare against a sorted copy of the selected source frames."""
    test.assertEqual(len(output.splitlines()), 1)
    actual = json.loads(output)
    values = [None if v is None else f32(v) for v in frames]
    ordered = sorted(v for v in values if v is not None)
    n = len(ordered)
    expected = dict(first=first, last=first + len(frames) - 1, count=n, missing=len(frames) - n,
                    min_ms=ordered[0] if n else None, max_ms=ordered[-1] if n else None,
                    peak=first + values.index(ordered[-1]) if n else None,
                    p95_ms=ordered[math.ceil(n * .95) - 1] if n else None,
                    over=sum(v > f32(budget) for v in ordered), budget_ms=f32(budget))
    # Shortest decimal JSON must round-trip the original f32. The mean is f64.
    for name in ("min_ms", "max_ms", "p95_ms", "budget_ms"):
        if actual[name] is not None:
            actual[name] = f32(actual[name])
    mean = actual.pop("mean_ms")
    if n:
        test.assertTrue(math.isclose(mean, math.fsum(ordered) / n, rel_tol=1e-12), mean)
    else:
        test.assertIsNone(mean)
    test.assertEqual(actual, expected)


class Exports(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(prefix="frame timings ")
        self.addCleanup(tmp.cleanup)
        self.folder = Path(tmp.name)

    def cli(self, *args, data=b"", error=False):
        p = subprocess.run([binary, *args], cwd=self.folder, input=data, capture_output=True,
                           timeout=TIMEOUT, env=dict(os.environ, NO_COLOR=""),
                           start_new_session=os.name == "posix",
                           creationflags=subprocess.DETACHED_PROCESS if os.name == "nt" else 0)
        self.assertNotIn(b"\x1b", p.stdout + p.stderr)
        if error:
            self.assertEqual((p.returncode, p.stdout), (2, b""), args)
            self.assertTrue(p.stderr.startswith(b"timings: "), p.stderr)
            return p.stderr
        self.assertEqual((p.returncode, p.stderr), (0, b""), args)
        return p.stdout

    def test_embedded_capture_and_pipeline(self):
        data = (ROOT / "examples/session.ms").read_bytes()
        frames = [float(s) for s in data.splitlines() if s.strip() and not s.startswith(b"#")]
        self.assertEqual(len(frames), 434)
        default = self.cli(data=b"ignored without a dash")
        check_summary(self, default, frames)
        self.assertEqual(default, self.cli("--summary", "-", data=data))
        check_summary(self, self.cli("--range", "2:33", "--budget", "1"), frames[1:33], 2, 1)
        self.assertIn(b"--range", self.cli("--help"))

    def test_gaps_ties_threshold_and_literal_filename(self):
        data = b"# header\r\n 9e1 \r\n\r\n-\r\n2.5\r\n\t# note\r\n+5\r\n-\r\n5\r\n0"
        path = self.folder / "-frames & delays.ms"
        path.write_bytes(data)
        args = ["--budget", "2.5", "--range", "2:7"]
        result = self.cli(*args, "--", path.name)
        check_summary(self, result, [None, 2.5, 5, None, 5, 0], 2, 2.5)
        self.assertEqual(result, self.cli(*args, "-", data=data))
        svg = ElementTree.fromstring(self.cli("--svg", "--", path.name))
        self.assertIn(path.name, "".join(svg.itertext()))
        check_summary(self, self.cli("--range", "5:5", "-", data=data), [None], 5)
        check_summary(self, self.cli("-", data=b"-\n-\n"), [None, None])
        check_summary(self, self.cli("-", data=b"86400000"), [86400000])
        check_summary(self, self.cli("-", data=b"0e-999"), [0])
        self.assertEqual(path.read_bytes(), data)

    def test_nearest_rank_ignores_gaps(self):
        # 20 finite samples put p95 exactly one place below the maximum.
        frames = list(range(20, 0, -1)) + [None] * 4
        data = b"".join(f"{i}\n".encode() for i in range(20, 0, -1)) + b"-\n" * 4
        check_summary(self, self.cli("--budget", "19", "-", data=data), frames, budget=19)

    def test_invalid_data_and_options_produce_no_partial_report(self):
        for value in (b"-1", b"NaN", b"inf", b"0x20", b"1_0", b"2ms", b"1 2",
                      b"86400001", b"1e90", b"1e-80", b"1e-999", b"-1e-999",
                      b"\xff", b"\x1b[31m"):
            with self.subTest(value=value):
                error = self.cli("-", data=b"1\n# comment\n\n" + value, error=True)
                self.assertIn(b"line 4:", error)
        self.cli("-", data=b"# no frames\n \t\n", error=True)
        self.cli("missing.ms", error=True)
        for value in ("0:1", "2:1", "1:4", "1:", "1", "2:2:2", "0_1:0_3"):
            self.cli("--range", value, "-", data=b"1\n2\n3\n", error=True)
        for args in (("--summary", "--tty"), ("--snapshot", "--svg"), ("--images=png",),
                     ("--budget", "0"), ("--budget", "-1"), ("--budget", "NaN"),
                     ("--snapshot", "--width", "0"), ("--svg", "--height", "no"),
                     ("--width", "42"), ("--svg", "--width", "2048", "--height", "2048"),
                     ("--unknown",), ("--budget",), ("-", "-")):
            self.cli(*args, error=True)

    def test_source_limits(self):
        path = self.folder / "large.ms"
        n = 1 << 20
        path.write_bytes(b"-\n" * (n - 1) + b"17\n")
        check_summary(self, self.cli("--range", f"{n-1}:{n}", path), [None, 17], n - 1)
        with path.open("ab") as f:
            f.write(b"-")
        self.cli(path, error=True)
        path.write_bytes(b"1\n#" + b"x" * ((16 << 20) - 3))
        check_summary(self, self.cli(path), [1])
        with path.open("ab") as f:
            f.write(b"\n")
        self.cli(path, error=True)

    def test_clipped_plain_text_and_svg(self):
        for w, h in ((1, 1), (27, 4), (100, 24)):
            opts = ["--width", str(w), "--height", str(h), "--mono", "--range", "2:42"]
            rows = self.cli("--snapshot", *opts).decode().splitlines()
            self.assertEqual([len(row) for row in rows], [w] * h)
            svg = ElementTree.fromstring(self.cli("--svg", *opts))
            self.assertEqual(svg.get("viewBox"), f"0 0 {10*w} {20*h}")
            if w == 100:
                self.assertIn("Timings", rows[0])
                self.assertIn("Selected #2–42", "\n".join(rows))
                text = "".join(svg.itertext())
                self.assertIn("Timings", text)
                self.assertFalse(any("\u2800" <= ch <= "\u28ff" for ch in text))
        self.assertNotEqual(self.cli("--snapshot"), self.cli("--snapshot", "--linear"))
        self.assertIn(b"No data", self.cli("--snapshot", "-", data=b"-\n-\n"))


HOME, END, LEFT, RIGHT = b"\x1b[H", b"\x1b[F", b"\x1b[D", b"\x1b[C"
EXTEND_LEFT, EXTEND_RIGHT = b"\x1b[1;2D", b"\x1b[1;2C"


@unittest.skipUnless(sys.platform in ("linux", "darwin"), "requires POSIX PTY")
class Browse(TerminalTest):
    def launch(self, *options, frames=(2, 7, None, 0, 5, 7, 9, 8)):
        from tty_session import attached
        self.frames = frames
        command = [binary, "--tty", "--images=cells", "--budget", "5", *options, "-"]
        self.proc = subprocess.Popen(
            attached(command, self.slave), cwd=self.cwd, pass_fds=(self.slave,),
            start_new_session=True, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            stderr=subprocess.PIPE, env=dict(os.environ, TERM="xterm-256color", NO_COLOR="1"))
        self.addCleanup(self.reap)
        self.proc.stdin.write("".join("-\n" if v is None else f"{v}\n" for v in frames).encode())
        self.proc.stdin.close()
        self.proc.stdin = None
        self.expect("Timings")

    def result(self, keys, first=None, last=None):
        # The tty_session parent checks termios before macOS revokes the slave.
        self.assertEqual(os.write(self.master, keys), len(keys))
        self.expect("\x1b[?1049l")
        stdout, stderr = self.proc.communicate(timeout=TIMEOUT)
        self.assertEqual((self.proc.returncode, stderr), (0, b""))
        self.assertNotIn(b"\x1b_G", self.output)
        self.assertNotIn(b'"mean_ms"', self.output)
        if first is None:
            self.assertEqual(stdout, b"")
        else:
            check_summary(self, stdout, self.frames[first-1:last], first, 5)

    def test_keyboard_bounds_and_reverse_extension(self):
        self.launch()
        self.result(END + EXTEND_LEFT * 2 + b"\r", 6, 8)

    def test_collapse_then_step_to_missing(self):
        self.launch("--range", "2:6")
        self.result(LEFT + RIGHT + b"\r", 3, 3)

    def test_zoom_and_fit_preserve_source_indices(self):
        self.launch("--range", "3:7")
        self.command(b"z", "5 frames")
        self.result(HOME + EXTEND_RIGHT + b"0\r", 3, 4)

    def test_clear_selection_exports_window(self):
        self.launch("--range", "2:5")
        self.result(b"za\r", 2, 5)

    def test_slowest_tie_and_next_budget_breach(self):
        self.launch()
        # Third slowest is frame 2, ahead of the equal value at 6. The gap
        # and the exact budget at 5 must be skipped on the way to frame 6.
        self.result(b"3]\r", 6, 6)

    def test_escape_clears_then_fits_then_quits(self):
        self.launch("--range", "2:6")
        for key in (b"z", b"\x1b", b"\x1b"):
            self.command(key, "Timings")
        self.result(b"\x1b")

    def test_drag_includes_release_beyond_plot(self):
        self.launch("--range", "1:1", frames=(3, 6, 9))
        # Start on the middle sample and release above the right edge.
        self.result(b"\x1b[<0;45;12M\x1b[<32;49;12M\x1b[<0;120;1m\r", 2, 3)

    def test_dense_drag_selects_both_endpoint_buckets(self):
        # At 95 columns the plot occupies columns 8 through 71 inclusive.
        # Each cell owns two source frames, including the endpoints.
        self.resize(95, 24)
        self.launch(frames=range(128))
        self.result(b"\x1b[<0;15;9M\x1b[<32;14;9M\x1b[<0;12;9m\r", 9, 16)

    def test_cancel_drag_keeps_previous_range(self):
        self.launch("--range", "2:4")
        self.command(b"\x1b[<0;45;12M\x1b[<32;80;12M", "Drag #")
        self.command(b"\x1b", "Selected #2–4")
        self.result(b"\r", 2, 4)

    def test_help_and_tiny_layout_do_not_submit(self):
        self.launch("--range", "2:4")
        self.command(b"?", "Shortcuts")
        self.command(b"\r", "Selected #2–4")
        self.resize(22, 5)
        self.expect("24 × 6 minimum")
        self.command(b"\r", "24 × 6 minimum")
        self.resize(100, 24)
        self.expect("Selected #2–4")
        self.result(b"\r", 2, 4)

    def test_cancel_never_exports(self):
        self.launch("--range", "2:4")
        self.result(b"q")

    def direct(self, *args):
        self.color = True
        self.proc = subprocess.Popen(
            [binary, *args], cwd=self.cwd, stdin=self.slave, stdout=self.slave, stderr=subprocess.PIPE,
            env=dict(os.environ, TERM="xterm-kitty", COLORTERM="truecolor", NO_COLOR="",
                     KITTY_WINDOW_ID="1", TMUX="1"))
        self.addCleanup(self.reap)
        self.addCleanup(self.proc.stderr.close)
        self.expect("Timings")

    def test_auto_mode_and_multiplexer(self):
        self.direct()
        self.command(paste("q\r"), "Timings")
        self.finish()
        self.assertEqual(self.proc.stderr.read(), b"")
        self.assertNotIn(b"\x1b_G", self.output)

    def test_explicit_kitty_frame_and_cleanup(self):
        self.direct("--images=kitty")
        self.expect("\x1b_Ga=T")
        self.expect("\x1b[?2026l")
        self.finish()
        self.assertEqual(self.proc.stderr.read(), b"")
        self.assertIn(b"\x1b_Ga=d", self.output)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--prefix", type=Path, default=ROOT / "zig-out")
    options, rest = parser.parse_known_args()
    binary = options.prefix.resolve() / "bin" / NAME
    unittest.main(argv=[sys.argv[0], *rest])
