"""Optional POSIX smoke test. Run with python3 test-session.py [demo.mjs]."""
import fcntl
import os
import pty
import re
import select
import signal
import struct
import subprocess
import sys
import termios
import time


def resize(fd, width, height):
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", height, width, 0, 0))


ENTER, LEAVE = b"\x1b[?1049h", b"\x1b[?1049l"


def read_until(fd, child, *markers, timeout=5):
    """Wait for the actual frame, including markers split across PTY reads."""
    end = time.monotonic() + timeout
    data = bytearray()
    while (remaining := end - time.monotonic()) > 0:
        if not select.select([fd], [], [], min(remaining, 0.1))[0]:
            if child.poll() is not None:
                break
            continue
        chunk = os.read(fd, 65536)
        if not chunk:
            break
        data.extend(chunk)
        if LEAVE not in markers and LEAVE in data:
            raise AssertionError(f"early exit while waiting for {markers!r}: {data[-1200:]!r}")
        if all(marker in data if isinstance(marker, bytes) else marker.search(data)
               for marker in markers):
            return
        if len(data) > 4 * 1024 * 1024:
            break
    raise AssertionError(f"missing {markers!r}, exit={child.poll()}: {data[-1200:]!r}")


def test(program):
    master, tty = pty.openpty()
    resize(tty, 96, 23)
    previous = termios.tcgetattr(tty)
    child = subprocess.Popen(["node", program], stdin=tty, stdout=tty, stderr=tty)
    try:
        if program.endswith("demo.mjs"):
            read_until(master, child, ENTER, b"1,000,000 records", b"0528624")
            os.write(master, b"\x1b[F")
            read_until(master, child, b"1000000")
            # A pasted q must leave the demo alive for the resize and Home.
            os.write(master, b"\x1b[200~q\x1b[201~")
            resize(tty, 40, 9)
            child.send_signal(signal.SIGWINCH)
            read_until(master, child, b"minimum")
            resize(tty, 105, 25)
            child.send_signal(signal.SIGWINCH)
            read_until(master, child, b"1000000")
            os.write(master, b"\x1b[H")
            read_until(master, child, b"0000001")
        else:
            read_until(master, child, ENTER, b"40%")
            os.write(master, b"\x1b[C")
            # Only the changed digit in 45% is painted. Ignore CSI parameters.
            read_until(master, child, re.compile(rb"\x1b\[3;93H(?:\x1b\[[0-9;]*m)*5"))
        os.write(master, b"q")
        read_until(master, child, LEAVE)
        code = child.wait(timeout=5)
        if code:
            raise AssertionError(f"{program} exited with {code}")
        if termios.tcgetattr(tty) != previous:
            raise AssertionError("React demo did not restore terminal settings")
        print("PASS", program)
    finally:
        if child.poll() is None:
            child.kill()
            child.wait()
        os.close(tty)
        os.close(master)


test(sys.argv[1] if len(sys.argv) > 1 else "demo.mjs")
