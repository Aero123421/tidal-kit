"""POSIX pipe + controlling TTY. Run after zig build apps, or supply a binary."""
import errno
import fcntl
import os
import pty
import select
import struct
import subprocess
import sys
import termios
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from tty_session import attached

command = sys.argv[1:] or ["zig-out/bin/stream"]


def attach():
    fcntl.ioctl(1, termios.TIOCSCTTY, 0)


def run(case):
    master, slave = pty.openpty()
    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 18, 98, 0, 0))
    # On Linux launch the viewer directly so /proc reports its CPU time,
    # not the Python session leader's. Darwin needs the cleanup wrapper.
    direct = sys.platform.startswith("linux")
    before = termios.tcgetattr(slave)
    child = subprocess.Popen(command if direct else attached(command), stdin=subprocess.PIPE,
                             stdout=slave, stderr=slave, start_new_session=True, bufsize=0,
                             preexec_fn=attach if direct else None)

    def read(until=None, seconds=5):
        deadline = time.monotonic() + seconds
        data = bytearray()
        while time.monotonic() < deadline:
            if not select.select([master], [], [], max(0, deadline - time.monotonic()))[0]:
                break
            data.extend(os.read(master, 65536))
            if until and until in data:
                break
        assert not until or until in data, (case, child.poll(), until, data[-500:])
        return data

    def check_idle():
        stat = Path(f"/proc/{child.pid}/stat")

        def ticks():
            return sum(map(int, stat.read_text().rsplit(")", 1)[1].split()[11:13]))

        start = ticks() if direct and stat.exists() else None
        assert not read(seconds=.5)
        if start is not None:
            used = ticks() - start
            assert used <= os.sysconf("SC_CLK_TCK") // 5 + 1, used

    try:
        read(b"quit")
        read(seconds=.05)
        if case == "eof":
            # A partial line is invisible until the delimiter or EOF.
            child.stdin.write(b"split-\xf0\x9f")
            assert not read(seconds=0.15)
            child.stdin.write(b"\x8c\x8a\r\n\x1b]2;injected\x07\nfinal")
            child.stdin.close()
            data = read(b"final")
            # ECH clears the two cells reserved for an emoji without moving
            # the cursor. Permit only that guard between prefix and scalar.
            wave = "🌊".encode()
            assert any(b"split-" + guard + wave in data for guard in (b"", b"\x1b[2X")), data
            assert data.count(wave) == 1 and b"injected" not in data, data
            assert b"\x1b]2;injected" not in data and b"\x07" not in data, data
            os.write(master, b"q")
        elif case == "long":
            child.stdin.write(("prefix " + "海" * 60 + " ER\x1b[31mROR\x1b[m reason\n").encode())
            first = read("…".encode())
            assert b"ERROR" not in first
            os.write(master, b"e")
            read(b"ERROR reason")
            os.write(master, b"0")
            read(b"prefix")
            os.write(master, b"\x1b[C")
            read(b"+8")
            os.write(master, b"\x1b[F")
            read(b"prefix")
            child.stdin.close()
            read(b"DON")  # LIVE and DONE share the final E in a delta frame.
            os.write(master, b"q")
        elif case == "focus":
            # Synchronize on a full focus-in repaint before losing focus.
            os.write(master, b"\x1b[I\x1b[O")
            read(b"quit")
            read(seconds=.05)
            # More than a pipe, one read buffer and the UI queue together.
            fd = child.stdin.fileno()
            os.set_blocking(fd, False)
            data = memoryview((b"x" * 255 + b"\n") * 8192 + b"last-record\n")
            deadline = time.monotonic() + 10
            while data:
                timeout = max(0, deadline - time.monotonic())
                assert select.select([], [fd], [], timeout)[1], len(data)
                data = data[os.write(fd, data[:65536]):]
            child.stdin.close()
            # Data ingestion must not require any terminal writes.
            check_idle()
            os.write(master, b"\x1b[I")
            result = read(b"last-record")
            assert b"DONE" in result and b"8193 lines" in result, result[-500:]
            os.write(master, b"q")
        elif case == "resume":
            os.write(master, b" ")
            read(b"HOLD")
            child.stdin.write(b"held\n" * 100 + b"last-record\n")
            child.stdin.close()
            read(seconds=.05)
            check_idle()
            # The producer has exited. Resume must deliver queued data
            # even though no more notifications can come from it.
            os.write(master, b" ")
            read(b"last-record")
            os.write(master, b"q")
        elif case == "pressure":
            os.write(master, b" ")
            read(b"HOLD")
            read(seconds=.05)
            # A stopped consumer must backpressure the sender. Never wait on
            # a full pipe in the test itself, and keep the writer open at quit.
            fd = child.stdin.fileno()
            os.set_blocking(fd, False)
            sent = 0
            while sent < 4 * 1024 * 1024 and select.select([], [fd], [], .2)[1]:
                sent += os.write(fd, b"x\n" * 2048)
            assert 256 < sent < 4 * 1024 * 1024, sent
            check_idle()
            os.write(master, b"\x03")
        else:
            check_idle()
            os.write(master, b"\x03")
        read(b"\x1b[?1049l")
        assert child.wait(timeout=5) == 0
        if direct:
            assert termios.tcgetattr(slave) == before
        print("PASS stream", case)
    finally:
        if child.poll() is None:
            child.kill()
            child.wait()
        child.stdin.close()
        os.close(master)
        os.close(slave)


def diagnostics():
    result = subprocess.run([*command, "--unknown"], input=b"private", capture_output=True, timeout=5)
    assert result.returncode != 0 and not result.stdout
    assert result.stderr.startswith(b"stream:") and b"--once" in result.stderr
    assert result.stderr.count(b"\n") == 1
    master, slave = pty.openpty()
    try:
        with Path(__file__).open("rb") as source:
            result = subprocess.run(attached(command), stdin=source, stdout=slave, stderr=subprocess.PIPE,
                                    start_new_session=True, timeout=5)
        assert result.returncode != 0 and result.stderr.startswith(b"stream:")
        assert b"--once" in result.stderr and b"pipe" in result.stderr
        assert result.stderr.count(b"\n") == 1
        # A revoked Darwin PTY is readable at EOF. Reject any actual
        # terminal output, including a single setup or teardown byte.
        if select.select([master], [], [], 0)[0]:
            try:
                assert os.read(master, 1) == b""
            except OSError as error:
                if sys.platform != "darwin" or error.errno != errno.EIO:
                    raise
    finally:
        os.close(master)
        os.close(slave)
    print("PASS stream diagnostics")


diagnostics()
for name in ("idle", "pressure", "resume", "focus", "eof", "long"):
    run(name)
