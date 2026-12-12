"""Interact with an external, installed --embed template under a Linux PTY."""
import fcntl
from hashlib import sha256
import json
import os
from pathlib import Path
import pty
import select
import struct
import subprocess
import sys
import termios
import time

png = Path(__file__).resolve().parents[1] / "examples/review/desktop.png"
master, slave = pty.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 30, 120, 0, 0))
original = termios.tcgetattr(slave)
env = dict(os.environ, TERM="xterm-256color", COLORTERM="truecolor")
for name in ("KITTY_WINDOW_ID", "WEZTERM_PANE", "TERM_PROGRAM", "NO_COLOR"):
    env.pop(name, None)
proc = subprocess.Popen(["node", "main.js", png], cwd=sys.argv[1], env=env,
                        stdin=slave, stdout=slave, stderr=subprocess.PIPE)
data = bytearray()


def until(token):
    start = time.monotonic()
    while token not in data:
        if time.monotonic() - start > 8:
            raise AssertionError((token, proc.poll(), data[-128:]))
        if select.select([master], [], [], .1)[0]:
            data.extend(os.read(master, 65536))


try:
    until(b"desktop.png")
    until("▀".encode())
    os.write(master, b":\x1b[200~" + "見出しを変更".encode() + b"\x1b[201~q\r")
    until("見出しを変更q".encode())
    os.write(master, b"q")
    until(b"\x1b[?1049l")
    until(b'"}\r\n')
    proc.wait(timeout=3)
    assert proc.returncode == 0, proc.stderr.read()[:256]
    note = json.loads(data[data.rindex(b'{"text"'):])
    assert note == {"image": 1, "text": "見出しを変更q", "sha256": sha256(png.read_bytes()).hexdigest()}
    assert termios.tcgetattr(slave) == original
    print("PASS installed --embed PTY, note, original digest, terminal restore")
finally:
    if proc.poll() is None:
        proc.kill()
    proc.wait()
    proc.stderr.close()
    os.close(slave)
    os.close(master)
