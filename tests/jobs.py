"""Drive one queue workflow in Zig, Rust and Go with a real controlling TTY."""
import argparse
import os
from pathlib import Path
import subprocess
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
from cli_examples import Pipeline, build
from integration import ROOT, TIMEOUT, paste
from native_apps import TARGET, cell_width

prefix = ROOT / "dist" / (TARGET or "linux-x64")
static = False
TSV = ("ci.84\tFetch sources\tready\r\n"
       "test_85\tTest 日本語\tqueued\n"
       "build/release:100\tDeploy 한 🧑🏻‍❤️‍💋‍🧑🏼\tblocked").encode()


def setUpModule():
    global env, clients
    env, clients = build("jobs", prefix, static)


class Snapshot(unittest.TestCase):
    def test_first_page(self):
        frames = []
        for name, exe in clients.items():
            with self.subTest(name=name):
                result = subprocess.run([exe, "--snapshot"], env=env, stdin=subprocess.DEVNULL,
                                        capture_output=True, start_new_session=True,
                                        check=True, timeout=TIMEOUT)
                self.assertEqual(result.stderr, b"")
                self.assertNotIn(b"\033", result.stdout)
                rows = result.stdout.decode().split("\n")
                self.assertEqual(len(rows), 12)
                for row in rows:
                    self.assertEqual(sum(map(cell_width, row)), 80)
                self.assertEqual(rows[0].strip(), "Job queue   1 / 100000")
                self.assertTrue(rows[1].startswith("> #000001 Build API"))
                self.assertIn("Test 日本語", rows[10])
                self.assertIn("Enter Print", rows[11])
                frames.append(result.stdout)
        self.assertEqual(len(set(frames)), 1)



    def test_data_preview(self):
        frames = set()
        for name, exe in clients.items():
            for flags in (["--tsv", "--snapshot"], ["--snapshot", "--tsv"]):
                with self.subTest(name=name, flags=flags):
                    p = subprocess.run([exe, *flags], env=env, input=TSV, start_new_session=True,
                                       capture_output=True, check=True, timeout=TIMEOUT)
                    self.assertEqual(p.stderr, b"")
                    self.assertTrue(p.stdout.startswith(b"Job queue   1 / 3 "))
                    self.assertRegex(p.stdout, rb"> ci\.84 +Fetch sources")
                    self.assertIn("Test 日本語".encode(), p.stdout)
                    self.assertIn("Deploy 한 🧑🏻‍❤️‍💋‍🧑🏼".encode(), p.stdout)
                    self.assertNotIn(b"\x1b", p.stdout)
                    frames.add(p.stdout)
        self.assertEqual(len(frames), 1)

    def test_disambiguate_ids(self):
        frames = set()
        long_id = b"pipeline-" + b"0" * 55
        data = (long_id + b"\tA\tqueued\npipeline-001\tx\tdone\npipeline-002\tx\tdone")
        for name, exe in clients.items():
            with self.subTest(name=name):
                snapshot = subprocess.check_output([exe, "--tsv", "--snapshot"], input=data,
                                                   env=env, start_new_session=True, timeout=TIMEOUT)
                rows = snapshot.splitlines()
                self.assertIn(long_id, rows[0])
                self.assertIn("… A".encode(), rows[1])
                self.assertIn(b"pipeline-001 ", rows[2])
                self.assertIn(b"pipeline-002 ", rows[3])
                frames.add(snapshot)
        self.assertEqual(len(frames), 1)

    def test_error_points_to_row_and_field_without_echoing_input(self):
        valid = b"opaque\tprivate\tok\r\n"
        fields = b"ID, name and status separated by tabs"
        identifier = b"ID of 1-64 ASCII letters, digits or #._:/-"
        cell = b" of 1-4096 UTF-8 bytes without controls"
        cases = [
            (1, b"no-tabs", fields),
            (2, b"one\ttwo\tthree\tfour\r\n", fields),
            (2, b"bad id\tName\tstate\n", identifier),
            (3, b"ok\t\xff\tstate", b"name" + cell),
            (3, b"ok\tName\tsecret\x1b", b"status" + cell),
            (4, b"ok\tName\t" + b"z" * 4097, b"status" + cell),
            (100_000, "部署\tprivate\tready".encode(), identifier),
        ]
        for name, exe in clients.items():
            command = exe.name if name == "zig" else "jobs"
            for row, record, reason in cases:
                with self.subTest(name=name, row=row, reason=reason):
                    result = subprocess.run([exe, "--tsv"], env=env, start_new_session=True,
                                            input=valid * (row - 1) + record, capture_output=True,
                                            timeout=20)
                    self.assertEqual(result.returncode, 1)
                    self.assertEqual(result.stdout, b"")
                    self.assertEqual(result.stderr, f"{command}: TSV row {row}: expected ".encode() + reason + b"\n")

    def test_input_limits(self):
        valid = b"opaque\tName\tstate\n"
        # 2048-byte records make the exact 16 MiB limit with only 8192 rows.
        limit = (b"id\t" + b"A" * 2042 + b"\tB\n") * 8192
        self.assertEqual(len(limit), 16 * 1024 * 1024)
        for name, exe in clients.items():
            for sample in (valid * 100_000, limit):
                with self.subTest(name=name, bytes=len(sample)):
                    p = subprocess.run([exe, "--snapshot", "--tsv"], env=env, input=sample,
                                       start_new_session=True, capture_output=True, timeout=20)
                    self.assertEqual(p.returncode, 0, p.stderr)
                    self.assertTrue(p.stdout.startswith(b"Job queue   1 / %d " % sample.count(b"\n")))
            for i, sample in enumerate((
                b"", b"\n", valid + b"\n", valid + b"a\tb\tc\r", b"a\tb", b"a\t\tc",
                b"a\tb\tc\td", b"bad id\tb\tc", b"id\tb\t\xff", b"a\tb\x1b\tc",
                b"a\tb\tc\xc2\x85", b"a\tb\tc\x7f", b"x" * 65 + b"\tb\tc",
                b"id\t" + b"a" * 4097 + b"\tc", valid * 100_001, limit + b"\n",
            )):
                with self.subTest(name=name, invalid=i):
                    p = subprocess.run([exe, "--snapshot", "--tsv"], env=env, input=sample,
                                       start_new_session=True, capture_output=True, timeout=20)
                    self.assertEqual(p.returncode, 1, p.stderr)
                    self.assertEqual(p.stdout, b"")
                    self.assertTrue(p.stderr)
                    self.assertNotIn(b"opaque", p.stderr)
                    self.assertNotIn(b"\x1b", p.stderr)


class Cases:
    def start_jobs(self, data=None):
        args = ("--tsv",) if data is not None else ()
        self.start_client(clients[self.name], env, "Job queue", 80, 12, args=args, data=data)
        self.expect("Enter Print")

    def test_click_after_end_in_same_batch(self):
        self.start_jobs()
        self.finish_client(b"\x1b[F\x1b[<0;1;2M\r", "#000001\n")

    def test_original_id(self):
        self.start_jobs(TSV)
        self.finish_client(b"\x1b[F\r", "build/release:100\n")

    def test_cancel_tsv(self):
        self.start_jobs(TSV)
        self.finish_client(b"\x1b")

    def test_resize_and_choose(self):
        self.start_jobs()
        self.command(b"\x1b[F", "> #100000")
        self.resize(22, 5)
        self.expect("> #100000 Sync cache")
        # Three records now fit. A left click on the first must select 99998.
        self.finish_client(b"\x1b[<0;1;2M\r", "#099998\n")

    def test_tiny_enter_requires_readable_id(self):
        self.start_jobs()
        self.resize(1, 1)
        self.expect("↔")
        self.command(b"\x1b[B\r", "↔")  # keep navigation, block Enter
        self.resize(4, 3)
        self.expect("Grow")
        self.command(b"\r", "Grow")
        self.resize(7, 1)
        self.expect("#000002")
        self.finish_client(b"\r", "#000002\n")

    def test_headerless_same_prefix_ids(self):
        data = b"deploy-production-A\tRestart\tready\ndeploy-production-B\tRestart\tready\n"
        self.start_jobs(data)
        self.resize(49, 2)
        self.expect("> deploy-production-A Restart")
        self.expect("deploy-production-B Restart")
        self.finish_client(b"\x1b[B\r", "deploy-production-B\n")

    def test_batched_enter_checks_new_row(self):
        self.start_jobs(b"ok\tBuild\tready\ndeploy-production-B\tRestart\tready\n")
        self.resize(18, 3)
        self.expect("Enter")
        self.command(b"\x1b[B\r", "Resize to 19 cols")
        start = self.cursor
        self.expect("Esc Quit")
        self.assertNotIn(b"Enter", self.output[start:self.cursor])
        self.finish_client(b"\x1b[A\r", "ok\n")

    def test_cancel_too_narrow(self):
        self.start_jobs(b"deploy-production-A\tRestart\tready\n")
        self.resize(4, 3)
        self.expect("Grow")
        self.finish_client(b"\r\x1b")

    def test_page(self):
        self.start_jobs()
        self.finish_client(b"\x1b[6~\r", "#000011\n")

    def test_ignore_paste(self):
        self.start_jobs()
        packet = paste("\x1b[F\r\x03")
        self.assertEqual(os.write(self.master, packet), len(packet))
        self.finish_client(b"\r", "#000001\n")

    def test_cancel(self):
        self.start_jobs()
        self.finish_client(b"\x1b")

    def test_interrupt(self):
        self.start_jobs()
        self.finish_client(b"\x03")


class Zig(Cases, Pipeline):
    name = "zig"


class Rust(Cases, Pipeline):
    name = "rust"


class Go(Cases, Pipeline):
    name = "go"


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prefix", type=Path, default=prefix)
    parser.add_argument("--static", action="store_true", help="link Rust and Go against the SDK archive")
    options, remaining = parser.parse_known_args()
    prefix = options.prefix.resolve()
    static = options.static
    unittest.main(argv=[sys.argv[0], *remaining])
