"""Check save, build failure, recovery and shutdown with redirected output on POSIX."""
from pathlib import Path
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


def check(prefix):
    with tempfile.TemporaryDirectory(prefix="tidal watch ") as directory:
        base = Path(directory)
        invoke(base, "new", "python", "app", "--prefix", prefix)
        app = base / "app"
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
