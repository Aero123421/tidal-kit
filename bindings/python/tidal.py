"""Tidal ABI v1 for Python 3.9+. Uses only the standard library.

Run zig build in the repository root first, or provide a trusted library
path explicitly. Keep each screen on its creating thread. Tidal owns no
terminal state: consume render() bytes in order using your own output loop.
"""
import ctypes as C
import math
import struct
import sys
import platform
import threading
import weakref
from contextlib import contextmanager
from dataclasses import dataclass
from enum import IntFlag, IntEnum
from functools import lru_cache
from pathlib import Path

__version__ = "2.0.0"
__all__ = ["Tidal", "Attr", "Mode", "Batch", "Decoder",
           "KeyEvent", "MouseEvent", "FocusEvent", "PasteEvent"]

_BG, _FG, _ACCENT = 0x0B0E18, 0xF2F1FC, 0x69E1E5
_MAX = 1 << 20


class Mode(IntEnum):
    RGB = 0
    INDEXED = 1
    MONO = 2


class Attr(IntFlag):
    BOLD = 1
    DIM = 2
    ITALIC = 4
    UNDERLINE = 8
    REVERSE = 16
    STRIKE = 32


@lru_cache(maxsize=4)
def _load(path):
    lib = C.CDLL(str(path))
    u, p, b = C.c_uint32, C.c_void_p, C.c_char_p

    def bind(name, result, *args):
        fn = getattr(lib, "tidal_" + name)
        fn.argtypes, fn.restype = args, result
        return fn

    if bind("version", u)() != 1:
        raise RuntimeError("Expected Tidal ABI 1")
    # ABI 1 permits additive exports. Older RGB-only builds can still
    # draw directly. A requested extension must be present.
    if hasattr(lib, "tidal_set_mode"):
        bind("set_mode", u, p, u)
    if hasattr(lib, "tidal_batch"):
        bind("batch", u, p, b, u, b, u)
    if hasattr(lib, "tidal_parser_size"):
        bind("parser_size", u)
        bind("parser_reset", u, p)
        bind("parser_step", u, p, u, p)
    bind("create", p, u, u)
    bind("destroy", None, p)
    bind("resize", u, p, u, u)
    bind("clear", None, p, u)
    bind("fill", None, p, u, u, u, u, u, u, u, u)
    bind("text", u, p, u, u, u, b, u, u, u, u)
    bind("width", u, b, u)
    bind("panel", None, p, u, u, u, u, u, u)
    bind("line", None, p, u, u, u, u, u)
    bind("progress", None, p, u, u, u, u, u, u)
    bind("invalidate", None, p)
    bind("render", u, p)
    bind("output", p, p)
    if hasattr(lib, "tidal_snapshot"):
        bind("snapshot", u, p, p, u)
    return lib


def _library(path):
    if path is not None:
        return _load(Path(path).resolve(strict=True))
    folder = Path(__file__).resolve().parent
    subdir, name = {
        "win32": ("bin", "tidal.dll"),
        "darwin": ("lib", "libtidal.dylib"),
    }.get(sys.platform, ("lib", "libtidal.so"))
    choices = [folder / name]
    # A wheel contains the binary next to __init__.py. Only search the
    # checkout for alternate builds when importing bindings/python/tidal.py.
    if folder.name == "python" and folder.parent.name == "bindings":
        root = folder.parent.parent
        choices.append(root / "zig-out" / subdir / name)
        target = {("Darwin", "arm64"): "macos-arm64",
                  ("Linux", "x86_64"): "linux-x64",
                  ("Linux", "aarch64"): "linux-arm64",
                  ("Linux", "arm64"): "linux-arm64",
                  ("Windows", "amd64"): "windows-x64",
                  ("Windows", "x86_64"): "windows-x64"}.get(
                      (platform.system(), platform.machine().lower()))
        if target:
            choices.append(root / "dist" / target / subdir / name)
    for candidate in choices:
        if candidate.is_file():
            return _load(candidate)
    raise FileNotFoundError(f"Build {name} with zig build or pass library=path")


def _uint(n, maximum=0x7FFFFFFF):
    if type(n) is not int:
        raise TypeError("Expected an integer")
    if not 0 <= n <= maximum:
        raise ValueError(f"Integer out of range 0..{maximum}")
    return n


def _size(w, h):
    if not _uint(w, 8192) or not _uint(h, 8192) or w * h > _MAX:
        raise ValueError("Expected a nonempty grid of at most 1,048,576 cells")


def _rgb(n):
    return _uint(n, 0xFFFFFF)


def _attrs(n):
    return _uint(int(n) if isinstance(n, Attr) else n, 63)


def _encode(value):
    if type(value) not in (str, bytes):
        raise TypeError("Expected str or bytes")
    if len(value) > _MAX:
        raise ValueError("Text exceeds 1 MiB")
    data = value.encode("utf-8") if type(value) is str else value
    if len(data) > _MAX:
        raise ValueError("UTF-8 text exceeds 1 MiB")
    return data


def _scalar(ch):
    if type(ch) is not str or len(ch) != 1 or 0xD800 <= ord(ch) <= 0xDFFF:
        raise ValueError("Expected a single Unicode scalar")
    return ord(ch)


def _level(value):
    if type(value) not in (int, float) or (type(value) is float and not math.isfinite(value)):
        raise ValueError("Expected a finite number")
    return round(1000 * max(0, min(value, 1)))


_RECORD = struct.Struct("<9I")


class Batch:
    """Reusable list of typed draw calls. The surface is borrowed only at submission."""

    __slots__ = ("_table", "_strings", "_packed")

    def __init__(self, records=()):
        self._table, self._strings = bytearray(), bytearray()
        self._packed = None
        methods = {"fill": self.fill, "text": self.text,
                   "line": self.line, "progress": self.progress}
        for record in records:
            if type(record) is not dict or record.get("op") not in methods:
                raise ValueError("Expected a fill, text, line or progress record")
            params = dict(record)
            methods[params.pop("op")](**params)

    def __len__(self):
        return len(self._table) // _RECORD.size

    def _pack(self):
        if self._packed is None:
            self._packed = (bytes(self._table), bytes(self._strings))
        return self._packed

    def _push(self, op, x, y, w, h, value, fg, bg, attrs, data=b""):
        if len(self) >= 16384:
            raise ValueError("A batch holds up to 16384 draws")
        if len(self._strings) + len(data) > _MAX:
            raise ValueError("Batch text exceeds 1 MiB")
        encoded = _RECORD.pack(op, _uint(x), _uint(y), _uint(w), _uint(h), value,
                               _rgb(fg), _rgb(bg), _attrs(attrs))
        self._packed = None
        self._table.extend(encoded)
        self._strings.extend(data)
        return self

    def text(self, x, y, value, *, fg=_FG, bg=_BG, attrs=0, max_width=None):
        data = _encode(value)
        width = 8192 if max_width is None else max_width
        return self._push(2, x, y, width, len(data), len(self._strings), fg, bg, attrs, data)

    def fill(self, x, y, width, height, ch=" ", *, fg=_FG, bg=_BG, attrs=0):
        return self._push(1, x, y, width, height, _scalar(ch), fg, bg, attrs)

    def line(self, x, y, x1, y1, fg=_ACCENT):
        return self._push(3, x, y, x1, y1, 0, fg, 0, 0)

    def progress(self, x, y, width, value, *, fg=_ACCENT, bg=_BG):
        return self._push(4, x, y, width, 0, _level(value), fg, bg, 0)


class Tidal:
    """An owned drawing surface. Use as a context manager or call close()."""

    __slots__ = ("_lib", "_owner", "_width", "_height", "_handle", "_cleanup", "_mode",
                 "__weakref__")

    def __init__(self, width: int, height: int, *, library=None, mode=Mode.RGB):
        _size(width, height)
        self._owner = threading.current_thread()
        self._lib = _library(library)
        self._width, self._height = width, height
        self._handle = self._lib.tidal_create(width, height)
        if not self._handle:
            raise MemoryError("Tidal allocation failed")
        self._cleanup = weakref.finalize(self, self._lib.tidal_destroy, self._handle)
        try:
            self.set_mode(mode)
        except BaseException:
            self.close()
            raise

    def __reduce_ex__(self, protocol):
        raise TypeError("Tidal instances cannot be copied or serialized")

    @property
    def _ctx(self):
        if threading.current_thread() is not self._owner:
            raise RuntimeError("Use this screen only on its creating thread")
        if not self._cleanup.alive:
            raise RuntimeError("Tidal screen is closed")
        return self._handle

    @property
    def width(self):
        return self._width

    @property
    def height(self):
        return self._height

    @property
    def mode(self) -> Mode:
        return self._mode

    def set_mode(self, mode):
        """Set RGB, indexed or monochrome and repaint on the next change of mode."""
        if type(mode) is str:
            try:
                mode = Mode[mode.upper()]
            except KeyError:
                raise ValueError("Expected rgb, indexed or mono") from None
        elif type(mode) in (int, Mode):
            mode = Mode(mode)
        else:
            raise TypeError("Expected a Mode or color mode name")
        ctx = self._ctx
        if hasattr(self._lib, "tidal_set_mode"):
            if not self._lib.tidal_set_mode(ctx, mode.value):
                raise RuntimeError("Tidal rejected color mode")
        elif mode != Mode.RGB:
            raise RuntimeError("Rebuild Tidal for color modes")
        self._mode = mode

    def close(self):
        if self._cleanup.alive:
            self._ctx  # Check thread affinity before destruction.
            self._cleanup()

    def __enter__(self):
        self._ctx
        return self

    def __exit__(self, *exc):
        self.close()

    def measure(self, value) -> int:
        """Count terminal cells under the renderer's Unicode policy."""
        self._ctx
        data = _encode(value)
        return self._lib.tidal_width(data, len(data)) if data else 0

    def resize(self, width, height):
        _size(width, height)
        ctx = self._ctx
        if (width, height) == (self.width, self.height):
            return
        if not self._lib.tidal_resize(ctx, width, height):
            raise MemoryError("Tidal resize failed")
        self._width, self._height = width, height

    def clear(self, bg=_BG):
        self._lib.tidal_clear(self._ctx, _rgb(bg))

    def fill(self, x, y, width, height, ch=" ", *, fg=_FG, bg=_BG, attrs=0):
        self._lib.tidal_fill(self._ctx, _uint(x), _uint(y), _uint(width),
                             _uint(height), _scalar(ch), _rgb(fg), _rgb(bg), _attrs(attrs))

    def text(self, x, y, value, *, fg=_FG, bg=_BG, attrs=0, max_width=None) -> int:
        """Draw a clipped line of str or UTF-8 bytes. Return cells drawn."""
        data = _encode(value)
        limit = self.width if max_width is None else _uint(max_width)
        return self._lib.tidal_text(self._ctx, _uint(x), _uint(y), limit, data,
                                    len(data), _rgb(fg), _rgb(bg), _attrs(attrs))

    def panel(self, x, y, width, height, *, fg=_ACCENT, bg=_BG):
        self._lib.tidal_panel(self._ctx, _uint(x), _uint(y), _uint(width),
                              _uint(height), _rgb(fg), _rgb(bg))

    def line(self, x0, y0, x1, y1, fg=_ACCENT):
        """Draw in Braille subpixels. Each cell is 2 wide by 4 high."""
        self._lib.tidal_line(self._ctx, _uint(x0), _uint(y0), _uint(x1), _uint(y1), _rgb(fg))

    def progress(self, x, y, width, value, *, fg=_ACCENT, bg=_BG):
        """Draw a fraction, clamped to the interval [0, 1]."""
        level = _level(value)
        self._lib.tidal_progress(self._ctx, _uint(x), _uint(y), _uint(width),
                                 level, _rgb(fg), _rgb(bg))

    def batch(self, records):
        """Validate then submit an iterable of draw dictionaries or a reusable Batch."""
        self._ctx
        if not isinstance(records, Batch):
            records = Batch(records)
        if not hasattr(self._lib, "tidal_batch"):
            raise RuntimeError("Rebuild Tidal for batch drawing")
        table, strings = records._pack()
        count = len(table) // _RECORD.size
        if count and not self._lib.tidal_batch(self._ctx, table, count, strings, len(strings)):
            raise ValueError("Tidal rejected the batch or its total drawing cost")

    @contextmanager
    def commands(self):
        """Defer drawing until the block exits successfully. Does not render."""
        self._ctx
        batch = Batch()
        yield batch
        self.batch(batch)

    def invalidate(self):
        """Force a full repaint after dropping a frame or switching outputs."""
        self._lib.tidal_invalidate(self._ctx)

    def snapshot(self) -> str:
        """Plain cell contents, LF-separated. Does not consume a frame."""
        if not hasattr(self._lib, "tidal_snapshot"):
            raise RuntimeError("snapshot requires a Tidal library >= 1.2.0")
        n = self._lib.tidal_snapshot(self._ctx, None, 0)
        if n == 0xFFFFFFFF:
            raise RuntimeError("Tidal snapshot failed")
        out = C.create_string_buffer(n)
        if self._lib.tidal_snapshot(self._ctx, out, n) != n:
            raise RuntimeError("Tidal snapshot changed")
        return out.raw.decode("utf-8")

    def render(self) -> bytes:
        """Commit the ANSI diff and copy it into owned bytes. Empty if unchanged."""
        ctx = self._ctx
        n = self._lib.tidal_render(ctx)
        if n == 0xFFFFFFFF:
            raise RuntimeError("Tidal rendering failed")
        if not n:
            return b""
        data = self._lib.tidal_output(ctx)
        if not data:
            raise RuntimeError("Tidal returned no data")
        return C.string_at(data, n)


@dataclass(frozen=True)
class KeyEvent:
    code: str
    text: str = ""
    ctrl: bool = False
    alt: bool = False
    shift: bool = False


@dataclass(frozen=True)
class MouseEvent:
    button: str
    kind: str
    x: int
    y: int
    ctrl: bool = False
    alt: bool = False
    shift: bool = False


@dataclass(frozen=True)
class FocusEvent:
    focused: bool


@dataclass(frozen=True)
class PasteEvent:
    """Pasted bytes are data, never shortcuts. Display with Tidal.text."""
    data: bytes
    truncated: bool = False

    @property
    def text(self) -> str:
        return self.data.decode("utf-8", "replace")


_EVENT = struct.Struct("<6I")
_KEYS = ("char", "enter", "tab", "escape", "backspace", "up", "down", "left",
         "right", "home", "end", "page_up", "page_down", "insert", "delete",
         "f1", "f2", "f3", "f4", "f5", "f6", "f7", "f8", "f9", "f10", "f11", "f12")
_BUTTONS = ("left", "middle", "right", "none",
            "wheel_up", "wheel_down", "wheel_left", "wheel_right")
_MOUSE_KINDS = ("press", "release", "move")


class Decoder:
    """Stream a terminal's raw VT input. No stdin reads or mode changes.

    Feed at most 65536 bytes per call. Call timeout() after a short idle
    interval to distinguish a lone Escape from a partial key sequence.
    """
    __slots__ = ("_lib", "_owner", "_state", "_out", "_paste", "_limit", "_truncated")

    def __init__(self, *, max_paste_bytes=65536, library=None):
        self._owner = threading.current_thread()
        self._limit = _uint(max_paste_bytes, _MAX)
        self._lib = _library(library)
        if not hasattr(self._lib, "tidal_parser_size"):
            raise RuntimeError("Rebuild Tidal for VT input decoding")
        size = self._lib.tidal_parser_size()
        if not 1 <= size <= _MAX:
            raise RuntimeError("Invalid Tidal parser size")
        self._state = C.create_string_buffer(size)
        self._out = C.create_string_buffer(_EVENT.size)
        self._paste = bytearray()
        self.reset()

    def __reduce_ex__(self, protocol):
        raise TypeError("A Tidal decoder cannot be copied or serialized")

    def _check(self):
        if threading.current_thread() is not self._owner:
            raise RuntimeError("Use the decoder only on its creating thread")

    def reset(self):
        self._check()
        if not self._lib.tidal_parser_reset(self._state):
            raise RuntimeError("Tidal input reset failed")
        self._paste.clear()
        self._truncated = False

    def feed(self, data: bytes) -> list:
        self._check()
        if type(data) not in (bytes, bytearray):
            raise TypeError("Expected bytes or bytearray")
        if len(data) > 65536:
            raise ValueError("Feed up to 65536 bytes at a time")
        events = []
        for b in bytes(data):
            self._step(b, events)
        return events

    def timeout(self) -> list:
        self._check()
        events = []
        self._step(257, events)
        return events

    def _step(self, action, events):
        step = self._lib.tidal_parser_step
        while True:
            emitted = step(self._state, action, self._out)
            if emitted:
                kind, code, cp, flags, x, y = _EVENT.unpack_from(self._out)
                if kind == 1:
                    events.append(KeyEvent(_KEYS[code], chr(cp) if code == 0 else "",
                                           bool(flags & 1), bool(flags & 2), bool(flags & 4)))
                elif kind == 2:
                    events.append(MouseEvent(_BUTTONS[code], _MOUSE_KINDS[cp], x, y,
                                             bool(flags & 1), bool(flags & 2), bool(flags & 4)))
                elif kind == 3:
                    events.append(FocusEvent(bool(cp)))
                elif kind == 4:
                    self._paste.clear()
                    self._truncated = False
                elif kind == 5:
                    if len(self._paste) < self._limit:
                        self._paste.append(cp)
                    else:
                        self._truncated = True
                elif kind == 6:
                    events.append(PasteEvent(bytes(self._paste), self._truncated))
                    self._paste.clear()
                else:
                    raise RuntimeError("Invalid Tidal event kind")
            if action == 256 and not emitted:
                return
            action = 256
