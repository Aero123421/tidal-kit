"""Check save, build failure, recovery and shutdown with redirected output on POSIX."""
import fcntl
import os
from pathlib import Path
import pty
import py_compile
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
                resize(11, 2)
                expect(b"11x1  ^C")
                resize(11, 1)
                single = expect(b"0          \r")
                assert b"\n" not in single and b"^C" not in single
                resize(11, 2)
                assert b"0          \r\n" in expect(b"11x1  ^C")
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
    print("PASS fit preview including one-row resizes and 1x2, with unchanged termios")


def helper_edits(app):
    # Import an existing timestamp-based cache. All edits below have equal
    # length and fall within the same second, even on a slow CI runner.
    helper = app / "settings_local.py"
    source = app / "counter.py"
    source.write_text("import settings_local\n" + source.read_text(encoding="utf-8").replace(
        "self.count = 0", "self.count = settings_local.initial"), encoding="utf-8")

    def save(value):
        helper.write_text(f"initial = {value}\n", encoding="utf-8")
        stamp = 1_730_400_000_000_000_000 + value * 100_000_000
        os.utime(helper, ns=(stamp, stamp))

    save(1)
    py_compile.compile(str(helper), doraise=True, invalidation_mode=py_compile.PycInvalidationMode.TIMESTAMP)
    save(2)
    args = ["--size", "1", "1"]
    assert invoke(app, "inspect", *args) == b"2\n"
    with subprocess.Popen([*CLI, "dev", *args], cwd=app, stdin=subprocess.DEVNULL,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE) as process:
        try:
            for value in (2, 3):
                if value == 3:
                    save(value)
                assert select.select([process.stdout], [], [], 15)[0]
                assert process.stdout.readline() == f"{value}\n".encode()
            process.stdout.close()
            save(4)
            assert process.wait(timeout=15) == 1
            errors = process.stderr.read()
            assert b"Preview failed" not in errors and b"Exception ignored" not in errors, errors
        finally:
            if process.poll() is None:
                process.kill()
    print("PASS same-second Python helper saves and closed preview pipe")


def input_edits(app):
    # A custom app reads a caller-relative fixture outside the project.
    (app / "counter.py").write_text(
        "import sys\nassert sys.argv[1:] == ['--snapshot', '--label', 'Demo title']\n"
        "print(sys.argv[-1], sys.stdin.read().strip())\n", encoding="utf-8")
    base = app.parent
    sample = base / "example data.bin"
    sample.write_bytes(b"first\n")
    frame = app / "preview.txt"
    errors = app / "errors.txt"
    args = [*CLI, "dev", app.name, "--stdin-file", sample.name, "--", "--label", "Demo title"]
    with frame.open("wb") as out, errors.open("wb") as err:
        with subprocess.Popen(args, cwd=base, stdout=out, stderr=err) as process:
            try:
                until(process, frame, b"Demo title first\n")
                sample.unlink()
                until(process, errors, b"Preview failed")
                sample.write_bytes(b"next\n")
                until(process, frame, b"Demo title next\n")
                replacement = base / "replacement"
                replacement.write_bytes(b"last\n")
                replacement.replace(sample)
                until(process, frame, b"Demo title last\n")
                time.sleep(.75)
                assert frame.read_bytes() == b"Demo title first\nDemo title next\nDemo title last\n"
                process.send_signal(signal.SIGINT)
                assert process.wait(timeout=5) == 130
            finally:
                if process.poll() is None:
                    process.kill()
    with sample.open("ab") as same_file:
        result = subprocess.run(args, cwd=base, stdout=same_file, stderr=subprocess.PIPE, timeout=5)
        assert result.returncode == 1 and b"output" in result.stderr
    sample.unlink()
    os.mkfifo(sample)
    result = subprocess.run(args, cwd=base, capture_output=True, timeout=5)
    assert result.returncode == 1 and b"regular file" in result.stderr
    print("PASS preview arguments, stdin edits, recovery, FIFO and output conflicts")


def file_arguments(app):
    # The input path belongs to the app. It may be missing on the first build
    # and may refer to a sibling directory outside the source tree.
    (app / "counter.py").write_text(
        "import sys\nfrom pathlib import Path\n"
        "print(Path(sys.argv[-1]).read_text(encoding='utf-8').strip())\n", encoding="utf-8")
    base = app.parent
    for name in ("路線.csv", "image.png", "../review sample.bin"):
        sample = app / name
        frame, errors = app / "preview.txt", app / "diagnostics.txt"
        with frame.open("wb") as out, errors.open("wb") as err:
            args = [*CLI, "dev", app.name, "--", name]
            with subprocess.Popen(args, cwd=base, stdin=subprocess.DEVNULL, stdout=out, stderr=err) as process:
                try:
                    until(process, errors, b"Preview failed")
                    sample.write_bytes(b"first")
                    until(process, frame, b"first\n")
                    tmp = base / "replacement"
                    tmp.write_bytes(b"later")
                    tmp.replace(sample)
                    until(process, frame, b"later\n")
                    process.send_signal(signal.SIGINT)
                    assert process.wait(timeout=5) == 130
                    assert frame.read_bytes() == b"first\nlater\n"
                finally:
                    if process.poll() is None:
                        process.kill()
    print("PASS create and replace app file arguments inside and outside the project")


def interrupted_previews():
    """Change one input during rendering, then leave the watcher idle."""
    from types import SimpleNamespace
    from unittest.mock import Mock, patch

    with patch.object(sys, "path", [str(Path(CLI[-1]).parent / "tools"), *sys.path]):
        import projects

    for fit in (False, True):
        args = SimpleNamespace(fit=fit, size=None, stdin_file=None, forwarded=[])
        app = Mock(path=Path("app"))
        source = 1
        app.changes.side_effect = lambda: [source]
        app.build.side_effect = lambda folder: source
        bounds = (40, 6)
        size = Mock(return_value=bounds)

        def preview(command, area, options):
            nonlocal source
            assert command == source
            assert area == ((40, 5) if fit else None)
            if app.preview.call_count == 1:
                if fit:
                    # Different at presentation, back to the original size
                    # by the next poll. Reuse the build, retry the frame.
                    size.side_effect = [(40, 8)] + [bounds] * 32
                else:
                    source += 1  # An editor saved while this preview ran.
                return "stale\n"
            return "current\n"

        app.preview.side_effect = preview
        # Bound the watch loop even when the retry never arrives.
        clock = Mock()
        clock.sleep.side_effect = [None] * 8
        with patch.object(sys.stdout, "isatty", return_value=True), \
                patch.object(projects, "time", clock), \
                patch.object(projects, "terminal_size", size), \
                patch.object(projects, "show_preview") as show:
            try:
                projects.watch(app, args)
            except StopIteration:
                pass
        show.assert_called_once_with(app.path, "current\n", bounds if fit else None)
        assert app.build.call_count == (1 if fit else 2)
        assert app.preview.call_count == 2
    print("PASS save during preview and round-trip resize retry without stale frames")


def check(prefix):
    interrupted_previews()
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
        helper_edits(app)
        input_edits(app)
        file_arguments(app)


if __name__ == "__main__":
    check(Path(sys.argv[1] if len(sys.argv) > 1 else "zig-out").resolve(strict=True))
