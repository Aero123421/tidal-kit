"""Optional Linux SSH channel smoke test. See docs/SSH.md."""
import argparse
import asyncio
import os
from pathlib import Path
import platform
import socket
import subprocess
import sys
import termios

import asyncssh


SIZES = [(84, 20), (40, 12), (8, 3), (84, 20)]
QUERY = "東京".encode()
TERM = "xterm-256color"

# A new session needs a controlling terminal even when choose reads a pipe.
# Keep Python code out of preexec_fn in case the event loop uses threads.
ATTACH = """
import fcntl, os, sys, termios
fcntl.ioctl(1, termios.TIOCSCTTY, 0)
os.execv(sys.argv[1], sys.argv[1:])
"""


def check(condition, message):
    if not condition:
        raise AssertionError(message)


class Terminal(asyncssh.SSHServerSession):
    def __init__(self, master, slave):
        self.master = master
        self.slave = slave
        self.sizes = []

    def connection_made(self, channel):
        self.channel = channel

    def pty_requested(self, term_type, term_size, term_modes):
        if term_type != TERM:
            return False
        self.terminal_size_changed(*term_size)
        return True

    def terminal_size_changed(self, width, height, pixel_width, pixel_height):
        termios.tcsetwinsize(self.slave, (height, width))
        self.sizes.append(termios.tcgetwinsize(self.slave)[::-1])

    def subsystem_requested(self, subsystem):
        return subsystem == "fixture" and self.sizes == SIZES[:1]

    def data_received(self, data, datatype):
        check(os.write(self.master, data) == len(data), "short PTY write")

    def forward_output(self):
        try:
            while data := os.read(self.master, 65536):
                self.channel.write(data)
        except BlockingIOError:
            pass


class Fixture(asyncssh.SSHServer):
    def __init__(self, terminal):
        self.terminal = terminal

    def begin_auth(self, username):
        # Only the other end of our private socket pair can open a channel.
        return False

    def session_requested(self):
        terminal, self.terminal = self.terminal, False
        return terminal


async def exercise(client, tty, executable, key):
    picker = executable.name == "choose"
    remote = await client.create_process(
        subsystem="fixture", term_type=TERM, term_size=SIZES[0])
    before = termios.tcgetattr(tty.slave)
    loop = asyncio.get_running_loop()
    loop.add_reader(tty.master, tty.forward_output)
    child = None
    try:
        # The local harness alone chooses the executable. No command is sent over SSH.
        child = subprocess.Popen(
            [sys.executable, "-I", "-S", "-c", ATTACH, executable],
            stdin=subprocess.PIPE if picker else tty.slave,
            stdout=tty.slave, stderr=tty.slave, start_new_session=True,
            env={"LANG": "C.UTF-8", "TERM": TERM})
        if picker:
            child.stdin.write("Apple\n東京\n大阪\n".encode())
            child.stdin.close()

        await remote.stdout.readuntil(b"Filter" if picker else b"\x1b[?1049h")
        flags = termios.tcgetattr(tty.slave)[3]
        check(not flags & (termios.ICANON | termios.ECHO | termios.ISIG), "expected raw input")
        for char in "東京":
            remote.stdin.write(char.encode())
            await remote.stdout.readuntil(char.encode())
        for size in SIZES[1:]:
            remote.change_terminal_size(*size)
            if picker:
                # The previous frame can also contain the query in a result row.
                await remote.stdout.readuntil(b"\r\x1b[0m\x1b[J")
            # The 40x12 stacked project list still accepts input. The 8x3
            # pane can only fit a resize prompt until the window recovers.
            marker = b"Resize" if not picker and size == (8, 3) else QUERY
            await remote.stdout.readuntil(marker)
            check(tty.sizes[-1] == size, f"missing resize to {size}")
        check(tty.sizes == SIZES, f"unexpected PTY sizes {tty.sizes}")

        remote.stdin.write(key)
        while child.poll() is None:
            await asyncio.sleep(0.01)
        tty.forward_output()
        tty.channel.exit(child.returncode)
        output = await remote.stdout.read()
        await remote.wait_closed()
        check(remote.exit_status == 0, f"SSH exit status {remote.exit_status}")
        check(termios.tcgetattr(tty.slave) == before, "terminal attributes changed")
        suffix = b"\x1b[?25h" if picker else b"\x1b[?25h\x1b[?1049l"
        if key == b"\r":
            suffix += QUERY + b"\r\n"
        check(output.endswith(suffix), f"unexpected terminal cleanup or selection {output[-80:]!r}")
    finally:
        loop.remove_reader(tty.master)
        if child is not None:
            if child.poll() is None:
                child.kill()
            child.wait(timeout=2)
            if child.stdin:
                child.stdin.close()


async def run_case(executable, key):
    host = asyncssh.generate_private_key("ssh-ed25519")
    master, slave = os.openpty()
    try:
        os.set_blocking(master, False)
        terminal = Terminal(master, slave)
        left, right = socket.socketpair()
        with left, right:
            # AsyncSSH needs a host label for an unnamed Unix socket.
            server, client = await asyncio.gather(
                asyncssh.run_server(left, config=None, server_host_keys=[host],
                                    server_factory=lambda: Fixture(terminal),
                                    line_editor=False, encoding=None),
                asyncssh.run_client(right, host="fixture.invalid", config=None,
                                    username="fixture", client_keys=None, agent_path=None,
                                    known_hosts=([host.convert_to_public()], [], []),
                                    encoding=None))
            try:
                await exercise(client, terminal, executable, key)
            finally:
                client.abort()
                server.abort()
                async with asyncio.timeout(2):
                    await asyncio.gather(client.wait_closed(), server.wait_closed())
    finally:
        os.close(master)
        os.close(slave)


async def main(prefix):
    print(f"Linux {platform.release()}, Python {platform.python_version()}, AsyncSSH {asyncssh.__version__}")
    for name, key in [("projects", b"\x03"), ("choose", b"\x03"), ("choose", b"\r")]:
        executable = prefix.resolve() / "bin" / name
        if not executable.is_file() or not os.access(executable, os.X_OK):
            raise SystemExit(f"Expected an executable at {executable}")
        action = "Enter" if key == b"\r" else "Ctrl+C"
        try:
            async with asyncio.timeout(10):
                await run_case(executable, key)
        except TimeoutError:
            raise SystemExit(f"{name} {action} timed out") from None
        print(f"PASS {name} {action}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prefix", type=Path, default=Path("zig-out"))
    asyncio.run(main(parser.parse_args().prefix))
