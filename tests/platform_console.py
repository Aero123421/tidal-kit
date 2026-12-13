"""Isolated native terminal sessions. Run with --prefix zig-out after zig build apps.

The Windows worker starts detached and requires its own newly allocated console.
The POSIX tests route all terminal traffic through private pseudo-terminal pairs.
"""
import argparse
from contextlib import contextmanager
import os
import signal
from pathlib import Path
import struct
import subprocess
import sys
from tempfile import TemporaryDirectory
import time

ROOT = Path(__file__).resolve().parents[1]
SAMPLE = "波の音🌊🌊"
START = "OriginalLine"
TIMEOUT = 8


def require(condition, reason):
    if not condition:
        raise RuntimeError(reason)


@contextmanager
def editor(exe, reader, writer):
    with TemporaryDirectory(prefix="tidal tty ") as folder:
        path = Path(folder, "下書き draft.txt")
        path.write_bytes(START.encode())
        proc = subprocess.Popen([str(exe), path.name], cwd=folder, stdin=reader,
                                stdout=writer, stderr=subprocess.PIPE)
        completed = False
        try:
            yield proc, path
            completed = True
        finally:
            if proc.poll() is None:
                proc.kill()
            _, errors = proc.communicate(timeout=TIMEOUT)
            if errors and not completed:
                print(errors[-512:].decode("utf-8", "replace"), file=sys.stderr)


def saved(proc, path):
    require(proc.wait(timeout=TIMEOUT) == 0, "Editor returned an error")
    require(path.read_bytes() == (SAMPLE + START).encode(), "UTF-8 round-trip failed")
    require(list(path.parent.iterdir()) == [path], "Editor left temporary files")


def check_termios(fd, before):
    import termios

    after = termios.tcgetattr(fd)
    fields = ("iflag", "oflag", "cflag", "lflag", "ispeed", "ospeed", "cc")
    changes = [f"{name} {a!r} -> {b!r}" for name, a, b in zip(fields, before, after) if a != b]
    require(after == before, "Input settings were not restored: " + ", ".join(changes))


def posix_session(exe, exit_key):
    import fcntl
    import pty
    import select
    import termios

    # Keep stdin attached when simulating an output disconnect. A single
    # master would make reading back the old termios impossible after hangup.
    im, ins = pty.openpty()
    om, outs = pty.openpty()

    def size(cols, rows):
        fcntl.ioctl(outs, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))

    def until(marker):
        deadline = time.monotonic() + TIMEOUT
        data = bytearray()
        while marker not in data:
            wait = deadline - time.monotonic()
            if wait <= 0 or not select.select([om], [], [], wait)[0]:
                raise TimeoutError(f"Expected {marker!r}, received {data[-160:]!r}")
            data.extend(os.read(om, 65536))
            require(len(data) < 1024 * 1024, "Unexpected volume from idle editor")
        return data

    try:
        size(110, 30)
        before = termios.tcgetattr(ins)
        with editor(exe, ins, outs) as (proc, path):
            until(b"UTF-8")
            require(not termios.tcgetattr(ins)[3] & (termios.ECHO | termios.ICANON | termios.ISIG),
                    "Raw input missing")
            if isinstance(exit_key, signal.Signals):
                proc.send_signal(exit_key)
                until(b"\x1b[?1049l")
                require(proc.wait(timeout=TIMEOUT) == 0, f"Did not exit cleanly on {exit_key}")
                require(path.read_bytes() == START.encode(), "Unexpected save during shutdown")
            elif exit_key == "oversize":
                os.write(im, b"x")
                until(b"riginalLine")
                # An excessive axis, then a valid pair exceeding the cell cap.
                # Read the actual edited line on both sides of each resize.
                for width, height in ((9000, 20), (1025, 1024), (110, 30)):
                    size(width, height)
                    output = until(b"riginalLine")
                    if width != 110:
                        require(b"\x1b[2J" in output, "Old cells left outside the bounded canvas")
                os.write(im, b"\x13")
                until(b"Saved")
                os.write(im, b"\x11")
                until(b"\x1b[?1049l")
                require(proc.wait(timeout=TIMEOUT) == 0, "Failed to exit after oversized resize")
                require(path.read_bytes() == b"x" + START.encode(), "Resize lost an unsaved edit")
            elif exit_key in ("delimiter", "gesture"):
                os.write(im, b"x")
                until(b"riginalLine")
                os.write(im, b"\x1b[200~partial\x1b[20")
                time.sleep(.65)
                # A stalled paste stays inert. This packet is *not* an
                # isolated Ctrl+C and must not invoke quit, discard or save.
                os.write(im, b"\x03\x11d\x13")
                time.sleep(.65)
                require(proc.poll() is None, "Paste invoked an editor shortcut")
                os.write(im, b"\x03")
                until(b"cancelled")
                os.write(im, b"1~\x13\x11d")
                if exit_key == "delimiter":
                    os.write(im, b"\x1b[201~")
                else:
                    time.sleep(.65)
                    os.write(im, b"\x03")
                until(b"resumed")
                require(proc.poll() is None and path.read_bytes() == START.encode(),
                        "Recovery committed a partial paste or dispatched residual keys")
                os.write(im, b"\x13")
                until(b"Saved")
                os.write(im, b"\x11")
                until(b"\x1b[?1049l")
                require(proc.wait(timeout=TIMEOUT) == 0, "Recovery failed to restore normal keys")
                require(path.read_bytes() == b"x" + START.encode(), "Recovery lost an unsaved edit")
            elif exit_key is None:
                os.close(om)
                om = None
                # Wake the idle loop on platforms that notice a hangup on write.
                os.write(im, b"x")
                require(proc.wait(timeout=TIMEOUT) > 0, "Expected a reported output error")
                require(path.read_bytes() == START.encode(), "Unexpected save on disconnect")
            else:
                size(25, 6)
                until(b"28 x 7")
                size(110, 30)
                until(b"UTF-8")
                packet = b"\033[200~" + SAMPLE.encode() + b"\033[201~\x13"
                require(os.write(im, packet) == len(packet), "Short PTY write")
                until(b"Saved")
                os.write(im, exit_key)
                until(b"\x1b[?1049l")
                saved(proc, path)
            check_termios(ins, before)
    finally:
        for fd in (im, ins, om, outs):
            if fd is not None:
                os.close(fd)


def posix_stalled_startup(exe):
    import pty
    import termios

    master, slave = pty.openpty()
    try:
        before = termios.tcgetattr(slave)
        # Suspend output before opening the session so even the VT setup
        # sequence stalls. Wait for raw mode, which follows signal setup.
        termios.tcflow(slave, termios.TCOOFF)
        with editor(exe, slave, slave) as (proc, path):
            deadline = time.monotonic() + TIMEOUT
            while termios.tcgetattr(slave)[3] & termios.ICANON:
                require(proc.poll() is None and time.monotonic() < deadline, "Raw setup failed")
                time.sleep(.01)
            proc.send_signal(signal.SIGTERM)
            require(proc.wait(timeout=2) == 0, "Stopped startup returned an error")
            check_termios(slave, before)
            require(path.read_bytes() == START.encode(), "Startup shutdown changed the file")
    finally:
        termios.tcflow(slave, termios.TCOON)
        os.close(slave)
        os.close(master)


def posix_stalled_studio(exe, stop):
    import fcntl
    import pty
    import select
    import termios

    master, slave = pty.openpty()
    proc = None
    try:
        size = struct.pack("HHHH", 30, 100, 1000, 600)
        fcntl.ioctl(slave, termios.TIOCSWINSZ, size)
        before = termios.tcgetattr(slave)
        flags = fcntl.fcntl(slave, fcntl.F_GETFL)
        proc = subprocess.Popen([str(exe), "--kitty", "--still"], stdin=slave,
                                stdout=slave, stderr=subprocess.PIPE)
        deadline = time.monotonic() + TIMEOUT
        data = bytearray()
        while b"\x1b_Ga=T" not in data:
            left = deadline - time.monotonic()
            require(left > 0 and select.select([master], [], [], left)[0], "No Kitty transfer")
            data.extend(os.read(master, 65536))
        require(not termios.tcgetattr(slave)[3] & termios.ECHO, "Studio never entered raw mode")
        # Stop reading. A partial paste must not dispatch Q or Ctrl+C.
        os.write(master, b"\x1b[200~Q\x03\x1b[201~")
        time.sleep(.15)
        require(proc.poll() is None, "Pasted quit key stopped the viewer")
        if isinstance(stop, bytes):
            os.write(master, stop)
        else:
            proc.send_signal(stop)
        require(proc.wait(timeout=2) == 0, f"Failed to stop pending output with {stop!r}")
        check_termios(slave, before)
        require(fcntl.fcntl(slave, fcntl.F_GETFL) == flags, "TTY file flags changed")
    finally:
        if proc is not None:
            if proc.poll() is None:
                proc.kill()
            proc.communicate(timeout=TIMEOUT)
        os.close(master)
        os.close(slave)


def windows_worker(exe):
    # Only reached in the detached helper below. AllocConsole fails if a
    # console is already attached. Never detach from or modify a user's tty.
    import ctypes as c
    from ctypes import wintypes as w
    import msvcrt

    kernel = c.WinDLL("kernel32", use_last_error=True)
    DWORD, HANDLE, P = w.DWORD, w.HANDLE, c.POINTER

    def bind(name, restype, *args):
        api = getattr(kernel, name)
        api.argtypes = args
        api.restype = restype
        return api

    def check(result):
        if not result:
            raise c.WinError(c.get_last_error())
        return result

    class Cursor(c.Structure):
        _fields_ = (("size", DWORD), ("visible", w.BOOL))

    class Screen(c.Structure):
        _fields_ = (("size", w._COORD), ("cursor", w._COORD), ("attributes", w.WORD),
                    ("window", w.SMALL_RECT), ("largest", w._COORD))

    allocate = bind("AllocConsole", w.BOOL)
    release = bind("FreeConsole", w.BOOL)
    create = bind("CreateFileW", HANDLE, w.LPCWSTR, DWORD, DWORD, c.c_void_p,
                  DWORD, DWORD, HANDLE)
    close = bind("CloseHandle", w.BOOL, HANDLE)
    mode = bind("GetConsoleMode", w.BOOL, HANDLE, P(DWORD))
    get_cp = bind("GetConsoleOutputCP", w.UINT)
    set_cp = bind("SetConsoleOutputCP", w.BOOL, w.UINT)
    cursor_info = bind("GetConsoleCursorInfo", w.BOOL, HANDLE, P(Cursor))
    screen_info = bind("GetConsoleScreenBufferInfo", w.BOOL, HANDLE, P(Screen))
    send = bind("WriteConsoleInputW", w.BOOL, HANDLE, c.c_void_p, DWORD, P(DWORD))
    read_cells = bind("ReadConsoleOutputCharacterW", w.BOOL, HANDLE, c.c_void_p,
                      DWORD, w._COORD, P(DWORD))

    def console_file(name):
        # GENERIC_READ | GENERIC_WRITE, shared read and write, OPEN_EXISTING.
        handle = create(name, 0xc0000000, 3, None, 3, 0, None)
        if handle == HANDLE(-1).value:
            raise c.WinError(c.get_last_error())
        try:
            return msvcrt.open_osfhandle(handle, os.O_RDWR | os.O_BINARY)
        except BaseException:
            close(handle)
            raise

    def flags(handle):
        value = DWORD()
        check(mode(handle, c.byref(value)))
        return value.value

    def state():
        cursor, screen = Cursor(), Screen()
        check(cursor_info(ho, c.byref(cursor)))
        check(screen_info(ho, c.byref(screen)))
        return (flags(hi), flags(ho), check(get_cp()), cursor.size,
                bool(cursor.visible), screen.attributes)

    # An INPUT_RECORD contains the event type, two alignment bytes, then
    # the 16-byte KEY_EVENT_RECORD. A UTF-16 unit is passed as an integer.
    def key(unit, vk=0xe7, ctrl=False, repeat=1):
        return struct.pack("<H2xI4HI", 1, 1, repeat, vk, 0, unit, 8 if ctrl else 0)

    def shortcut(letter):
        return key(ord(letter) - 64, vk=ord(letter), ctrl=True)

    def deliver(proc, data):
        end = time.monotonic() + TIMEOUT
        while flags(hi) & 7 or get_cp() != 65001:
            require(proc.poll() is None and time.monotonic() < end,
                    "Win32 console did not enter raw UTF-8 mode")
            time.sleep(.02)
        require(flags(hi) & 0x18 == 0x18 and not flags(hi) & 0x40,
                "Expected mouse/window events and Quick Edit disabled")
        count = DWORD()
        check(send(hi, c.create_string_buffer(data), len(data) // 20, c.byref(count)))
        require(count.value * 20 == len(data), "Short console input write")

    def check_compose():
        # The submitted text is printed *after* restoring the original CP.
        # Read the buffer as Unicode so a UTF-8 WriteFile under CP437 fails.
        before = state()
        with subprocess.Popen([str(exe.with_name("compose.exe"))], stdin=handles[0],
                              stdout=handles[1], stderr=subprocess.PIPE) as proc:
            try:
                deliver(proc, cjk + shortcut("S"))
                require(proc.wait(timeout=TIMEOUT) == 0, "Compose returned an error")
            finally:
                if proc.poll() is None:
                    proc.kill()
        require(before == state(), "Compose changed console settings")
        screen = Screen()
        check(screen_info(ho, c.byref(screen)))
        origin = w._COORD(0, max(0, screen.cursor.Y - 1))
        size = screen.size.X * (screen.cursor.Y - origin.Y + 1)
        cells, count = (w.WCHAR * size)(), DWORD()
        check(read_cells(ho, cells, size, origin, c.byref(count)))
        # Hosts vary in their treatment of continuation cells for wide text.
        visible = "".join(cells[:count.value])
        start = 0
        for ch in SAMPLE[:-2]:
            pos = visible.find(ch, start)
            require(pos >= start, f"Missing {ch!r} in Compose result under CP437")
            start = pos + 1

    cjk = b"".join(key(ord(ch)) for ch in SAMPLE[:-2])
    packet = cjk
    high, low = struct.unpack("<HH", SAMPLE[-1].encode("utf-16-le"))
    packet += key(high, repeat=2) + key(low, repeat=2) + shortcut("S")
    check(allocate())
    handles = []
    try:
        handles.append(console_file("CONIN$"))
        handles.append(console_file("CONOUT$"))
        hi, ho = map(msvcrt.get_osfhandle, handles)
        # Exercise restoration even if the runner would default to UTF-8.
        check(set_cp(437))
        for last in ("Q", "C"):
            before = state()
            with editor(exe, *handles) as (proc, path):
                deliver(proc, packet + shortcut(last))
                saved(proc, path)
            after = state()
            require(after == before, f"Console settings changed from {before} to {after}")
        check_compose()
    finally:
        for fd in handles:
            os.close(fd)
        check(release())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prefix", type=Path, default=ROOT / "zig-out")
    args = parser.parse_args()
    exe = (args.prefix / "bin" / ("editor.exe" if os.name == "nt" else "editor")).resolve(strict=True)
    if os.name == "nt":
        # Keep the parent entirely separate from the worker's console.
        subprocess.run([sys.executable, "-c",
                        "import sys, platform_console as p; p.windows_worker(p.Path(sys.argv[1]))",
                        str(exe)], cwd=Path(__file__).parent, creationflags=subprocess.DETACHED_PROCESS,
                       stdin=subprocess.DEVNULL, check=True, timeout=TIMEOUT * 7)
        print("PASS isolated Win32 console, UTF-16 repeats, save, Ctrl+Q/C, Compose under CP437, mode and CP restore")
    elif os.name == "posix":
        for keycode in (b"\x11", b"\x03", None, signal.SIGTERM, signal.SIGHUP, signal.SIGINT,
                        "delimiter", "gesture", "oversize"):
            posix_session(exe, keycode)
        if sys.platform.startswith("linux"):
            posix_stalled_startup(exe)
        for stop in (b"Q", b"\x03", signal.SIGTERM, signal.SIGHUP):
            posix_stalled_studio(exe.with_name("studio"), stop)
        print("PASS POSIX PTY resize, save, paste recovery, hangup, signals, stalled Kitty, termios")
    else:
        parser.error("Unsupported terminal host")


if __name__ == "__main__":
    main()
