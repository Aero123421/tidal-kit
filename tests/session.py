"""POSIX lifecycle test. Run after zig build or pass a command as arguments."""
import os, pty, termios, fcntl, select, struct, subprocess, sys, time

m, d = pty.openpty()

def size(w, h):
    fcntl.ioctl(d, termios.TIOCSWINSZ, struct.pack("HHHH", h, w, 0, 0))

def read_until(s, timeout=3):
    limit = time.monotonic() + timeout
    data = bytearray()
    while s not in data and time.monotonic() < limit:
        if select.select([m], [], [], .02)[0]:
            data.extend(os.read(m, 65536))
    assert s in data, (s, bytes(data[-100:]))
    return data

size(120, 36)
before = termios.tcgetattr(d)
cmd = sys.argv[1:] or ["zig-out/bin/demo"]
p = subprocess.Popen(cmd, stdin=d, stdout=d, stderr=d,
                     env={**os.environ, 'NO_COLOR':'', 'COLORTERM':'truecolor'})
try:
    read_until(b'\x1b[?1049h')
    os.write(m, b'\x1b[200~\x03\x1b[201~')
    time.sleep(.15)
    assert p.poll() is None
    size(42, 12)
    time.sleep(.25)
    size(84, 26)
    time.sleep(.25)
    os.write(m, b'\x03')
    read_until(b'\x1b[?1049l')
    assert p.wait(timeout=3) == 0
    assert termios.tcgetattr(d) == before
    print('PASS', *cmd)
finally:
    if p.poll() is None:
        p.kill()
        p.wait()
    os.close(d)
    os.close(m)
