"""Plot data streams, exports and interaction through a separate controlling PTY."""
import argparse
import math
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from xml.etree import ElementTree

sys.path.insert(0, str(Path(__file__).resolve().parent))
from integration import ROOT, TIMEOUT, TerminalTest, paste

NAME = "plot.exe" if os.name == "nt" else "plot"
binary = ROOT / "zig-out" / "bin" / NAME
HEADER = b'"DayID","Signal ""V""\r\nunit"'
ROWS = (b'1,101', b'"2",', b'3," 303.25 "', b'4,+4.04e2', b'5,505')
CSV = b'\xef\xbb\xbf' + b'\r\n'.join((HEADER, *ROWS))


def selected(*rows):
    """Only record separators are normalized and the leading BOM omitted."""
    return b'\n'.join((HEADER, *rows)) + b'\n'


class Exports(unittest.TestCase):
    def cli(self, *args, data=CSV, status=0):
        p = subprocess.run([binary, *args], input=data, capture_output=True, timeout=TIMEOUT,
                           start_new_session=os.name == "posix",
                           creationflags=subprocess.DETACHED_PROCESS if os.name == "nt" else 0)
        self.assertEqual(p.returncode, status, (args, p.stderr))
        self.assertNotIn(b"\x1b", p.stderr)
        if status:
            self.assertTrue(p.stderr.startswith(b"plot: "), p.stderr)
            self.assertEqual(p.stdout, b"")
        else:
            self.assertEqual(p.stderr, b"")
        return p.stdout

    def test_summary_and_lossless_rows(self):
        self.assertIn(b"--tty", self.cli("--help"))
        self.assertEqual(self.cli("-"), self.cli("--summary", "-"))
        summary = dict(item.split("=") for item in self.cli("-").decode().split())
        self.assertEqual({k: float(v) for k, v in summary.items()},
                         dict(rows=5, series=1, first=1, last=5, x_min=1, x_max=5))
        self.assertEqual(self.cli("--print", "-"), selected(*ROWS))
        data = b'"0"\t-1\t\r\n0\t\t5e-324\r\n1.e3'
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "mixed data.TSV"
            path.write_bytes(data)
            expected = data.replace(b"\r\n", b"\n") + b"\n"
            self.assertEqual(self.cli("--no-header", "--print", "--", path), expected)
            self.assertEqual(self.cli("--tsv", "--no-header", "--print", "-", data=data), expected)
            self.assertEqual(path.read_bytes(), data)

    def test_embedded_data_round_trip(self):
        values = self.cli("--print", "--tsv")
        self.assertEqual(self.cli(), self.cli("--tsv", "-", data=values))

    def test_neighboring_millivolts_and_unix_milliseconds_remain_distinct(self):
        stamps = [1700000000000 + i * 1000 for i in range(5)]
        raw = "ms,V\n" + "".join(f"{x},3.30{i}\n" for i, x in enumerate(stamps))
        for width in (57, 96):
            lines = self.cli("--snapshot", "--width", str(width), "--height", "16", "-",
                             data=raw.encode()).decode().splitlines()
            self.assertEqual(lines[0].split()[-1], "1700000002000")
            self.assertEqual(lines[1].split()[-1], "3.302")
            labels = [s.split()[0] for s in lines[2:-2] if s.lstrip().startswith("3.")]
            self.assertEqual(labels, ["3.304", "3.303", "3.302", "3.301", "3.3"])
            ticks = [int(s) for s in lines[-2].split()]
            self.assertGreaterEqual(len(ticks), 2)
            self.assertEqual(ticks, sorted(set(ticks)))
            self.assertTrue(all(stamps[0] <= x <= stamps[-1] for x in ticks))

    def test_small_views_extreme_values_and_safe_labels(self):
        raw = b'"X","<A> & B\x1b]9;raw\x07",b,c,d\n1,-1.7976931348623157e308,,4,\n1,0,,,5e-324'
        self.assertEqual(self.cli("--print", "-", data=raw), raw + b"\n")
        for width, height in ((1, 1), (27, 8), (28, 9), (96, 24)):
            view = self.cli("--snapshot", "--mono", "--log-x", "--width", str(width),
                            "--height", str(height), "-", data=raw)
            self.assertEqual(len(view.decode().splitlines()), height)
            self.assertNotIn(b"\x1b", view)
        svg = self.cli("--svg", "-", data=raw)
        self.assertNotIn(b"\x1b", svg)
        self.assertIn("<A> & B", "".join(ElementTree.fromstring(svg).itertext()))
        gaps = self.cli("--log-y", "--snapshot", "-", data=b"x,y\n0,-1\n1,0")
        self.assertIn(b"No positive", gaps)

    def test_growing_a_pane_does_not_replace_distinct_names_with_identical_prefixes(self):
        names = ["latency_p95_ms", "latency_p99_ms", "timeouts", "requests"]
        data = ("s," + ",".join(names) + "\n1,3,8,0,1000\n").encode()
        for width in (28, 48, 56, 96, 100, 104, 120, 124, 160, 192, 196):
            lines = self.cli("--snapshot", "--width", str(width), "--height", "12",
                             "-", data=data).decode().splitlines()
            positions = [next(i for i, line in enumerate(lines) if name in line) for name in names]
            self.assertIn(positions, [[1, 2, 3, 4], [1, 1, 2, 2], [1, 1, 1, 1]])
            if "─●─" in lines[1]:
                self.assertGreaterEqual(width // positions.count(1), len(names[0]) + 24 + 11)

    def test_data_identity_survives_widths_where_the_x_value_rounds_up_to_infinity(self):
        for value in ("1.7976931348623157e308", "-1.7976931348623157e308"):
            raw = f"x,y\n{value},1\n".encode()
            for width in range(28, 34):
                lines = self.cli("--snapshot", "--width", str(width), "--height", "9",
                                 "-", data=raw).decode().splitlines()
                self.assertIn("Row 1", lines[0])
                sample = lines[0].split()[-1]
                parsed = float(sample.lstrip("≈"))
                self.assertTrue(math.isfinite(parsed))
                self.assertEqual(sample.startswith("≈"), parsed != float(value))
                self.assertIn("e Row", lines[-1])
                self.assertIn("Enter Range", lines[-1])
            self.assertEqual(parsed, float(value))

    def test_invalid_data_and_arguments_fail_before_output(self):
        for data in (b"", b"x,y", b"x\n1", b"x,y\n1,", b"x,y\n1,2\n0,1", b"x,y\n1,nan",
                     b"x,y\n1,1e-9999", b"x,y\n1e400,2", b'x,y\n1,"2', b"x,y\n1,2,3,4,5,6",
                     b"x," + b"y" * 65537 + b"\n1,2"):
            with self.subTest(length=len(data)):
                self.cli("--print", "-", data=data, status=1)
        self.cli("--log-x", "-", data=b"x,y\n0,1", status=1)
        for args in (("--width", "4"), ("--snapshot", "--height", "0"), ("--print", "--tty"),
                     ("--tsv", "--csv"), ("--snapshot", "--width", "8192", "--height", "8192")):
            self.cli(*args, status=2)


# SGR mouse reports are one-based. At 100 columns these positions pick the
# middle and last x values. Release beyond the chart checks capture.
DRAG = b"\x1b[<0;55;9M\x1b[<32;98;9M"
RELEASE = b"\x1b[<0;100;1m"
HOVER = b"\x1b[<35;98;9M"
HOME, RIGHT = b"\x1b[H", b"\x1b[C"


@unittest.skipUnless(sys.platform == "linux", "requires a private Linux PTY")
class Browse(TerminalTest):
    def launch(self, data=CSV, width=100, height=24):
        from tty_session import attached
        self.resize(width, height)
        env = dict(os.environ, TERM="xterm-kitty", KITTY_WINDOW_ID="1", TMUX="1", NO_COLOR="1")
        self.proc = subprocess.Popen(
            attached([binary, "--tty", "-"], self.slave), cwd=self.cwd, env=env,
            pass_fds=(self.slave,), start_new_session=True, stdin=subprocess.PIPE,
            stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self.addCleanup(self.reap)
        self.proc.stdin.write(data)
        self.proc.stdin.close()
        self.proc.stdin = None
        self.expect("Quit")

    def result(self, keys, expected):
        self.assertEqual(os.write(self.master, keys), len(keys))
        self.expect("\x1b[?1049l")
        # tty_session also verifies termios restoration.
        out, err = self.proc.communicate(timeout=TIMEOUT)
        self.assertEqual((self.proc.returncode, err), (0, b""))
        self.assertEqual(out, expected)
        self.assertNotIn(HEADER, self.output)
        self.assertNotIn(b"\x1b_G", self.output)
        self.assertNotIn(b"\x1bP", self.output)

    def test_missing_row_is_selectable_after_paste_and_hover(self):
        self.launch()
        self.command(paste("q\re") + HOVER, "Row 5")
        self.result(HOME + RIGHT + b"e", selected(ROWS[1]))

    def test_drag_commits_on_release_and_waits_for_repaint(self):
        self.launch()
        self.command(DRAG, "Release to zoom")
        self.command(RELEASE + b"\re", "Row 5")
        self.command(b"u", "1–5 / 5")
        self.command(b"r", "3–5 / 5")
        self.result(b"\r", selected(*ROWS[2:]))

    def test_enter_cancels_drag_and_blur_ignores_input(self):
        self.launch()
        self.command(DRAG, "Release to zoom")
        self.command(b"\r" + RELEASE, "Row 3")
        self.command(DRAG, "Release to zoom")
        self.command(b"\x1b[O" + RELEASE + HOVER + b"\re", "Row 3")
        self.result(b"e", selected(ROWS[2]))

    def test_first_frame_after_resize_restores_numeric_readout(self):
        self.launch()
        self.command(DRAG, "Release to zoom")
        self.expect("Quit")
        self.resize(90, 24)
        self.expect("303.25")
        self.expect("Quit")
        self.result(RELEASE + b"e", selected(ROWS[2]))

    def test_help_and_too_small_layout_block_both_exports(self):
        self.launch()
        self.command(b"?", "Plot controls")
        self.command(HOVER + b"\re", "Plot controls")
        self.command(b"?\re", "Row 3")
        self.resize(27, 8)
        self.expect("Grow")
        self.command(DRAG + RELEASE + b"\re", "Grow")
        self.resize(28, 9)
        self.expect("303.25")
        self.result(b"\r", selected(*ROWS))

    def test_same_point_different_records_redraw_without_a_focus_event(self):
        data = b"seconds,ms\n1,6\n1,6.0\n2,7\n"
        self.launch(data, 28, 9)
        self.command(HOME, "Row 1")
        self.expect("Quit")
        # No focus-in report here: moving between two overlapping records
        # must generate its own update, even in a 28-column pane.
        os.write(self.master, RIGHT)
        self.expect("2")
        for w, h in [(56, 12), (80, 16), (80, 17), (28, 9)]:
            self.resize(w, h)
            self.expect("Row 2")
            self.expect("Quit")
        self.result(b"e", b"seconds,ms\n1,6.0\n")

    def test_one_row_footer_exports_the_highlight_instead_of_the_range(self):
        data = b"seconds,ms\n1,6\n1,6.0\n2,7\n"
        self.launch(data, 28, 9)
        self.command(HOME, "Row 1")
        self.expect("Quit")
        self.result(b"\x1b[<0;2;9M\x1b[<0;2;9m", b"seconds,ms\n1,6\n")

    def test_range_footer_keeps_duplicate_timestamps(self):
        data = b"seconds,ms\n1,6\n1,6.0\n2,7\n"
        self.launch(data, 28, 9)
        self.command(HOME + RIGHT, "Row 2")
        self.expect("Quit")
        self.result(b"\x1b[<0;8;9M\x1b[<0;8;9m", data)

    def test_footer_press_cannot_survive_resize(self):
        # Derive the active export key's position from the corresponding
        # snapshot. A fresh click there should still work after cancellation.
        frame = subprocess.check_output(
            [binary, "--snapshot", "--mono", "--width", "100", "--height", "24", "-"],
            input=CSV, timeout=TIMEOUT)
        x = frame.decode().splitlines()[-1].index("Enter") + 1
        button = f"\x1b[<0;{x};24".encode()
        self.launch()
        self.command(button + b"M", "Quit")
        self.resize(110, 24)
        self.expect("Quit")
        self.command(button + b"m", "Quit")
        self.resize(100, 24)
        self.expect("Quit")
        self.result(button + b"M" + button + b"m", selected(*ROWS))

    def test_terminal_receives_summary_after_cleanup_and_no_raw_records(self):
        path = self.cwd / "values.csv"
        path.write_bytes(CSV)
        self.proc = subprocess.Popen(
            [binary, "--images=cells", path], cwd=self.cwd, stdin=self.slave,
            stdout=self.slave, stderr=subprocess.PIPE,
            env=dict(os.environ, TERM="xterm-256color", NO_COLOR="1"))
        self.addCleanup(self.reap)
        self.addCleanup(self.proc.stderr.close)
        self.expect("Quit")
        os.write(self.master, HOME + b"e")
        self.expect("\x1b[?1049l")
        self.expect("rows=1 series=1 first=1 last=1")
        self.assertEqual(self.proc.wait(timeout=TIMEOUT), 0)
        self.assertEqual(self.proc.stderr.read(), b"")
        self.assertNotIn(HEADER, self.output)

    def test_small_plot_reports_unsupported_log_domain(self):
        self.launch(b"t,v\n0,1\n1,2", 28, 9)
        self.command(b"x", "positive")
        self.result(b"q", b"")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--prefix", type=Path, default=ROOT / "zig-out")
    options, rest = parser.parse_known_args()
    binary = options.prefix.resolve() / "bin" / NAME
    unittest.main(argv=[sys.argv[0], *rest])
