"""Optional Linux screen checks for interactive apps. See docs/VTERM.md."""
import argparse
from contextlib import ExitStack
import ctypes as c
import ctypes.util
import difflib
import fcntl
import os
from pathlib import Path
import select
import struct
import subprocess
import sys
import tempfile
import termios
import time
import unicodedata

ROOT = Path(__file__).resolve().parents[1]
SIZES = [(1, 1), (24, 5), (30, 9), (30, 14), (31, 16), (35, 8), (36, 8), (56, 16),
         (59, 17), (60, 8), (60, 17), (84, 20), (120, 36)]
DRAFT = "Release notes\n日本語のガイド"
TIMEOUT = 5


class Position(c.Structure):
    _fields_ = [("row", c.c_int), ("col", c.c_int)]


class Rect(c.Structure):
    _fields_ = [(key, c.c_int) for key in ("start_row", "end_row", "start_col", "end_col")]


def library(path):
    lib = c.CDLL(path or ctypes.util.find_library("vterm") or "libvterm.so.0")

    def bind(name, result, *args):
        fn = getattr(lib, "vterm_" + name)
        fn.restype, fn.argtypes = result, args

    ptr, integer = c.c_void_p, c.c_int
    bind("new", ptr, integer, integer)
    bind("free", None, ptr)
    bind("set_utf8", None, ptr, integer)
    bind("set_size", None, ptr, integer, integer)
    bind("obtain_state", ptr, ptr)
    bind("state_get_cursorpos", None, ptr, c.POINTER(Position))
    bind("obtain_screen", ptr, ptr)
    bind("screen_enable_altscreen", None, ptr, integer)
    bind("screen_reset", None, ptr, integer)
    bind("input_write", c.c_size_t, ptr, c.c_char_p, c.c_size_t)
    bind("screen_get_text", c.c_size_t, ptr, c.c_char_p, c.c_size_t, Rect)
    return lib


def paste(text):
    return b"\033[200~" + text.encode() + b"\033[201~"


def attach():
    os.setsid()
    fcntl.ioctl(0 if os.isatty(0) else 1, termios.TIOCSCTTY, 0)


class Session:
    def __init__(self, stack, lib, exe, size, env, *, args=(), records=None):
        self.lib = lib
        self.term = lib.vterm_new(size[1], size[0])
        if not self.term:
            raise MemoryError("vterm_new failed")
        stack.callback(lib.vterm_free, self.term)
        lib.vterm_set_utf8(self.term, 1)
        self.screen = lib.vterm_obtain_screen(self.term)
        if not self.screen:
            raise MemoryError("vterm_obtain_screen failed")
        lib.vterm_screen_enable_altscreen(self.screen, 1)
        lib.vterm_screen_reset(self.screen, 1)

        self.master, self.slave = os.openpty()
        stack.callback(os.close, self.master)
        stack.callback(os.close, self.slave)
        self.resize(size)
        self.before = termios.tcgetattr(self.slave)
        # Compose pipes stdout. Stream and Choose pipe stdin. All three
        # read interaction from the controlling terminal.
        pipe_in = exe.name == "stream" or records is not None
        self.proc = stack.enter_context(subprocess.Popen(
            [exe, *args], env=env, preexec_fn=attach, stdin=subprocess.PIPE if pipe_in else self.slave,
            stdout=subprocess.PIPE if exe.name == "compose" else self.slave,
            stderr=subprocess.PIPE))
        stack.callback(self.reap)
        if records is not None:
            self.proc.stdin.write(records)
            self.proc.stdin.flush()
            if exe.name != "stream":
                self.proc.stdin.close()
                self.proc.stdin = None

    def reap(self):
        if self.proc.poll() is None:
            self.proc.kill()
        self.proc.wait(timeout=TIMEOUT)

    def resize_pty(self, cols, rows):
        fcntl.ioctl(self.slave, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))

    def resize(self, size):
        self.cols, self.rows = size
        self.lib.vterm_set_size(self.term, self.rows, self.cols)
        self.resize_pty(*size)

    def text(self):
        buf = c.create_string_buffer(32 * self.cols)
        lines = []
        for row in range(self.rows):
            area = Rect(row, row + 1, 0, self.cols)
            n = self.lib.vterm_screen_get_text(self.screen, buf, len(buf), area)
            line = buf.raw[:n].decode()
            # libvterm omits empty cells on the right. The fixtures use single
            # characters and wide Japanese glyphs, without combining marks.
            width = sum(2 if unicodedata.east_asian_width(ch) in "WF" else 1 for ch in line)
            lines.append(line + " " * (self.cols - width))
        return "\n".join(lines)

    def check_input_position(self, row, col):
        state = self.lib.vterm_obtain_state(self.term)
        if not state:
            raise MemoryError("vterm_obtain_state failed")
        pos = Position()
        self.lib.vterm_state_get_cursorpos(state, c.byref(pos))
        if (pos.row, pos.col) != (row, col):
            raise AssertionError(f"input anchor at {(pos.row, pos.col)}, expected {(row, col)}")

    def send(self, keys):
        if os.write(self.master, keys) != len(keys):
            raise AssertionError("short PTY write")

    def read_batch(self, deadline):
        pending = bytearray()
        while time.monotonic() < deadline:
            if select.select([self.master], [], [], .05)[0]:
                pending.extend(os.read(self.master, 65536))
                if len(pending) > 4 * 1024 * 1024:
                    raise AssertionError("excessive PTY output")
                continue
            if self.proc.poll() is not None:
                raise AssertionError(f"early exit {self.proc.returncode}: {self.proc.stderr.read()!r}")
            if pending:
                return bytes(pending)
        return b""

    def consume(self, data):
        # Old frames may contain a two-cell glyph that cannot fit anywhere
        # on a one-column screen. Never hand those bytes to libvterm.
        if self.cols == 1 and any(unicodedata.east_asian_width(ch) in "WF" for ch in data.decode()):
            raise AssertionError("wide text queued for a one-column screen")
        if self.lib.vterm_input_write(self.term, data, len(data)) != len(data):
            raise AssertionError("libvterm did not consume the complete PTY stream")
        return self.text()

    def expect(self, *labels, keys=None, exact=None):
        if keys:
            self.send(keys)
        deadline = time.monotonic() + TIMEOUT
        text = ""
        while pending := self.read_batch(deadline):
            text = self.consume(pending)
            if all(label in text for label in labels) and (exact is None or text == exact):
                return text
        if exact is not None:
            diff = difflib.unified_diff(exact.splitlines(), text.splitlines(), "expected", "libvterm",
                                        lineterm="")
            raise AssertionError("screen mismatch\n" + "\n".join(diff))
        raise AssertionError(f"waiting for {labels!r}, saw\n{text}")

    def check_burst(self, sizes, *, wait_first=False):
        """Check the last resize before parsing bytes at the final geometry."""
        for i, size in enumerate(sizes[:-1]):
            self.resize_pty(*size)
            if i == 0 and wait_first and not select.select([self.master], [], [], TIMEOUT)[0]:
                raise AssertionError("missing intermediate frame")
        self.resize(sizes[-1])
        raw = self.read_batch(time.monotonic() + TIMEOUT)
        if not raw:
            raise AssertionError("no output after burst")
        # A PTY does not mark frame boundaries. A focus-in asks the app for
        # a fresh full frame. Its exact bytes must already end the burst.
        self.send(b"\x1b[I")
        redraw = self.read_batch(time.monotonic() + TIMEOUT)
        if not redraw or not raw.endswith(redraw):
            raise AssertionError(f"missing final repaint at {sizes[-1]} ({len(raw)}, {len(redraw)} bytes)")
        if wait_first and len(raw) == len(redraw):
            raise AssertionError("expected an undrained intermediate frame")
        return self.consume(redraw)

    def check_resize(self, size, *labels, exact=None, cursor=None):
        """Compare the resize alone with a full repaint of the same app state."""
        self.resize(size)
        resized = self.expect(*labels, exact=exact)
        if cursor is not None:
            self.check_input_position(*cursor)
        # A new app would lose the selection, scroll offsets and draft. Erase
        # only the emulator's display, then ask the running app to redraw it.
        clear = b"\x1b[0m\x1b[2J\x1b[H"
        if self.lib.vterm_input_write(self.term, clear, len(clear)) != len(clear) or self.text().strip():
            raise AssertionError("libvterm did not clear the display")
        self.expect(keys=b"\x1b[I", exact=resized)
        if cursor is not None:
            self.check_input_position(*cursor)
        return resized

    def finish(self, keys, expected=None):
        self.send(keys)
        out, err = self.proc.communicate(timeout=TIMEOUT)
        if self.proc.returncode or err or out != expected:
            raise AssertionError(f"exit={self.proc.returncode}, stdout={out!r}, stderr={err!r}")
        if termios.tcgetattr(self.slave) != self.before:
            raise AssertionError("terminal settings were not restored")


def stream(session):
    session.expect("quit")
    source = session.proc.stdin
    source.write(b"split-\xf0\x9f")
    source.flush()
    source.write(b"\x8c\x8a\r\n\x1b]2;injected\x07\nfinal")
    source.close()
    session.proc.stdin = None  # communicate() must not flush a closed pipe.
    lines = session.expect("split-🌊", "final").splitlines()
    if "injected" in "\n".join(lines) or [line.rstrip() for line in lines[1:4]] != ["split-🌊", "", "final"]:
        raise AssertionError(f"unexpected stream rows {lines[1:4]!r}")
    session.finish(b"q")


def projects(session, size, snapshot):
    session.expect(exact=snapshot)
    if size == (36, 8):
        session.expect("2/6", "Mobile checkout", "Testing  70%", keys=b"\033[B")
        session.expect("Mark complete?", "Cancel", keys=b"\r")
        session.expect("2/6", "Testing  70%", "Esc Quit", keys=b"\t\r")
    if size == (84, 20):
        filtered = session.expect("1/1", "Invoice export", keys=paste("invoice"))
        # This burst can reach the button before the disabled state redraws.
        warning = session.expect("Edit or move", "Invoice export", keys=paste("bad\ninput") + b"\t\r")
        if "Mark complete?" in warning:
            raise AssertionError("review opened on the stale selection after rejected input")
        session.expect(keys=b"\x1b[B", exact=filtered)
        narrow = session.check_resize((38, 17), "In progress  50%", "Invoice export")
        session.expect("Mark complete?", keys=b"\r")
        session.expect(keys=b"\033", exact=narrow)
        session.expect("Mark complete?", keys=b"\r")
        session.expect("Complete  100%", keys=b"\r")
        session.expect("1/6", keys=b"\033")
        session.check_resize(size, "Project review", "Next step")
    session.finish(b"\x11")


def compose(session, snapshot):
    blank = session.expect("Compose", "Ctrl+S Submit")
    if any(row != "│" + " " * 58 + "│" for row in blank.splitlines()[1:-2]):
        raise AssertionError(f"expected a blank draft, saw\n{blank}")
    session.check_input_position(1, 1)
    session.expect(keys=paste(DRAFT), exact=snapshot)
    session.check_input_position(2, 15)
    session.expect(keys=b"\x1b[D", exact=snapshot)
    session.check_input_position(2, 13)
    session.expect(keys=b"\x1b[C", exact=snapshot)
    session.check_input_position(2, 15)
    session.expect(keys=b"\x1a", exact=blank)
    session.expect(keys=b"\x19", exact=snapshot)
    # A Ctrl+S in the rejecting read must neither close the editor nor
    # display Submit. Keep the input anchor on the original draft.
    rejected = session.expect("! Input rejected  Edit or F2 Keep draft", "Esc Cancel",
                              keys=paste("bad\x13") + b"\x13")
    if "Submit" in rejected or rejected.splitlines()[:-1] != snapshot.splitlines()[:-1]:
        raise AssertionError(f"unexpected change to a rejected draft\n{rejected}")
    session.check_input_position(2, 15)
    warning = "! Rejected  F2 Keep  Esc"
    session.check_resize((24, 3), "日本語のガイド", warning, cursor=(1, 14))
    session.check_resize((24, 1), exact=warning)
    session.expect("日本語のガイド", keys=b"\x1bOQ")
    session.check_input_position(0, 14)
    session.check_resize((34, 7), "日本語のガイド", "╰" + "─" * 32 + "╯", cursor=(2, 15))
    session.check_resize((60, 12), exact=snapshot, cursor=(2, 15))
    session.finish(b"\x13", DRAFT.encode())


def width_changes(lib, prefix, inline):
    # Inspect fixed columns, not the number of code points returned for a
    # glyph. The emulator can use a different Unicode version from Tidal.
    sys.path.insert(0, str(ROOT / "bindings/python"))
    from tidal import Tidal

    terms = ("☰", "🫪", "✈️", "🇯", "🇯🇵", "각", "か\u3099", "👋🏽", "👨‍👩‍👧‍👦",
             "कु", "कि", "की", "गि", "✌", "✌🏻", "1️⃣", "❤️", "🏃‍➡️", "👩🏻‍❤️‍💋‍👨🏾")
    suffix = "|abcdefghi|"
    with ExitStack() as stack:
        term = lib.vterm_new(2, 24)
        if not term:
            raise MemoryError("vterm_new failed")
        stack.callback(lib.vterm_free, term)
        lib.vterm_set_utf8(term, 1)
        screen = lib.vterm_obtain_screen(term)
        if not screen:
            raise MemoryError("vterm_obtain_screen failed")
        lib.vterm_screen_reset(screen, 1)
        ui = stack.enter_context(Tidal(24, 1, library=prefix / "lib/libtidal.so"))
        present = ui.render_inline if inline else ui.render
        buf = c.create_string_buffer(256)

        def read(x, end):
            n = lib.vterm_screen_get_text(screen, buf, len(buf), Rect(0, 1, x, end))
            return buf.raw[:n].decode()

        def paint(text):
            ui.clear()
            ui.text(0, 0, "<" + text + suffix)
            data = present()
            if lib.vterm_input_write(term, data, len(data)) != len(data):
                raise AssertionError("short libvterm write")
            x = 1 + ui.measure(text)
            if read(0, 1) != "<" or read(x, x + len(suffix)) != suffix or present():
                raise AssertionError(f"misaligned or unstable frame for {text!r}: {read(0, 24)!r}")
            return read(1, x)

        for text in terms:
            ui.invalidate()
            full = paint(text)
            paint("W" * ui.measure(text))
            diff = paint(text)
            if "W" in diff or diff != full:
                raise AssertionError(f"stale cells after {text!r}: full {full!r}, diff {diff!r}")
    print("PASS width changes", "inline" if inline else "fullscreen", len(terms), "glyphs")


def live_output(lib, prefix):
    """Default wrap on. Interleave permanent records and transient rows at the bottom."""
    sys.path.insert(0, str(ROOT / "bindings/python"))
    from tidal import Tidal

    rows, cols = 6, 16
    with ExitStack() as stack:
        term = lib.vterm_new(rows, cols)
        if not term:
            raise MemoryError("vterm_new failed")
        stack.callback(lib.vterm_free, term)
        lib.vterm_set_utf8(term, 1)
        screen = lib.vterm_obtain_screen(term)
        if not screen:
            raise MemoryError("vterm_obtain_screen failed")
        lib.vterm_screen_reset(screen, 1)
        state = lib.vterm_obtain_state(term)
        ui = stack.enter_context(Tidal(cols - 1, 2, library=prefix / "lib/libtidal.so"))

        def send(data):
            if b"\x1b[?" in data or lib.vterm_input_write(term, data, len(data)) != len(data):
                raise AssertionError(f"unexpected live output {data!r}")

        def check(lines, y, x=0):
            buf = c.create_string_buffer(256)
            actual = []
            for row in range(rows):
                n = lib.vterm_screen_get_text(screen, buf, len(buf), Rect(row, row + 1, 0, cols))
                actual.append(buf.raw[:n].decode().rstrip())
            position = Position()
            lib.vterm_state_get_cursorpos(state, c.byref(position))
            cursor = position.row, position.col
            if actual != lines or cursor != (y, x):
                raise AssertionError(f"live output expected {lines!r} at {(y,x)}, got {actual!r} at {cursor}")

        # A terminal can print the two pictographs separately. Do not let
        # an expanding sequence wrap and leave a stale line above the block.
        send(b"prev\r\n")
        for glyph in ("👩‍💻", "👩‍👩‍👧‍👦", "👨🏽‍🤝‍👨🏿", "海", "🌊"):
            ui.clear()
            ui.text(0, 0, "Status")
            ui.text(cols - 3, 0, glyph)
            ui.text(0, 1, "speed")
            send(ui.render_live())
            shown = glyph if glyph in ("海", "🌊") else "?"
            check(["prev", "Status       " + shown, "speed", "", "", ""], 1)
            plain = ui.render_live("finish", plain=True)
            if plain != ("Status       " + glyph + "\nspeed\n").encode():
                raise AssertionError(f"original text lost for {glyph!r}: {plain!r}")
            if ui.render_live():
                raise AssertionError(f"nonempty idle diff for {glyph!r}")
            send(ui.render_live("clear"))
            check(["prev", "", "", "", "", ""], 1)
        ui.clear()
        send(b"earlier\r\n" * 4 + b"command\r\n")
        ui.text(0, 0, "海辺")
        ui.text(0, 1, "-" * (cols - 1))
        send(ui.render_live())
        check(["earlier"] * 3 + ["command", "海辺", "-" * 15], 4)
        ui.text(0, 1, "5")
        send(ui.render_live())
        check(["earlier"] * 3 + ["command", "海辺", "5" + "-" * 14], 4)
        for n in range(12):
            send(ui.render_live("log", f"record {n}"))
        check([f"record {n}" for n in range(8, 12)] + ["海辺", "5" + "-" * 14], 4)
        ui.resize(cols - 1, 1)
        ui.text(1, 0, "done")
        send(ui.render_live("finish"))
        send(b"$ ")
        check([f"record {n}" for n in range(8, 12)] + [" done", "$"], 5, 2)

        send(b"next\r\n")
        ui.resize(10, 3)
        ui.text(3, 2, "pending")
        send(ui.render_live())
        send(ui.render_live("clear"))
        send(b"after")
        check(["record 11", " done", "$ next", "after", "", ""], 3, 5)
    print("PASS live CLI width at right edge, bottom scroll, partial edit, 12 log records, shrink, finish and clear")


def resize_preferences(s):
    """Stop hidden confirmations from firing and never show two sets of keys."""
    editor = s.check_resize((24, 6), "Notifications", "Ctrl+S Review", "佐藤 美咲")
    s.expect("Notification keys", "1–3/5", keys=b"\033OP")
    s.expect("checkbox", "5/5", keys=b"\033[F")
    s.expect(exact=editor, keys=b"\033OP")
    review = s.expect("Print JSON?", "Back", "Print", keys=b"\x13")
    keys = s.expect("Confirmation keys", "Esc Close", keys=b"\033OP")
    if "Print JSON?" in keys or "Select" in keys.splitlines()[-1]:
        raise AssertionError("the inactive dialog is visible through unframed help")
    s.check_resize((23, 5), "Resize to 24×6")
    s.expect("Resize to 24×6", keys=b"\r\x1b[I")  # force a frame after the ignored Enter
    s.check_resize((24, 6), exact=keys)
    s.expect(exact=review, keys=b"\033OP")
    s.expect(exact=editor, keys=b"\r")


def resize_form(s):
    """Keep the checked item in view and verify the two published frames."""
    s.check_resize((44, 5), "Notifications")
    wide = s.expect("[x] Weekly digest", "4-6/6", keys=b"\t" * 5 + b" ")
    small = s.check_resize((16, 4), "Ctrl+S save", "5-6 Save", "Cancel")
    for guide in ("ARRANGE.md", "ARRANGE.ja.md"):
        doc = (ROOT / "docs" / guide).read_text(encoding="utf-8")
        for screen in (wide, small):
            if "\n".join(row.rstrip() for row in screen.splitlines()) not in doc:
                raise AssertionError(f"{guide} differs from the terminal\n{screen}")
    s.check_resize((4, 2), "x W", "Esc")
    s.check_resize((24, 1), "[x] Weekly digest")
    s.check_resize((44, 5), exact=wide)


def resize_bursts(lib, prefix, env, mode):
    env = dict(env, TIDAL_REDUCED_MOTION="1")
    env.pop("COLORTERM", None)
    with ExitStack() as stack:
        s = Session(stack, lib, prefix / "bin/changes", (100, 24), env, args=("--sample", "--split"))
        initial = s.expect("prompt.zig")
        # Leave the split diff (including Japanese text) queued before
        # shrinking to one column. A normal resize race is nondeterministic.
        tiny = s.check_resize((1, 1))
        s.check_resize((16, 4))
        if s.check_burst([(105, 10), (1, 1)], wait_first=True) != tiny:
            raise AssertionError("collapsed diff changed after a queued wide frame")
        for i, final in enumerate(((114, 30), (72, 17), (71, 17), (27, 8), (28, 9), (29, 14),
                                   (30, 14), (45, 12), (4, 2), (8, 3), (16, 4), (1, 1), (100, 24))):
            steps = [(1 + (i * 23 + j * 31) % 129, 1 + (i * 11 + j * 7) % 32) for j in range(17)]
            result = s.check_burst(steps + [final])
        if result != initial:
            raise AssertionError("diff did not recover its original screen")
        s.finish(b"q")
    print("PASS queued and rapid Changes resizes", mode)


def resize_screens(lib, prefix, env, mode):
    """Shrink live interfaces past their minimum size and restore all cells."""
    sys.path.insert(0, str(ROOT / "tools"))
    try:
        from verify import APPS
    finally:
        sys.path.pop(0)

    with tempfile.TemporaryDirectory(prefix="tidal-resize-") as tmp:
        home = Path(tmp).resolve()
        env = {k: v for k, v in env.items() if not k.startswith("GIT_")}
        env.pop("COLORTERM", None)
        env.update(HOME=str(home), XDG_CONFIG_HOME=str(home), TIDAL_REDUCED_MOTION="1",
                   GIT_CONFIG_NOSYSTEM="1", GIT_CEILING_DIRECTORIES=str(home))
        repo = home / "project"
        repo.mkdir()
        log = home / "data.txt"
        log.write_bytes(b"INFO data imported\nERROR code 4\n")
        (repo / "notes.txt").write_bytes(b"Review this change\n")
        for command in (["init", "-q"], ["add", "notes.txt"]):
            subprocess.run(["git", *command], check=True, env=env, cwd=repo, timeout=TIMEOUT)
        # Every interactive executable. Meter writes progress without taking input.
        # Wait for initial data, then assert whole labels at 16 columns.
        cases = {
            "changes": (("--sample", "--split"), "prompt.zig", ("@@", "q Quit", "↑↓ Move")),
            "choose": ((), "東京", ("Filter", "Esc", "東京")),
            "commands": ((), "Ctrl+P", ("Ctrl+P", "Esc Quit")),
            "compose": ((), "Submit", ("Ctrl+S", "Esc")),
            "contact-sheet": ((ROOT / "examples/review/mobile.png",), "390×790", ("20×6", "q quits")),
            "demo": ((), "Tidal Kit", ("36 × 12 minimum", "Ctrl+C")),
            "easing": ((), "cubic-bezier", ("34 × 10", "q quit")),
            "editor": ((), "scratch.zig", ("28 x 7 minimum", "Ctrl+Q")),
            "files": ((repo,), "notes.txt", ("project/", "notes.txt")),
            "gallery": ((), "Gallery", ("52×16", "Ctrl+C")),
            "hybrid": (("--cells",), "Paper Tide", ("38×10", "q quit")),
            "inspect": (("--images=cells",), "16,735 changed", ("?", "q Quit")),
            "jobs": ((), "Job queue", ("Enter", "Esc")),
            "logs": ((log,), "L2/2", ("Tab", "Esc", "F1")),
            "palette": ((), "Palette", ("40 × 11", "Quit")),
            "plot": ((), "Blackbody", ("28 × 9", "q Quit")),
            "projects": ((), "Project review", ("30×9", "quit")),
            "preferences": ((), "Notifications", ("Resize to 24×6",)),
            "scroll-form": ((), "Notifications", ("Ctrl+S save", "Esc", "Save", "Cancel")),
            "sheet": ((), "Reykjavík", ("E3", "q Quit")),
            "stream": ((), "first line", ("Space", "Esc")),
            "studio": (("--cells", "--still"), "Tidal Studio", ("36 x 13 minimum", "q quit")),
            "tidal-review": (("--repo", repo, "--staged"), "notes.txt", ("@@", "Tab Files", "? q")),
            "timings": ((), "Timings", ("24 × 6 minimum", "q quit")),
            "worker": (("--sample",), "Enter hash", ("Enter hash", "Esc")),
        }
        missing = (set(APPS) - {"meter"}) ^ set(cases)
        if missing:
            raise AssertionError(f"resize cases differ from interactive SDK apps: {sorted(missing)}")
        records = {"choose": "London\n東京\nLima\nNew York\n".encode(), "stream": b"first line\n"}
        for name, (args, ready, compact) in cases.items():
            size = (40, 10)
            try:
                with ExitStack() as stack:
                    s = Session(stack, lib, prefix / "bin" / name, size, env,
                                args=args, records=records.get(name))
                    initial = s.expect(ready)
                    for size in ((72, 17), (71, 17), (60, 17), (59, 17), (26, 6),
                                 (16, 4), (4, 2), (1, 1), (96, 24), (40, 10)):
                        labels = compact if size == (16, 4) else ()
                        s.check_resize(size, *labels, exact=initial if size == (40, 10) else None)
                    if name == "scroll-form":
                        resize_form(s)
                    elif name == "preferences":
                        resize_preferences(s)
                    s.finish(b"\x03", b"" if name == "compose" else None)
            except (AssertionError, OSError, subprocess.TimeoutExpired) as exc:
                raise SystemExit(f"FAIL resize {name} {mode} {size}: {exc}") from exc
            print("PASS resize", name, mode)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prefix", type=Path, default=ROOT / "zig-out", help="directory containing bin/")
    parser.add_argument("--library", type=Path, help="path to the libvterm shared library")
    parser.add_argument("--live", action="store_true", help="also verify output-only CLI status and scrollback")
    parser.add_argument("--stream", action="store_true", help="also verify split UTF-8 and sanitized pipe output")
    parser.add_argument("--resize", action="store_true", help="also resize every interactive app (requires Git)")
    parser.add_argument("--width", action="store_true", help="also compare full and sparse frames using libtidal.so")
    args = parser.parse_args()
    try:
        lib = library(str(args.library.resolve()) if args.library else None)
    except (OSError, AttributeError) as exc:
        parser.error(f"cannot load libvterm ({exc}). See docs/VTERM.md or use --library.")
    if args.live:
        live_output(lib, args.prefix.resolve())
    if args.width:
        for inline in (False, True):
            width_changes(lib, args.prefix.resolve(), inline)
    for mode in ("color", "NO_COLOR"):
        env = dict(os.environ, TERM="xterm-256color")
        env.pop("NO_COLOR", None)
        if mode == "NO_COLOR":
            env["NO_COLOR"] = "1"
        if args.resize:
            resize_bursts(lib, args.prefix.resolve(), env, mode)
            resize_screens(lib, args.prefix.resolve(), env, mode)
        if args.stream:
            with ExitStack() as stack:
                stream(Session(stack, lib, args.prefix.resolve() / "bin/stream", (98, 18), env))
            print("PASS Stream split UTF-8 and sanitized output", mode)
        for name, sizes in (("projects", SIZES), ("compose", [(60, 12)])):
            exe = args.prefix.resolve() / "bin" / name
            for size in sizes:
                label = f"{exe} {size[0]}x{size[1]} {mode}"
                try:
                    dims = list(map(str, size)) if name == "projects" else []
                    result = subprocess.run([exe, "--snapshot", *dims], env=env, stdin=subprocess.DEVNULL,
                                            capture_output=True, timeout=TIMEOUT)
                    if result.returncode or result.stderr:
                        raise AssertionError(f"--snapshot exit={result.returncode}, stderr={result.stderr!r}")
                    with ExitStack() as stack:
                        session = Session(stack, lib, exe, size, env)
                        if name == "projects":
                            projects(session, size, result.stdout.decode())
                        else:
                            compose(session, result.stdout.decode())
                except (AssertionError, OSError, subprocess.TimeoutExpired) as exc:
                    raise SystemExit(f"FAIL {label}: {exc}") from exc
                print("PASS", label)


if __name__ == "__main__":
    main()
