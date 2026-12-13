"""Tidal ABI v1 for Python 3.9+. Uses only the standard library.

Install a wheel, build in the repository root or pass a trusted library
path explicitly. Keep each surface on its creating thread. Consume render()
bytes in your own output loop, or use App to manage a terminal session.
"""
import ctypes as C
import math
import os
import struct
import sys
import platform
import threading
import weakref
from contextlib import contextmanager
from dataclasses import dataclass
from enum import Enum, IntFlag, IntEnum
from functools import lru_cache
from pathlib import Path

__version__ = "2.0.0"
__all__ = ["Tidal", "Attr", "Mode", "Batch", "Decoder",
           "KeyEvent", "MouseEvent", "FocusEvent", "PasteEvent",
           "PixelSurface", "PngError", "PngStatus", "App", "Action"]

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
    if hasattr(lib, "tidal_draw_rgb"):
        bind("draw_rgb", u, p, u, u, u, u, p, u, u, u, u, u, u)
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


def _library(path, *, pixels=False):
    load = _load_pixels if pixels else _load
    if path is not None:
        return load(Path(path).resolve(strict=True))
    folder = Path(__file__).resolve().parent
    subdir, name = {
        "win32": ("bin", "tidal.dll"),
        "darwin": ("lib", "libtidal.dylib"),
    }.get(sys.platform, ("lib", "libtidal.so"))
    if pixels:
        name = name.replace("tidal.", "tidal_pixels.")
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
            return load(candidate)
    step = "pixels" if pixels else "native"
    raise FileNotFoundError(f"Build {name} with zig build {step} or pass library=path")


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

    def draw_rgb(self, data, src_width, src_height, x=0, y=0, width=None, height=None,
                 *, fit="contain", mode="quadrants", background=0):
        """Draw packed RGB24 into a cell rectangle. No pixel library is required.

        fit: contain, stretch, cover. mode: quadrants, half, mono. A mono
        screen always uses luminance characters. App can also present this
        image as pixels when images="auto" or images="kitty".
        """
        data = _bitmap(data, src_width, src_height, 3, limit=16 * _MAX)
        self._draw_rgb((data, src_width, src_height), x, y, width, height, fit, mode, background)

    def _draw_rgb(self, source, x, y, width, height, fit, mode, background):
        if not hasattr(self._lib, "tidal_draw_rgb"):
            raise RuntimeError("Rebuild Tidal for RGB cell drawing")
        fits = ("contain", "stretch", "cover")
        modes = ("quadrants", "half", "mono")
        if type(fit) is not str or fit not in fits:
            raise ValueError("Expected fit to be contain, stretch or cover")
        if type(mode) is not str or mode not in modes:
            raise ValueError("Expected image mode to be quadrants, half or mono")
        fit, mode = fits.index(fit), modes.index(mode)
        x, y = _uint(x), _uint(y)
        width = max(0, self.width - x) if width is None else _uint(width)
        height = max(0, self.height - y) if height is None else _uint(height)
        background = _rgb(background)
        data, w, h = source._buffer() if isinstance(source, PixelSurface) else source
        if not self._lib.tidal_draw_rgb(self._ctx, x, y, width, height, data, 3 * w * h,
                                        w, h, fit, mode, background):
            raise ValueError("Tidal rejected the RGB image or placement")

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


class _Events:
    """Assemble native parser or session words into the same owned events."""

    __slots__ = ("limit", "paste", "truncated")

    def __init__(self, limit):
        self.limit = _uint(limit, _MAX)
        self.paste = bytearray()
        self.truncated = False

    def reset(self):
        self.paste.clear()
        self.truncated = False

    def decode(self, words):
        kind, code, cp, flags, x, y = _EVENT.unpack_from(words)
        if kind == 1:
            return KeyEvent(_KEYS[code], chr(cp) if code == 0 else "",
                            bool(flags & 1), bool(flags & 2), bool(flags & 4))
        if kind == 2:
            return MouseEvent(_BUTTONS[code], _MOUSE_KINDS[cp], x, y,
                              bool(flags & 1), bool(flags & 2), bool(flags & 4))
        if kind == 3:
            return FocusEvent(bool(cp))
        if kind == 4:
            self.reset()
        elif kind == 5:
            if len(self.paste) < self.limit:
                self.paste.append(cp)
            else:
                self.truncated = True
        elif kind == 6:
            event = PasteEvent(bytes(self.paste), self.truncated)
            self.reset()
            return event
        else:
            raise RuntimeError("Invalid Tidal event kind")
        return None


class Decoder:
    """Stream a terminal's raw VT input. No stdin reads or mode changes.

    Feed at most 65536 bytes per call. Call timeout() after a short idle
    interval to distinguish a lone Escape from a partial key sequence.
    """
    __slots__ = ("_lib", "_owner", "_state", "_out", "_events")

    def __init__(self, *, max_paste_bytes=65536, library=None):
        self._owner = threading.current_thread()
        self._events = _Events(max_paste_bytes)
        self._lib = _library(library)
        if not hasattr(self._lib, "tidal_parser_size"):
            raise RuntimeError("Rebuild Tidal for VT input decoding")
        size = self._lib.tidal_parser_size()
        if not 1 <= size <= _MAX:
            raise RuntimeError("Invalid Tidal parser size")
        self._state = C.create_string_buffer(size)
        self._out = C.create_string_buffer(_EVENT.size)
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
        self._events.reset()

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
                event = self._events.decode(self._out)
                if event is not None:
                    events.append(event)
            if action == 256 and not emitted:
                return
            action = 256


@lru_cache(maxsize=4)
def _load_pixels(path):
    """Load the independent pixel ABI only when a surface is constructed."""
    lib = C.CDLL(str(path))
    u, i, p, b, f = C.c_uint32, C.c_int32, C.c_void_p, C.c_char_p, C.c_float

    def bind(name, result, *args):
        fn = getattr(lib, "tidal_pixels_" + name)
        fn.argtypes, fn.restype = args, result
        return fn

    if bind("version", u)() != 1:
        raise RuntimeError("Expected Tidal Pixels ABI 1")
    bind("create", p, u, u)
    bind("destroy", None, p)
    bind("resize", u, p, u, u)
    bind("width", u, p)
    bind("height", u, p)
    bind("data", p, p)
    bind("push_clip", u, p, f, f, f, f)
    bind("pop_clip", u, p)
    bind("clear", u, p, u)
    bind("pixel", u, p, i, i, u, u)
    bind("rect", u, p, f, f, f, f, f, u, u)
    bind("border", u, p, f, f, f, f, f, f, u, u)
    bind("gradient", u, p, f, f, f, f, f, u, u, u)
    bind("shadow", u, p, f, f, f, f, f, f, u, u)
    bind("glass", u, p, f, f, f, f, f, u, u, u)
    bind("circle", u, p, f, f, f, u, u)
    bind("glow", u, p, f, f, f, u, u)
    bind("line", u, p, f, f, f, f, f, u, u)
    bind("composite", u, p, p, u, u, u, f, f, f, f, f, u)
    bind("mask", u, p, b, u, u, u, i, i, u, u)
    bind("measure", f, b, u, f, u, f)
    bind("text", f, p, f, f, b, u, f, u, f, u, u)
    bind("kitty", u, p, u, u, u)
    bind("remove_kitty", u, p, u)
    bind("output", p, p)
    if hasattr(lib, "tidal_pixels_load_png_status"):
        bind("load_png_status", u, p, b, u, u, u, u, u)
    elif hasattr(lib, "tidal_pixels_load_png"):
        bind("load_png", u, p, b, u, u, u, u)
    return lib


class PngStatus(IntEnum):
    OK = 0
    INVALID_OPTIONS = 1
    INVALID = 2
    UNSUPPORTED = 3
    TOO_LARGE = 4
    ANIMATED = 5
    NO_MEMORY = 6


class PngError(ValueError):
    """PNG replacement failed. The original image is still available."""

    def __init__(self, status):
        self.status = PngStatus(status)
        super().__init__("PNG decode failed: " + self.status.name.lower().replace("_", " "))


def _pixel_size(width, height, limit=8 * _MAX):
    if not _uint(width, 8192) or not _uint(height, 8192) or width * height > limit:
        raise ValueError(f"Expected a nonempty image of at most {limit:,} pixels")


def _number(value, low=-_MAX, high=_MAX):
    if type(value) not in (int, float):
        raise TypeError("Expected a number")
    if not low <= value <= high:
        raise ValueError(f"Expected a finite number in {low}..{high}")
    return value


def _integer(value, low=-(1 << 31), high=(1 << 31) - 1):
    if type(value) is not int:
        raise TypeError("Expected an integer")
    return _number(value, low, high)


def _box(x, y, width, height):
    return _number(x), _number(y), _number(width, 0), _number(height, 0)


def _font(value, size, bold, tracking):
    if type(bold) is not bool:
        raise TypeError("Expected bold to be a bool")
    data = _encode(value)
    if len(data) > 4096:
        raise ValueError("Pixel text exceeds 4096 UTF-8 bytes")
    return data, len(data), _number(size, 1, 256), int(bold), _number(tracking, -64, 64)


def _bitmap(data, width, height, channels, *, limit=8 * _MAX):
    _pixel_size(width, height, limit)
    size = width * height * channels
    with memoryview(data) as view:
        if view.nbytes != size:
            raise ValueError(f"Expected exactly {size} bytes")
        # The native call releases the GIL. Snapshot mutable inputs first.
        return data if type(data) is bytes else view.tobytes()


class PixelSurface:
    """Owned RGB24 image. Coordinates are absolute pixels, colors are 0xRRGGBB.

    Use on the creating thread with 'with' or close(). Alpha ranges from 0
    (transparent) to 255 (opaque). No native buffer escapes the surface.
    """

    __slots__ = ("_owner", "_lib", "_handle", "_cleanup", "_depth", "__weakref__")

    def __init__(self, width: int, height: int, *, library=None):
        _pixel_size(width, height)
        self._owner = threading.current_thread()
        self._lib = _library(library, pixels=True)
        self._depth = 0
        self._handle = self._lib.tidal_pixels_create(width, height)
        if not self._handle:
            raise MemoryError("Pixel surface allocation failed")
        self._cleanup = weakref.finalize(self, self._lib.tidal_pixels_destroy, self._handle)

    def __reduce_ex__(self, protocol):
        raise TypeError("Pixel surfaces cannot be copied or serialized")

    @property
    def _ctx(self):
        if threading.current_thread() is not self._owner:
            raise RuntimeError("Use this pixel surface only on its creating thread")
        if not self._cleanup.alive:
            raise RuntimeError("Pixel surface is closed")
        return self._handle

    def __enter__(self):
        self._ctx
        return self

    def __exit__(self, *exc):
        self.close()

    def close(self):
        if self._cleanup.alive:
            self._ctx
            self._cleanup()

    @property
    def width(self) -> int:
        return self._lib.tidal_pixels_width(self._ctx)

    @property
    def height(self) -> int:
        return self._lib.tidal_pixels_height(self._ctx)

    def _unclipped(self):
        self._ctx
        if self._depth:
            raise RuntimeError("Cannot replace the image inside a clip")

    def resize(self, width, height):
        """Clear to black if the dimensions change. Failure preserves the image."""
        self._unclipped()
        _pixel_size(width, height)
        if not self._lib.tidal_pixels_resize(self._ctx, width, height):
            raise MemoryError("Pixel surface resize failed")

    def _buffer(self):
        # Use the allocation's actual dimensions even in subclasses. Borrow
        # only until the next synchronous native call, never across a resize.
        ctx = self._ctx
        return (self._lib.tidal_pixels_data(ctx), self._lib.tidal_pixels_width(ctx),
                self._lib.tidal_pixels_height(ctx))

    def rgb(self) -> bytes:
        """Copy tightly packed RGB bytes in row order."""
        data, w, h = self._buffer()
        return C.string_at(data, w * h * 3)

    def copy_rgb(self, output):
        """Copy to a caller-owned writable contiguous buffer of exactly 3*w*h bytes."""
        with memoryview(output) as view:
            if view.readonly or not view.c_contiguous or view.itemsize != 1:
                raise TypeError("Expected a writable contiguous byte buffer")
            data, w, h = self._buffer()
            if view.nbytes != w * h * 3:
                raise ValueError("Output size must match the image")
            target = (C.c_ubyte * view.nbytes).from_buffer(view)
            C.memmove(target, data, view.nbytes)
        return output

    def write_rgb(self, data):
        """Replace all pixels with tightly packed RGB bytes of the same size."""
        with memoryview(data) as view:
            self._unclipped()
            target, w, h = self._buffer()
            if view.nbytes != w * h * 3:
                raise ValueError("Input size must match the image")
            source = data if type(data) is bytes else view.tobytes()
            C.memmove(target, source, view.nbytes)

    def load_png(self, data, *, max_width=1280, max_height=960, background=0xFFFFFF,
                 allow_tall=False):
        """Replace from PNG bytes, fitting within the bounds without enlargement."""
        self._unclipped()
        if type(allow_tall) is not bool:
            raise TypeError("Expected allow_tall to be a bool")
        _pixel_size(max_width, max_height)
        with memoryview(data) as view:
            if view.nbytes > 16 * _MAX:
                raise PngError(PngStatus.TOO_LARGE)
            data = data if type(data) is bytes else view.tobytes()
        args = (self._ctx, data, len(data), max_width, max_height, _rgb(background))
        if hasattr(self._lib, "tidal_pixels_load_png_status"):
            status = self._lib.tidal_pixels_load_png_status(*args, int(allow_tall))
            if status:
                raise PngError(status)
        elif not allow_tall and hasattr(self._lib, "tidal_pixels_load_png"):
            if not self._lib.tidal_pixels_load_png(*args):
                raise ValueError("Legacy Tidal Pixels library could not decode PNG")
        else:
            raise RuntimeError("Rebuild Tidal Pixels for this PNG operation")

    def _draw(self, fn, *args):
        if not fn(self._ctx, *args):
            raise ValueError(f"{fn.__name__} failed")

    @contextmanager
    def clip(self, x, y, width, height):
        """Intersect the active clip until block exit, including exceptional exit."""
        self._draw(self._lib.tidal_pixels_push_clip, *_box(x, y, width, height))
        self._depth += 1
        try:
            yield self
        finally:
            if self._cleanup.alive:
                self._draw(self._lib.tidal_pixels_pop_clip)
                self._depth -= 1

    def clear(self, color=0):
        self._draw(self._lib.tidal_pixels_clear, _rgb(color))

    def pixel(self, x, y, color, *, alpha=255):
        self._draw(self._lib.tidal_pixels_pixel, _integer(x), _integer(y),
                   _rgb(color), _uint(alpha, 255))

    def rect(self, x, y, width, height, color, *, radius=0, alpha=255):
        self._draw(self._lib.tidal_pixels_rect, *_box(x, y, width, height),
                   _number(radius, 0), _rgb(color), _uint(alpha, 255))

    def border(self, x, y, width, height, color, *, radius=0, thickness=1, alpha=255):
        self._draw(self._lib.tidal_pixels_border, *_box(x, y, width, height),
                   _number(radius, 0), _number(thickness, 0), _rgb(color), _uint(alpha, 255))

    def gradient(self, x, y, width, height, top, bottom, *, radius=0, alpha=255):
        self._draw(self._lib.tidal_pixels_gradient, *_box(x, y, width, height),
                   _number(radius, 0), _rgb(top), _rgb(bottom), _uint(alpha, 255))

    def shadow(self, x, y, width, height, color=0, *, radius=0, blur=8, alpha=128):
        self._draw(self._lib.tidal_pixels_shadow, *_box(x, y, width, height),
                   _number(radius, 0), _number(blur, 0, 256), _rgb(color), _uint(alpha, 255))

    def glass(self, x, y, width, height, tint=0xFFFFFF, *, radius=0, blur=8, alpha=64):
        """Blur the backdrop within a rounded rectangle and apply a tint."""
        self._draw(self._lib.tidal_pixels_glass, *_box(x, y, width, height),
                   _number(radius, 0), _uint(blur, 256), _rgb(tint), _uint(alpha, 255))

    def circle(self, cx, cy, radius, color, *, alpha=255):
        self._draw(self._lib.tidal_pixels_circle, _number(cx), _number(cy),
                   _number(radius, 0), _rgb(color), _uint(alpha, 255))

    def glow(self, cx, cy, radius, color, *, alpha=255):
        self._draw(self._lib.tidal_pixels_glow, _number(cx), _number(cy),
                   _number(radius, 0), _rgb(color), _uint(alpha, 255))

    def line(self, x0, y0, x1, y1, color, *, thickness=1, alpha=255):
        self._draw(self._lib.tidal_pixels_line, _number(x0), _number(y0),
                   _number(x1), _number(y1), _number(thickness, 0), _rgb(color),
                   _uint(alpha, 255))

    def mask(self, data, width, height, x, y, color, *, alpha=255):
        """Draw one byte of coverage per pixel, e.g. a host-shaped glyph."""
        data = _bitmap(data, width, height, 1)
        self._draw(self._lib.tidal_pixels_mask, data, len(data), width, height,
                   _integer(x, -_MAX, _MAX), _integer(y, -_MAX, _MAX),
                   _rgb(color), _uint(alpha, 255))

    def composite_rgb(self, data, src_width, src_height, x, y, width, height, *,
                      radius=0, alpha=255):
        """Scale a packed RGB24 image into the destination rectangle."""
        data = _bitmap(data, src_width, src_height, 3)
        self._draw(self._lib.tidal_pixels_composite, data, len(data), src_width, src_height,
                   *_box(x, y, width, height), _number(radius, 0), _uint(alpha, 255))

    def composite(self, source, x, y, width, height, *, radius=0, alpha=255):
        """Borrow another surface for the draw. Self-compositing uses a snapshot."""
        if not isinstance(source, PixelSurface):
            raise TypeError("Expected a PixelSurface")
        box = _box(x, y, width, height)
        radius, alpha = _number(radius, 0), _uint(alpha, 255)
        # Both owners stay live on this thread for the synchronous call.
        # The native compositor requires disjoint source and destination.
        data, w, h = source._buffer()
        size = 3 * w * h
        if source is self:
            data = C.string_at(data, size)
        self._draw(self._lib.tidal_pixels_composite, data, size, w, h,
                   *box, radius, alpha)

    def measure(self, value, *, size=16, bold=False, tracking=0) -> float:
        """Return the built-in font's advance in pixels."""
        self._ctx
        advance = self._lib.tidal_pixels_measure(*_font(value, size, bold, tracking))
        if advance < 0:
            raise ValueError("Expected valid UTF-8 pixel text")
        return advance

    def text(self, x, y, value, color=0xFFFFFF, *, size=16, bold=False, tracking=0,
             alpha=255) -> float:
        """Draw from the top left and return the advance in pixels."""
        font = _font(value, size, bold, tracking)
        advance = self._lib.tidal_pixels_text(self._ctx, _number(x), _number(y), *font,
                                              _rgb(color), _uint(alpha, 255))
        if advance < 0:
            raise ValueError("Expected valid UTF-8 pixel text")
        return advance

    def draw_to(self, ui: Tidal, x=0, y=0, width=None, height=None, *,
                fit="contain", mode="quadrants", background=0):
        """Draw into cells or an App image pane using the options of draw_rgb()."""
        if not isinstance(ui, Tidal):
            raise TypeError("Expected a Tidal screen")
        ui._draw_rgb(self, x, y, width, height, fit, mode, background)

    def _kitty(self, fn, image_id, *placement):
        if not _uint(image_id, 0xFFFFFFFF):
            raise ValueError("Kitty image IDs must be nonzero")
        n = fn(self._ctx, image_id, *placement)
        if not n:
            raise RuntimeError("Kitty command encoding failed")
        return C.string_at(self._lib.tidal_pixels_output(self._ctx), n)

    def kitty(self, image_id, cols, rows) -> bytes:
        """Encode a full Kitty image at the cursor without performing I/O."""
        _pixel_size(cols, rows)
        return self._kitty(self._lib.tidal_pixels_kitty, image_id, cols, rows)

    def remove_kitty(self, image_id) -> bytes:
        """Encode deletion of one owned Kitty image."""
        return self._kitty(self._lib.tidal_pixels_remove_kitty, image_id)


class Action(Enum):
    """Return from an App event or tick callback. None also means IGNORE."""

    IGNORE = 0
    REDRAW = 1
    QUIT = 2


@lru_cache(maxsize=4)
def _app_api(lib):
    """Bind only on entry, using the exact library that owns the screen."""
    u, p = C.c_uint32, C.c_void_p

    def bind(name, result, *args):
        fn = getattr(lib, "tidal_" + name)
        fn.argtypes, fn.restype = args, result

    try:
        bind("app_open_ex", p, u, u, u, u)
        bind("app_poll", u, p, u, p, p, u)
        if hasattr(lib, "tidal_app_images"):
            bind("app_images", u, p, p, u)
        bind("app_present", u, p, p)
        bind("app_close", u, p)
        bind("waker_create", p)
        bind("waker_notify", u, p)
        bind("waker_destroy", None, p)
    except AttributeError as err:
        raise RuntimeError("Rebuild the native Tidal library for App") from err
    return lib


def _terminal_mode():
    term = os.environ.get("TERM", "").lower()
    if os.environ.get("NO_COLOR") or term == "dumb":
        return Mode.MONO
    if os.environ.get("COLORTERM", "").lower() in ("truecolor", "24bit"):
        return Mode.RGB
    return Mode.INDEXED if term.endswith("-256color") else Mode.RGB


class App:
    """One native terminal session, entered with 'with' and run once.

    Only stop() may be called from another thread. The native loop owns
    input, presentation and terminal modes until the context exits.
    images="cells" is portable. "auto" allows image panes on supported
    local terminals. Use "kitty" only when compatibility is known.
    """

    def __init__(self, *, mouse=False, mode=None, tick_ms=0, max_paste_bytes=65536,
                 controlling_tty=False, inline_rows=0, images="cells", library=None):
        if type(mouse) is not bool or type(controlling_tty) is not bool:
            raise TypeError("Expected mouse and controlling_tty to be bools")
        self._rows = _uint(inline_rows, 8192)
        if self._rows and mouse:
            raise ValueError("Inline sessions do not support mouse input")
        protocols = ("cells", "auto", "kitty")
        if type(images) is not str or images not in protocols:
            raise ValueError("Expected images to be cells, auto or kitty")
        if images == "kitty" and (inline_rows or controlling_tty):
            raise ValueError("Kitty images require a full-screen stdin/stdout session")
        self._images = protocols.index(images)
        self._mouse = int(mouse)
        self._tty = int(controlling_tty)
        self._tick_ms = _uint(tick_ms, 0xFFFFFFFF)
        self._events = _Events(max_paste_bytes)
        self._mode = mode
        self._library = library
        self._lock = threading.Lock()
        self._owner = self._session = self._waker = None
        self._stopped = self._started = self._running = False

    def __reduce_ex__(self, protocol):
        raise TypeError("App sessions cannot be copied or serialized")

    def __enter__(self):
        if self._owner is not None:
            raise RuntimeError("App sessions cannot be reused")
        self._owner = threading.current_thread()
        mode = _terminal_mode() if self._mode is None else self._mode
        self._ui = Tidal(1, 1, mode=mode, library=self._library)
        try:
            self._lib = _app_api(self._ui._lib)
            if self._images and not hasattr(self._lib, "tidal_app_images"):
                if self._images == 2:
                    raise RuntimeError("Rebuild Tidal for Kitty image placement")
                self._images = 0  # Auto on older ABI 1 builds uses cells.
            self._waker = self._lib.tidal_waker_create()
            if not self._waker:
                raise OSError("Could not create a terminal waker")
            self._session = self._lib.tidal_app_open_ex(
                self._mouse, self._tick_ms, self._tty, self._rows)
            if not self._session:
                raise OSError("Could not open an exclusive TTY with the requested options")
            return self
        except BaseException:
            self._close()
            raise

    def __exit__(self, *exc):
        if threading.current_thread() is not self._owner or self._running:
            raise RuntimeError("Exit App on its owner thread after run() returns")
        self._close()

    def _close(self):
        try:
            session, self._session = self._session, None
            if session and not self._lib.tidal_app_close(session):
                raise OSError("Tidal could not fully restore the terminal")
        finally:
            # No producer can still be in notify after we detach under the lock.
            with self._lock:
                waker, self._waker = self._waker, None
            if waker:
                self._lib.tidal_waker_destroy(waker)
            self._events.reset()
            self._ui.close()

    def stop(self):
        """Request exit from any thread. Already running callbacks can finish."""
        with self._lock:
            self._stopped = True
            if self._waker and not self._lib.tidal_waker_notify(self._waker):
                raise OSError("Tidal could not wake the terminal")

    def run(self, draw, on_event, *, on_tick=None):
        """Run until QUIT, stop(), Ctrl+C or EOF. A redraw follows each resize.

        draw(ui) paints the borrowed screen and returns None. on_event(event)
        and on_tick() return an Action or None. Supply on_tick iff tick_ms > 0.
        """
        if not self._session or threading.current_thread() is not self._owner:
            raise RuntimeError("Use run() on the thread that entered the App context")
        if self._started:
            raise RuntimeError("Call run() only once per App")
        if not callable(draw) or not callable(on_event):
            raise TypeError("Expected draw and on_event callbacks")
        if self._tick_ms and not callable(on_tick):
            raise TypeError("A positive tick_ms requires an on_tick callback")
        if not self._tick_ms and on_tick is not None:
            raise ValueError("Set tick_ms to enable on_tick")
        self._started = self._running = True
        try:
            self._loop(draw, on_event, on_tick)
        finally:
            self._running = False

    def _loop(self, draw, on_event, on_tick):
        words = (C.c_uint32 * 6)()
        redraw = 0
        while not self._stopped:
            # Re-enter Python during idle waits so the main thread can
            # dispatch pending signals, even with ticks off or focus lost.
            step = self._lib.tidal_app_poll(self._session, redraw, words, self._waker, 200)
            redraw = 0
            if self._stopped or step == 0:
                return
            if step == 1:
                event = self._events.decode(words)
                if event is None:
                    continue
                action = on_event(event)
            elif step == 2:
                action = on_tick()
            elif step == 3:
                self._ui.resize(*_EVENT.unpack_from(words)[:2])
                if self._images and not self._lib.tidal_app_images(
                        self._session, self._ui._ctx, self._images):
                    raise OSError("Tidal could not prepare image placement")
                if draw(self._ui) is not None:
                    raise TypeError("draw must return None")
                if self._stopped:
                    return
                if not self._lib.tidal_app_present(self._session, self._ui._ctx):
                    raise OSError("Tidal terminal presentation failed")
                continue
            elif step in (4, 5):  # Wake or idle timeout
                continue
            else:
                raise OSError("Tidal terminal poll failed")
            if action is Action.QUIT:
                return
            if action is Action.REDRAW:
                redraw = 1
            elif action is not None and action is not Action.IGNORE:
                raise TypeError("Expected an Action or None from event or tick callback")
