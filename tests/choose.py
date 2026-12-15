"""Run the Zig, Rust and Go pipeline examples from an isolated SDK copy."""
import argparse
import fcntl
import os
from pathlib import Path
import pty
import re
import select
import signal
import shutil
import struct
import subprocess
import sys
import tempfile
import termios
import time
import unittest

ROOT = Path(__file__).resolve().parents[1]
LINES = "alpha\r\n 東京 \r\nalpha\ncharlie".encode()
TIMEOUT = 6


def setUpModule():
    global env, clients, sdk
    work = tempfile.TemporaryDirectory(prefix="choose sdk ")
    unittest.addModuleCleanup(work.cleanup)
    sdk = Path(work.name)
    lib = "libtidal.dylib" if sys.platform == "darwin" else "libtidal.so"
    for pattern in ("include/tidal.h", "bindings/go/*.go", "bindings/go/go.mod",
                    "bindings/go/cmd/choose/main.go", "bindings/rust/Cargo.*",
                    "bindings/rust/build.rs", "bindings/rust/src/*.rs", "bindings/rust/examples/choose.rs"):
        for source in ROOT.glob(pattern):
            target = sdk / source.relative_to(ROOT)
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(source, target)
    native = sdk / "zig-out/lib"
    native.mkdir(parents=True)
    shutil.copyfile(prefix / "lib" / lib, native / lib)
    shutil.copy2(prefix / "bin/choose", sdk / "zig-choose")

    env = dict(os.environ, CARGO_TARGET_DIR=str(sdk / "target"), CGO_ENABLED="1",
               GOWORK="off", GOPROXY="off", GOTOOLCHAIN="local", NO_COLOR="1")
    for key in ("CGO_CFLAGS", "CGO_LDFLAGS", "TIDAL_LIB_DIR", "LIBRARY_PATH"):
        env.pop(key, None)
    subprocess.run(["cargo", "build", "--offline", "--example", "choose"],
                   cwd=sdk / "bindings/rust", env=env, check=True, timeout=180)
    subprocess.run(["go", "build", "-buildvcs=false", "-o", sdk / "go-choose", "./cmd/choose"],
                   cwd=sdk / "bindings/go", env=env, check=True, timeout=180)
    env["DYLD_LIBRARY_PATH" if sys.platform == "darwin" else "LD_LIBRARY_PATH"] = str(native)
    clients = {"zig": sdk / "zig-choose", "rust": sdk / "target/debug/examples/choose", "go": sdk / "go-choose"}


# Attach a controlling PTY while keeping both application streams redirected.
ATTACH = """
import os, sys, fcntl, termios
fd = int(sys.argv[1])
fcntl.ioctl(fd, termios.TIOCSCTTY, 0)
os.close(fd)
os.execv(sys.argv[2], sys.argv[2:])
"""


class Choose(unittest.TestCase):
    def exercise(self, exe, data, keys=None, expected=b"", *, repaint=False, rejected=None, args=(), tiny=False,
                 hints=None, steps=()):
        master, slave = pty.openpty()
        try:
            def resize(rows, cols):
                fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))

            resize(*(1, 28) if tiny else (16, 52))
            before = termios.tcgetattr(slave)
            cmd = [sys.executable, "-c", ATTACH, str(slave), exe, *args]
            child_env = dict(env, **(hints or {}))
            with subprocess.Popen(cmd, env=child_env, cwd=sdk, start_new_session=True, pass_fds=(slave,),
                                  stdin=slave if data is None else subprocess.PIPE,
                                  stdout=subprocess.PIPE, stderr=subprocess.PIPE) as child:
                raw = bytearray()
                try:
                    if keys is not None:
                        child.stdin.write(data)
                        child.stdin.close()
                        child.stdin = None

                        def wait_for(marker):
                            start = len(raw)
                            end = time.monotonic() + TIMEOUT
                            while raw.find(marker, start) < 0:
                                wait = end - time.monotonic()
                                if child.poll() is not None:
                                    self.fail(f"exited before showing {marker!r}: {child.stderr.read()!r}")
                                self.assertGreater(wait, 0, f"missing {marker!r} in {raw[-160:]!r}")
                                if select.select([master], [], [], min(.1, wait))[0]:
                                    raw.extend(os.read(master, 65536))

                        if tiny:
                            wait_for(b"alpha")
                            self.assertIn(b"Filter", raw)
                            resize(1, 5)
                            wait_for(b"Grow")
                            # Enter cannot accept alpha. Down still moves the
                            # selection to beta for the next visible preview.
                            os.write(master, b"\r\x1b[B")
                            with self.assertRaises(subprocess.TimeoutExpired):
                                child.wait(timeout=.2)
                            resize(1, 28)
                            wait_for(b"beta")
                            os.write(master, b"\x1b[B")
                            wait_for("東京".encode())
                        else:
                            wait_for(b"\x1b[5A")
                        if repaint:
                            # A rapid round trip can leave geometry unchanged
                            # and the previous screen contents destroyed.
                            self.assertFalse(select.select([master], [], [], .25)[0])
                            child.send_signal(signal.SIGWINCH)
                            frame = bytearray()
                            start = raw.index(b"\r\x1b[0m\x1b[J")
                            while len(frame) < len(raw) - start:
                                self.assertTrue(select.select([master], [], [], TIMEOUT)[0])
                                frame.extend(os.read(master, 65536))
                            self.assertEqual(frame, raw[start:])
                            self.assertFalse(select.select([master], [], [], .25)[0])
                        if rejected is not None:
                            os.write(master, b"\x1b[200~" + rejected + b"\x1b[201~\r")
                            wait_for(b"Input rejected")
                        for sequence, marker in steps:
                            self.assertEqual(os.write(master, sequence), len(sequence))
                            wait_for(marker)
                        sent = 0
                        while sent < len(keys):
                            sent += os.write(master, keys[sent:])
                    out, err = child.communicate(data if keys is None else None, timeout=TIMEOUT)
                finally:
                    if child.poll() is None:
                        child.kill()
                while select.select([master], [], [], 0)[0]:
                    raw.extend(os.read(master, 65536))
                self.assertEqual(out, expected)
                self.assertEqual(termios.tcgetattr(slave), before)
                if keys is None:
                    self.assertNotEqual(child.returncode, 0)
                    self.assertTrue(err.startswith(b"choose:"), err)
                    self.assertNotIn(b"\x1b", err)
                    self.assertFalse(raw)
                else:
                    self.assertEqual((child.returncode, err), (0, b""))
                    first = data.split(b"\0", 1)[0] if "--read0" in args else data.splitlines()[0]
                    self.assertIn(first[:8], raw)
                    self.assertNotIn(b"\x1b[?1049", raw)
                    self.assertTrue(raw.endswith(b"\x1b[?25h"))
                    return bytes(raw)
        finally:
            os.close(master)
            os.close(slave)

    def test_zig_filename_selection(self):
        danger = b"doc\nname\t\xff\x1b]9;unsafe\x07\r"
        literal = br"doc\nname"
        data = b"first\0" + danger + b"\0" + literal + b"\0"
        args = ("--read0", "--print0")
        raw = self.exercise(clients["zig"], data, br"doc\n" + b"\r", danger + b"\0", args=args)
        self.assertIn(br"doc\nname\t\xff\x1b]9;unsafe\x07\r", raw)
        self.assertIn(br"doc\\nname", raw)
        self.assertNotIn(b"\x1b]9;", raw)
        self.assertNotIn(b"\xff", raw)
        self.exercise(clients["zig"], data, br"doc\\n" + b"\r", literal + b"\0", args=args)
        self.exercise(clients["zig"], data, b"\x1b", args=args)
        self.exercise(clients["zig"], data, b"\x1b[B\r",
                      br"doc\nname\t\xff\x1b]9;unsafe\x07\r" + b"\n", args=("--read0",))
        self.exercise(clients["zig"], b"first\0\0", args=args)

    def test_zig_raw_output_refuses_terminal(self):
        master, slave = pty.openpty()
        try:
            before = termios.tcgetattr(slave)
            for args in [[], ["--filter", ""], ["--multi"]]:
                with self.subTest(args=args):
                    p = subprocess.run([clients["zig"], "--read0", "--print0", *args],
                                       input=b"\x1b]9;unsafe\x07\0", stdout=slave, stderr=subprocess.PIPE,
                                       cwd=sdk, env=env, start_new_session=True, timeout=TIMEOUT)
                    self.assertNotEqual(p.returncode, 0)
                    self.assertIn(b"--print0 requires redirected stdout", p.stderr)
                    self.assertFalse(select.select([master], [], [], 0)[0])
                    self.assertEqual(termios.tcgetattr(slave), before)
        finally:
            os.close(master)
            os.close(slave)

    def test_zig_filter_and_help_without_terminal(self):
        def run(*args, data=LINES):
            return subprocess.run([clients["zig"], *args], input=data, capture_output=True,
                                  cwd=sdk, env=env, start_new_session=True, timeout=TIMEOUT)

        help_result = run("--help", data=b"")
        self.assertEqual((help_result.returncode, help_result.stderr), (0, b""))
        self.assertIn(b"--print0", help_result.stdout)
        self.assertIn(b"--multi", help_result.stdout)
        p = run("--filter=ALPHA")
        self.assertEqual((p.returncode, p.stdout, p.stderr), (0, b"alpha\nalpha\n", b""))
        p = run("--filter", "no match")
        self.assertEqual((p.returncode, p.stdout, p.stderr), (1, b"", b""))
        p = run("--filter", "京", "--print0")
        self.assertEqual((p.returncode, p.stdout, p.stderr), (0, " 東京 \0".encode(), b""))

        # Include every byte legal in a POSIX filename record, without a trailing separator.
        data = b"other\0" + "é".encode() + bytes(range(1, 256))
        p = run("--read0", "--print0", "--filter", "É", data=data)
        self.assertEqual((p.returncode, p.stdout, p.stderr), (0, data[6:] + b"\0", b""))
        p = run("--read0", "--filter", "", data=b" \x9b\x01\xff\0\\xff\0")
        self.assertEqual((p.returncode, p.stdout, p.stderr),
                         (0, br"\x20\x9b\x01\xff" + b"\n" + br"\\xff" + b"\n", b""))

        for args, data in [
            (["--bad"], LINES), (["--filter"], LINES), (["--filter", "x\n"], LINES),
            (["--filter", "x" * 4097], LINES), (["--filter", ""], b"match\nbad\x1b"),
            (["--read0", "--filter", ""], b"first\0\0"),
            (["--read0", "--filter", ""], b"x" * 4097),
            (["--read0", "--filter", ""], b"x\0" * 4097),
            (["--read0", "--filter", ""], (b"x" * 4095 + b"\0") * 64 + b"x"),
        ]:
            with self.subTest(args=args[0], length=len(data)):
                p = run(*args, data=data)
                self.assertEqual((p.returncode, p.stdout), (2, b""))
                self.assertTrue(p.stderr.startswith(b"choose:"))
                self.assertNotIn(b"\x1b", p.stderr)

    def test_interactive(self):
        for name, exe in clients.items():
            for keys, expected in [("京\r".encode(), " 東京 \n".encode()), (b"\x1b[B" * 2 + b"\r", b"alpha\n"),
                                   (b"char\r", b"charlie\n"), (b"\x1b", b""), (b"\x03", b"")]:
                with self.subTest(client=name, keys=keys):
                    raw = self.exercise(exe, LINES, keys, expected)
                    for hint in (b"Filter", b"Enter", b"select", b"Esc", b"cancel"):
                        self.assertIn(hint, raw)

    def test_unreadable_result_does_not_submit(self):
        # At 52 columns the second record has no visible text. A queued
        # Enter must not choose it, even after a click-free batch of keys.
        data = b"alpha\n" + b" " * 60 + b"hidden\nbeta\n"
        for name, exe in clients.items():
            for args in ((), ("--multi",)):
                with self.subTest(client=name, args=args):
                    self.exercise(exe, data, b"\x1b[B\r\x1b[B\r", b"beta\n", args=args)
            with self.subTest(client=name):
                self.exercise(exe, data, b"\x14\r", b"alpha\n", args=("--multi",))
        # NUL mode gives an all-space path a visible escaped caption.
        raw = self.exercise(clients["zig"], b"alpha\0   \0", b"\x1b[B\r", b"   \0",
                            args=("--read0", "--print0"))
        self.assertIn(br"\x20 \x20", raw)

    def test_automatic_color(self):
        # Isolate the client's terminal hints from the build host. An empty
        # NO_COLOR allows color, while even "0" requests monochrome.
        indexed = dict(TERM="xterm-256color", COLORTERM="", WT_SESSION="", NO_COLOR="")
        rgb = dict(indexed, COLORTERM="TrueColor")
        cases = [(indexed, b"5"), (rgb, b"2"), (dict(indexed, WT_SESSION="local"), b"2"),
                 (dict(rgb, TERM="dumb"), None), (dict(rgb, NO_COLOR="0"), None)]
        for name, exe in clients.items():
            for hints, mode in cases:
                with self.subTest(client=name, hints=hints):
                    raw = self.exercise(exe, LINES, b"\r", b"alpha\n", hints=hints)
                    sgr = re.findall(rb"\x1b\[([0-9;]*)m", raw)
                    self.assertTrue(sgr)
                    if mode is None:
                        # Allow reset and emphasis, but no basic, bright or extended colors.
                        self.assertTrue(all(int(n or 0) < 30 for code in sgr for n in code.split(b";")))
                    else:
                        colors = {pair for code in sgr for pair in re.findall(rb"(?:^|;)([34]8);([25]);", code)}
                        self.assertEqual(colors, {(b"38", mode), (b"48", mode)})

    def test_review_checks_across_filters(self):
        data = b"src/design.zig\nsrc/picker.zig\nsrc/view.zig\n"
        f2, f3 = b"\x1bOQ", b"\x1bOR"
        for name, exe in clients.items():
            with self.subTest(client=name):
                # Move back to the saved filter, check it and review the two
                # paths in source order. Restore only the second after clearing.
                self.exercise(exe, data, f2 + b"\r", b"src/picker.zig\n", args=("--multi",),
                              hints={"NO_COLOR": "1"}, steps=(
                                  (b"picker\t\x15design", b"1 hidden"),
                                  (f3, b"1/1"),
                                  (f3, b"1 hidden"),
                                  (f2 + f3, b"1/2"),
                                  (f2 + b"\x1b[B" + f2, b"None checked"),
                              ))
                self.exercise(exe, data, b"\x1b", args=("--multi",),
                              steps=((b"\t" + f3, b"1/1"), (b"\x1b", b"Filter")))

    def test_multi_selection(self):
        tokyo = " 東京 \n".encode()
        cases = [
            # With no checks, Enter accepts the cursor. Space is query text.
            (b"\r", b"alpha\n"),
            (b" \r", tokyo),
            (b"\t\t\r", b"alpha\n" + tokyo),
            # Check charlie, the second alpha, then Tokyo in reverse order.
            (b"\x1b[B" * 3 + b"\x1b[Z" * 3 + b"\r", tokyo + b"alpha\ncharlie\n"),
            # Backtab checks the second alpha, then unchecks only Tokyo.
            (b"\t\t\x1b[Z\x1b[Z\r", b"alpha\nalpha\n"),
            (b"\t\x1b", b""),
            (b"\x14\x03", b""),
        ]
        for name, exe in clients.items():
            for keys, expected in cases:
                with self.subTest(client=name, keys=keys):
                    self.exercise(exe, LINES, keys, expected, args=("--multi",))

    def test_multi_toggle_matches_and_keep_hidden_checks(self):
        # Ctrl+T checks a partially checked set, clears a fully checked
        # set, and leaves nonmatches alone. Ctrl+U clears only the query.
        for name, exe in clients.items():
            for keys, expected in [
                (b"\tALPHA\x14\x15char\x14\r", b"alpha\nalpha\ncharlie\n"),
                (b"\x14alpha\x14\r", " 東京 \ncharlie\n".encode()),
                (b"char\x14\x15no-match\x14\r", b"charlie\n"),
            ]:
                with self.subTest(client=name, keys=keys):
                    self.exercise(exe, LINES, keys, expected, args=("--multi",))

    def test_multi_bulk_selection_beyond_visible_rows(self):
        labels = [f"job {n:03} {'ready' if n % 3 else 'held'}\n".encode() for n in range(4096)]
        expected = b"".join(labels[::3])
        for name, exe in clients.items():
            with self.subTest(client=name):
                self.exercise(exe, b"".join(labels), b"held\x14\r", expected, args=("--multi",))

    def test_pasted_ctrl_t_never_checks_records(self):
        for name, exe in clients.items():
            with self.subTest(client=name):
                self.exercise(exe, LINES, b"\x1b[B\r", " 東京 \n".encode(),
                              args=("--multi",), rejected=b"\x14")

    def test_zig_multi_filename_output(self):
        odd = b"doc\nname\t\xff\x1b]9;unsafe\x07\r"
        literal = br"doc\nname"
        names = [odd, literal, odd]
        data = b"first\0" + b"\0".join(names)  # Final record need not end in NUL.
        args = ("--multi", "--read0")
        keys = b"doc\x14\r"
        raw = self.exercise(clients["zig"], data, keys, b"\0".join(names) + b"\0",
                            args=(*args, "--print0"))
        escaped = br"doc\nname\t\xff\x1b]9;unsafe\x07\r"
        self.assertIn(escaped, raw)
        self.assertIn(br"doc\\nname", raw)
        self.assertNotIn(b"\x1b]9;", raw)
        self.assertNotIn(b"\xff", raw)
        self.exercise(clients["zig"], data, keys,
                      b"\n".join([escaped, br"doc\\nname", escaped]) + b"\n", args=args)

    def test_multi_rejects_invalid_input_before_opening_terminal(self):
        for name, exe in clients.items():
            with self.subTest(client=name):
                self.exercise(exe, b"first\nbad\x1b[2J", args=("--multi",))
        for args in [("--multi", "--filter", "alpha"), ("--filter=", "--multi"),
                     ("--multi", "--multi")]:
            with self.subTest(args=args):
                self.exercise(clients["zig"], LINES, args=args)

    def test_single_row_preview_resize_and_recovery(self):
        for name, exe in clients.items():
            for keys, expected in [(b"\r", "東京\n".encode()), (b"\x1b", b"")]:
                with self.subTest(client=name, keys=keys):
                    self.exercise(exe, "alpha\nbeta\n東京\n".encode(), keys, expected, tiny=True)

    def test_clipboard_lines(self):
        # Exactly 4096 bytes plus the copied CRLF must still fit.
        long = b"z" * 4093 + "波".encode()
        for name, exe in clients.items():
            for label, ending in [(b"second", b"\n"), (b"second", b"\r"), (long, b"\r\n")]:
                with self.subTest(client=name, size=len(label), ending=ending):
                    keys = b"\x1b[200~" + label + ending + b"\x1b[201~\r"
                    self.exercise(exe, b"first\n" + label + b"\n", keys, label + b"\n")

    def test_failed_paste_blocks_enter_until_recovery(self):
        for name, exe in clients.items():
            for bad in (b"second\nthird", b"x" * 4097, b"\xc0"):
                with self.subTest(client=name, size=len(bad)):
                    self.exercise(exe, b"first\nsecond\n", b"\x1b[B\r", b"second\n", rejected=bad)

    def test_standalone_repaint_then_idle(self):
        self.exercise(clients["zig"], LINES, b"\r", b"alpha\n", repaint=True)

    def test_limits(self):
        # Exact total, label size, and count limits in one input.
        data = b"x" * 4096 + b"\n" + (b"a" * 62 + b"\n") * 4094
        data += b"z" * (256 * 1024 - len(data) - 1) + b"\n"
        for name, exe in clients.items():
            with self.subTest(client=name):
                self.exercise(exe, data, b"\r", b"x" * 4096 + b"\n")

    def test_invalid_input_before_terminal_setup(self):
        bad = [None, b"", b"a\n\nb", b"x\x00", b"\xff", b"x\x1b[2J", b"\xc2\x9b",
               b"x\r", b"x" * 4097, b"a\n" * 4097, (b"x" * 4095 + b"\n") * 64 + b"x"]
        for name, exe in clients.items():
            for i, data in enumerate(bad):
                with self.subTest(client=name, case=i):
                    self.exercise(exe, data)

    def test_headless(self):
        for name, exe in clients.items():
            for args in ((), ("--multi",)):
                with self.subTest(client=name, args=args):
                    p = subprocess.run([exe, *args], input=LINES, env=env, cwd=sdk, start_new_session=True,
                                       capture_output=True, timeout=TIMEOUT)
                    self.assertNotEqual(p.returncode, 0)
                    self.assertEqual(p.stdout, b"")
                    self.assertTrue(p.stderr.startswith(b"choose:"), p.stderr)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prefix", type=Path, default=ROOT / "zig-out")
    options, remaining = parser.parse_known_args()
    prefix = options.prefix.resolve()
    unittest.main(argv=[sys.argv[0], *remaining])
