"""Portable sheet exports and POSIX terminal interaction. Run after building sheet."""
import argparse
import csv
import io
import os
from pathlib import Path
import random
import subprocess
import sys
import tempfile
import unittest
import xml.etree.ElementTree as ET

sys.path.insert(0, str(Path(__file__).resolve().parent))
from integration import ROOT, TIMEOUT, TerminalTest, paste

NAME = "sheet.exe" if os.name == "nt" else "sheet"
binary = ROOT / "zig-out" / "bin" / NAME
DAYLIGHT_RANGE = b"0.0,6.9,11.1\n5.0,8.2,11.3\n6.6,9.0,11.5\n"


def quoted(rows, newline="\n"):
    out = io.StringIO(newline="")
    csv.writer(out, quoting=csv.QUOTE_ALL, lineterminator=newline).writerows(rows)
    return out.getvalue().encode()


class Files(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(prefix="sheet data ")
        self.addCleanup(tmp.cleanup)
        self.folder = Path(tmp.name)

    def cli(self, *args, data=b"", error=None):
        p = subprocess.run([binary, *args], cwd=self.folder, input=data,
                           capture_output=True, timeout=TIMEOUT)
        if error:
            self.assertEqual((p.returncode, p.stdout), (2, b""))
            self.assertEqual(p.stderr.splitlines()[0], f"sheet: {error}".encode())
        else:
            self.assertEqual((p.returncode, p.stderr), (0, b""))
        return p.stdout

    def test_daylight_and_default_pipeline(self):
        self.assertIn(b"--range", self.cli("--help"))
        self.assertEqual(self.cli(data=b"ignored"), b"rows=15 columns=13 header=1\n")
        self.assertEqual(self.cli("--print", "--range", "d4:B2"), DAYLIGHT_RANGE)
        frame = self.cli("--snapshot").decode()
        for text in ("Reykjavík", "15 Apr", "E3"):
            self.assertIn(text, frame)
        totals = self.cli("--snapshot", "--range", "B2:D4")
        for text in (b"9 cells", b"sum 69.60", b"mean 7.73"):
            self.assertIn(text, totals)

    def test_range_summary_and_raw_fields(self):
        data = 'id,minutes,note,gate\n01,26,"",D5\n02,18,NULL,A2\n03,120\n04,-2,'.encode() + "海".encode() * 240 + b',D6'
        narrow = self.cli("--snapshot", "--width", "56", "--height", "10", "--range", "C1", "-", data=data).decode()
        for item in ('""', "(empty)", "NULL", "—", "gate", "D6", "海海", "…"):
            self.assertIn(item, narrow)
        missing = self.cli("--snapshot", "--width", "36", "--range", "C3", "-", data=data).decode()
        self.assertIn("C3  note  (missing)", missing)
        area = ["--range", "D4:B1", "-"]
        summary = self.cli("--snapshot", *area, data=data).decode()
        for item in ("D4:B1", "12 cells", "4 numbers", "1 empty", "2 missing", "5 text",
                     "sum 162.00", "mean 40.50", "min -2.00", "max 120.00"):
            self.assertIn(item, summary)
        self.assertEqual(self.cli("--print", *area, data=data),
                         b'26,"",D5\n18,NULL,A2\n120,,\n-2,' + "海".encode() * 240 + b',D6\n')

    def test_range_totals_are_never_partial_or_false_zero(self):
        huge = b"n\n" + 4097 * b"1\n"
        frame = self.cli("--snapshot", "--range", "A1:A4097", "-", data=huge)
        self.assertIn(b"4097 cells", frame)
        self.assertIn(b"Totals unavailable", frame)
        self.assertNotIn(b"sum", frame)
        frame = self.cli("--snapshot", "--range", "A1:A2", "-", data=b"n\n1e-8\n2e-8")
        self.assertIn(b"sum 3.000e-8", frame)

    def test_numeric_sort_and_slice_after_sort(self):
        # Independent stable order, with equivalent numbers, blanks and
        # CRLF inside fields. Quoting survives output, row endings become LF.
        scores = ["10", "-3.5", "2e0", "  ", "02", "", "1000", "+2.0"]
        rows = [[str(i), score, '船,"oar"\r\nport'] for i, score in enumerate(scores * 33)]
        data = b"\xef\xbb\xbf" + quoted([["id", "score", "note"], *rows], "\r\n")
        filled = [r for r in rows if r[1].strip()]
        blanks = [r for r in rows if not r[1].strip()]
        for desc in (False, True):
            opts = ["--sort", "b"] + (["--desc"] if desc else [])
            ordered = sorted(filled, key=lambda r: float(r[1]), reverse=desc) + blanks
            self.assertEqual(self.cli("--print", *opts, "-", data=data), quoted(ordered))
            part = self.cli("--print", *opts, "--range", "C8:B2", "-", data=data)
            self.assertEqual(part, quoted([r[1:] for r in ordered[1:8]]))

    def test_adjacent_nanoseconds_sort_before_range(self):
        data = b"timestamp,event\n1712345678123456789,later\n1712345678123456788,first\n"
        options = ["--print", "--sort", "A", "--range", "A1:B1"]
        self.assertEqual(self.cli(*options, "-", data=data), b"1712345678123456788,first\n")
        self.assertEqual(self.cli(*options, "--desc", "-", data=data), b"1712345678123456789,later\n")

    def test_exact_integer_order_matches_python_across_signs_lengths_and_ties(self):
        rng = random.Random(918)
        keys = ["", " ", "0", "+0", "-000", "-0001", "  +1 ", "0002", "2", "9" * 400,
                "-" + "9" * 401, "1" + "0" * 400, str(2**53), str(2**53 + 1)]
        for _ in range(800):
            digits = str(rng.getrandbits(rng.choice([1, 8, 64, 160, 2048])))
            keys.append(rng.choice(["", "+", "-"]) + "0" * rng.randrange(7) + digits)
        rng.shuffle(keys)
        # Exercise the compact and arbitrary-length comparisons independently.
        compact = [key for key in keys if len(key.strip()) <= 18]
        for group in (compact, keys):
            rows = [[str(i), value] for i, value in enumerate(group)]
            data = quoted([["id", "key"], *rows])
            filled = [row for row in rows if row[1].strip()]
            blanks = [row for row in rows if not row[1].strip()]
            for desc in (False, True):
                opts = ["--sort", "B"] + (["--desc"] if desc else [])
                expected = sorted(filled, key=lambda row: int(row[1]), reverse=desc) + blanks
                self.assertEqual(self.cli("--print", *opts, "-", data=data), quoted(expected))

    def test_integer_order_up_to_decoded_field_limit(self):
        prefix = b"7" * 65535
        data = b"n\n" + prefix + b"2\n" + prefix + b"1\n" + b"9" * 65535 + b"\n"
        self.assertEqual(self.cli("--print", "--sort", "A", "-", data=data),
                         b"9" * 65535 + b"\n" + prefix + b"1\n" + prefix + b"2\n")

    def test_ragged_tsv_and_literal_filename(self):
        path = self.folder / "-移動 & trips.TsV"
        data = b'key\ttext\tnote\r\n2\t"two\twords"\t"x""y"\r\n1\n3\tz'
        path.write_bytes(data)
        args = ["--", path.name]
        self.assertEqual(self.cli(*args), b"rows=3 columns=3 header=1\n")
        self.assertEqual(self.cli("--print", "--sort", "B", "--range", "B1:C3", *args),
                         b'"two\twords"\t"x""y"\nz\t\n\t\n')
        self.assertEqual(self.cli("--print", "--tsv", "--no-header", "--range", "a1", "-", data=data),
                         b"key\n")
        path.write_bytes(b"key,text\n")
        self.assertEqual(self.cli("--once", "--csv", *args), b"rows=0 columns=2 header=1\n")
        self.assertEqual(self.cli("--print", "--csv", *args), b"")

    def test_safe_exports_and_tiny_viewports(self):
        payload = b"\x1b[31mA&B<3\x00"
        data = b"key,note\n1," + payload
        self.assertEqual(self.cli("--print", "--range", "B1", "-", data=data), payload + b"\n")
        for w, h in ((1, 1), (57, 16), (96, 24)):
            args = ["--width", str(w), "--height", str(h), "--mono", "-"]
            frame = self.cli("--snapshot", *args, data=data)
            self.assertEqual(len(frame.split(b"\n")), h)
            self.assertNotIn(b"\x1b", frame)
            self.assertNotIn(b"\x00", frame)
            svg = ET.fromstring(self.cli("--svg", *args, data=data))
            self.assertEqual(svg.get("viewBox"), f"0 0 {w * 10} {h * 20}")
            if w > 1:
                self.assertIn("A&B<3", "".join(svg.itertext()))

    def test_mono_svg_uses_terminal_contrast_and_vector_dots(self):
        text = self.cli("--svg", "--mono")
        self.assertIn(b"#ffffff", text)
        self.assertIn(b"#000000", text)
        self.assertNotIn(b"#ffcd81", text)
        self.assertFalse(any(0x2800 <= ord(cp) <= 0x28FF for cp in text.decode()))
        self.assertIn("Reykjavík", "".join(ET.fromstring(text).itertext()))

    def test_boundaries_and_no_partial_output(self):
        row = b",".join(str(i).encode() for i in range(256))
        self.assertEqual(self.cli("--print", "--no-header", "--range", "iv1", "-", data=row), b"255\n")
        maximum = b"x" * 65536
        self.assertEqual(self.cli("--print", "-", data=b"field\n" + maximum), maximum + b"\n")
        for data, error in ((b"", "EmptyInput"), (row + b",", "TooManyColumns"),
                            (b"id\n1\n\xff", "InvalidUtf8"), (b'id\n1\n"bad', "UnterminatedQuote"),
                            (b"id\n1\n" + maximum + b"!", "FieldTooLong")):
            self.cli("--print", "-", data=data, error=error)
        for args, error in ((["--range", "IW1"], "InvalidColumn"), (["--range", "A0"], "InvalidRow"),
                            (["--range", "A16"], "RangeOutsideTable"), (["--sort", "N"], "UnknownColumn"),
                            (["--desc"], "ExpectedSortColumn"), (["--print", "--tty"], "ConflictingOptions"),
                            (["--width", "20"], "ExpectedExport")):
            self.cli(*args, error=error)


@unittest.skipUnless(sys.platform in ("linux", "darwin"), "requires POSIX PTY")
class Browse(TerminalTest):
    mouse_mode = 1003

    def launch_pipe(self, *args, data=b""):
        from tty_session import attached
        self.proc = subprocess.Popen(
            attached([binary, "--tty", "--images=cells", *args], self.slave),
            cwd=self.cwd, start_new_session=True, pass_fds=(self.slave,),
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            env=dict(os.environ, TERM="xterm-256color", NO_COLOR="1"))
        self.addCleanup(self.reap)
        self.proc.stdin.write(data)
        self.proc.stdin.close()
        self.proc.stdin = None
        self.expect("Enter")
        self.expect("Export")

    def exported(self, expected, keys=b"\r"):
        # tty_session also checks termios before Darwin revokes the slave.
        os.write(self.master, keys)
        self.expect("\x1b[?1049l")
        stdout, stderr = self.proc.communicate(timeout=TIMEOUT)
        self.assertEqual((self.proc.returncode, stderr), (0, b""))
        self.assertEqual(stdout, expected)

    def test_find_preview_restore_and_export(self):
        # A match past the clipped end of a cell must be readable before
        # Enter can change the selection. Quoting survives the round trip.
        note = b'"Use the ramp to the right of the ""North"" entrance"'
        self.launch_pipe("--range", "B1:C2", "-", data=(
            b"stop,Mon,Tue,access\nPort,10,11,Level\nRiver,36,15,Steps\n"
            b"North,8,3," + note + b"\n"))
        self.command(b"/entrance\r\r", "1/1")
        self.command(b"", "D3")
        self.resize(36, 8)
        self.expect("entrance")
        self.command(b" ", "Value")
        self.command(b"\t", "CSV spelling")
        self.command(b"\x1b", "1/1")
        self.command(b"\x1b", "B1:C2")
        self.resize(96, 16)
        self.expect("sum")
        self.expect("72.00")
        self.command(b"\x06" + paste('"North"') + b"\r\r", "1/1")
        self.command(b"\r\r", "Export")
        self.exported(note + b"\n")

    def test_preview_returns_to_match_without_changing_the_export(self):
        note = b'"' + b"line\r\n" * 45 + b'End\tGate"'
        self.launch_pipe("-", data=b"id,note\n1," + note + b"\n")
        self.command(b"/Gate\r", "1/1")
        self.command(b" ", "Value")
        self.command(b"\x1b[H", "Match")
        self.command(b"m", "Gate")
        self.command(b"\x1b", "1/1")
        self.command(b"\r", "Export")
        self.exported(note + b"\n")

    def test_find_skips_headings_and_recovers_from_rejected_paste(self):
        self.launch_pipe("-", data="stop,note\nRiver,Gate\nSouth,入口\n".encode())
        self.command(b"/note\r", "No matches")
        self.command(b"\x15" + paste("入口"), "入口")
        self.command(paste("\nGate") + b"\r", "Edit rejected")
        self.command(b"\x15" + paste("入口") + b"\r", "1/1")
        self.command(b"", "B2")
        self.command(b"\r", "Export")
        self.exported("入口\n".encode())

    def test_find_async_in_display_order(self):
        rows = 2048
        data = b"id,score,note\n" + b"".join(
            f"{i},{rows-i},{'gate' if i == 1 or i == rows - 1 else 'level'}\n".encode()
            for i in range(rows))
        # Start in the middle of a descending input file sorted by score.
        # The first result after A2 is at the other end of the sorted view.
        self.launch_pipe("--range", "A2", "--sort", "B", "-", data=data)
        self.command(b"/GATE\r", "2/2")
        self.command(b"", "C2047")
        self.command(b"n", "1/2")
        self.command(b"", "C1")
        self.command(b"N", "2/2")
        self.command(b"\x1b", "A2")
        self.exported(b"2046\n")

    def test_address_and_resize(self):
        self.launch_pipe()
        self.command(b"g", "Go to")
        self.command(b"Z1\r", "Unknown column Z")
        self.command(b"\x15" + paste("B2:D4") + b"\r", "9 cells")
        self.resize(57, 16)
        self.expect("B2:D4")
        self.exported(DAYLIGHT_RANGE)

    def test_read_only_inspection(self):
        self.color = False
        path = self.cwd / "report.csv"
        data = b'id,note\n1,ordinary\n2,"nested ""quotes"""\n'
        path.write_bytes(data)
        self.proc = subprocess.Popen([binary, path], cwd=self.cwd,
                                     stdin=self.slave, stdout=self.slave, stderr=self.slave,
                                     env=dict(os.environ, TERM="xterm-256color", NO_COLOR="1"))
        self.addCleanup(self.reap)
        self.expect("Enter")
        self.expect("Inspect")
        self.command(b"\x1b[B\x1b[C\r", "Value")
        self.expect('nested "quotes"')
        self.command(b"\t", "CSV spelling")
        self.expect('"nested ""quotes"""')
        self.command(b"\x1b", "Enter")
        self.expect("Inspect")
        self.finish()
        self.assertEqual(path.read_bytes(), data)

    def test_worker_sort_keeps_record_then_exports_display_order(self):
        # Exceed the asynchronous threshold. The second row in the input
        # becomes the penultimate row when sorted by its numeric score.
        rows = 2048
        start = 1712345678123456789
        data = b"id,points\n" + b"".join(f"job{i},{start-i}\n".encode() for i in range(rows))
        path = self.cwd / "scores.csv"
        path.write_bytes(data)
        # Derive the SGR mouse position from the header, using single-width cells.
        frame = subprocess.run([binary, "--snapshot", "--width", "120", "--height", "36", path],
                               capture_output=True, timeout=TIMEOUT, check=True)
        y, line = next((y, line) for y, line in enumerate(frame.stdout.decode().splitlines(), 1)
                       if "points" in line)
        x = line.index("points") + 1
        self.launch_pipe("--range", "B2", path)
        self.command(f"\x1b[<0;{x};{y}M\x1b[<0;{x};{y}m".encode(), "↑")
        self.command(b"", "B2047")
        self.expect("record 3")
        self.command(b"\x1b[1;2D\x1b[1;2B", "4 cells")
        self.exported(f"job1,{start-1}\njob0,{start}\n".encode())

    def test_export_click_requires_matching_release(self):
        # At 120 columns the primary action spans the left edge of the last row.
        self.launch_pipe("--range", "B1:B2", "-", data=b'id,note\n1,"one, two"\n2,"three"\n')
        self.expect("Quit")
        down = b"\x1b[<0;4;36M"
        up = b"\x1b[<0;4;36m"
        # Releasing above the bar must neither finish nor select a new row.
        self.command(down + b"\x1b[<32;4;8M\x1b[<0;4;8m", "B1:B2")
        self.command(b" ", "Value")
        self.expect("three")
        self.command(b"\x1b", "Export")
        self.command(down, "Export")
        self.assertIsNone(self.proc.poll())
        self.exported(b'"one, two"\n"three"\n', up)

    def test_pipeline_both_directions(self):
        self.launch_pipe("--range", "B1", "-", data=b'id,note\n2,"z,b"\n1,other\n')
        self.command(b"s", "↑")
        self.exported(b'"z,b"\n')

    def test_print_requires_redirect(self):
        p = subprocess.run([binary, "--print", "-"], input=b"id\nsecret\n",
                           stdout=self.slave, stderr=subprocess.PIPE, timeout=TIMEOUT)
        self.assertEqual((p.returncode, p.stderr), (2, b"sheet: PipeOutputExpected\n"))

    def test_quit_without_export(self):
        self.launch_pipe("-", data=b"id\n1\n")
        self.exported(b"", b"q")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--prefix", type=Path, default=ROOT / "zig-out")
    options, rest = parser.parse_known_args()
    binary = options.prefix.resolve() / "bin" / NAME
    unittest.main(argv=[sys.argv[0], *rest])
