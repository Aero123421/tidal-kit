"""Linux PTY tests against the public Node session, never the parent terminal."""
import fcntl
import os
from pathlib import Path
import pty
import select
import signal
import struct
import subprocess
import sys
import termios
import time

ROOT = Path(__file__).resolve().parents[1]


def probe(action):
    master, slave = pty.openpty()
    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 38, 190, 0, 0))
    original = termios.tcgetattr(slave)
    env = dict(os.environ, TERM="xterm-256color", COLORTERM="truecolor")
    env.pop("NO_COLOR", None)
    block = action in ("stalled", "signal")
    proc = subprocess.Popen(["node", "examples/session.mjs", "--kitty" if block else "--cells"],
                            cwd=ROOT, env=env, stdin=slave, stdout=slave, stderr=subprocess.PIPE)
    try:
        data = bytearray()
        def until(token):
            deadline = time.monotonic() + 8
            while token not in data:
                if time.monotonic() > deadline or proc.poll() is not None:
                    raise AssertionError((token, proc.returncode, data[-100:]))
                if select.select([master], [], [], .1)[0]:
                    data.extend(os.read(master, 65536))
        if block:
            until(b"\x1b_Ga=T")
            time.sleep(.08)  # Leave the real PTY queue full.
            start = time.monotonic()
            if action == "stalled":
                os.write(master, b"q")
            else:
                proc.send_signal(signal.SIGTERM)
            proc.wait(timeout=2)
            print("PASS blocked reader",action,round((time.monotonic()-start)*1000),"ms")
        else:
            until(b"Sample replay")
            os.write(master, b"/\x1b[200~partial")
            until(b"Enter confirm")
            time.sleep(.66)
            os.write(master, b"\x03")
            until(b"\x1b[?1049l")
            proc.wait(timeout=3)
            print("PASS interrupted paste and mode cleanup")
        assert proc.returncode == 0, proc.stderr.read()[:350]
        assert termios.tcgetattr(slave) == original
    finally:
        if proc.poll() is None:
            proc.kill()
        proc.wait()
        proc.stderr.close()
        os.close(slave)
        os.close(master)


if __name__ == "__main__":
    if sys.platform == "linux" and os.path.isdir("/proc/self/fd"):
        for kind in ("stalled", "signal", "paste"):
            probe(kind)
    else:
        print("SKIP Linux procfs terminal tests")
