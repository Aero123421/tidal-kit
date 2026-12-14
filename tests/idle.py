"""Measure terminal silence and Linux process CPU ticks while the demo is paused."""
import fcntl
import os
from pathlib import Path
import pty
import select
import struct
import subprocess
import termios
import time

root = Path(__file__).resolve().parents[1]
master, slave = pty.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 36, 120, 0, 0))
before = termios.tcgetattr(slave)
p = subprocess.Popen(["sh", str(root / "demo.sh")], stdin=slave, stdout=slave, stderr=slave,
                     env={**os.environ, "NO_COLOR": "", "COLORTERM": "truecolor",
                          "TIDAL_REDUCED_MOTION": "0", "REDUCE_MOTION": "0"})

def read(seconds, until=None):
    buf = bytearray()
    end = time.monotonic() + seconds
    # The child can exit before we are scheduled to read the last packet.
    # We still hold the slave for the termios comparison, so use the deadline.
    while time.monotonic() < end:
        if select.select([master], [], [], max(0, end - time.monotonic()))[0]:
            buf.extend(os.read(master, 65536))
            if until and until in buf:
                return buf
    assert not until or until in buf, (until, p.poll(), bytes(buf[-160:]))
    return buf

def ticks():
    fields = Path(f"/proc/{p.pid}/stat").read_text().split()
    return sum(map(int, fields[13:15]))

try:
    read(5, b"Wave probe")
    os.write(master, b" ")
    read(5, b"HOLD")
    read(.25)
    first = ticks()
    t = time.monotonic()
    data = read(5)
    duration = time.monotonic() - t
    cpu = ticks() - first
    hz = os.sysconf("SC_CLK_TCK")
    print(f"paused_demo seconds={duration:.3f} output_bytes={len(data)} cpu_ticks={cpu} ticks_per_sec={hz}")
    assert duration >= 5 and p.poll() is None and not data
    os.write(master, b"\x03")
    read(3, b"\x1b[?1049l")
    assert p.wait(timeout=3) == 0 and termios.tcgetattr(slave) == before
finally:
    if p.poll() is None:
        p.kill()
        p.wait()
    os.close(master)
    os.close(slave)
