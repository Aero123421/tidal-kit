"""Exercise POSIX job control with a private session and no real shell or display."""
import argparse
import os
from pathlib import Path
import signal
import subprocess
import sys
import time

if os.name == "posix":
    import fcntl
    import pty
    import select
    import termios
    import struct

ROOT = Path(__file__).resolve().parents[1]
TIMEOUT = 5
LEAVE = b"\x1b[?1049l"
# Compose anchors the IME at the insertion point after painting each frame.
# Wait for the actual editor state even if the hints use separate styles.
EMPTY_CURSOR = b"\x1b[0m\x1b[2;2H"
DRAFT_CURSOR = b"\x1b[0m\x1b[2;7H"


def check(condition, detail):
    if not condition:
        raise AssertionError(detail)


def stopped(proc, expected):
    end = time.monotonic() + TIMEOUT
    while time.monotonic() < end:
        pid, status = os.waitpid(proc.pid, os.WNOHANG | os.WUNTRACED)
        if pid:
            if not os.WIFSTOPPED(status):
                proc.returncode = os.waitstatus_to_exitcode(status)
                raise AssertionError((status, proc.stderr.read()))
            check(os.WSTOPSIG(status) == expected, (status, expected))
            return
        time.sleep(0.01)
    raise TimeoutError(f"Job did not stop on {expected}")


def read(master, marker):
    data = bytearray()
    end = time.monotonic() + TIMEOUT
    while marker not in data:
        if not select.select([master], [], [], max(0, end - time.monotonic()))[0]:
            raise TimeoutError((marker, data[-160:]))
        data.extend(os.read(master, 8192))
    return data


def exercise(exe, master, slave, case, private=False):
    before = termios.tcgetattr(slave)
    shell = os.getpgrp()
    background = case in ("background", "background-ignore")

    def launch():
        if case == "detached":
            os.setsid()
        else:
            os.setpgrp()
        signal.signal(signal.SIGTSTP, signal.SIG_IGN if case == "ignored" else signal.SIG_DFL)
        signal.signal(signal.SIGCONT, signal.SIG_DFL)
        if case != "detached" and not background:
            os.tcsetpgrp(0, os.getpgrp())
        if case != "background-ignore":
            signal.signal(signal.SIGTTOU, signal.SIG_DFL)

    with subprocess.Popen([exe], stdin=slave, stdout=subprocess.PIPE if private else slave,
                          stderr=subprocess.PIPE, preexec_fn=launch) as proc:
        try:
            if case == "startup":
                end = time.monotonic() + TIMEOUT
                while termios.tcgetattr(slave)[3] & termios.ICANON:
                    check(proc.poll() is None and time.monotonic() < end, "Raw setup failed")
                    time.sleep(.005)
                os.write(master, b"\x03")
                check(proc.wait(timeout=TIMEOUT) == 0, "Ctrl+C failed during VT setup")
                check(not select.select([master], [], [], 0)[0], "Unexpected output during stall")
            elif background:
                check(proc.wait(timeout=TIMEOUT) != 0, "Background job opened terminal")
                check(b"NotForeground" in proc.stderr.read(), "Unexpected startup error")
                check(not select.select([master], [], [], 0)[0], "Background job wrote to shell")
            else:
                read(master, EMPTY_CURSOR)
                os.write(master, b"draft")
                read(master, DRAFT_CURSOR)
                if case == "ignored":
                    proc.send_signal(signal.SIGTSTP)
                elif case != "detached":
                    sig = signal.SIGSTOP if case == "forced" else signal.SIGTSTP
                    proc.send_signal(sig)
                    stopped(proc, sig)
                    os.tcsetpgrp(slave, shell)
                    if sig == signal.SIGSTOP:
                        # An uncatchable stop gives the app no cleanup turn.
                        termios.tcsetattr(slave, termios.TCSANOW, before)
                    else:
                        check(b"\x1b[?25h" in read(master, LEAVE), "Cursor not restored")
                        check(termios.tcgetattr(slave) == before, "Raw shell at stop")
                    if case == "cancel":
                        proc.send_signal(signal.SIGTERM)
                        proc.send_signal(signal.SIGCONT)
                        check(proc.wait(timeout=TIMEOUT) == 0, "Cancelled job did not exit")
                        check(termios.tcgetattr(slave) == before, "Changed shell settings on exit")
                        check(not select.select([master], [], [], 0)[0], "Re-entered tty on exit")
                        return
                    if case == "background-resume":
                        proc.send_signal(signal.SIGCONT)
                        stopped(proc, signal.SIGSTOP)
                        check(termios.tcgetattr(slave) == before, "Raw shell after bg")
                        check(not select.select([master], [], [], 0)[0], "bg wrote to shell")
                    os.tcsetpgrp(slave, proc.pid)
                    proc.send_signal(signal.SIGCONT)
                    frame = read(master, DRAFT_CURSOR)
                    check(b"\x1b[?1049h" in frame and b"Compose" in frame and b"draft" in frame,
                          "Missing full repaint on fg")
                    check(not termios.tcgetattr(slave)[3] & (termios.ICANON | termios.ECHO),
                          "Terminal not raw on fg")
                os.write(master, b"X\x1a!")  # Ctrl+Z is still editor undo.
                read(master, b"!")
                os.write(master, b"\x13")
                check(proc.wait(timeout=TIMEOUT) == 0, proc.returncode)
                output = read(master, LEAVE if private else LEAVE + b"draft!")
                result = proc.stdout.read() if private else output.split(LEAVE)[1]
                check(result == b"draft!", result)
            check(termios.tcgetattr(slave) == before, "Terminal settings changed on exit")
        finally:
            if proc.poll() is None:
                proc.kill()
                proc.wait(timeout=TIMEOUT)
            if case != "detached":
                os.tcsetpgrp(slave, shell)


def session(exe):
    check(os.getpid() == os.getsid(0) == os.getpgrp(), "Need an isolated session")
    signal.signal(signal.SIGTTOU, signal.SIG_IGN)
    signal.signal(signal.SIGHUP, signal.SIG_IGN)
    master, slave = pty.openpty()
    try:
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 8, 60, 0, 0))
        exercise(exe, master, slave, "detached")
        fcntl.ioctl(slave, termios.TIOCSCTTY, 0)
        for private in [False, True]:
            if sys.platform.startswith("linux"):
                flags = fcntl.fcntl(slave, fcntl.F_GETFL)
                termios.tcflow(slave, termios.TCOOFF)
                try:
                    exercise(exe, master, slave, "startup", private)
                finally:
                    termios.tcflow(slave, termios.TCOON)
                check(fcntl.fcntl(slave, fcntl.F_GETFL) == flags, "TTY file flags changed")
            for case in ("background", "background-ignore", "suspend", "background-resume",
                         "forced", "cancel", "ignored"):
                exercise(exe, master, slave, case, private)
        print("PASS detached PTY, foreground checks, suspend, bg, fg, SIGSTOP, cancellation, "
              "inherited signal ignores and Ctrl+Z on stdio and /dev/tty")
    finally:
        os.close(slave)
        os.close(master)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prefix", type=Path, default=ROOT / "zig-out")
    parser.add_argument("--session", action="store_true", help=argparse.SUPPRESS)
    args = parser.parse_args()
    if os.name != "posix":
        print("SKIP POSIX job control")
    elif args.session:
        session(args.prefix.resolve() / "bin/compose")
    else:
        subprocess.run([sys.executable, "-I", __file__, "--session", "--prefix", args.prefix],
                       start_new_session=True, stdin=subprocess.DEVNULL, timeout=60, check=True)
