"""Optional POSIX smoke test. Run with python3 test-session.py [demo.mjs]."""
import fcntl
import os
import pty
import select
import signal
import struct
import subprocess
import sys
import termios
import time


def resize(fd, width, height):
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", height, width, 0, 0))


def read(fd, duration=0.18):
    end = time.monotonic() + duration
    data = bytearray()
    while time.monotonic() < end:
        if select.select([fd], [], [], 0.015)[0]:
            data.extend(os.read(fd, 65536))
    return bytes(data)


def test(program):
    master, tty = pty.openpty()
    resize(tty, 96, 23)
    previous = termios.tcgetattr(tty)
    child = subprocess.Popen(["node", program], stdin=tty, stdout=tty, stderr=tty)
    try:
        start = read(master, 0.75)
        assert b"\x1b[?1049h" in start and b"\x1b[?1049l" not in start, start[-1200:]
        if program.endswith("demo.mjs"):
            assert b"1,000,000 records" in start and b"0528624" in start
            os.write(master, b"\x1b[F")
            assert b"1000000" in read(master)
            os.write(master, b"\x1b[200~q\x1b[201~")
            read(master)
            assert child.poll() is None
            resize(tty, 40, 9)
            child.send_signal(signal.SIGWINCH)
            assert b"minimum" in read(master)
            resize(tty, 105, 25)
            child.send_signal(signal.SIGWINCH)
            assert b"1000000" in read(master)
        else:
            assert b"40%" in start
            os.write(master, b"\x1b[C")
            assert b"5" in read(master)
        os.write(master, b"q")
        end = read(master, 0.4)
        assert child.wait(timeout=1) == 0 and b"\x1b[?1049l" in end, end[-1200:]
        assert termios.tcgetattr(tty) == previous
        print("PASS", program)
    finally:
        if child.poll() is None:
            child.kill()
            child.wait()
        os.close(tty)
        os.close(master)


test(sys.argv[1] if len(sys.argv) > 1 else "demo.mjs")
