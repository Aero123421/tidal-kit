"""Exercise the read-only patch viewer from piped stdin on Linux and macOS."""
import argparse
import fcntl
import json
import re
import os
from pathlib import Path
import pty
import select
import struct
import subprocess
import sys
import termios
import time
from xml.etree import ElementTree

sys.path.insert(0, str(Path(__file__).resolve().parent))
from tty_session import attached

ROOT = Path(__file__).resolve().parents[1]

FIRST = "修正案.txt"
SECOND = "summary.txt"
PATCH = f"""--- a/{FIRST}
+++ b/{FIRST}
@@ -1,2 +1,2 @@
-old label
+海辺へ
 common
@@ -12 +12 @@
-first
+second
--- a/{SECOND}
+++ b/{SECOND}
@@ -0,0 +1,2 @@
+record \x1b[31mwith color\x1b[0m
+the end {"x" * 95}
""".encode()
SUMMARY = b"files=2 hunks=3 additions=4 deletions=2\n"


def check(binary):
    if not __debug__:
        raise RuntimeError("Assertions required")
    for args in ([], ["--once"], ["--sample", "--once"]):
        p = subprocess.run([binary, *args], input=PATCH, capture_output=True, timeout=5)
        assert (p.returncode, p.stderr, p.stdout) == (0, b"", SUMMARY), p
    p = subprocess.run([binary], input=b"", capture_output=True, timeout=5)
    assert (p.returncode, p.stderr, p.stdout) == (0, b"", b"files=0 hunks=0 additions=0 deletions=0\n")
    for sample in (b"\xff", b"@@ -1 +1 @@\n-private content\n",
                   b"private content", b"x" * (8 * 1024 * 1024 + 1)):
        p = subprocess.run([binary, "--once"], input=sample, capture_output=True, timeout=5)
        assert p.returncode != 0 and not p.stdout and p.stderr and b"private" not in p.stderr
    split = subprocess.run([binary, "--snapshot", "--split"], input=PATCH,
                           capture_output=True, timeout=5, check=True)
    assert not split.stderr and b"\x1b" not in split.stdout
    rows = split.stdout.decode().splitlines()
    assert len(rows) == 16 and "Split" in rows[0]
    assert any("old label" in left and "海辺へ" in right for left, _, right in
               (row.partition("│") for row in rows))
    for name, width, height in (("changes", 96, 13), ("changes-narrow", 48, 15)):
        args = [binary, "--sample", "--split", "--width", str(width), "--height", str(height)]
        svg = subprocess.run([*args, "--svg"], input=b"", capture_output=True, timeout=5, check=True)
        assert not svg.stderr and b"\x1b" not in svg.stdout
        assert ElementTree.fromstring(svg.stdout).tag == "{http://www.w3.org/2000/svg}svg"
        assert svg.stdout == (ROOT / f"docs/{name}.svg").read_bytes()
        rows = subprocess.check_output([*args, "--snapshot"], timeout=5).decode().splitlines()
        assert len(rows) == height and "Enter to continue" in rows[-3]
        assert "←→ Pan" in rows[-1] and all("…" not in row for row in rows)
        if width == 48:
            assert "Unified" in rows[0] and "fn draw() void {  src/prompt.zig" in rows[8]

    for width in (1, 5, 6, 7, 14, 15, 16, 22, 23, 32, 33, 34, 35, 36, 37, 44, 45, 48,
                  50, 51, 60, 61, 62, 71, 72, 73, 79, 80, 95, 96, 97, 100, 101):
        view = subprocess.check_output([binary, "--sample", "--split", "--width", str(width), "--snapshot"], timeout=5)
        rows = view.decode().splitlines()
        assert len(rows) == 16 and ("Split" in rows[0]) == (width >= 72)
        # Widening the viewer should never hide an earlier shortcut.
        expected = []
        if width >= 33:
            expected.append("n/p Hunk")
        if width >= 15:
            expected.append("↑↓ Move")
        if width >= 23:
            expected.append("←→ Pan")
        if width >= 72:
            expected.append("s Unified")
        if width >= 61:
            expected.append("PgUp/PgDn Page")
        if width >= 45:
            expected.append("g/G Ends")
        expected.append("q Quit" if width >= 6 else "q")
        assert rows[-1].split() == " ".join(expected).split(), (width, rows[-1])
        if width < 72:
            assert all("│" not in row for row in rows)
            continue
        headers = [row for row in rows if "@@" in row]
        assert len(headers) == 3
        for row, path in zip(headers, ("b/src/prompt.zig", "b/src/prompt.zig", "b/docs/example.txt")):
            left, bar, right = row.partition("│")
            assert bar and len(left) == (width - 1) // 2 and "@@" in left and "b/" not in left, row
            assert right.strip() == path, row
        assert headers[0].startswith("> @@")
    for flags in (["--snapshot", "--once"], ["--svg", "--snapshot"], ["--wrong"],
                  ["--width", "48"], ["--svg", "--width"], ["--width", "x", "--snapshot"],
                  ["--svg", "--width", "0"], ["--width", "8193", "--svg"],
                  ["--width", "48", "--width", "72", "--svg"],
                  ["--height", "13", "--once"], ["--snapshot", "--height"], ["--svg", "--height", "x"],
                  ["--snapshot", "--height", "0"], ["--svg", "--height", "8193"],
                  ["--height", "13", "--height", "15", "--snapshot"],
                  ["--width", "8192", "--height", "129", "--svg"]):
        bad = subprocess.run([binary, *flags], input=PATCH, capture_output=True, timeout=5)
        assert bad.returncode and not bad.stdout and b"usage:" in bad.stderr
    print("PASS changes pipe, sample, invalid arguments, split snapshot, SVG, empty, truncated and oversized data")


def terminal_reader(master, child, full):
    pending = bytearray()

    def wait_for(text):
        token = text.encode()
        limit = time.monotonic() + 6
        while token not in pending:
            left = limit - time.monotonic()
            if left <= 0 or not select.select([master], [], [], max(0, left))[0]:
                raise AssertionError((text, pending[-300:], child.poll()))
            packet = os.read(master, 65536)
            full.extend(packet)
            pending.extend(packet)
            pending[:] = re.sub(rb"\x1b\[[0-9;]*m", b"", pending)
            assert len(full) < 1024 * 1024
        end = pending.index(token) + len(token)
        seen = pending[:end]
        del pending[:end]
        return seen

    return wait_for


def pick(binary, *steps, data=PATCH, args=(), size=(72, 12), finish=b"\r", expected=None):
    """Keep stdin and stdout on pipes. Only the terminal may carry the UI."""
    master, slave = pty.openpty()
    try:
        def resize(w, h):
            fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", h, w, 0, 0))

        resize(*size)
        cmd = attached([binary, "--pick", *args], fd=2)
        with subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=slave,
                              start_new_session=True, env=dict(os.environ, NO_COLOR="1")) as child:
            try:
                child.stdin.write(data)
                child.stdin.close()
                wait = terminal_reader(master, child, bytearray())
                wait("Pick")
                wait("Select a line")
                assert b"Enter Pick" not in wait("Quit")
                for action, marker in steps:
                    if isinstance(action, tuple):
                        resize(*action)
                    else:
                        # Force a full repaint even if only one digit changed.
                        os.write(master, action + b"\x1b[I")
                    wait(marker)
                    if marker == "Grow":
                        continue
                    footer = wait("Quit")
                    assert (b"Enter Pick" in footer) == (marker != "Select a line"), footer
                assert not select.select([child.stdout], [], [], 0)[0], "premature result"
                os.write(master, finish)
                wait("\x1b[?1049l")
                assert child.wait(timeout=6) == 0
                result = child.stdout.read()
            finally:
                if child.poll() is None:
                    child.kill()
        if expected is None:
            assert result == b"", result
        else:
            assert result.endswith(b"\n") and result.count(b"\n") == 1, result
            assert b"\x7f" not in result and b"\xc2\x9b" not in result, result
            assert json.loads(result) == expected, result
    finally:
        os.close(master)
        os.close(slave)


def check_pick(binary):
    def run(data, *flags):
        return subprocess.run([binary, "--pick", *flags], input=data, capture_output=True,
                              start_new_session=True, timeout=5)

    for data in (b"", b"@@ -0,0 +0,0 @@\n", b"@@ -0,0 +0,0 @@\n\\ No newline at end of file\n"):
        empty = run(data)
        assert (empty.returncode, empty.stdout, empty.stderr) == (0, b"", b""), empty
    for flags in (["--once"], ["--snapshot"], ["--svg"], ["--width", "36"], ["--height", "8"]):
        p = run(PATCH, *flags)
        assert p.returncode == 1 and not p.stdout and b"usage:" in p.stderr, p
    for data in (PATCH, b"@@ -1 +1 @@\n-private\n", b"\xff"):
        p = run(data)
        assert p.returncode == 1 and not p.stdout and p.stderr and b"private" not in p.stderr, p

    # A press on the hunk header does nothing. Old and new are separate
    # source rows even though they share the same split display row.
    old = (b"\rj", "Old 1")
    pick(binary, old, args=("--split",),
         expected=dict(path="b/" + FIRST, kind="removed", oldLine=1, newLine=None, text="old label"))
    pick(binary, old, (b"t\r", "New 1"), ((36, 8), "New 1"), ((72, 12), "New 1"),
         args=("--split",),
         expected=dict(path="b/" + FIRST, kind="added", oldLine=None, newLine=1, text="海辺へ"))
    pick(binary, (b"j", "Old 3"), args=("--sample",), data=b"", size=(36, 8),
         expected=dict(path="b/src/prompt.zig", kind="context", oldLine=3, newLine=3,
                       text='const title = "海辺";'))

    # The two line numbers can consume almost the entire minimum width.
    path = 'b/"quoted"\\name'
    context = f"--- a/x\n+++ {path}\n@@ -4294967294 +4294967295 @@\n same\n".encode()
    pick(binary, (b"j", "Old 4294967294  New 4294967295"), data=context, size=(32, 6),
         expected=dict(path=path, kind="context", oldLine=4294967294, newLine=4294967295, text="same"))

    raw = '東京\t"quote"\\\x00\x1b[31m\x7f\x9b\u2028' + "long " * 32
    patch = f"--- /dev/null\n+++ b/a.txt\n@@ -0,0 +1,2 @@\n+\n+{raw}\n\\ No newline at end of file\n".encode()
    pick(binary, (b"j", "New 1"), data=patch, size=(36, 8),
         expected=dict(path="b/a.txt", kind="added", oldLine=None, newLine=1, text=""))
    pick(binary, (b"G", "Select a line"), (b"\rk", "New 2"), data=patch, size=(36, 8),
         expected=dict(path="b/a.txt", kind="added", oldLine=None, newLine=2, text=raw))
    for key in (b"q", b"\x03", b"\x1b"):
        pick(binary, old, (b"\x1b[O\r", "Old 1"), finish=key)
    pick(binary, old, ((31, 8), "Grow"), (b"\r", "Grow"), ((36, 5), "Grow"),
         (b"\r", "Grow"), ((36, 8), "Old 1"), finish=b"q")
    print("PASS changes --pick JSON, focus, resize, cancellation and terminal cleanup")


def interactive(binary, quit_key):
    master, slave = pty.openpty()
    full = bytearray()

    def resize(w, h):
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", h, w, 0, 0))

    try:
        resize(88, 18)
        with subprocess.Popen(attached([binary]), stdin=subprocess.PIPE, stdout=slave, stderr=slave,
                              start_new_session=True, env=dict(os.environ, NO_COLOR="1")) as child:
            try:
                child.stdin.write(PATCH)
                child.stdin.close()
                wait_for = terminal_reader(master, child, full)
                wait_for("Changes")
                wait_for("Hunk 1/3")
                wait_for(FIRST)
                wait_for("海辺へ")
                wait_for("Quit")
                assert not termios.tcgetattr(slave)[3] & (termios.ECHO | termios.ICANON)
                os.write(master, b"s\x1b[I")
                wait_for("Split")
                wait_for("Hunk 1/3")
                wait_for("old label")
                wait_for("海辺へ")
                wait_for("Quit")
                # Request a full repaint on focus-in, since the diff might
                # otherwise only carry one changed digit in the title.
                os.write(master, b"\x1b[200~qnp\x1b[201~n\x1b[I")
                wait_for("Hunk 2/3")
                wait_for("second")
                wait_for("Quit")
                resize(20, 6)
                wait_for("@@ -12")
                resize(98, 20)
                wait_for("Split")
                wait_for("Hunk 2/3")
                wait_for(FIRST)
                wait_for("Quit")
                os.write(master, b"n\x1b[C\x1b[I")
                wait_for("+8 cols")
                wait_for("Hunk 3/3")
                wait_for(SECOND)
                wait_for("Quit")
                os.write(master, b"0\x1b[I")
                wait_for("the end")
                wait_for("Quit")
                os.write(master, b"p\x1b[I")
                wait_for("Hunk 2/3")
                wait_for("first")
                os.write(master, quit_key)
                wait_for("\x1b[?1049l")
                assert child.wait(timeout=6) == 0
            finally:
                if child.poll() is None:
                    child.kill()
        assert b"\x1b[31m" not in full
        assert not any(c in full for c in (b"38;2;", b"48;2;", b"38;5;", b"48;5;"))
        print("PASS changes hunk navigation, Japanese, resize, monochrome and", repr(quit_key))
    finally:
        os.close(master)
        os.close(slave)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("binary", type=Path, nargs="?", default=Path("zig-out/bin/changes"))
    args = parser.parse_args()
    check(args.binary)
    check_pick(args.binary)
    for key in (b"q", b"\x03", b"\x1b"):
        interactive(args.binary, key)
