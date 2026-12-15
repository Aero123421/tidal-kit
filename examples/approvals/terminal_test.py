"""Linux PTY integration check. Run with python3 examples/approvals/terminal_test.py."""
import fcntl
import json
import os
from pathlib import Path
import pty
import select
import struct
import subprocess
import termios
import time


def attach_terminal():
    os.setsid()
    fcntl.ioctl(2, termios.TIOCSCTTY, 0)


def wait_for(fd, token):
    data = b""
    deadline = time.monotonic() + 5
    while token not in data:
        if not select.select([fd], [], [], max(0, deadline - time.monotonic()))[0]:
            raise TimeoutError(token, data[-250:])
        chunk = os.read(fd, 65536)
        if not chunk:
            raise EOFError(token)
        data += chunk


def run():
    master, slave = pty.openpty()
    try:
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 19, 100, 0, 0))
        original = termios.tcgetattr(slave)
        cli = Path(__file__).resolve().parent.parent / "approvals.mjs"
        with subprocess.Popen(
            ["node", cli, "--events", "-"], stderr=slave, stdin=subprocess.PIPE,
            stdout=subprocess.PIPE, preexec_fn=attach_terminal,
        ) as app:
            try:
                wait_for(master, b"Waiting for requests")
                for number, key, choice in [(1, b"a", b"allow"), (2, b"d", b"deny")]:
                    item = {"type": "request", "id": str(number), "action": "Change", "text": "New title"}
                    app.stdin.write(json.dumps(item).encode() + b"\n")
                    app.stdin.flush()
                    wait_for(master, b"New title")
                    os.write(master, key)
                    wait_for(master, b"Enter " + choice)
                    if number == 1:
                        # Blur cancels the painted Allow prompt. A fresh D
                        # in that same read must not arm Deny in the background.
                        os.write(master, b"\x1b[Od")
                        wait_for(master, b"A allow")
                        # Neither a background Enter nor Enter on return
                        # may decide the request. Require a new choice.
                        os.write(master, b"\r\x1b[I\ra")
                        wait_for(master, b"Enter allow")
                        assert not select.select([app.stdout], [], [], 0)[0]
                    os.write(master, b"\r")
                    wait_for(master, b"Waiting for requests")
                    assert select.select([app.stdout], [], [], 3)[0]
                    assert json.loads(app.stdout.readline()) == {"id": str(number), "decision": choice.decode()}
                # A producer awaiting input should never prevent an early exit.
                os.write(master, b"q")
                assert app.wait(timeout=5) == 2
                assert app.stdout.read() == b""
                assert termios.tcgetattr(slave) == original
            finally:
                if app.poll() is None:
                    os.killpg(app.pid, 9)
    finally:
        os.close(master)
        os.close(slave)


if __name__ == "__main__":
    run()
