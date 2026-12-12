"""Run the actual JS review CLI on a PTY. No terminal or remote agent needed."""
import base64
import fcntl
import json
import os
from pathlib import Path
import pty
import select
import struct
import subprocess
import tempfile
import termios
import time

ROOT = Path(__file__).resolve().parents[1]
APC = b"\x1b_G"
END = b"\x1b[?2026l"
TINY = base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAYAAAD0In+KAAAAEUlEQVR4nGPgFlP8z8nJyQAABw0BXVapxQQAAAAASUVORK5CYII=")


def exercise(mode, path):
    log = path / "session.jsonl"
    log.write_bytes(b"")
    image = path / "tiny.png"
    image.write_bytes(TINY)
    master, slave = pty.openpty()
    before = termios.tcgetattr(slave)
    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 33, 120, 0, 0))
    env = {**os.environ, "TERM": "xterm-256color", "COLORTERM": "truecolor"}
    env.pop("NO_COLOR", None)
    proc = subprocess.Popen(
        ["node", "bindings/js/cli.js", "review", mode, "--events", log, "bench/signal.png", image],
        cwd=ROOT, env=env, stdin=slave, stdout=slave, stderr=subprocess.PIPE,
    )

    def capture(until):
        data = bytearray()
        deadline = time.monotonic() + 7
        while time.monotonic() < deadline:
            if select.select([master], [], [], 0.10)[0]:
                data.extend(os.read(master, 65536))
            elif until in data:
                return bytes(data)
            elif proc.poll() is not None:
                break
        raise AssertionError((mode, until, len(data), data[-110:], proc.poll()))

    def append(text, ref=None):
        with log.open("ab") as stream:
            event = {"agent": "Browser", "text": text, "image": ref}
            stream.write(json.dumps(event, ensure_ascii=False).encode() + b"\n")

    try:
        kitty = mode == "--kitty"
        first = capture(END if kitty else b"800")
        assert (b"Kitty graphics" if kitty else b"Cell preview") in first
        assert b"Image 1" not in first and b"Image 2" not in first
        if kitty:
            assert first.count(APC + b"a=T") == 24 and b"o=z" in first
        else:
            assert APC not in first
        # A split record, an oversized line and a malformed record must not
        # interfere with the next update. File names in JSON are not selectors.
        with log.open("ab") as f:
            f.write(b"x" * 9000 + b"\n{}bad\n" + b'{"agent":"Bot","text":"')
        with log.open("ab") as f:
            f.write("確認中".encode() + b'"}\n')
        append("loaded", "tiny.png")
        text = capture(b"loaded")
        assert "確認中".encode() in text and APC not in text
        append("second", 2)
        changed = capture(END if kitty else b"second")
        assert (APC + b"a=T" in changed) == kitty
        if kitty:
            assert changed.count(APC + b"a=d") == 24
        os.write(master, b"\x1b[D")
        pinned = capture(END if kitty else b"Pinned")
        assert b"Pinned" in pinned
        append("staying", 2)
        assert APC not in capture(b"staying")
        os.write(master, b"f")
        resumed = capture(END if kitty else b"Following")
        assert b"Following" in resumed
        os.write(master, b"c")
        pair = capture(END if kitty else b"signal")
        if kitty:
            assert pair.count(APC + b"a=T") >= 2
        os.write(master, b"z")
        if kitty:
            assert APC + b"a=d" in capture(END)
        else:
            assert APC not in capture(b"\x1b[")
        os.write(master, b"q")
        tail = capture(b"\x1b[?1049l")
        assert (APC + b"a=d" in tail) == kitty
        assert proc.wait(timeout=4) == 0
        assert termios.tcgetattr(slave) == before
        print("PASS review", mode, "stream, image switching, pin, zoom and cleanup")
    finally:
        if proc.poll() is None:
            proc.kill()
        proc.wait()
        error = proc.stderr.read()
        if error:
            print(error[:500])
        proc.stderr.close()
        os.close(master)
        os.close(slave)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as name:
        for flag in ("--kitty", "--cells"):
            exercise(flag, Path(name))
