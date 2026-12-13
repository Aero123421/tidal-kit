"""Run a foreground command under a session leader that checks terminal cleanup."""
import fcntl
import signal
import subprocess
import sys
import termios
from pathlib import Path


def attached(command, fd=1):
    """Use with start_new_session=True and an inherited slave descriptor."""
    return [sys.executable, str(Path(__file__).resolve()), str(fd), *command]


if __name__ == "__main__":
    # On Darwin the session leader's exit revokes the slave, so the PTY
    # parent cannot reliably read back the settings after waiting for it.
    fd = int(sys.argv[1])
    fcntl.ioctl(fd, termios.TIOCSCTTY, 0)
    before = termios.tcgetattr(fd)
    with subprocess.Popen(sys.argv[2:]) as child:
        signal.signal(signal.SIGTERM, lambda sig, _: child.send_signal(sig))
        status = child.wait()
    after = termios.tcgetattr(fd)
    if after != before:
        raise RuntimeError(f"Terminal settings changed from {before!r} to {after!r}")
    sys.exit(status if status >= 0 else 128 - status)
