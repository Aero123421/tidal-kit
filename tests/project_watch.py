"""Check save, build failure, recovery and shutdown with redirected output on POSIX."""
import fcntl
import os
from pathlib import Path
import pty
import select
import struct
import termios
import signal
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, str(Path(__file__).resolve().parent))
from project_commands import CLI, invoke


def until(process, log, marker):
    start = time.monotonic()
    while marker not in log.read_bytes():
        if process.poll() is not None or time.monotonic() - start >= 15:
            raise AssertionError((process.poll(), marker, log.read_bytes()[-400:]))
        time.sleep(.05)


def fit(app):
    master, slave = pty.openpty()

    def resize(cols, rows):
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))

    def expect(marker):
        deadline = time.monotonic() + 15
        data = b""
        while marker not in data:
            if time.monotonic() > deadline:
                raise AssertionError((marker, data[-200:]))
            if select.select([master], [], [], .1)[0]:
                data += os.read(master, 65536)
        return data

    settings = termios.tcgetattr(slave)
    try:
        resize(39, 5)
        with subprocess.Popen([*CLI, "dev", "--fit"], cwd=app, stdin=slave, stdout=slave, stderr=slave,
                              env=dict(os.environ, TERM="xterm-256color")) as process:
            try:
                first = expect(b"39x4   Ctrl+C stop")
                assert "カウント".encode() in first
                resize(11, 3)
                assert b"Enter Esc" in expect(b"11x2  ^C")
                resize(1, 2)
                assert b"0" in expect(b"0\r\n")
                resize(39, 5)
                assert "カウント".encode() in expect(b"39x4   Ctrl+C stop")
                process.send_signal(signal.SIGINT)
                assert process.wait(timeout=4) == 130
            finally:
                if process.poll() is None:
                    process.kill()
        assert termios.tcgetattr(slave) == settings
    finally:
        os.close(slave)
        os.close(master)
    print("PASS fit preview on four terminal sizes, including 1x2, with unchanged termios")


def check(prefix):
    with tempfile.TemporaryDirectory(prefix="tidal watch ") as directory:
        base = Path(directory)
        invoke(base, "new", "python", "app", "--prefix", prefix)
        app = base / "app"
        fit(app)
        invoke(app, "dev", "--fit", status=1)
        source = app / "counter.py"
        original = source.read_text(encoding="utf-8")
        expected = invoke(app, "inspect")
        assert "カウント".encode() in expected
        preview = app / "preview.txt"
        errors = app / "diagnostics.txt"
        with preview.open("wb") as out, errors.open("wb") as err:
            process = subprocess.Popen([*CLI, "dev"], cwd=app, stdin=subprocess.DEVNULL, stdout=out, stderr=err)
            try:
                until(process, preview, expected)
                source.write_text("invalid syntax!\n", encoding="utf-8")
                until(process, errors, b"Preview failed")
                assert preview.read_bytes() == expected
                # Simulate an editor replacing the inode rather than overwriting it.
                save = source.with_suffix(".tmp")
                save.write_text(original.replace("カウント", "トウロク"), encoding="utf-8")
                save.replace(source)
                changed = expected.replace("カウント".encode(), "トウロク".encode())
                until(process, preview, changed)
                # Writing frames and diagnostics inside the app must not retrigger a build.
                time.sleep(1.2)
                assert preview.read_bytes() == expected + changed
                process.send_signal(signal.SIGINT)
                assert process.wait(timeout=5) == 130
            finally:
                if process.poll() is None:
                    process.kill()
                    process.wait()
        print("PASS redirected watch, invalid edit, atomic save, recovery and interrupt")


if __name__ == "__main__":
    check(Path(sys.argv[1] if len(sys.argv) > 1 else "zig-out").resolve(strict=True))
