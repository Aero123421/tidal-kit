"""Tidal ABI v1 for Python 3.9+. Uses only the standard library.

Install a wheel, build in the repository root or pass a trusted library
path explicitly. Keep each surface on its creating thread. Consume render()
bytes in your own output loop, or use App to manage a terminal session.
"""
import ctypes as C
import inspect
import math
import os
import struct
import sys
import platform
import threading
import weakref
from array import array
from contextlib import ExitStack, contextmanager
from dataclasses import dataclass, field, replace
from enum import Enum, IntFlag, IntEnum
from functools import lru_cache
from itertools import count, islice
from pathlib import Path
from types import FrameType, SimpleNamespace, TracebackType
from typing import (TYPE_CHECKING, Any, AsyncIterable, Callable, ClassVar, ContextManager, Generic,
                    Iterable, Iterator, Literal, NamedTuple, NoReturn, Optional, Sequence, SupportsIndex,
                    TypeVar, Union, cast, overload)

__version__ = "2.1.0"
__all__ = ["Tidal", "Canvas", "Layer", "Cell", "TextFit", "Attr", "Mode", "Batch", "Decoder",
           "color_scale", "contrast_ratio", "ink", "graphemes", "wrapped_height", "live_size",
           "Oklch", "IndexedColor", "indexed_color", "IndexedLine", "AnsiMatch",
           "Hint", "HintSpan", "HintLayout", "measure_hints", "Shortcut", "Shortcuts",
           "GuidePosition", "HintGuideLayout", "measure_hint_guide",
           "Style", "HintVariant", "HintPlacement", "HintBarOptions", "HintBarLayout", "measure_hint_bar",
           "DesignPart", "PartPatch", "DesignSystem", "Workspace", "RowLayout", "StatusFact", "StatusSlot",
           "FormLayout", "measure_form_row",
           "Event", "KeyEvent", "MouseEvent", "MousePixel", "FocusEvent", "PasteEvent",
           "Gesture", "GestureResult",
           "PixelSurface", "PixelHintBarLayout", "TextMetrics", "ImageViewport", "Sampling", "PngError", "PngStatus",
           "App", "Action", "AsyncUI", "run_async",
           "VectorPath", "PathCommand", "PathBounds", "PathNearest", "Transform", "FillRule",
           "Gradient", "GradientStop",
           "Document", "DocumentRange", "DocumentRow", "DocumentPosition", "DocumentHit", "DocumentSpan",
           "DiffView", "DiffInfo", "DiffRow",
           "Scale", "SeriesPoint", "TracePlot", "PixelTrace", "SampleRange", "Brush", "BrushResult",
           "Bezier", "Transition", "TransitionSample", "FrameInfo",
           "Field", "FieldResult", "FieldState", "FilterIndex", "find", "SearchExcerpt", "excerpt",
           "TextArea", "TextAreaState", "SubmissionState", "Edit",
           "Picker", "MultiPicker", "pick", "pick_many", "Choice", "PickConfirmation",
           "Command", "CommandPalette", "VirtualList", "Theme", "TestScreen", "Focus", "Region", "Route",
           "DataGrid", "GridState", "GridEffect", "GridRect", "GridSpan", "GridFrame", "Tiles",
           "TrackSpec", "Arrangement", "arrange", "FlowLayout", "flow",
           "Split", "SplitLayout", "Slider", "SliderResult", "Popup", "place_popup", "ImageMetrics", "PaneMap"]

_BG, _FG, _ACCENT = 0x0B0E18, 0xF2F1FC, 0x69E1E5
_MAX = 1 << 20


class Mode(IntEnum):
    RGB = 0
    INDEXED = 1
    MONO = 2

    @classmethod
    def detect(cls) -> "Mode":
        """Read the App color hints without opening or probing a terminal."""
        term = os.environ.get("TERM", "")
        term = term.lower() if len(term) <= 128 and term.isascii() else ""
        if os.environ.get("NO_COLOR") or term == "dumb":
            return cls.MONO
        if os.environ.get("WT_SESSION") or os.environ.get("COLORTERM", "").lower() in ("truecolor", "24bit"):
            return cls.RGB
        return cls.INDEXED if term.endswith("-256color") else cls.RGB


_Library = Optional[Union[str, os.PathLike[str]]]
_Mode = Union[Mode, int, str]
_Text = Union[str, bytes]
_AnsiColors = Literal["all", "foreground", "plain"]
_Records = Iterable[dict[str, Any]]
_Area = Union[tuple[int, int, int, int], list[int]]
_Fit = Literal["contain", "stretch", "cover"]
_ImageMode = Literal["quadrants", "half", "mono"]
_MousePixels = Literal["off", "auto", "zero_based", "one_based"]
_Images = Literal["cells", "auto", "kitty", "sixel"]
_LiveAction = Literal["update", "log", "finish", "clear"]
_LIVE_ACTIONS = ("update", "log", "finish", "clear")
_IMAGE_PROTOCOLS = {"cells": 0, "auto": 1, "kitty": 2, "sixel": 3}
_ALIGNMENTS = ("left", "center", "right")

# The ctypes stub names and Buffer ABC are unavailable at runtime on
# Python 3.9. Keep annotations introspectable without typing_extensions.
if TYPE_CHECKING:
    from ctypes import _NamedFuncPointer as _Native
    from typing_extensions import Buffer as _Buffer

    _ByRef = C._CArgObject
    _Indices = array[int]
    _Doubles = array[float]
else:
    _Buffer = Union[bytes, bytearray, memoryview, array]
    _Native = C._CFuncPtr
    _ByRef = type(C.byref(C.c_int()))
    _Indices = array
    _Doubles = array

_Words = C.Array[C.c_uint32]
_Prefix = TypeVar("_Prefix", bound=_Text)
_Output = TypeVar("_Output", bound=Union[bytearray, memoryview, _Indices])


class Attr(IntFlag):
    BOLD = 1
    DIM = 2
    ITALIC = 4
    UNDERLINE = 8
    REVERSE = 16
    STRIKE = 32


@dataclass(frozen=True)
class TextFit(Generic[_Prefix]):
    """Original prefix and its cell width, excluding any reserved ellipsis."""
    prefix: _Prefix
    cells: int
    clipped: bool


class Cell(NamedTuple):
    """A copy of a grid cell, with RGB colors before terminal conversion."""
    text: str
    width: int
    fg: int
    bg: int
    attrs: Attr


@lru_cache(maxsize=4)
def _load(path: Path) -> C.CDLL:
    lib = C.CDLL(str(path))
    u, p, b = C.c_uint32, C.c_void_p, C.c_char_p

    def bind(name: str, result: Optional[type], *args: type) -> _Native:
        fn: _Native = getattr(lib, "tidal_" + name)
        fn.argtypes, fn.restype = args, result
        return fn

    if bind("version", u)() != 1:
        raise RuntimeError("Expected Tidal ABI 1")
    # ABI 1 permits additive exports. Older RGB-only builds can still
    # draw directly. A requested extension must be present.
    if hasattr(lib, "tidal_set_mode"):
        bind("set_mode", u, p, u)
    if hasattr(lib, "tidal_restyle"):
        bind("restyle", u, p, p, u, u, u, u, u)
    if hasattr(lib, "tidal_button"):
        bind("button", u, p, p, b, u, u, p)
    if hasattr(lib, "tidal_button_ex"):
        bind("button_ex", u, p, p, b, u, u, p)
    if hasattr(lib, "tidal_checkbox"):
        bind("checkbox", u, p, p, b, u, u, u, p)
    if hasattr(lib, "tidal_label_style"):
        bind("label_style", u, p, p, b, u, u, u, u, u)
    if hasattr(lib, "tidal_markdown"):
        bind("markdown", u, p, p, b, u, u, p)
    if hasattr(lib, "tidal_hints"):
        bind("hints", u, p, p, p, u, p, p)
    if hasattr(lib, "tidal_hint_guide"):
        bind("hint_guide", u, p, p, p, p, u, p, p)
    if hasattr(lib, "tidal_hint_bar"):
        bind("hint_bar", u, p, p, p, u, p, p, p, p)
    if hasattr(lib, "tidal_overlay_size") and hasattr(lib, "tidal_overlay_rgb"):
        bind("overlay_size", u, p, p, p)
        bind("overlay_rgb", u, p, p, p, u, u, u, u)
    if hasattr(lib, "tidal_theme_preset"):
        bind("theme_preset", u, u, p)
    if hasattr(lib, "tidal_design_style"):
        bind("design_style", u, p, u, u, p)
    if hasattr(lib, "tidal_system_style"):
        bind("system_style", u, p, u, u, p)
    if hasattr(lib, "tidal_system_spacing"):
        bind("system_spacing", u, p, u, p)
    if hasattr(lib, "tidal_workspace_split"):
        bind("workspace_split", u, p, p, p, p)
    if hasattr(lib, "tidal_workspace_panel"):
        bind("workspace_panel", u, p, p, p, b, u, p)
    if hasattr(lib, "tidal_workspace_heading"):
        bind("workspace_heading", u, p, p, p, p)
    if hasattr(lib, "tidal_workspace_status"):
        bind("workspace_status", u, p, p, p, p, u, p)
    if hasattr(lib, "tidal_workspace_row"):
        bind("workspace_row", u, p, p, p, p, p)
    if hasattr(lib, "tidal_form_row"):
        bind("form_row", u, p, p, b, u, b, u, p, p, p)
    if hasattr(lib, "tidal_draw_rgb"):
        bind("draw_rgb", u, p, u, u, u, u, p, u, u, u, u, u, u)
    if hasattr(lib, "tidal_batch"):
        bind("batch", u, p, b, u, b, u)
    if hasattr(lib, "tidal_parser_size"):
        bind("parser_size", u)
        bind("parser_reset", u, p)
        bind("parser_step", u, p, u, p)
        if hasattr(lib, "tidal_parser_begin_read"):
            bind("parser_begin_read", u, p, p)
        if hasattr(lib, "tidal_parser_end_read"):
            bind("parser_end_read", u, p, p)
    bind("create", p, u, u)
    bind("destroy", None, p)
    bind("resize", u, p, u, u)
    bind("clear", None, p, u)
    bind("fill", None, p, u, u, u, u, u, u, u, u)
    bind("text", u, p, u, u, u, b, u, u, u, u)
    bind("width", u, b, u)
    if hasattr(lib, "tidal_grapheme_ends"):
        bind("grapheme_ends", u, b, u, p, u)
    if hasattr(lib, "tidal_fitted_width"):
        bind("fitted_width", u, b, u, u)
    if hasattr(lib, "tidal_fit_text"):
        bind("fit_text", u, b, u, u, u, p)
    bind("panel", None, p, u, u, u, u, u, u)
    bind("line", None, p, u, u, u, u, u)
    bind("progress", None, p, u, u, u, u, u, u)
    bind("invalidate", None, p)
    bind("render", u, p)
    if hasattr(lib, "tidal_render_inline"):
        bind("render_inline", u, p)
    if hasattr(lib, "tidal_render_live"):
        bind("render_live", u, p, u, u, b, u)
    if hasattr(lib, "tidal_live_size"):
        bind("live_size", u, u, p)
    bind("output", p, p)
    if hasattr(lib, "tidal_snapshot"):
        bind("snapshot", u, p, p, u)
    if hasattr(lib, "tidal_snapshot_svg"):
        bind("snapshot_svg", u, p, u, p, u)
    return lib


def _library(path: _Library, *, pixels: bool = False) -> C.CDLL:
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


# The bundled scripts and generated projects share these entry-point helpers.
# Importing the SDK or a model never changes standard streams or exit status.
def _example_tty() -> bool:
    return all(s is not None and not s.closed and s.isatty() for s in (sys.stdin, sys.stdout))


def _example_write(data: bytes) -> None:
    # Under python -u a raw write can succeed with only part of the payload.
    remaining = memoryview(data)
    while remaining:
        count = sys.stdout.buffer.write(remaining)
        if not count:
            raise OSError("stdout write made no progress")
        remaining = remaining[count:]


def _example_cli(main: Callable[[], Optional[int]], *, require_stdout: bool = True) -> NoReturn:
    from contextlib import redirect_stderr, suppress
    from io import StringIO

    name = Path(sys.argv[0]).stem
    out = sys.stdout
    if require_stdout and (out is None or out.closed):
        raise SystemExit(f"{name}: stdout is unavailable")

    def flush() -> None:
        if out is None or out.closed:
            return
        try:
            out.flush()
        except OSError:
            # Avoid a second failed flush and exit code 120 at shutdown.
            with suppress(OSError):
                out.close()
            raise

    try:
        with ExitStack() as stack:
            # argparse and print(file=None) otherwise send diagnostics to stdout.
            if sys.stderr is None or sys.stderr.closed:
                stack.enter_context(redirect_stderr(StringIO()))
            stack.callback(flush)
            status = main()
    except BrokenPipeError:
        raise SystemExit(1) from None
    except (OSError, ValueError, RuntimeError) as error:
        raise SystemExit(f"{name}: {error}") from None
    except KeyboardInterrupt:
        raise SystemExit(130) from None
    raise SystemExit(status)


def live_size(stream: Literal["stdout", "stderr"] = "stderr", *,
              library: _Library = None) -> Optional[tuple[int, int]]:
    """Return usable (columns, rows) for live output, or None for plain text.

    Query the process output descriptor, independent of stdin and Python
    stream replacements. The width already reserves one column for wrapping.
    Recheck before each refresh. Older libraries return None.
    """
    if type(stream) is not str or stream not in ("stdout", "stderr"):
        raise ValueError("Expected stdout or stderr")
    query = getattr(_library(library), "tidal_live_size", None)
    if query is None:
        return None
    size = (C.c_uint32 * 2)()
    if not query(1 if stream == "stdout" else 2, size):
        return None
    return size[0], size[1]


def _uint(n: int, maximum: int = 0x7FFFFFFF) -> int:
    if type(n) is not int:
        raise TypeError("Expected an integer")
    if not 0 <= n <= maximum:
        raise ValueError(f"Integer out of range 0..{maximum}")
    return n


def _size(w: int, h: int) -> None:
    if not _uint(w, 8192) or not _uint(h, 8192) or w * h > _MAX:
        raise ValueError("Expected a nonempty grid of at most 1,048,576 cells")


def _rgb(n: int) -> int:
    return _uint(n, 0xFFFFFF)


def _mode(mode: _Mode) -> Mode:
    if type(mode) is str:
        try:
            return Mode[mode.upper()]
        except KeyError:
            raise ValueError("Expected rgb, indexed or mono") from None
    if type(mode) is int or type(mode) is Mode:
        return Mode(mode)
    raise TypeError("Expected a Mode or color mode name")


def _attrs(n: int) -> int:
    return _uint(int(n) if isinstance(n, Attr) else n, 63)


def _encode(value: _Text, limit: int = _MAX) -> bytes:
    if type(value) not in (str, bytes):
        raise TypeError("Expected str or bytes")
    if len(value) > limit:
        raise ValueError(f"Text exceeds {limit:,} bytes")
    data = value.encode("utf-8") if isinstance(value, str) else value
    if len(data) > limit:
        raise ValueError(f"UTF-8 text exceeds {limit:,} bytes")
    return data


def _scalar(ch: str) -> int:
    if type(ch) is not str or len(ch) != 1 or 0xD800 <= ord(ch) <= 0xDFFF:
        raise ValueError("Expected a single Unicode scalar")
    return ord(ch)


def _level(value: float) -> int:
    if type(value) not in (int, float) or (type(value) is float and not math.isfinite(value)):
        raise ValueError("Expected a finite number")
    return round(1000 * max(0, min(value, 1)))


_RECORD = struct.Struct("<9I")


class Batch:
    """Reusable list of typed draw calls. The surface is borrowed only at submission."""

    __slots__ = ("_table", "_strings", "_packed")

    def __init__(self, records: _Records = ()) -> None:
        self._table, self._strings = bytearray(), bytearray()
        self._packed: Optional[tuple[bytes, bytes]] = None
        methods: dict[str, Callable[..., Batch]] = {
            "fill": self.fill, "text": self.text, "line": self.line, "progress": self.progress,
        }
        for record in records:
            if type(record) is not dict or record.get("op") not in methods:
                raise ValueError("Expected a fill, text, line or progress record")
            params = dict(record)
            methods[params.pop("op")](**params)

    def __len__(self) -> int:
        return len(self._table) // _RECORD.size

    def _pack(self) -> tuple[bytes, bytes]:
        if self._packed is None:
            self._packed = (bytes(self._table), bytes(self._strings))
        return self._packed

    def _push(self, op: int, x: int, y: int, w: int, h: int, value: int, fg: int, bg: int, attrs: int,
              data: bytes = b"") -> "Batch":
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

    def text(self, x: int, y: int, value: _Text, *, fg: int = _FG, bg: int = _BG, attrs: int = 0,
             max_width: Optional[int] = None) -> "Batch":
        data = _encode(value)
        width = 8192 if max_width is None else max_width
        return self._push(2, x, y, width, len(data), len(self._strings), fg, bg, attrs, data)

    def fill(self, x: int, y: int, width: int, height: int, ch: str = " ", *, fg: int = _FG,
             bg: int = _BG, attrs: int = 0) -> "Batch":
        return self._push(1, x, y, width, height, _scalar(ch), fg, bg, attrs)

    def line(self, x: int, y: int, x1: int, y1: int, fg: int = _ACCENT) -> "Batch":
        return self._push(3, x, y, x1, y1, 0, fg, 0, 0)

    def progress(self, x: int, y: int, width: int, value: float, *, fg: int = _ACCENT,
                 bg: int = _BG) -> "Batch":
        return self._push(4, x, y, width, 0, _level(value), fg, bg, 0)


_Owner = TypeVar("_Owner", bound="_Owned")


class _Owned:
    """One owner thread, one native destructor, no shallow copies."""
    __slots__ = ("_owner", "_lib", "_handle", "_cleanup", "__weakref__")

    _lib: C.CDLL

    def _adopt(self, handle: int, destroy: Callable[[int], object]) -> None:
        self._owner = threading.current_thread()
        self._handle = handle
        self._cleanup = weakref.finalize(self, destroy, handle)

    def __reduce_ex__(self, protocol: SupportsIndex) -> NoReturn:
        raise TypeError(f"{type(self).__name__} instances cannot be copied or serialized")

    @property
    def _ctx(self) -> int:
        if threading.current_thread() is not self._owner:
            raise RuntimeError(f"Use {type(self).__name__} only on its creating thread")
        if not self._cleanup.alive:
            raise RuntimeError(f"{type(self).__name__} is closed")
        return self._handle

    def _check_screen(self, ui: "_Controls") -> None:
        if not isinstance(ui, Tidal):
            raise TypeError("Expected a Tidal screen")
        if self._lib._handle != ui._lib._handle:
            raise ValueError("Control and screen must use the same native library")
        ui._ctx

    def __enter__(self: _Owner) -> _Owner:
        self._ctx
        return self

    def __exit__(self, *exc: object) -> None:
        self.close()

    def close(self) -> None:
        if self._cleanup.alive:
            self._ctx
            self._cleanup()


class ImageMetrics(NamedTuple):
    """Output pixels and bounded source pixels for a clipped image pane."""
    width: int
    height: int
    raster_width: int
    raster_height: int
    kind: str  # cells, estimated or measured


@lru_cache(maxsize=4)
def _measure_image_api(lib: C.CDLL) -> _Native:
    try:
        measure = lib.tidal_measure_image
    except AttributeError as err:
        raise NotImplementedError("Rebuild Tidal for image measurements") from err
    u, p = C.c_uint32, C.c_void_p
    measure.argtypes, measure.restype = (p, u, u, u, u, p), u
    return measure


def _ansi_colors(colors: _AnsiColors) -> int:
    policies = ("all", "foreground", "plain")
    if type(colors) is not str or colors not in policies:
        raise ValueError("Expected colors='all', 'foreground' or 'plain'")
    return policies.index(colors)


@lru_cache(maxsize=4)
def _cell_api(lib: C.CDLL) -> C.CDLL:
    u, p, b = C.c_uint32, C.c_void_p, C.c_char_p

    def bind(name: str, *args: type) -> None:
        fn: _Native = getattr(lib, "tidal_" + name)
        fn.argtypes, fn.restype = args, u

    try:
        bind("cell_at", p, u, u, p)
        bind("text_cursor", p, p)
        bind("set_text_cursor", p, u, u, u)
        bind("ansi_line", p, u, u, u, b, u, u, u, u, u, u, u)
        bind("ansi_width", b, u, u)
    except AttributeError as err:
        raise NotImplementedError("Rebuild Tidal for cell inspection and ANSI lines") from err
    return lib


@lru_cache(maxsize=4)
def _style_api(lib: C.CDLL) -> C.CDLL:
    u, p, b = C.c_uint32, C.c_void_p, C.c_char_p

    def bind(name: str, result: Optional[type], *args: type) -> None:
        fn: _Native = getattr(lib, "tidal_" + name)
        fn.argtypes, fn.restype = args, result

    try:
        bind("color_scale", u, p, u, p, u)
        bind("contrast_ratio", C.c_double, u, u, u)
        bind("color_ink", u, u, u, u, u)
        if hasattr(lib, "tidal_theme_from_colors"):
            bind("theme_from_colors", u, u, u, u, u, p)
        bind("wrapped_height", u, b, u, u, u, u)
        bind("wrapped_text", u, p, p, b, u, u, u, u, u, u)
    except AttributeError as err:
        raise NotImplementedError("Rebuild Tidal for color scales and wrapped text") from err
    return lib


def color_scale(stops: Iterable[int], size: int, *, library: _Library = None) -> list[int]:
    """Sample evenly spaced RGB stops in OKLab. A single sample uses the first stop."""
    colors = [_rgb(stop) for stop in islice(stops, 257)]
    if not 1 <= len(colors) <= 256 or not _uint(size, 65536):
        raise ValueError("Expected 1..256 RGB stops and 1..65536 samples")
    source = (C.c_uint32 * len(colors))(*colors)
    out = (C.c_uint32 * size)()
    if not _style_api(_library(library)).tidal_color_scale(source, len(colors), out, size):
        raise ValueError("Tidal rejected color scale")
    return out[:]


def contrast_ratio(a: int, b: int, mode: _Mode = Mode.RGB, *,
                   library: _Library = None) -> Optional[float]:
    """Return contrast in RGB or the standard xterm palette, or None in mono."""
    return _style_api(_library(library)).tidal_contrast_ratio(_rgb(a), _rgb(b), _mode(mode)) or None


def ink(bg: int, dark: int, light: int, mode: _Mode = Mode.RGB, *, library: _Library = None) -> int:
    """Choose the higher-contrast foreground. Ties and mono use dark."""
    return cast(int, _style_api(_library(library)).tidal_color_ink(_rgb(bg), _rgb(dark), _rgb(light), _mode(mode)))


@lru_cache(maxsize=4)
def _oklch_api(lib: C.CDLL) -> C.CDLL:
    u, d, p = C.c_uint32, C.c_double, C.c_void_p

    def bind(name: str, result: Optional[type], *args: type) -> None:
        fn: _Native = getattr(lib, "tidal_" + name)
        fn.argtypes, fn.restype = args, result

    try:
        bind("oklch_from_rgb", u, u, p)
        bind("oklch_to_rgb", u, d, d, d)
        bind("oklch_in_gamut", u, d, d, d)
        bind("oklch_max_chroma", d, d, d)
        bind("indexed_color", u, u, p)
    except AttributeError as err:
        raise NotImplementedError("Rebuild Tidal for OKLCH and indexed colors") from err
    return lib


def _component(value: float) -> float:
    # The native converters define nonfinite handling separately for each operation.
    if type(value) not in (int, float):
        raise TypeError("Expected a numeric OKLCH component")
    return float(value)


@dataclass(frozen=True)
class Oklch:
    """Perceptual lightness (0..1), nonnegative chroma and hue in degrees."""
    l: float
    c: float
    h: float

    def __post_init__(self) -> None:
        object.__setattr__(self, "l", _component(self.l))
        object.__setattr__(self, "c", _component(self.c))
        object.__setattr__(self, "h", _component(self.h))

    @classmethod
    def from_rgb(cls, rgb: int, *, library: _Library = None) -> "Oklch":
        """Convert 0xRRGGBB to OKLCH. Grays have zero chroma and hue."""
        out = (C.c_double * 3)()
        if not _oklch_api(_library(library)).tidal_oklch_from_rgb(_rgb(rgb), out):
            raise ValueError("Tidal rejected RGB color")
        return cls(out[0], out[1], out[2])

    def to_rgb(self, *, library: _Library = None) -> int:
        """Map to sRGB, reducing chroma as needed. Nonfinite components become zero."""
        return cast(int, _oklch_api(_library(library)).tidal_oklch_to_rgb(self.l, self.c, self.h))

    def in_gamut(self, *, library: _Library = None) -> bool:
        """True when the original color is within sRGB. Nonfinite inputs fail."""
        return bool(_oklch_api(_library(library)).tidal_oklch_in_gamut(self.l, self.c, self.h))

    @staticmethod
    def max_chroma(l: float, h: float, *, library: _Library = None) -> float:
        """End of the continuous sRGB chroma range from neutral at this lightness and hue."""
        return cast(float, _oklch_api(_library(library)).tidal_oklch_max_chroma(_component(l), _component(h)))


@dataclass(frozen=True)
class IndexedColor:
    """Standard xterm palette index (16..255) and its packed sRGB color."""
    index: int
    color: int


def indexed_color(rgb: int, *, library: _Library = None) -> IndexedColor:
    """Map 0xRRGGBB exactly as the indexed terminal renderer does."""
    out = (C.c_uint32 * 2)()
    if not _oklch_api(_library(library)).tidal_indexed_color(_rgb(rgb), out):
        raise ValueError("Tidal rejected RGB color")
    return IndexedColor(out[0], out[1])


def graphemes(text: _Text, *, library: _Library = None) -> list[str]:
    """Split up to 1 MiB into Unicode 17 extended grapheme clusters.

    Return one replacement character per malformed UTF-8 byte. Use
    ui.measure() for terminal cell widths, which differ from editing units.
    """
    data = _encode(text)
    lib = _library(library)
    if not hasattr(lib, "tidal_grapheme_ends"):
        raise NotImplementedError("Rebuild Tidal for Unicode graphemes")
    ends = (C.c_uint32 * len(data))()
    count = lib.tidal_grapheme_ends(data, len(data), ends, len(ends))
    if count > len(ends):
        raise RuntimeError("Tidal rejected the grapheme request")
    result = []
    start = 0
    for end in islice(ends, count):
        result.append(data[start:end].decode("utf-8", "replace"))
        start = end
    return result


_DocWrap = Literal["word", "glyph", "prose"]
# Indexed by the native wrap mode. Only TextArea accepts horizontal scrolling (2).
_WRAPS: tuple[Optional[_DocWrap], ...] = ("word", "glyph", None, "prose")


def _wrap(wrap: _DocWrap) -> int:
    if wrap is None or wrap not in _WRAPS:
        raise ValueError("Expected word, glyph or prose wrapping")
    return _WRAPS.index(wrap)


def _wrapped_rows(count: int) -> int:
    if count == 0xFFFFFFFF:
        raise ValueError("Tidal rejected wrapped text")
    return count


def wrapped_height(label: Union[str, bytes], width: int, max_rows: Optional[int] = None, *,
                   wrap: _DocWrap = "word", library: _Library = None) -> int:
    """Measure wrapped rows, stopping at max_rows.

    Use glyph to keep spaces or prose for mixed East Asian text.
    """
    data = _encode(label)
    limit = 0xFFFFFFFF if max_rows is None else _uint(max_rows, 0xFFFFFFFF)
    return _wrapped_rows(_style_api(_library(library)).tidal_wrapped_height(
        data, len(data), _uint(width, 8192), limit, _wrap(wrap)))


@dataclass(frozen=True)
class Hint:
    """A shortcut and its label. An empty compact label allows a bare key."""
    key: str
    label: str = ""
    compact: Optional[str] = None
    priority: int = 0


class HintSpan(NamedTuple):
    """Local cell range in a hints row. Width zero means hidden."""
    x: int
    width: int
    compact: bool


class HintLayout(NamedTuple):
    """Immutable geometry in declaration order. Width includes gaps but excludes padding."""
    shown: int
    width: int
    spans: tuple[HintSpan, ...]

    def hit(self, column: int) -> Optional[int]:
        """Return the original item index or None in gaps, padding or outside the row."""
        if type(column) is not int:
            raise TypeError("Expected an integer column")
        for index, span in enumerate(self.spans):
            if span.x <= column < span.x + span.width:
                return index
        return None


class _HintData(C.Structure):
    _fields_ = [("key", C.c_char_p), ("key_len", C.c_uint32),
                ("label", C.c_char_p), ("label_len", C.c_uint32),
                ("compact", C.c_char_p), ("compact_len", C.c_uint32), ("priority", C.c_uint32)]


def _hint_items(items: Iterable[Hint], remaining: int = _MAX) -> C.Array[_HintData]:
    if isinstance(items, (str, bytes)):
        raise TypeError("Expected an iterable of hints")
    chosen = tuple(islice(items, 65))
    if len(chosen) > 64:
        raise ValueError("Expected at most 64 hints")

    def encode(value: str) -> bytes:
        nonlocal remaining
        if type(value) is not str:
            raise TypeError("Expected a string for hint text")
        data = _encode(value, remaining)
        remaining -= len(data)
        return data

    # ctypes retains the encoded bytes on the array. b"" stays distinct from NULL.
    rows = (_HintData * len(chosen))()
    for row, item in zip(rows, chosen):
        if not isinstance(item, Hint):
            raise TypeError("Expected a Hint")
        key, label = encode(item.key), encode(item.label)
        compact = item.compact
        row.key, row.key_len = key, len(key)
        row.label, row.label_len = label, len(label)
        if compact is not None:
            short = encode(compact)
            row.compact, row.compact_len = short, len(short)
        row.priority = _uint(item.priority, 255)
    return rows


def _hint_layout(lib: C.CDLL, ui: Optional["_Controls"], rect: _Words, rows: C.Array[_HintData], gap: int,
                 align: str, pressed: Optional[int] = None, key_fg: int = 0, key_bg: int = 0,
                 key_attrs: int = 0, label_fg: int = 0, label_bg: int = 0, label_attrs: int = 0) -> HintLayout:
    if not hasattr(lib, "tidal_hints"):
        raise NotImplementedError("Rebuild Tidal for shortcut hints")
    if type(align) is not str or align not in _ALIGNMENTS:
        raise ValueError("Expected 'left', 'center' or 'right'")
    held = 0 if pressed is None else _uint(pressed) + 1
    if held > len(rows):
        raise ValueError("Pressed hint index outside the row")
    style = (C.c_uint32 * 9)(_uint(gap, 0xFFFFFFFF), _ALIGNMENTS.index(align), held,
                             _rgb(key_fg), _rgb(key_bg), _attrs(key_attrs),
                             _rgb(label_fg), _rgb(label_bg), _attrs(label_attrs))
    out = ((C.c_uint32 * 3) * len(rows))()
    shown = lib.tidal_hints(None if ui is None else ui._ctx, rect, rows, len(rows), style, out)
    if shown == 0xFFFFFFFF:
        raise ValueError("Tidal rejected shortcut hints")
    spans = tuple(HintSpan(x, w, bool(compact)) for x, w, compact in out)
    end = max((s.x + s.width for s in spans), default=0)
    start = next((s.x for s in spans if s.width), 0)
    return HintLayout(shown, end - start, spans)


def measure_hints(items: Iterable[Hint], width: int, *, gap: int = 2,
                  align: Literal["left", "center", "right"] = "left",
                  library: _Library = None) -> HintLayout:
    """Lay out a row in at most 8192 cells without a screen."""
    rect = (C.c_uint32 * 4)(0, 0, _uint(width, 8192), 1)
    return _hint_layout(_library(library), None, rect, _hint_items(items), gap, align)


class Style(NamedTuple):
    """Complete terminal style with two 0xRRGGBB colors and optional Attr flags."""
    fg: int
    bg: int
    attrs: int = 0


HintVariant = Literal["minimal", "keycaps", "segmented", "floating", "toolbar"]
_HINT_VARIANTS: tuple[HintVariant, ...] = ("minimal", "keycaps", "segmented", "floating", "toolbar")


def _disabled_indices(disabled: Iterable[int]) -> tuple[int, ...]:
    if isinstance(disabled, (str, bytes)):
        raise TypeError("Expected an iterable of disabled indices")
    indices = tuple(islice(disabled, 65))
    if len(indices) > 64:
        raise ValueError("Expected at most 64 disabled indices")
    return indices


def _disabled_mask(indices: Iterable[int], count: int) -> tuple[int, int]:
    mask = 0
    for index in indices:
        mask |= 1 << _uint(index, count - 1)
    return mask & 0xFFFFFFFF, mask >> 32


@dataclass(frozen=True)
class HintBarOptions:
    """Reusable options for measuring and drawing. State indices are zero-based.

    Primary accents one key and label. Trailing starts a right-aligned group,
    keeping earlier items on the left. Padding surrounds the item.
    Keycaps also pad the key before a label. Reserve sets preferred content
    widths by original item index. Extra space is outside click targets.
    None selects automatic padding or separator. Zero or "" turn them off.
    With keep_gap=True, gap is the minimum spacing between items on a
    line. A zero gap requests the default two cells in either mode.
    """
    variant: HintVariant = "minimal"
    align: Literal["left", "center", "right"] = "left"
    gap: int = 2
    padding: Optional[int] = None
    wrap: bool = False
    separator: Optional[str] = None
    hovered: Optional[int] = None
    selected: Optional[int] = None
    focused: Optional[int] = None
    pressed: Optional[int] = None
    disabled: Iterable[int] = ()
    theme: Optional["Theme"] = None
    key: Optional[Style] = None
    label: Optional[Style] = None
    surface: Optional[Style] = None
    divider: Optional[Style] = None
    primary: Optional[int] = None
    trailing: Optional[int] = None
    reserve: Sequence[int] = ()
    keep_gap: bool = False

    def __post_init__(self) -> None:
        # Snapshot generators so measurement and drawing see the same state.
        object.__setattr__(self, "disabled", _disabled_indices(self.disabled))
        if isinstance(self.reserve, (str, bytes)):
            raise TypeError("Expected a sequence of reserved widths")
        widths = tuple(islice(self.reserve, 65))
        if len(widths) > 64:
            raise ValueError("Expected at most 64 reserved widths")
        object.__setattr__(self, "reserve", widths)


class HintPlacement(NamedTuple):
    """Local cell rectangles. Hidden items have empty bounds."""
    bounds: "GridRect"
    cap: "GridRect"
    key: "GridRect"
    label: "GridRect"
    separator: "GridRect"
    compact: bool
    disabled: bool


class HintBarLayout(NamedTuple):
    """Actual frame and geometry in original item order, relative to the bar area."""
    frame: "GridRect"
    variant: HintVariant
    gap: int
    padding: int
    shown: int
    slots: tuple[HintPlacement, ...]
    background: int

    def hit(self, x: int, y: int) -> Optional[int]:
        """Return the original index of an enabled item at this local cell."""
        if type(x) is not int or type(y) is not int:
            raise TypeError("Expected integer coordinates")
        for index, slot in enumerate(self.slots):
            left, top, width, height = slot.bounds
            if not slot.disabled and left <= x < left + width and top <= y < top + height:
                return index
        return None


class _BarOptions(C.Structure):
    _fields_ = [("variant", C.c_uint32), ("alignment", C.c_uint32),
                ("gap", C.c_uint32), ("padding", C.c_uint32), ("wrap", C.c_uint32),
                ("hovered", C.c_uint32), ("selected", C.c_uint32),
                ("focused", C.c_uint32), ("pressed", C.c_uint32),
                ("disabled_lo", C.c_uint32), ("disabled_hi", C.c_uint32),
                ("overrides", C.c_uint32), ("styles", (C.c_uint32 * 3) * 4),
                ("primary", C.c_uint32), ("trailing", C.c_uint32),
                ("separator", C.c_char_p), ("separator_len", C.c_uint32),
                ("reserve", C.POINTER(C.c_uint32)), ("reserve_len", C.c_uint32)]


class _BarPlacement(C.Structure):
    _fields_ = [("bounds", C.c_uint32 * 4), ("cap", C.c_uint32 * 4),
                ("key", C.c_uint32 * 4), ("label", C.c_uint32 * 4),
                ("separator", C.c_uint32 * 4), ("compact", C.c_uint32), ("disabled", C.c_uint32)]

    def placement(self) -> HintPlacement:
        return HintPlacement(GridRect(*self.bounds), GridRect(*self.cap), GridRect(*self.key),
                             GridRect(*self.label), GridRect(*self.separator),
                             bool(self.compact), bool(self.disabled))


def _choice(value: str, names: tuple[str, ...]) -> int:
    if type(value) is not str or value not in names:
        raise ValueError("Expected one of " + ", ".join(names))
    return names.index(value)


class _BarCall(NamedTuple):
    """Shared argument tail for both bar ABIs. Retain all buffers until the call returns."""
    rows: C.Array[_HintData]
    options: _BarOptions
    colors: Optional[_Words]
    slots: C.Array[_BarPlacement]
    out: _Words

    def native(self) -> tuple[C.Array[_HintData], int, _ByRef, Optional[_Words], C.Array[_BarPlacement], _Words]:
        return self.rows, len(self.rows), C.byref(self.options), self.colors, self.slots, self.out

    def layout(self, shown: int) -> HintBarLayout:
        if shown == 0xFFFFFFFF:
            raise ValueError("Tidal rejected shortcut bar")
        out = self.out
        return HintBarLayout(GridRect(*out[:4]), _HINT_VARIANTS[out[4]], out[5], out[6], shown,
                             tuple(slot.placement() for slot in self.slots), out[7])


def _bar_call(items: Iterable[Hint], options: HintBarOptions) -> _BarCall:
    if not isinstance(options, HintBarOptions):
        raise TypeError("Expected HintBarOptions")
    data = _BarOptions()
    data.variant = _choice(options.variant, _HINT_VARIANTS)
    data.alignment = _choice(options.align, _ALIGNMENTS)
    data.gap = _uint(options.gap, 8192)
    padding, text = options.padding, options.separator
    data.padding = 0 if padding is None else _uint(padding, 8192) + 1
    data.wrap = _flag(options.wrap)
    # TIDAL_HINT_KEEP_GAP shares the override word with four style bits.
    data.overrides = _flag(options.keep_gap) << 4
    if text is not None:
        if type(text) is not str:
            raise TypeError("Expected a string separator")
        separator = _encode(text)
        data.separator, data.separator_len = separator, len(separator)
    rows = _hint_items(items, _MAX - data.separator_len)
    if options.reserve:
        if len(options.reserve) > len(rows):
            raise ValueError("More reserved widths than hints")
        data.reserve_len = len(options.reserve)
        data.reserve = (C.c_uint32 * data.reserve_len)(*(_uint(w, 8192) for w in options.reserve))

    def state(index: Optional[int]) -> int:
        return 0 if index is None else _uint(index, len(rows) - 1) + 1

    data.primary, data.trailing = state(options.primary), state(options.trailing)
    data.hovered, data.selected = state(options.hovered), state(options.selected)
    data.focused, data.pressed = state(options.focused), state(options.pressed)
    data.disabled_lo, data.disabled_hi = _disabled_mask(options.disabled, len(rows))
    for bit, style in enumerate((options.key, options.label, options.surface, options.divider)):
        if style is not None:
            if not isinstance(style, Style):
                raise TypeError("Expected a Style")
            data.overrides |= 1 << bit
            data.styles[bit][:] = _rgb(style.fg), _rgb(style.bg), _attrs(style.attrs)
    return _BarCall(rows, data, _colors(options.theme),
                    (_BarPlacement * len(rows))(), (C.c_uint32 * 8)())


def _hint_bar(lib: C.CDLL, ui: Optional["_Controls"], x: int, y: int, width: int, height: int,
              items: Iterable[Hint], options: HintBarOptions,
              pixels: Optional["PixelSurface"] = None) -> HintBarLayout:
    if not hasattr(lib, "tidal_hint_bar"):
        raise NotImplementedError("Rebuild Tidal for shortcut bars")
    args = _bar_call(items, options)
    # Resolve canvas bounds after consuming user iterators, which may resize the screen.
    if ui is None:
        rect = (C.c_uint32 * 4)(0, 0, _uint(width, 8192), _uint(height, 8192))
    else:
        rect = ui._rect(x, y, width, height)
    if pixels is not None:
        pixels._ctx
    layout = args.layout(lib.tidal_hint_bar(None if ui is None else ui._ctx, rect, *args.native()))
    if pixels is not None and ui is not None and layout.shown:
        rect[3] = layout.frame.height
        pixels._overlay_bar(ui, rect, args, layout)
    return layout


def measure_hint_bar(items: Iterable[Hint], width: int, height: int,
                     options: HintBarOptions = HintBarOptions(), *, library: _Library = None) -> HintBarLayout:
    """Fit up to 64 shortcuts without drawing. Each dimension is at most 8192 cells."""
    return _hint_bar(_library(library), None, 0, 0, width, height, items, options)


class GuidePosition(NamedTuple):
    """Zero-based hint index and line within a hint taller than the viewport."""
    item: int = 0
    line: int = 0


@dataclass(frozen=True)
class HintGuideLayout:
    """Visible hints span [first.item, end). Navigation stops at the edges.

    Long keys can stack above their labels. A zero label_x stacks all keys.
    """
    first: GuidePosition
    previous: GuidePosition
    next: GuidePosition
    page_up: GuidePosition
    page_down: GuidePosition
    last: GuidePosition
    end: int
    count: int
    rows: int
    total_rows: int
    label_x: int


def _hint_guide(lib: C.CDLL, ui: Optional["_Controls"], x: int, y: int, width: int, height: int,
                items: Iterable[Hint], first: tuple[int, int], gap: int, min_label: int,
                disabled: Iterable[int], system: Optional["DesignSystem"]) -> HintGuideLayout:
    fn = _design_fn(lib, "hint_guide")
    if not isinstance(first, tuple) or len(first) != 2:
        raise TypeError("Expected a GuidePosition or (item, line) tuple")
    hints = _hint_items(items)
    options = (C.c_uint32 * 6)(_uint(first[0], 0xFFFFFFFF), _uint(first[1], 0xFFFFFFFF),
                               _uint(gap, 8192), _uint(min_label, 8192),
                               *_disabled_mask(_disabled_indices(disabled), len(hints)))
    design = _system_arg(system)
    # Resolve clipped geometry after consuming user iterators, as for hint_bar.
    if ui is None:
        rect = (C.c_uint32 * 4)(0, 0, _uint(width, 8192), _uint(height, 8192))
    else:
        rect = ui._rect(x, y, width, height)
    out = (C.c_uint32 * 17)()
    if not fn(None if ui is None else ui._ctx, rect, design, hints, len(hints), options, out):
        raise ValueError("Tidal rejected shortcut guide")
    return HintGuideLayout(GuidePosition(*out[0:2]), GuidePosition(*out[2:4]), GuidePosition(*out[4:6]),
                           GuidePosition(*out[6:8]), GuidePosition(*out[8:10]), GuidePosition(*out[10:12]),
                           *out[12:])


def measure_hint_guide(items: Iterable[Hint], width: int, height: int, *,
                       first: tuple[int, int] = GuidePosition(), gap: int = 2, min_label: int = 12,
                       disabled: Iterable[int] = (), system: Optional["DesignSystem"] = None,
                       library: _Library = None) -> HintGuideLayout:
    """Measure full shortcut captions and navigation positions without drawing."""
    return _hint_guide(_library(library), None, 0, 0, width, height, items, first, gap, min_label, disabled, system)


_FormStatus = Literal["normal", "pending", "valid", "invalid"]
_FORM_STATUSES = ("normal", "pending", "valid", "invalid")


class FormLayout(NamedTuple):
    """Row-local (x, y, width, height) rectangles and desired height before vertical clipping."""
    label: tuple[int, int, int, int]
    input: tuple[int, int, int, int]
    message: tuple[int, int, int, int]
    marker: tuple[int, int, int, int]
    height: int
    stacked: bool
    label_clipped: bool
    message_clipped: bool


def _form_row(lib: C.CDLL, ui: Optional["_Controls"], rect: _Words, label: _Text, message: _Text, status: str,
              label_width: int, min_input: int, reserve_message: bool, colors: Optional[_Words]) -> FormLayout:
    if not hasattr(lib, "tidal_form_row"):
        raise NotImplementedError("Rebuild Tidal for form rows")
    if type(status) is not str or status not in _FORM_STATUSES:
        raise ValueError("Expected 'normal', 'pending', 'valid' or 'invalid'")
    caption, note = _encode(label), _encode(message)
    if len(caption) + len(note) > _MAX:
        raise ValueError("Combined label and message exceed 1 MiB")
    options = (C.c_uint32 * 4)(_uint(label_width, 0xFFFFFFFF), _uint(min_input, 0xFFFFFFFF),
                               _FORM_STATUSES.index(status), _flag(reserve_message))
    out = (C.c_uint32 * 20)()
    if not lib.tidal_form_row(None if ui is None else ui._ctx, rect, caption, len(caption),
                              note, len(note), options, colors, out):
        raise ValueError("Expected valid UTF-8 form label and message")
    return FormLayout((out[0], out[1], out[2], out[3]), (out[4], out[5], out[6], out[7]),
                      (out[8], out[9], out[10], out[11]), (out[12], out[13], out[14], out[15]),
                      out[16], bool(out[17]), bool(out[18]), bool(out[19]))


def measure_form_row(label: _Text, width: int, height: int, *, message: _Text = "",
                     status: _FormStatus = "normal", label_width: int = 0, min_input: int = 0,
                     reserve_message: bool = False, library: _Library = None) -> FormLayout:
    """Measure a labelled input without a screen. Pass height=0 to query desired height."""
    rect = (C.c_uint32 * 4)(0, 0, _uint(width, 8192), _uint(height, 8192))
    return _form_row(_library(library), None, rect, label, message, status, label_width, min_input,
                     reserve_message, None)


class FrameInfo(NamedTuple):
    """Monotonic time and preferences for one draw."""
    seconds: float
    focused: bool
    reduced_motion: bool


def _clip(bounds: tuple[int, int, int, int], x: int, y: int,
          width: int, height: int) -> tuple[int, int, int, int]:
    """Translate a local rectangle, saturating both edges inside the parent."""
    ox, oy, w, h = bounds
    x, y = min(_uint(x), w), min(_uint(y), h)
    return ox + x, oy + y, min(_uint(width), w - x), min(_uint(height), h - y)


class _Controls:
    """Rectangular native drawing shared by the full screen and local canvases."""
    __slots__ = ()
    _lib: C.CDLL

    @property
    def bounds(self) -> tuple[int, int, int, int]:
        raise NotImplementedError

    @property
    def _ctx(self) -> int:
        raise NotImplementedError

    def _rect(self, x: int, y: int, width: int, height: int) -> _Words:
        return (C.c_uint32 * 4)(*_clip(self.bounds, x, y, width, height))

    def _clipped_rect(self, x: int, y: int, width: Optional[int], height: Optional[int]) -> _Words:
        bounds = self.bounds
        w = bounds[2] if width is None else width
        h = bounds[3] if height is None else height
        return (C.c_uint32 * 4)(*_clip(bounds, x, y, w, h))

    def measure_image(self, x: int = 0, y: int = 0, width: Optional[int] = None,
                      height: Optional[int] = None) -> Optional[ImageMetrics]:
        """Measure an image target before drawing. Empty areas return None.

        Coordinates are local to this screen or Canvas. The destination is
        clipped before fitting. Use raster_width and raster_height for a bitmap. The target
        kind describes this draw's capabilities. Complex overlays can still
        force cell rendering. No image library is needed and no frame is committed.
        """
        ctx = self._ctx
        area = self._clipped_rect(x, y, width, height)
        out = (C.c_uint32 * 5)()
        if not _measure_image_api(self._lib)(ctx, *area, out):
            return None
        w, h, rw, rh, kind = out
        if kind > 2:
            raise RuntimeError("Unknown Tidal image target")
        return ImageMetrics(w, h, rw, rh, ("cells", "estimated", "measured")[kind])

    def draw_rgb(self, data: _Buffer, src_width: int, src_height: int, x: int = 0, y: int = 0,
                 width: Optional[int] = None, height: Optional[int] = None, *, fit: _Fit = "contain",
                 mode: _ImageMode = "quadrants", background: int = 0) -> None:
        """Draw packed RGB24 into a cell rectangle. No pixel library is required.

        fit: contain, stretch, cover. mode: quadrants, half, mono. A mono
        screen always uses luminance characters. App can also present this
        image as pixels with images="auto", "kitty" or "sixel". Draw menus
        afterwards. A partly covered pane can keep pixels in up to 16 visible
        rectangles if each cell spans whole pixels on both axes of the
        transferred bitmap. Other partial overlaps use cells.
        """
        data = _bitmap(data, src_width, src_height, 3, limit=16 * _MAX)
        self._draw_rgb((data, src_width, src_height), x, y, width, height, fit, mode, background)

    def _draw_rgb(self, source: Union["PixelSurface", tuple[bytes, int, int]], x: int, y: int,
                  width: Optional[int], height: Optional[int], fit: _Fit, mode: _ImageMode,
                  background: int) -> None:
        if not hasattr(self._lib, "tidal_draw_rgb"):
            raise RuntimeError("Rebuild Tidal for RGB cell drawing")
        fits = ("contain", "stretch", "cover")
        modes = ("quadrants", "half", "mono")
        if type(fit) is not str or fit not in fits:
            raise ValueError("Expected fit to be contain, stretch or cover")
        if type(mode) is not str or mode not in modes:
            raise ValueError("Expected image mode to be quadrants, half or mono")
        fit_id, mode_id = fits.index(fit), modes.index(mode)
        area = self._clipped_rect(x, y, width, height)
        background = _rgb(background)
        data, w, h = source._buffer() if isinstance(source, PixelSurface) else source
        if not self._lib.tidal_draw_rgb(self._ctx, *area, data, 3 * w * h,
                                        w, h, fit_id, mode_id, background):
            raise ValueError("Tidal rejected the RGB image or placement")

    def capture_layer(self, x: int = 0, y: int = 0, width: Optional[int] = None,
                      height: Optional[int] = None) -> "Layer":
        """Copy a clipped rectangle of cells. The returned layer owns its storage."""
        rect = self._clipped_rect(x, y, width, height)
        api = _widget_api(self._lib, "layer")
        out = (C.c_uint32 * 4)()
        layer = Layer.__new__(Layer)
        layer._lib = self._lib
        handle = api.capture(self._ctx, rect, out)
        if not handle:
            raise RuntimeError("Cannot capture layer: pending image or insufficient memory")
        layer._adopt(handle, api.destroy)
        layer._bounds = out[0], out[1], out[2], out[3]
        return layer

    def draw_layer(self, layer: "Layer", x: int = 0, y: int = 0,
                   width: Optional[int] = None, height: Optional[int] = None, *,
                   source_x: int = 0, source_y: int = 0, skip_spaces: bool = False) -> None:
        """Copy whole glyphs from a layer-local offset, without scaling or moving the text cursor."""
        if not isinstance(layer, Layer):
            raise TypeError("Expected a Layer")
        layer._check_screen(self._ui if isinstance(self, Canvas) else self)
        rect = self._clipped_rect(x, y, width, height)
        sx, sy = _uint(source_x, 0xFFFFFFFF), _uint(source_y, 0xFFFFFFFF)
        draw = _widget_api(self._lib, "layer").draw
        if not draw(layer._ctx, self._ctx, rect, sx, sy, _flag(skip_spaces)):
            raise RuntimeError("Cannot draw layer")

    def workspace_panel(self, x: int, y: int, width: int, height: int, title: _Text, *,
                        system: Optional["DesignSystem"] = None) -> "GridRect":
        """Draw a titled panel in local cells and return absolute inner bounds."""
        fn = _design_fn(self._lib, "workspace_panel")
        data = _encode(title)
        out = (C.c_uint32 * 4)()
        if not fn(self._ctx, self._rect(x, y, width, height), _system_arg(system), data, len(data), out):
            raise ValueError("Tidal rejected workspace panel")
        return GridRect(*out)

    def workspace_heading(self, x: int, y: int, width: int, height: int, title: _Text, *,
                          context: _Text = "", meta: _Text = "", inset: Optional[int] = None,
                          system: Optional["DesignSystem"] = None) -> None:
        """Draw a single heading with optional leading context and trailing metadata."""
        fn = _design_fn(self._lib, "workspace_heading")
        name = _encode(title)
        prefix = _encode(context, _MAX - len(name))
        suffix = _encode(meta, _MAX - len(name) - len(prefix))
        data = _HeadingData(name, len(name), prefix, len(prefix), suffix, len(suffix),
                            0xFFFFFFFF if inset is None else _uint(inset, 8192))
        if not fn(self._ctx, self._rect(x, y, width, height), _system_arg(system), C.byref(data)):
            raise ValueError("Tidal rejected workspace heading")

    def workspace_status(self, x: int, y: int, width: int, height: int,
                         facts: Iterable["StatusFact"], *,
                         system: Optional["DesignSystem"] = None) -> tuple["StatusSlot", ...]:
        """Replace only the first row. Return absolute text bounds in input order."""
        return _workspace_status(self._lib, self, (x, y, width, height), system, facts)

    def workspace_row(self, x: int, y: int, width: int, height: int, label: _Text, *,
                      meta: _Text = "", strong: bool = False, minimum: int = 12,
                      match: tuple[int, int] = (0, 0), hovered: bool = False, selected: bool = False,
                      focused: bool = False, pressed: bool = False, disabled: bool = False,
                      system: Optional["DesignSystem"] = None) -> "RowLayout":
        """Draw in local cells and return absolute bounds. match uses UTF-8 byte offsets."""
        return _workspace_row(self._lib, self._ctx, self._rect(x, y, width, height), system,
                              label, meta, strong, minimum, match, hovered, selected, focused,
                              pressed, disabled)

    def restyle(self, x: int, y: int, width: int, height: int, *,
                fg: Optional[int] = None, bg: Optional[int] = None, opacity: int = 255,
                add: int = 0, remove: int = 0) -> None:
        """Blend colors on whole glyphs. Remove attributes before adding, even at opacity zero."""
        if not hasattr(self._lib, "tidal_restyle"):
            raise NotImplementedError("Rebuild Tidal for restyling")
        rect = self._rect(x, y, width, height)
        ink = 0xFFFFFFFF if fg is None else _rgb(fg)
        paper = 0xFFFFFFFF if bg is None else _rgb(bg)
        if not self._lib.tidal_restyle(self._ctx, rect, ink, paper, _uint(opacity, 255),
                                       _attrs(add), _attrs(remove)):
            raise ValueError("Tidal rejected style patch")

    def draw_excerpt(self, x: int, y: int, text: _Text, hit: tuple[int, int], *,
                     max_width: Optional[int] = None, fg: int = _FG, bg: int = _BG, attrs: int = 0,
                     highlight_style: Optional[Style] = None) -> "SearchExcerpt":
        """Draw one search result in local cells, clipped to this screen or canvas.

        Pass a nonempty byte range from find(). The default highlight swaps
        the base colors and adds bold to attrs. Highlight offsets start at x.
        """
        data, start, end = _excerpt_input(text, hit)
        fg, bg = _rgb(fg), _rgb(bg)
        normal = (C.c_uint32 * 3)(fg, bg, _attrs(attrs))
        if highlight_style is None:
            highlight_style = Style(bg, fg, attrs | Attr.BOLD)
        if not isinstance(highlight_style, Style):
            raise TypeError("Expected a Style")
        mark = (C.c_uint32 * 3)(_rgb(highlight_style.fg), _rgb(highlight_style.bg), _attrs(highlight_style.attrs))
        area = self._clipped_rect(x, y, max_width, 1)
        lib = _search_api(self._lib)
        if not hasattr(lib, "tidal_draw_excerpt"):
            raise NotImplementedError("Rebuild Tidal for draw_excerpt")
        out = (C.c_uint32 * 10)()
        if not lib.tidal_draw_excerpt(self._ctx, area, data, len(data), start, end, normal, mark, out):
            raise ValueError("Expected valid UTF-8 text and a nonempty hit on UTF-8 boundaries")
        return _read_excerpt(data, out)

    def fit_text(self, text: _Prefix, limit: int, *, ellipsis: bool = False) -> TextFit[_Prefix]:
        """Fit whole grapheme clusters and display glyphs in a cell budget.

        The prefix keeps the input type. With ellipsis=True reserve one
        cell only when clipped. Append the marker yourself if limit > 0.
        """
        self._ctx
        if not hasattr(self._lib, "tidal_fit_text"):
            raise NotImplementedError("Rebuild Tidal for fit_text")
        data = _encode(text)
        out = (C.c_uint32 * 2)()
        if not self._lib.tidal_fit_text(data, len(data), _uint(limit, 0xFFFFFFFF), _flag(ellipsis), out):
            raise RuntimeError("Tidal rejected the text fit request")
        end, cells = out
        if end == len(data):
            return TextFit(text, cells, False)
        prefix = data[:end].decode("utf-8") if isinstance(text, str) else data[:end]
        return TextFit(cast(_Prefix, prefix), cells, True)

    def label(self, x: int, y: int, width: int, height: int, label: _Text, *,
              align: Literal["left", "center", "right"] = "left", fg: int = _FG,
              bg: int = _BG, attrs: int = 0) -> None:
        """Align one line on the first row, clipping at whole glyphs with an ellipsis."""
        if not hasattr(self._lib, "tidal_label_style"):
            raise NotImplementedError("Rebuild Tidal for styled labels")
        if type(align) is not str or align not in _ALIGNMENTS:
            raise ValueError("Expected 'left', 'center' or 'right'")
        rect = self._rect(x, y, width, height)
        data = _encode(label)
        if not self._lib.tidal_label_style(self._ctx, rect, data, len(data), _ALIGNMENTS.index(align),
                                           _rgb(fg), _rgb(bg), _attrs(attrs)):
            raise ValueError("Tidal rejected label")

    def form_row(self, x: int, y: int, width: int, height: int, label: _Text, *, message: _Text = "",
                 status: _FormStatus = "normal", label_width: int = 0, min_input: int = 0,
                 reserve_message: bool = False, theme: Optional["Theme"] = None) -> FormLayout:
        """Draw a label, status and message. Paint your control in the returned local input area."""
        colors = _colors(theme)
        rect = self._rect(x, y, width, height)
        return _form_row(self._lib, self, rect, label, message, status, label_width, min_input,
                         reserve_message, colors)

    def hints(self, x: int, y: int, width: int, items: Iterable[Hint], *, gap: int = 2,
              align: Literal["left", "center", "right"] = "left", pressed: Optional[int] = None,
              theme: Optional["Theme"] = None, key_fg: Optional[int] = None,
              key_bg: Optional[int] = None, key_attrs: int = Attr.BOLD, label_fg: Optional[int] = None,
              label_bg: Optional[int] = None, label_attrs: int = 0) -> HintLayout:
        """Replace one row and return local hit ranges. Pressed is a zero-based item index."""
        self._ctx
        rows = _hint_items(items)
        colors = _colors(theme)
        bg, fg, muted = (Theme.bg, Theme.fg, Theme.muted) if colors is None else colors[:3]
        rect = self._rect(x, y, width, 1)
        return _hint_layout(self._lib, self, rect, rows, gap, align, pressed,
                            fg if key_fg is None else key_fg, bg if key_bg is None else key_bg,
                            key_attrs, muted if label_fg is None else label_fg,
                            bg if label_bg is None else label_bg, label_attrs)

    def hint_bar(self, x: int, y: int, width: int, height: int, items: Iterable[Hint],
                 options: HintBarOptions = HintBarOptions()) -> HintBarLayout:
        """Paint a responsive bar and return cell geometry local to its clipped area."""
        self._ctx
        return _hint_bar(self._lib, self, x, y, width, height, items, options)

    def hint_guide(self, x: int, y: int, width: int, height: int, items: Iterable[Hint], *,
                   first: tuple[int, int] = GuidePosition(), gap: int = 2, min_label: int = 12,
                   disabled: Iterable[int] = (), system: Optional["DesignSystem"] = None) -> HintGuideLayout:
        """Clear the clipped area and draw full captions. Pass a returned position as first to scroll."""
        self._ctx
        return _hint_guide(self._lib, self, x, y, width, height, items, first, gap, min_label, disabled, system)

    def markdown(self, x: int, y: int, width: int, height: int, text: _Text, *,
                 offset: int = 0, theme: Optional["Theme"] = None) -> int:
        """Clear the area and draw Markdown from a visual row. Return visible rows painted."""
        if not hasattr(self._lib, "tidal_markdown"):
            raise NotImplementedError("Rebuild Tidal for Markdown")
        data = _encode(text)
        colors = _colors(theme)
        rect = self._rect(x, y, width, height)
        rows: int = self._lib.tidal_markdown(self._ctx, rect, data, len(data), _uint(offset, 0xFFFFFFFF), colors)
        if rows == 0xFFFFFFFF:
            raise ValueError("Tidal rejected Markdown")
        return rows

    def button(self, x: int, y: int, width: int, height: int, label: _Text, *, focused: bool = False,
               pressed: bool = False, disabled: bool = False, theme: Optional["Theme"] = None) -> None:
        """Paint a centered button. Disabled overrides pressed, which overrides focused."""
        state = _button_state(focused, pressed, disabled)
        draw = getattr(self._lib, "tidal_button_ex", None)
        if draw is None:
            if state > 1:
                raise NotImplementedError("Rebuild Tidal for pressed and disabled buttons")
            if not hasattr(self._lib, "tidal_button"):
                raise RuntimeError("Rebuild Tidal for buttons")
            draw = self._lib.tidal_button
        rect = self._rect(x, y, width, height)
        data = _encode(label)
        colors = _colors(theme)
        if not draw(self._ctx, rect, data, len(data), state, colors):
            raise RuntimeError("Button drawing failed")

    def checkbox(self, x: int, y: int, width: int, height: int, label: _Text, *, checked: bool = False,
                 focused: bool = False, pressed: bool = False, disabled: bool = False,
                 theme: Optional["Theme"] = None) -> None:
        """Draw one row using button states. The caller owns the checked value and input."""
        if not hasattr(self._lib, "tidal_checkbox"):
            raise NotImplementedError("Rebuild Tidal for checkboxes")
        state = _button_state(focused, pressed, disabled)
        rect = self._rect(x, y, width, height)
        data = _encode(label)
        colors = _colors(theme)
        if not self._lib.tidal_checkbox(self._ctx, rect, data, len(data), _flag(checked), state, colors):
            raise ValueError("Tidal rejected checkbox")


class Layer(_Owned):
    """Immutable cell copy from capture_layer(). Close on the creating thread."""
    __slots__ = ("_bounds",)
    _bounds: tuple[int, int, int, int]

    def __init__(self) -> None:
        raise TypeError("Create a Layer with capture_layer()")

    @property
    def bounds(self) -> tuple[int, int, int, int]:
        """Absolute clipped rectangle on the original screen."""
        self._ctx
        return self._bounds

    @property
    def width(self) -> int:
        return self.bounds[2]

    @property
    def height(self) -> int:
        return self.bounds[3]


class Tidal(_Owned, _Controls):
    """An owned drawing surface. Use as a context manager or call close()."""

    __slots__ = ("_width", "_height", "_mode", "_revision", "_size_token", "_frames")

    def __init__(self, width: int, height: int, *, library: _Library = None,
                 mode: _Mode = Mode.RGB) -> None:
        _size(width, height)
        self._lib = _library(library)
        self._width, self._height = width, height
        self._revision = 0
        # Grid anchors survive the end of a draw callback, unlike borrowed canvases.
        self._size_token = object()
        self._frames: Optional[Union[App, TestScreen]] = None
        handle = self._lib.tidal_create(width, height)
        if not handle:
            raise MemoryError("Tidal allocation failed")
        self._adopt(handle, self._lib.tidal_destroy)
        try:
            self.set_mode(mode)
        except BaseException:
            self.close()
            raise

    @property
    def width(self) -> int:
        return self._width

    @property
    def height(self) -> int:
        return self._height

    @property
    def mode(self) -> Mode:
        return self._mode

    @property
    def bounds(self) -> tuple[int, int, int, int]:
        self._ctx
        return 0, 0, self.width, self.height

    def view(self, x: int, y: int, width: int, height: int) -> "Canvas":
        """Borrow a clipped region until resize, close or the end of this draw callback."""
        return Canvas(self, x, y, width, height)

    def tiles(self, area: _Area, count: int, *, min_width: int, min_height: int,
              gap_x: int = 0, gap_y: int = 0, max_columns: int = 0, max_rows: int = 0,
              first: int = 0, reveal: Optional[int] = None) -> "Tiles":
        """Lay out cards in absolute cells. Pass ui.bounds or a clipped view's bounds."""
        return Tiles(area, count, min_width=min_width, min_height=min_height, gap_x=gap_x,
                     gap_y=gap_y, max_columns=max_columns, max_rows=max_rows,
                     first=first, reveal=reveal, library=self)

    def frame_info(self) -> Optional[FrameInfo]:
        """Return the current App or TestScreen draw's clock, or None outside a draw."""
        self._ctx
        return self._frames._frame_info() if self._frames is not None else None

    def request_frame(self, fps: int = 60) -> bool:
        """Request one more draw. Return False while unfocused or motion is reduced."""
        self._ctx
        if not _uint(fps, 240):
            raise ValueError("Frame rate must be in 1..240")
        if self._frames is None:
            raise RuntimeError("Request a frame only during draw")
        return self._frames._request_frame(fps)

    def set_mode(self, mode: _Mode) -> None:
        """Set RGB, indexed or monochrome and repaint on the next change of mode."""
        selected = _mode(mode)
        ctx = self._ctx
        if hasattr(self._lib, "tidal_set_mode"):
            if not self._lib.tidal_set_mode(ctx, selected.value):
                raise RuntimeError("Tidal rejected color mode")
        elif selected != Mode.RGB:
            raise RuntimeError("Rebuild Tidal for color modes")
        self._mode = selected

    def measure(self, value: _Text) -> int:
        """Count terminal cells under the renderer's Unicode policy."""
        self._ctx
        data = _encode(value)
        return self._lib.tidal_width(data, len(data)) if data else 0

    def fitted_width(self, value: _Text, limit: int) -> int:
        """Count cells in the longest whole-glyph prefix that fits, without an ellipsis."""
        self._ctx
        if not hasattr(self._lib, "tidal_fitted_width"):
            raise NotImplementedError("Rebuild Tidal for fitted widths")
        data = _encode(value)
        return cast(int, self._lib.tidal_fitted_width(data, len(data), _uint(limit, 0xFFFFFFFF)))

    def resize(self, width: int, height: int) -> None:
        _size(width, height)
        ctx = self._ctx
        if (width, height) == (self.width, self.height):
            return
        if not self._lib.tidal_resize(ctx, width, height):
            raise MemoryError("Tidal resize failed")
        self._width, self._height = width, height
        self._revision += 1
        self._size_token = object()

    def clear(self, bg: int = _BG) -> None:
        self._lib.tidal_clear(self._ctx, _rgb(bg))

    def fill(self, x: int, y: int, width: int, height: int, ch: str = " ", *, fg: int = _FG,
             bg: int = _BG, attrs: int = 0) -> None:
        self._lib.tidal_fill(self._ctx, _uint(x), _uint(y), _uint(width),
                             _uint(height), _scalar(ch), _rgb(fg), _rgb(bg), _attrs(attrs))

    def text(self, x: int, y: int, value: _Text, *, fg: int = _FG, bg: int = _BG, attrs: int = 0,
             max_width: Optional[int] = None) -> int:
        """Draw a clipped line of str or UTF-8 bytes. Return cells drawn."""
        data = _encode(value)
        limit = self.width if max_width is None else _uint(max_width)
        cells: int = self._lib.tidal_text(self._ctx, _uint(x), _uint(y), limit, data,
                                          len(data), _rgb(fg), _rgb(bg), _attrs(attrs))
        return cells

    def wrapped_text(self, x: int, y: int, width: int, height: int, label: Union[str, bytes],
                     *, offset: int = 0, wrap: _DocWrap = "word",
                     fg: int = _FG, bg: int = _BG, attrs: int = 0) -> int:
        """Paint from a zero-based wrapped row. Return visible rows, including blank ones."""
        area = (C.c_uint32 * 4)(*_area(self, x, y, width, height))
        data = _encode(label)
        return _wrapped_rows(_style_api(self._lib).tidal_wrapped_text(
            self._ctx, area, data, len(data), _uint(offset, 0xFFFFFFFF), _wrap(wrap),
            _rgb(fg), _rgb(bg), _attrs(attrs)))

    def ansi_width(self, value: Union[str, bytes], *, tab_stop: int = 4) -> int:
        """Measure the first ANSI line in cells, before clipping or scrolling."""
        self._ctx
        data = _encode(value)
        width: int = _cell_api(self._lib).tidal_ansi_width(data, len(data), _uint(tab_stop, 255))
        if width == 0xFFFFFFFF:
            raise ValueError("Tidal rejected ANSI measurement")
        return width

    def ansi_line(self, x: int, y: int, value: Union[str, bytes], *,
                  fg: int = _FG, bg: int = _BG, attrs: int = 0, max_width: Optional[int] = None,
                  scroll: int = 0, tab_stop: int = 4,
                  colors: _AnsiColors = "all") -> int:
        """Draw one ANSI line, returning cells drawn. Use plain for untrusted styles."""
        data = _encode(value)
        policy = _ansi_colors(colors)
        limit = self.width if max_width is None else _uint(max_width)
        drawn: int = _cell_api(self._lib).tidal_ansi_line(
            self._ctx, _uint(x), _uint(y), limit, data, len(data), _rgb(fg), _rgb(bg),
            _attrs(attrs), _uint(scroll), _uint(tab_stop, 255), policy)
        if drawn == 0xFFFFFFFF:
            raise ValueError("Tidal rejected ANSI line")
        return drawn

    def cell_at(self, x: int, y: int) -> Optional[Cell]:
        """Inspect a cell without rendering. Outside the grid or under a pending image, return None."""
        out = (C.c_uint32 * 14)()
        if not _cell_api(self._lib).tidal_cell_at(self._ctx, _uint(x), _uint(y), out):
            return None
        words = struct.unpack_from("<14I", out)
        text = "".join(chr(ch) for ch in words[:10] if ch)
        return Cell(text, words[10], words[11], words[12], Attr(words[13]))

    @property
    def text_cursor(self) -> Optional[tuple[int, int]]:
        """Requested text cursor in grid coordinates, or None when hidden."""
        out = (C.c_uint32 * 2)()
        if _cell_api(self._lib).tidal_text_cursor(self._ctx, out):
            return struct.unpack_from("<2I", out)
        return None

    def set_text_cursor(self, x: int, y: int) -> None:
        """Anchor terminal input at a cell. Paint any visible caret separately."""
        if not _cell_api(self._lib).tidal_set_text_cursor(self._ctx, _uint(x), _uint(y), 1):
            raise ValueError("Text cursor must be inside the grid")

    def clear_text_cursor(self) -> None:
        """Release the input anchor without clearing the grid."""
        if not _cell_api(self._lib).tidal_set_text_cursor(self._ctx, 0, 0, 0):
            raise RuntimeError("Unable to clear text cursor")

    def panel(self, x: int, y: int, width: int, height: int, *, fg: int = _ACCENT,
              bg: int = _BG) -> None:
        self._lib.tidal_panel(self._ctx, _uint(x), _uint(y), _uint(width),
                              _uint(height), _rgb(fg), _rgb(bg))

    def line(self, x0: int, y0: int, x1: int, y1: int, fg: int = _ACCENT) -> None:
        """Draw in Braille subpixels. Each cell is 2 wide by 4 high."""
        self._lib.tidal_line(self._ctx, _uint(x0), _uint(y0), _uint(x1), _uint(y1), _rgb(fg))

    def trace(self, values: Iterable[float], x: int = 0, y: int = 0, width: Optional[int] = None,
              height: Optional[int] = None, *, extent: Optional[tuple[float, float]] = None,
              highlight: Optional[tuple[int, int]] = None, brush: Optional["Brush"] = None,
              fg: int = _ACCENT, bg: int = _BG, attrs: int = 0, selected_fg: int = _ACCENT,
              selected_bg: int = _BG, selected_attrs: int = Attr.REVERSE) -> "TracePlot":
        """Replace a lane with up to 1,048,576 regularly spaced float32 samples.

        NaN and infinities mark gaps. An optional Brush supplies the highlight
        instead of [first, end). Keep array('f') data unchanged during this call.
        """
        self._ctx
        api = _widget_api(self._lib, "trace")
        if brush is not None:
            if not isinstance(brush, Brush):
                raise TypeError("Expected a Brush")
            if brush._lib._handle != self._lib._handle:
                raise ValueError("Brush and screen must use the same Tidal library")
        low, high = (0, 0) if extent is None else _trace_extent(extent)
        first, end = (0, 0) if highlight is None else highlight
        _sample_range(first, end)
        options = _TraceOptions((_rgb(fg), _rgb(bg), _attrs(attrs),
                                 _rgb(selected_fg), _rgb(selected_bg), _attrs(selected_attrs)),
                                first, end, int(extent is not None), low, high)
        plot = _TraceData()
        with _trace_samples(values) as (address, count, borrowed):
            # A user iterator could resize or close the screen during conversion.
            area = (C.c_uint32 * 4)(*_area(self, x, y, width, height))
            state = None if brush is None else brush._state
            draw = api.borrow if borrowed else api.draw
            if not draw(self._ctx, area, address, count, C.byref(options), state, C.byref(plot)):
                raise ValueError("Invalid trace area, options or brush")
        return TracePlot(api, plot)

    def progress(self, x: int, y: int, width: int, value: float, *, fg: int = _ACCENT,
                 bg: int = _BG) -> None:
        """Draw a fraction, clamped to the interval [0, 1]."""
        level = _level(value)
        self._lib.tidal_progress(self._ctx, _uint(x), _uint(y), _uint(width),
                                 level, _rgb(fg), _rgb(bg))

    def batch(self, records: Union[Batch, _Records]) -> None:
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
    def commands(self) -> Iterator[Batch]:
        """Defer drawing until the block exits successfully. Does not render."""
        self._ctx
        batch = Batch()
        yield batch
        self.batch(batch)

    def invalidate(self) -> None:
        """Force a full repaint after dropping a frame or switching outputs."""
        self._lib.tidal_invalidate(self._ctx)

    def snapshot(self) -> str:
        """Plain LF-separated text. Leave queued graphics and the ANSI diff pending."""
        if not hasattr(self._lib, "tidal_snapshot"):
            raise RuntimeError("snapshot requires a Tidal library >= 1.2.0")
        return self._snapshot(self._lib.tidal_snapshot)

    def snapshot_svg(self, *, vector_dots: bool = False) -> str:
        """Standalone SVG of the current output-mode cells, including image previews.

        The viewer supplies fonts. Set vector_dots=True for Braille dot geometry.
        Output is limited to 64 MiB. Queued graphics and ANSI remain pending.
        """
        dots = _flag(vector_dots)
        if not hasattr(self._lib, "tidal_snapshot_svg"):
            raise NotImplementedError("Rebuild Tidal for SVG snapshots")
        return self._snapshot(self._lib.tidal_snapshot_svg, dots, limit=64 * _MAX)

    def _snapshot(self, snapshot: Callable[..., int], *args: int, limit: int = 0xFFFFFFFE) -> str:
        n = snapshot(self._ctx, *args, None, 0)
        if n > limit:
            raise RuntimeError("Tidal snapshot failed")
        out = C.create_string_buffer(n)
        if snapshot(self._ctx, *args, out, n) != n:
            raise RuntimeError("Tidal snapshot changed")
        return out.raw.decode("utf-8")

    def render(self) -> bytes:
        """Commit the ANSI diff and copy it into owned bytes. Empty if unchanged."""
        return self._render(self._lib.tidal_render)

    def render_inline(self) -> bytes:
        """Commit a relative ANSI diff for a prompt on a fresh line.

        Disable wrapping and reserve the display below that line. A complete
        frame returns to the first row. For a managed app use inline_rows.
        """
        if not hasattr(self._lib, "tidal_render_inline"):
            raise RuntimeError("Rebuild Tidal for inline rendering")
        return self._render(self._lib.tidal_render_inline)

    def render_live(self, action: _LiveAction = "update", text: _Text = "", *,
                    plain: bool = False) -> bytes:
        """Return owned progress bytes for a single ordered output stream.

        Start on a fresh line and reserve the rows below it. Only log takes
        text. Finish leaves the grid in history and clear erases the block.
        For pipes, plain emits only logs and the final grid, without ANSI or
        changes to terminal rendering state.
        """
        if type(action) is not str or action not in _LIVE_ACTIONS:
            raise ValueError("Expected update, log, finish or clear")
        data = _encode(text)
        if data and action != "log":
            raise ValueError("Only log accepts text")
        render = getattr(self._lib, "tidal_render_live", None)
        if render is None:
            raise NotImplementedError("Rebuild Tidal for live rendering")
        return self._render(render, _LIVE_ACTIONS.index(action), _flag(plain), data, len(data))

    def _render(self, render: Callable[..., int], *args: object) -> bytes:
        ctx = self._ctx
        n = render(ctx, *args)
        if n == 0xFFFFFFFF:
            raise RuntimeError("Tidal rendering failed")
        if not n:
            return b""
        data = self._lib.tidal_output(ctx)
        if not data:
            raise RuntimeError("Tidal returned no data")
        return C.string_at(data, n)


class Canvas(_Controls):
    """A local drawing area. The screen owns its cells, native handle and lifetime."""

    __slots__ = ("_ui", "_lib", "_owner", "_revision", "_bounds")
    _ui: Tidal

    def __init__(self, parent: Union[Tidal, "Canvas"], x: int, y: int, width: int, height: int) -> None:
        if not isinstance(parent, (Tidal, Canvas)):
            raise TypeError("Expected a Tidal screen or Canvas")
        self._bounds = _clip(parent.bounds, x, y, width, height)
        self._ui = parent if isinstance(parent, Tidal) else parent._ui
        self._lib = self._ui._lib
        self._owner, self._revision = self._ui._cleanup, self._ui._revision

    @property
    def _ctx(self) -> int:
        if self._ui._cleanup is not self._owner or self._ui._revision != self._revision:
            raise RuntimeError("Canvas expired after draw, resize or screen replacement")
        return self._ui._ctx

    @property
    def bounds(self) -> tuple[int, int, int, int]:
        """Absolute (x, y, width, height), suitable for a focus region."""
        self._ctx
        return self._bounds

    @property
    def width(self) -> int:
        return self.bounds[2]

    @property
    def height(self) -> int:
        return self.bounds[3]

    def view(self, x: int, y: int, width: int, height: int) -> "Canvas":
        """Clip a rectangle relative to this canvas."""
        return Canvas(self, x, y, width, height)

    def inset(self, dx: int, dy: int) -> "Canvas":
        """Trim equal margins from opposite sides, allowing an empty result."""
        _, _, w, h = self.bounds
        return self.view(dx, dy, max(0, w - 2 * _uint(dx)), max(0, h - 2 * _uint(dy)))

    def measure(self, value: _Text) -> int:
        self._ctx
        return self._ui.measure(value)

    def fitted_width(self, value: _Text, limit: int) -> int:
        self._ctx
        return self._ui.fitted_width(value, limit)

    def cell_at(self, x: int, y: int) -> Optional[Cell]:
        """Inspect one local cell, returning None outside this canvas."""
        x, y, w, h = _clip(self.bounds, x, y, 1, 1)
        return self._ui.cell_at(x, y) if w and h else None

    def fill(self, x: int, y: int, width: int, height: int, ch: str = " ", *, fg: int = _FG,
             bg: int = _BG, attrs: int = 0) -> None:
        self._ui.fill(*_clip(self.bounds, x, y, width, height), ch, fg=fg, bg=bg, attrs=attrs)

    def text(self, x: int, y: int, value: _Text, *, fg: int = _FG, bg: int = _BG, attrs: int = 0,
             max_width: Optional[int] = None) -> int:
        """Draw the whole glyphs that fit on this row and return the number of cells written."""
        bounds = self.bounds
        x, y, w, h = _clip(bounds, x, y, bounds[2] if max_width is None else max_width, 1)
        return self._ui.text(x, y, value, fg=fg, bg=bg, attrs=attrs, max_width=w if h else 0)

    def progress(self, x: int, y: int, width: int, value: float, *, fg: int = _ACCENT,
                 bg: int = _BG) -> None:
        x, y, w, h = _clip(self.bounds, x, y, width, 1)
        self._ui.progress(x, y, w if h else 0, value, fg=fg, bg=bg)


class AnsiMatch(NamedTuple):
    """Half-open display columns in an IndexedLine, before scrolling."""
    start: int
    end: int


class IndexedLine(_Owned):
    """An owned ANSI line for repeated horizontal scrolling.

    Accept up to 1 MiB of str or arbitrary bytes. Only the first line is
    indexed. Keep on the creating thread and use with or close().
    """
    __slots__ = ("_api",)

    def __init__(self, value: _Text, *, tab_stop: int = 4, library: _Library = None) -> None:
        if hasattr(self, "_cleanup"):
            raise RuntimeError("IndexedLine is already initialized")
        data = _encode(value)
        tab_stop = _uint(tab_stop, 255)
        self._lib = _library(library)
        try:
            self._api = _widget_api(self._lib, "ansi_index")
        except RuntimeError as err:
            raise NotImplementedError("Rebuild Tidal for IndexedLine") from err
        handle = self._api.create(data, len(data), tab_stop)
        if not handle:
            raise MemoryError("Cannot allocate ANSI line index")
        self._adopt(handle, self._api.destroy)

    @property
    def width(self) -> int:
        """Width in display cells, including expanded tabs."""
        width: int = self._api.width(self._ctx)
        if width == 0xFFFFFFFF:
            raise RuntimeError("Cannot read ANSI line width")
        return width

    def find(self, query: _Text, *, case_sensitive: bool = False, backward: bool = False) -> Optional[AnsiMatch]:
        """Find the first visible literal, or the last with backward=True.

        Unicode simple case folding is on unless case_sensitive=True.
        Pass up to 512 UTF-8 bytes. An empty query or a miss returns None.
        Older indexes support only the default search.
        """
        needle = _encode(query, 512)
        options = _flag(backward) | (0 if _flag(case_sensitive) else 2)
        out = (C.c_uint32 * 2)()
        if options == 2:
            result = self._api.find(self._ctx, needle, len(needle), out)
        else:
            result = self._api.find_ex(self._ctx, needle, len(needle), options, out)
        if result == 0xFFFFFFFF:
            raise ValueError("Expected a valid UTF-8 query")
        return AnsiMatch(out[0], out[1]) if result else None

    def draw(self, ui: Union[Tidal, Canvas], x: int = 0, y: int = 0, *,
             fg: int = _FG, bg: int = _BG, attrs: int = 0, max_width: Optional[int] = None,
             scroll: int = 0, colors: _AnsiColors = "all", ellipsis: bool = False,
             highlight: Optional[tuple[int, int]] = None, highlight_style: Optional[Style] = None) -> int:
        """Draw in local cells and return the number written.

        Pass find()'s result or a (start, end) pair in source columns. The
        default highlight swaps the base colors and clears attributes.
        With ellipsis=True, mark right clipping in the last visible cell.
        """
        self._check_screen(ui._ui if isinstance(ui, Canvas) else ui)
        bounds = ui.bounds
        x, y, w, h = _clip(bounds, x, y, bounds[2] if max_width is None else max_width, 1)
        fg, bg = _rgb(fg), _rgb(bg)
        mark = None
        if highlight_style is not None:
            if not isinstance(highlight_style, Style):
                raise TypeError("Expected a Style")
            style = _rgb(highlight_style.fg), _rgb(highlight_style.bg), _attrs(highlight_style.attrs)
        else:
            style = bg, fg, 0
        if highlight is not None:
            if not isinstance(highlight, tuple) or len(highlight) != 2:
                raise TypeError("Expected a (start, end) pair of display columns")
            mark = (C.c_uint32 * 5)(_uint(highlight[0]), _uint(highlight[1]), *style)
        drawn: int = self._api.draw(ui._ctx, self._ctx, x, y, w if h else 0, fg, bg,
                                    _attrs(attrs), _uint(scroll), _ansi_colors(colors), _flag(ellipsis), mark)
        if drawn == 0xFFFFFFFF:
            raise ValueError("Tidal rejected indexed ANSI line drawing")
        return drawn


@dataclass(frozen=True)
class KeyEvent:
    code: str
    text: str = ""
    ctrl: bool = False
    alt: bool = False
    shift: bool = False


@dataclass(frozen=True)
class MousePixel:
    """Zero-based device pixel and the measured size of one terminal cell."""
    x: int
    y: int
    cell_w: int
    cell_h: int

    def __post_init__(self) -> None:
        for value in (self.x, self.y, self.cell_w, self.cell_h):
            _uint(value, 0xFFFFFFFF)
        if not self.cell_w or not self.cell_h:
            raise ValueError("Mouse pixel cell dimensions must be positive")


@dataclass(frozen=True)
class MouseEvent:
    """Absolute cell coordinates. A release may be outside the current grid."""
    button: str
    kind: str
    x: int
    y: int
    ctrl: bool = False
    alt: bool = False
    shift: bool = False
    pixel: Optional[MousePixel] = None

    def __post_init__(self) -> None:
        p = self.pixel
        if p is not None:
            if not isinstance(p, MousePixel):
                raise TypeError("Expected a MousePixel or None")
            if (p.x // p.cell_w, p.y // p.cell_h) != (self.x, self.y):
                raise ValueError("Mouse pixel must lie within the reported cell")

    @property
    def position(self) -> tuple[float, float]:
        """Fractional cells at the pixel center, or the cell center without pixels."""
        p = self.pixel
        if p is None:
            return self.x + 0.5, self.y + 0.5
        return (p.x + 0.5) / p.cell_w, (p.y + 0.5) / p.cell_h


@dataclass(frozen=True)
class FocusEvent:
    """A blur during a foreground-only paste carries no text.

    Pass it to the active input so it can reject the unfinished edit.
    """
    focused: bool
    paste_interrupted: bool = False

    def __post_init__(self) -> None:
        if type(self.paste_interrupted) is not bool or (self.paste_interrupted and self.focused):
            raise ValueError("Only a focus loss can interrupt a paste")


@dataclass(frozen=True)
class PasteEvent:
    """Pasted bytes are data, never shortcuts. Display with Tidal.text."""
    data: bytes
    truncated: bool = False

    @property
    def text(self) -> str:
        return self.data.decode("utf-8", "replace")


Event = Union[KeyEvent, MouseEvent, FocusEvent, PasteEvent]

_EVENT = struct.Struct("<6I")
_KEYS = ("char", "enter", "tab", "escape", "backspace", "up", "down", "left",
         "right", "home", "end", "page_up", "page_down", "insert", "delete",
         "f1", "f2", "f3", "f4", "f5", "f6", "f7", "f8", "f9", "f10", "f11", "f12")
_BUTTONS = ("left", "middle", "right", "none",
            "wheel_up", "wheel_down", "wheel_left", "wheel_right")
_MOUSE_KINDS = ("press", "release", "move")


# A logical clock orders paste starts and focus changes without retaining
# routers or subscribing them to a particular input source.
_input_order = count()


def _paste_event(data: bytes, truncated: bool, started: Optional[int]) -> PasteEvent:
    event = PasteEvent(data, truncated)
    if started is not None:
        # Internal routing metadata, outside the public value and equality.
        object.__setattr__(event, "_started", started)
    return event


class _Events:
    """Assemble native parser or session words into the same owned events."""

    __slots__ = ("limit", "paste", "truncated", "started")

    def __init__(self, limit: int) -> None:
        self.limit = _uint(limit, _MAX)
        self.paste = bytearray()
        self.reset()

    def reset(self) -> None:
        self.paste.clear()
        self.truncated = False
        self.started: Optional[int] = None

    def interrupt(self, event: FocusEvent) -> FocusEvent:
        # Win32 focus records can arrive between the start and end of a
        # paste. The native gate drops the suffix, including the delimiter.
        if not event.focused and self.started is not None:
            self.reset()
            return FocusEvent(False, paste_interrupted=True)
        return event

    def decode(self, words: Union[C.Array[C.c_char], _Words],
               read_pixel: Optional[Callable[[], Optional[MousePixel]]] = None) -> Optional[Event]:
        kind, code, cp, flags, x, y = _EVENT.unpack_from(words)
        if kind == 1:
            return KeyEvent(_KEYS[code], chr(cp) if code == 0 else "",
                            bool(flags & 1), bool(flags & 2), bool(flags & 4))
        if kind == 2:
            return MouseEvent(_BUTTONS[code], _MOUSE_KINDS[cp], x, y,
                              bool(flags & 1), bool(flags & 2), bool(flags & 4),
                              read_pixel() if read_pixel else None)
        if kind == 3:
            return FocusEvent(bool(cp))
        if kind == 4:
            self.reset()
            self.started = next(_input_order)
        elif kind in (5, 6) and self.started is None:
            # A manual decoder or a legacy prompt can still see the suffix.
            return None
        elif kind == 5:
            if len(self.paste) < self.limit:
                self.paste.append(cp)
            else:
                self.truncated = True
        elif kind == 6:
            event = _paste_event(bytes(self.paste), self.truncated, self.started)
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

    def __init__(self, *, max_paste_bytes: int = 65536, library: _Library = None) -> None:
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

    def __reduce_ex__(self, protocol: SupportsIndex) -> NoReturn:
        raise TypeError("A Tidal decoder cannot be copied or serialized")

    def _check(self) -> None:
        if threading.current_thread() is not self._owner:
            raise RuntimeError("Use the decoder only on its creating thread")

    def reset(self) -> None:
        self._check()
        if not self._lib.tidal_parser_reset(self._state):
            raise RuntimeError("Tidal input reset failed")
        self._events.reset()

    def retire_pointer(self) -> None:
        """Discard a partial mouse press or move after layout or focus changes.

        An established drag still gets its release. Preserve keys and paste.
        Older native libraries ignore this action.
        """
        self._check()
        self._lib.tidal_parser_step(self._state, 258, self._out)

    def feed(self, data: Union[bytes, bytearray]) -> list[Event]:
        """Decode a complete batch. For ordered focus routing use iter_feed()."""
        return list(self.iter_feed(data))

    def iter_feed(self, data: Union[bytes, bytearray]) -> Iterator[Event]:
        """Decode one event at a time, so Tab can move focus before a paste starts.

        Exhaust the iterator on the owner thread before using the decoder again.
        """
        self._check()
        if type(data) not in (bytes, bytearray):
            raise TypeError("Expected bytes or bytearray")
        if len(data) > 65536:
            raise ValueError("Feed up to 65536 bytes at a time")
        data = bytes(data)

        def events() -> Iterator[Event]:
            self._check()
            for b in data:
                yield from self._step(b)

        return events()

    def timeout(self) -> list[Event]:
        self._check()
        return list(self._step(257))

    def _step(self, action: int) -> Iterator[Event]:
        step = self._lib.tidal_parser_step
        while True:
            emitted = step(self._state, action, self._out)
            if emitted:
                event = self._events.decode(self._out)
                if event is not None:
                    yield event
                    self._check()  # The iterator could resume on a different thread.
            if action == 256 and not emitted:
                return
            action = 256


class _TextMetricsData(C.Structure):
    _fields_ = [("advance", C.c_float), ("baseline", C.c_float),
                ("left", C.c_float), ("top", C.c_float), ("right", C.c_float), ("bottom", C.c_float),
                ("fallback", C.c_uint32), ("missing", C.c_uint32)]


def _pixels_binder(lib: C.CDLL) -> Callable[..., _Native]:
    def bind(name: str, result: Optional[type], *args: type) -> _Native:
        fn: _Native = getattr(lib, "tidal_pixels_" + name)
        fn.argtypes, fn.restype = args, result
        return fn
    return bind


@lru_cache(maxsize=4)
def _load_pixels(path: Path) -> C.CDLL:
    """Load the independent pixel ABI on first use."""
    lib = C.CDLL(str(path))
    u, i, p, b, f = C.c_uint32, C.c_int32, C.c_void_p, C.c_char_p, C.c_float
    bind = _pixels_binder(lib)
    if bind("version", u)() != 1:
        raise RuntimeError("Expected Tidal Pixels ABI 1")
    bind("create", p, u, u)
    bind("destroy", None, p)
    bind("resize", u, p, u, u)
    bind("width", u, p)
    bind("height", u, p)
    bind("data", p, p)
    if hasattr(lib, "tidal_pixels_color_at"):
        bind("color_at", u, p, u, u)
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
    if hasattr(lib, "tidal_pixels_hint_bar"):
        bind("hint_bar", u, p, p, u, u, p, u, p, p, p, p, p)
    if hasattr(lib, "tidal_pixels_metrics"):
        bind("metrics", u, p, b, u, f, u, f, C.POINTER(_TextMetricsData))
    if hasattr(lib, "tidal_pixels_set_atlas"):
        bind("set_atlas", u, p, b, u)
    bind("text", f, p, f, f, b, u, f, u, f, u, u)
    bind("kitty", u, p, u, u, u)
    bind("remove_kitty", u, p, u)
    bind("output", p, p)
    if hasattr(lib, "tidal_pixels_encode_png"):
        bind("encode_png", u, p)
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

    def __init__(self, status: int) -> None:
        self.status = PngStatus(status)
        super().__init__("PNG decode failed: " + self.status.name.lower().replace("_", " "))


def _pixel_size(width: int, height: int, limit: int = 8 * _MAX) -> None:
    if not _uint(width, 8192) or not _uint(height, 8192) or width * height > limit:
        raise ValueError(f"Expected a nonempty image of at most {limit:,} pixels")


def _number(value: float, low: float = -_MAX, high: float = _MAX) -> float:
    if type(value) not in (int, float):
        raise TypeError("Expected a number")
    if not low <= value <= high:
        raise ValueError(f"Expected a finite number in {low}..{high}")
    return value


@lru_cache(maxsize=4)
def _motion_api(lib: C.CDLL) -> C.CDLL:
    u, p, d = C.c_uint32, C.c_void_p, C.c_double

    def bind(name: str, *args: type) -> None:
        fn: _Native = getattr(lib, "tidal_" + name)
        fn.argtypes, fn.restype = args, u

    if lib is None:
        lib = _library(None)
    try:
        bind("ease", p, d, p)
        bind("transition_init", p, d)
        bind("transition_retarget", p, d, d, d, p)
        bind("transition_sample", p, d, u, p)
    except AttributeError as err:
        raise NotImplementedError("Rebuild Tidal for timing curves and transitions") from err
    return lib


@dataclass(frozen=True)
class Bezier:
    """Cubic timing curve. The x axis is time. The y axis may overshoot."""
    x1: float
    y1: float
    x2: float
    y2: float
    _data: Any = field(init=False, repr=False, compare=False)

    LINEAR: ClassVar["Bezier"]
    EASE: ClassVar["Bezier"]
    EASE_IN: ClassVar["Bezier"]
    EASE_OUT: ClassVar["Bezier"]
    EASE_IN_OUT: ClassVar["Bezier"]

    def __post_init__(self) -> None:
        points = (C.c_double * 4)(_number(self.x1, 0, 1), _number(self.y1, -65536, 65536),
                                  _number(self.x2, 0, 1), _number(self.y2, -65536, 65536))
        object.__setattr__(self, "_data", points)

    def at(self, progress: float, *, library: _Library = None) -> float:
        """Evaluate at finite progress clamped to 0..1."""
        t = _number(progress, -sys.float_info.max, sys.float_info.max)
        out = C.c_double()
        api = _motion_api(None if library is None else _library(library))
        if not api.tidal_ease(self._data, t, C.byref(out)):
            raise ValueError("Invalid timing curve")
        return out.value


Bezier.LINEAR = Bezier(0, 0, 1, 1)
Bezier.EASE = Bezier(0.25, 0.1, 0.25, 1)
Bezier.EASE_IN = Bezier(0.42, 0, 1, 1)
Bezier.EASE_OUT = Bezier(0, 0, 0.58, 1)
Bezier.EASE_IN_OUT = Bezier(0.42, 0, 0.58, 1)


class TransitionSample(NamedTuple):
    value: float
    active: bool


class Transition:
    """One retargetable scalar on the creating thread. Times are monotonic seconds."""
    __slots__ = ("_owner", "_api", "_state", "_out")

    def __init__(self, initial: float, *, library: _Library = None) -> None:
        self._owner = threading.current_thread()
        self._api = _motion_api(None if library is None else _library(library))
        self._state = (C.c_double * 8)()
        self._out = C.c_double()
        if not self._api.tidal_transition_init(self._state, _number(initial, -1e100, 1e100)):
            raise ValueError("Invalid initial value")

    def __reduce_ex__(self, protocol: SupportsIndex) -> NoReturn:
        raise TypeError("Use a separate Transition for each value")

    def _check(self) -> None:
        if threading.current_thread() is not self._owner:
            raise RuntimeError("Use Transition only on its creating thread")

    def retarget(self, now: float, target: float, duration: float, curve: Bezier = Bezier.EASE) -> None:
        """Continue from the current value. Identical requests keep the original timeline."""
        self._check()
        if not isinstance(curve, Bezier):
            raise TypeError("Expected a Bezier timing curve")
        if not self._api.tidal_transition_retarget(
                self._state, _number(now, 0, sys.float_info.max), _number(target, -1e100, 1e100),
                _number(duration, 0, sys.float_info.max), curve._data):
            raise ValueError("Invalid transition target or timing")

    def sample(self, now: float, reduced_motion: bool = False) -> TransitionSample:
        """Settle permanently at the target on completion or reduced motion."""
        self._check()
        active = self._api.tidal_transition_sample(
            self._state, _number(now, 0, sys.float_info.max), _flag(reduced_motion), C.byref(self._out))
        if active == 0xFFFFFFFF:
            raise ValueError("Invalid transition sample")
        return TransitionSample(self._out.value, bool(active))


def _integer(value: int, low: int = -(1 << 31), high: int = (1 << 31) - 1) -> int:
    if type(value) is not int:
        raise TypeError("Expected an integer")
    _number(value, low, high)
    return value


def _box(x: float, y: float, width: float, height: float) -> tuple[float, float, float, float]:
    return _number(x), _number(y), _number(width, 0), _number(height, 0)


_GradientKind = Literal["linear", "radial", "sweep"]
_GradientSpread = Literal["pad", "repeat", "reflect"]
_Point = tuple[float, float]


class _StopData(C.Structure):
    _fields_ = [("offset", C.c_float), ("color", C.c_uint32), ("alpha", C.c_uint32)]


class _GradientData(C.Structure):
    _fields_ = [("kind", C.c_uint32), ("spread", C.c_uint32), ("count", C.c_uint32),
                ("x0", C.c_float), ("y0", C.c_float), ("x1", C.c_float), ("y1", C.c_float),
                ("stops", _StopData * 16)]


@lru_cache(maxsize=4)
def _gradient_api(lib: C.CDLL) -> C.CDLL:
    if lib is None:
        lib = _library(None, pixels=True)
    u, p, f = C.c_uint32, C.c_void_p, C.c_float
    bind = _pixels_binder(lib)
    try:
        bind("sample_gradient", u, p, f, f, p)
        bind("paint_rect", u, p, f, f, f, f, f, p, u)
        bind("fill_gradient", u, p, p, p, u, p, u)
        bind("stroke_gradient", u, p, p, p, f, p, u)
    except AttributeError as err:
        raise NotImplementedError("Rebuild Tidal Pixels for gradient paints") from err
    return lib


@dataclass(frozen=True)
class GradientStop:
    """Color and opacity at a fractional offset in 0..1."""
    offset: float
    color: int
    alpha: int = 255

    def __post_init__(self) -> None:
        _number(self.offset, 0, 1)
        _rgb(self.color)
        _uint(self.alpha, 255)


@dataclass(frozen=True, init=False)
class Gradient:
    """Reusable paint in absolute pixel coordinates. Equal offsets give hard edges."""
    start: _Point
    end: _Point
    stops: tuple[GradientStop, ...]
    kind: _GradientKind
    spread: _GradientSpread
    _data: _GradientData = field(init=False, repr=False, compare=False)

    def __init__(self, start: _Point, end: _Point, stops: Iterable[GradientStop], *,
                 kind: _GradientKind = "linear", spread: _GradientSpread = "pad") -> None:
        kinds = ("linear", "radial", "sweep")
        spreads = ("pad", "repeat", "reflect")
        if type(kind) is not str or kind not in kinds:
            raise ValueError("Expected linear, radial or sweep")
        if type(spread) is not str or spread not in spreads:
            raise ValueError("Expected pad, repeat or reflect")
        for point in (start, end):
            if not isinstance(point, (tuple, list)) or len(point) != 2:
                raise TypeError("Expected (x, y) gradient coordinates")
        start = _number(start[0]), _number(start[1])
        end = _number(end[0]), _number(end[1])
        items = tuple(islice(stops, 17))
        if not 2 <= len(items) <= 16:
            raise ValueError("Expected 2..16 gradient stops")
        data = _GradientData(kinds.index(kind), spreads.index(spread), len(items), *start, *end)
        if data.x0 == data.x1 and data.y0 == data.y1:
            raise ValueError("Gradient points must differ in float32 coordinates")
        for i, stop in enumerate(items):
            if not isinstance(stop, GradientStop):
                raise TypeError("Expected a GradientStop")
            if i and stop.offset < items[i - 1].offset:
                raise ValueError("Gradient offsets must be nondecreasing")
            data.stops[i] = _StopData(stop.offset, stop.color, stop.alpha)
        object.__setattr__(self, "start", start)
        object.__setattr__(self, "end", end)
        object.__setattr__(self, "stops", items)
        object.__setattr__(self, "kind", kind)
        object.__setattr__(self, "spread", spread)
        object.__setattr__(self, "_data", data)

    def sample(self, x: float, y: float, *, library: _Library = None) -> tuple[int, int]:
        """Return (0xRRGGBB, alpha) at an exact position before coverage or global alpha."""
        api = _gradient_api(None if library is None else _library(library, pixels=True))
        out = (C.c_uint32 * 2)()
        if not api.tidal_pixels_sample_gradient(C.byref(self._data), _number(x), _number(y), out):
            raise ValueError("Cannot sample gradient")
        return out[0], out[1]


def _gradient_data(gradient: Gradient) -> _ByRef:
    if not isinstance(gradient, Gradient):
        raise TypeError("Expected a Gradient")
    return C.byref(gradient._data)


@dataclass(frozen=True)
class TextMetrics:
    """Single-line pixel measurements relative to the pen and em box top.

    The four conservative bounds are zero for a run without ink. Fallback
    counts atlas masks and missing counts substitution glyphs.
    """
    advance: float
    baseline: float
    left: float
    top: float
    right: float
    bottom: float
    fallback: int
    missing: int


def _font(value: _Text, size: float, bold: bool, tracking: float) -> tuple[bytes, int, float, int, float]:
    if type(bold) is not bool:
        raise TypeError("Expected bold to be a bool")
    data = _encode(value)
    if len(data) > 4096:
        raise ValueError("Pixel text exceeds 4096 UTF-8 bytes")
    return data, len(data), _number(size, 1, 256), int(bold), _number(tracking, -64, 64)


def _bitmap(data: _Buffer, width: int, height: int, channels: int, *, limit: int = 8 * _MAX) -> bytes:
    _pixel_size(width, height, limit)
    size = width * height * channels
    with memoryview(data) as view:
        if view.nbytes != size:
            raise ValueError(f"Expected exactly {size} bytes")
        # The native call releases the GIL. Snapshot mutable inputs first.
        return data if type(data) is bytes else view.tobytes()


@lru_cache(maxsize=4)
def _path_api(lib: C.CDLL) -> C.CDLL:
    u, p, f = C.c_uint32, C.c_void_p, C.c_float
    bind = _pixels_binder(lib)
    try:
        bind("path_create", p, p, u, f)
        bind("path_destroy", None, p)
        bind("fill_path", u, p, p, p, u, u, u)
        bind("stroke_path", u, p, p, p, f, u, u)
        bind("path_contains", C.c_int32, p, p, u, f, f)
        bind("path_contains_stroke", C.c_int32, p, p, f, f, f)
    except AttributeError as err:
        raise NotImplementedError("Rebuild Tidal Pixels for vector paths") from err
    return lib


@lru_cache(maxsize=4)
def _path_queries(lib: Optional[C.CDLL]) -> C.CDLL:
    if lib is None:
        lib = _library(None, pixels=True)
    u, i, p, f = C.c_uint32, C.c_int32, C.c_void_p, C.c_float
    bind = _pixels_binder(lib)
    try:
        bind("path_bounds", i, p, p, f, p)
        bind("path_nearest", i, p, p, f, f, p)
        bind("transform_inverse", u, p, p)
        bind("transform_point", u, p, f, f, p)
        bind("transform_vector", u, p, f, f, p)
    except AttributeError as err:
        raise NotImplementedError("Rebuild Tidal Pixels for vector queries") from err
    return lib


def _transform_queries(library: _Library) -> C.CDLL:
    return _path_queries(None if library is None else _library(library, pixels=True))


class _Nearest(C.Structure):
    _fields_ = [("x", C.c_float), ("y", C.c_float), ("distance", C.c_double),
                ("t", C.c_double), ("segment", C.c_uint32), ("reserved", C.c_uint32)]


class PathBounds(NamedTuple):
    """Inclusive extents in device pixels."""
    min_x: float
    min_y: float
    max_x: float
    max_y: float

    def contains(self, x: float, y: float) -> bool:
        return self.min_x <= x <= self.max_x and self.min_y <= y <= self.max_y


class PathNearest(NamedTuple):
    """Closest point and distance in device pixels, with fraction t along segment."""
    x: float
    y: float
    distance: float
    t: float
    segment: int


class FillRule(IntEnum):
    EVEN_ODD = 0
    NON_ZERO = 1


class PathCommand(NamedTuple):
    """One path operation. Curve controls precede the endpoint."""
    kind: str
    points: tuple[float, ...]

    @staticmethod
    def move(x: float, y: float) -> "PathCommand":
        return PathCommand("move", (x, y))

    @staticmethod
    def line(x: float, y: float) -> "PathCommand":
        return PathCommand("line", (x, y))

    @staticmethod
    def quadratic(cx: float, cy: float, x: float, y: float) -> "PathCommand":
        return PathCommand("quadratic", (cx, cy, x, y))

    @staticmethod
    def cubic(cx1: float, cy1: float, cx2: float, cy2: float, x: float, y: float) -> "PathCommand":
        return PathCommand("cubic", (cx1, cy1, cx2, cy2, x, y))

    @staticmethod
    def arc(cx: float, cy: float, rx: float, ry: float, start: float, sweep: float) -> "PathCommand":
        """Ellipse with positive radii. Angles are radians, clockwise from the right.

        Sweep up to one turn in either direction. Start a contour or connect
        the open contour to the arc's start with a straight segment.
        """
        return PathCommand("arc", (cx, cy, rx, ry, start, sweep))

    @staticmethod
    def close() -> "PathCommand":
        return PathCommand("close", ())


@dataclass(frozen=True)
class Transform:
    """Immutable affine map (a*x + c*y + tx, b*x + d*y + ty). Chain in operation order."""
    a: float = 1
    b: float = 0
    c: float = 0
    d: float = 1
    tx: float = 0
    ty: float = 0

    def __post_init__(self) -> None:
        for n in (self.a, self.b, self.c, self.d, self.tx, self.ty):
            _number(n)

    def then(self, other: "Transform") -> "Transform":
        """Apply this transform first, followed by other."""
        if not isinstance(other, Transform):
            raise TypeError("Expected a Transform")
        return Transform(other.a * self.a + other.c * self.b,
                         other.b * self.a + other.d * self.b,
                         other.a * self.c + other.c * self.d,
                         other.b * self.c + other.d * self.d,
                         other.a * self.tx + other.c * self.ty + other.tx,
                         other.b * self.tx + other.d * self.ty + other.ty)

    def translate(self, x: float, y: float) -> "Transform":
        return self.then(Transform(tx=x, ty=y))

    def scale(self, x: float, y: Optional[float] = None) -> "Transform":
        return self.then(Transform(a=x, d=x if y is None else y))

    def rotate(self, radians: float) -> "Transform":
        angle = _number(radians)
        c, s = math.cos(angle), math.sin(angle)
        return self.then(Transform(c, s, -s, c))

    def inverse(self, *, library: _Library = None) -> "Transform":
        """Reverse the mapping. Singular or unrepresentable inverses raise ValueError."""
        out = (C.c_float * 6)()
        if not _transform_queries(library).tidal_pixels_transform_inverse(_matrix(self), out):
            raise ValueError("Transform is singular or its inverse is out of range")
        return Transform(*out)

    def _map(self, fn: _Native, x: float, y: float) -> tuple[float, float]:
        out = (C.c_float * 2)()
        if not fn(_matrix(self), _number(x), _number(y), out):
            raise ValueError("Transformed coordinates out of range")
        return out[0], out[1]

    def point(self, x: float, y: float, *, library: _Library = None) -> tuple[float, float]:
        """Map a position, including translation."""
        return self._map(_transform_queries(library).tidal_pixels_transform_point, x, y)

    def vector(self, dx: float, dy: float, *, library: _Library = None) -> tuple[float, float]:
        """Map a displacement, ignoring translation."""
        return self._map(_transform_queries(library).tidal_pixels_transform_vector, dx, dy)


def _matrix(t: Optional[Transform]) -> Optional[C.Array[C.c_float]]:
    if t is None:
        return None
    if not isinstance(t, Transform):
        raise TypeError("Expected a Transform or None")
    return (C.c_float * 6)(t.a, t.b, t.c, t.d, t.tx, t.ty)


def _fill_rule(rule: FillRule) -> int:
    if not isinstance(rule, FillRule):
        raise TypeError("Expected a FillRule")
    return rule.value


def _stroke_width(width: float) -> float:
    if not _number(width, 0, 16384):
        raise ValueError("Stroke width must be positive")
    return width


class VectorPath(_Owned):
    """Owned, reusable contours. Compile once and use on the creating thread."""
    __slots__ = ()

    def __init__(self, commands: Iterable[PathCommand], *, tolerance: float = 0.2,
                 library: _Library = None) -> None:
        ops = list(islice(commands, 1025))
        if not 1 <= len(ops) <= 1024:
            raise ValueError("Expected 1..1024 path commands")
        # Aligned native records: uint32 kind followed by six float coordinates.
        packed = (C.c_uint32 * 7 * len(ops))()
        for record, op in zip(packed, ops):
            if not isinstance(op, PathCommand) or type(op.points) is not tuple:
                raise TypeError("Expected PathCommand instances with coordinate tuples")
            kind = ("move", "line", "quadratic", "cubic", "close", "arc").index(op.kind)
            if len(op.points) != (2, 2, 4, 6, 0, 6)[kind]:
                raise ValueError(f"Wrong number of coordinates for {op.kind}")
            record[0] = kind
            for i, value in enumerate(op.points, 1):
                struct.pack_into("=f", record, 4 * i, _number(value))
        self._lib = _path_api(_library(library, pixels=True))
        handle = self._lib.tidal_pixels_path_create(packed, len(ops), _number(tolerance, 0.001, 4096))
        if not handle:
            message = "Cannot compile path: invalid commands, too many vertices or insufficient memory"
            if any(op.kind == "arc" for op in ops):
                message += ". Arcs require a Tidal Pixels build with arc support"
            raise ValueError(message)
        self._adopt(handle, self._lib.tidal_pixels_path_destroy)

    def _hit(self, fn: _Native, transform: Optional[Transform], option: float, x: float, y: float) -> bool:
        matrix = _matrix(transform)
        result = fn(self._ctx, matrix, option, _number(x), _number(y))
        if result < 0:
            raise ValueError("Invalid transformed path or hit test")
        return bool(result)

    def contains(self, x: float, y: float, *, transform: Optional[Transform] = None,
                 rule: FillRule = FillRule.EVEN_ODD) -> bool:
        """Test the filled shape in device pixels, independent of clips and alpha."""
        return self._hit(self._lib.tidal_pixels_path_contains, transform, _fill_rule(rule), x, y)

    def contains_stroke(self, x: float, y: float, *, transform: Optional[Transform] = None,
                        width: float = 1) -> bool:
        """Test the stroke in device pixels, independent of clips and alpha."""
        return self._hit(self._lib.tidal_pixels_path_contains_stroke, transform, _stroke_width(width), x, y)

    def bounds(self, *, transform: Optional[Transform] = None, stroke_width: float = 0) -> Optional[PathBounds]:
        """Bound transformed segments, optionally including a round stroke. Return None for moves alone."""
        width = _number(stroke_width, 0, 16384)
        if width and not C.c_float(width).value:
            raise ValueError("Stroke width is too small for float32")
        matrix = _matrix(transform)
        out = (C.c_double * 4)()
        result = _path_queries(self._lib).tidal_pixels_path_bounds(self._ctx, matrix, width, out)
        if result < 0:
            raise ValueError("Invalid transformed path or stroke width")
        return PathBounds(*out) if result else None

    def nearest(self, x: float, y: float, *, transform: Optional[Transform] = None) -> Optional[PathNearest]:
        """Closest point on the transformed centerline, or None without segments. First tie wins."""
        matrix = _matrix(transform)
        out = _Nearest()
        result = _path_queries(self._lib).tidal_pixels_path_nearest(
            self._ctx, matrix, _number(x), _number(y), C.byref(out))
        if result < 0:
            raise ValueError("Invalid transformed path or query point")
        return PathNearest(out.x, out.y, out.distance, out.t, out.segment) if result else None


class Sampling(IntEnum):
    """AUTO averages when shrinking and preserves pixel edges when enlarging."""
    AUTO = 0
    NEAREST = 1
    LINEAR = 2


class _ImageView(C.Structure):
    _fields_ = [("source_width", C.c_uint32), ("source_height", C.c_uint32),
                ("width", C.c_uint32), ("height", C.c_uint32),
                ("center_x", C.c_double), ("center_y", C.c_double), ("zoom", C.c_double)]


@lru_cache(maxsize=4)
def _view_api(lib: C.CDLL) -> C.CDLL:
    u, i, p, d = C.c_uint32, C.c_int32, C.c_void_p, C.c_double
    v = C.POINTER(_ImageView)
    bind = _pixels_binder(lib)
    try:
        bind("view_init", u, v, u, u, u, u)
        bind("view_resize", u, v, u, u)
        bind("view_reset", u, v)
        bind("view_move_to", u, v, d, d)
        bind("view_drag", u, v, d, d)
        bind("view_zoom_at", u, v, d, d, d)
        bind("view_scale", d, v)
        bind("view_project", u, v, d, d, C.POINTER(d))
        bind("view_unproject", u, v, d, d, C.POINTER(d))
        bind("view_pixel_at", u, v, d, d, C.POINTER(u))
        bind("draw_view", u, p, p, v, i, i, u, u)
    except AttributeError as err:
        raise NotImplementedError("Rebuild Tidal Pixels for image viewports") from err
    return lib


class ImageViewport:
    """Fit, zoom and pan an image. Target coordinates are local to the viewport.

    Holds geometry only. Pixel (x, y) has center (x + 0.5, y + 0.5).
    """
    __slots__ = ("_lib", "_state")

    def __init__(self, source_width: int, source_height: int, width: int, height: int, *,
                 library: _Library = None) -> None:
        self._lib = _view_api(_library(library, pixels=True))
        state = _ImageView()
        if not self._lib.tidal_pixels_view_init(
                state, _integer(source_width, 1, 8192), _integer(source_height, 1, 8192),
                _integer(width, 1, 65535), _integer(height, 1, 65535)):
            raise ValueError("Invalid image viewport dimensions")
        self._state = state

    def __deepcopy__(self, memo: dict[int, object]) -> "ImageViewport":
        # Published records never change. Share the CDLL instead of copying its pointers.
        from copy import copy
        return copy(self)

    @property
    def source_width(self) -> int:
        return cast(int, self._state.source_width)

    @property
    def source_height(self) -> int:
        return cast(int, self._state.source_height)

    @property
    def width(self) -> int:
        return cast(int, self._state.width)

    @property
    def height(self) -> int:
        return cast(int, self._state.height)

    @property
    def center_x(self) -> float:
        return cast(float, self._state.center_x)

    @property
    def center_y(self) -> float:
        return cast(float, self._state.center_y)

    @property
    def zoom(self) -> float:
        return cast(float, self._state.zoom)

    @property
    def scale(self) -> float:
        """Display pixels per source pixel."""
        return cast(float, self._lib.tidal_pixels_view_scale(self._state))

    def _change(self, fn: _Native, *args: float) -> None:
        # ctypes releases the GIL. Never mutate a record borrowed by a draw
        # or shared with a shallow copy of this viewport.
        state = _ImageView.from_buffer_copy(self._state)
        if not fn(state, *args):
            raise ValueError("Invalid image viewport change")
        self._state = state

    def resize(self, width: int, height: int) -> None:
        """Resize the target, preserving zoom and keeping the center in bounds."""
        self._change(self._lib.tidal_pixels_view_resize,
                     _integer(width, 1, 65535), _integer(height, 1, 65535))

    def reset(self) -> None:
        """Center and fit the entire source in the current target."""
        self._change(self._lib.tidal_pixels_view_reset)

    def move_to(self, source_x: float, source_y: float) -> None:
        """Center on a source point as far as the image bounds allow."""
        self._change(self._lib.tidal_pixels_view_move_to, _number(source_x), _number(source_y))

    def drag(self, dx: float, dy: float) -> None:
        """Move the displayed image by a delta in display pixels."""
        self._change(self._lib.tidal_pixels_view_drag, _number(dx), _number(dy))

    def zoom_at(self, zoom: float, x: float, y: float) -> None:
        """Set zoom relative to fit (1..8192), anchored at a display point."""
        self._change(self._lib.tidal_pixels_view_zoom_at, _number(zoom), _number(x), _number(y))

    def _map(self, fn: _Native, x: float, y: float) -> tuple[float, float]:
        out = (C.c_double * 2)()
        if not fn(self._state, _number(x), _number(y), out):
            raise ValueError("Invalid image viewport projection")
        return out[0], out[1]

    def project(self, x: float, y: float) -> tuple[float, float]:
        """Map a source point to display coordinates without clipping."""
        return self._map(self._lib.tidal_pixels_view_project, x, y)

    def unproject(self, x: float, y: float) -> tuple[float, float]:
        """Map a display point to source coordinates without clipping."""
        return self._map(self._lib.tidal_pixels_view_unproject, x, y)

    def pixel_at(self, x: float, y: float) -> Optional[tuple[int, int]]:
        """Return source indices or None outside the target or in a margin."""
        out = (C.c_uint32 * 2)()
        result = self._lib.tidal_pixels_view_pixel_at(self._state, _number(x), _number(y), out)
        if result == 0:
            return None
        if result != 1:
            raise ValueError("Invalid image viewport hit test")
        return out[0], out[1]


class PixelHintBarLayout(NamedTuple):
    """Local cell geometry with its absolute pixel area and effective drawing clip."""
    cells: HintBarLayout
    area: "GridRect"
    clip: "GridRect"
    cell_width: int
    cell_height: int

    def rect(self, local: "GridRect") -> "GridRect":
        """Project a local cell rectangle to absolute pixels before clipping."""
        return GridRect(self.area.x + local.x * self.cell_width,
                        self.area.y + local.y * self.cell_height,
                        local.width * self.cell_width, local.height * self.cell_height)

    def hit(self, x: int, y: int) -> Optional[int]:
        """Return the enabled item at an absolute pixel inside the clip, or None."""
        if type(x) is not int or type(y) is not int:
            raise TypeError("Expected integer pixel coordinates")
        left, top, width, height = self.clip
        if left <= x < left + width and top <= y < top + height:
            return self.cells.hit((x - self.area.x) // self.cell_width,
                                  (y - self.area.y) // self.cell_height)
        return None


class PixelSurface(_Owned):
    """Owned RGB24 image. Coordinates are absolute pixels, colors are 0xRRGGBB.

    Use on the creating thread with 'with' or close(). Alpha ranges from 0
    (transparent) to 255 (opaque). No native buffer escapes the surface.
    """

    __slots__ = ("_depth",)

    def __init__(self, width: int, height: int, *, library: _Library = None) -> None:
        _pixel_size(width, height)
        self._lib = _library(library, pixels=True)
        self._depth = 0
        handle = self._lib.tidal_pixels_create(width, height)
        if not handle:
            raise MemoryError("Pixel surface allocation failed")
        self._adopt(handle, self._lib.tidal_pixels_destroy)

    @property
    def width(self) -> int:
        return cast(int, self._lib.tidal_pixels_width(self._ctx))

    @property
    def height(self) -> int:
        return cast(int, self._lib.tidal_pixels_height(self._ctx))

    def _unclipped(self) -> None:
        self._ctx
        if self._depth:
            raise RuntimeError("Cannot replace the image inside a clip")

    def resize(self, width: int, height: int) -> None:
        """Clear to black if the dimensions change. Failure preserves the image."""
        self._unclipped()
        _pixel_size(width, height)
        if not self._lib.tidal_pixels_resize(self._ctx, width, height):
            raise MemoryError("Pixel surface resize failed")

    def _buffer(self) -> tuple[int, int, int]:
        # Use the allocation's actual dimensions even in subclasses. Borrow
        # only until the next synchronous native call, never across a resize.
        ctx = self._ctx
        return (self._lib.tidal_pixels_data(ctx), self._lib.tidal_pixels_width(ctx),
                self._lib.tidal_pixels_height(ctx))

    def rgb(self) -> bytes:
        """Copy tightly packed RGB bytes in row order."""
        data, w, h = self._buffer()
        return C.string_at(data, w * h * 3)

    def color_at(self, x: int, y: int) -> int:
        """Read one 0xRRGGBB pixel in absolute coordinates, ignoring drawing clips."""
        x, y = _integer(x, 0, 8191), _integer(y, 0, 8191)
        sample = getattr(self._lib, "tidal_pixels_color_at", None)
        if sample is None:
            data, w, h = self._buffer()
            if x < w and y < h:
                return int.from_bytes(C.string_at(data + 3 * (y * w + x), 3), "big")
        else:
            color: int = sample(self._ctx, x, y)
            if color != 0xFFFFFFFF:
                return color
        raise ValueError("Pixel outside the image")

    def copy_rgb(self, output: _Output) -> _Output:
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

    def write_rgb(self, data: _Buffer) -> None:
        """Replace all pixels with tightly packed RGB bytes of the same size."""
        with memoryview(data) as view:
            self._unclipped()
            target, w, h = self._buffer()
            if view.nbytes != w * h * 3:
                raise ValueError("Input size must match the image")
            source = data if type(data) is bytes else view.tobytes()
            C.memmove(target, source, view.nbytes)

    def _encoded(self, count: int, kind: str) -> bytes:
        # PNG and Kitty encodings share a native buffer. Copy before returning.
        data = self._lib.tidal_pixels_output(self._ctx) if count else None
        if not data:
            raise RuntimeError(f"{kind} encoding failed")
        return C.string_at(data, count)

    def encode_png(self) -> bytes:
        """Return an owned RGB PNG of the full surface, ignoring the active clip.

        Large images may exceed the PNG decoder's 16 MiB input limit.
        """
        ctx = self._ctx
        encode = getattr(self._lib, "tidal_pixels_encode_png", None)
        if encode is None:
            raise NotImplementedError("Rebuild Tidal Pixels for PNG encoding")
        return self._encoded(encode(ctx), "PNG")

    def load_png(self, data: _Buffer, *, max_width: int = 1280, max_height: int = 960,
                 background: int = 0xFFFFFF, allow_tall: bool = False) -> None:
        """Replace from PNG bytes, fitting within the bounds without enlargement."""
        self._unclipped()
        if type(allow_tall) is not bool:
            raise TypeError("Expected allow_tall to be a bool")
        _pixel_size(max_width, max_height)
        self._load_png(data, max_width, max_height, background, int(allow_tall))

    def load_png_exact(self, data: _Buffer, *, background: int = 0xFFFFFF) -> None:
        """Replace at original dimensions over an RGB background or fail unchanged.

        Limit 8,192 per axis and 8,388,608 pixels. No downsampling.
        """
        self._unclipped()
        self._load_png(data, 0, 0, background, 2)  # TIDAL_PNG_EXACT

    def _load_png(self, data: _Buffer, max_width: int, max_height: int, background: int, flags: int) -> None:
        with memoryview(data) as view:
            if view.nbytes > 16 * _MAX:
                raise PngError(PngStatus.TOO_LARGE)
            data = data if type(data) is bytes else view.tobytes()
        args = (self._ctx, data, len(data), max_width, max_height, _rgb(background))
        if hasattr(self._lib, "tidal_pixels_load_png_status"):
            status = self._lib.tidal_pixels_load_png_status(*args, flags)
            if status:
                raise PngError(status)
        elif not flags and hasattr(self._lib, "tidal_pixels_load_png"):
            if not self._lib.tidal_pixels_load_png(*args):
                raise ValueError("Legacy Tidal Pixels library could not decode PNG")
        else:
            raise RuntimeError("Rebuild Tidal Pixels for this PNG operation")

    def _draw(self, fn: _Native, *args: object) -> None:
        if not fn(self._ctx, *args):
            raise ValueError(f"{fn.__name__} failed")

    @contextmanager
    def clip(self, x: float, y: float, width: float, height: float) -> Iterator["PixelSurface"]:
        """Intersect the active clip until block exit, including exceptional exit."""
        self._draw(self._lib.tidal_pixels_push_clip, *_box(x, y, width, height))
        self._depth += 1
        try:
            yield self
        finally:
            if self._cleanup.alive:
                self._draw(self._lib.tidal_pixels_pop_clip)
                self._depth -= 1

    def clear(self, color: int = 0) -> None:
        self._draw(self._lib.tidal_pixels_clear, _rgb(color))

    def pixel(self, x: int, y: int, color: int, *, alpha: int = 255) -> None:
        self._draw(self._lib.tidal_pixels_pixel, _integer(x), _integer(y),
                   _rgb(color), _uint(alpha, 255))

    def rect(self, x: float, y: float, width: float, height: float, color: int, *, radius: float = 0,
             alpha: int = 255) -> None:
        self._draw(self._lib.tidal_pixels_rect, *_box(x, y, width, height),
                   _number(radius, 0), _rgb(color), _uint(alpha, 255))

    def border(self, x: float, y: float, width: float, height: float, color: int, *, radius: float = 0,
               thickness: float = 1, alpha: int = 255) -> None:
        self._draw(self._lib.tidal_pixels_border, *_box(x, y, width, height),
                   _number(radius, 0), _number(thickness, 0), _rgb(color), _uint(alpha, 255))

    def gradient(self, x: float, y: float, width: float, height: float, top: int, bottom: int, *,
                 radius: float = 0, alpha: int = 255) -> None:
        self._draw(self._lib.tidal_pixels_gradient, *_box(x, y, width, height),
                   _number(radius, 0), _rgb(top), _rgb(bottom), _uint(alpha, 255))

    def paint_rect(self, x: float, y: float, width: float, height: float, gradient: Gradient, *,
                   radius: float = 0, alpha: int = 255) -> None:
        """Fill a rounded rectangle with a gradient sampled at pixel centers."""
        self._draw(_gradient_api(self._lib).tidal_pixels_paint_rect, *_box(x, y, width, height),
                   _number(radius, 0), _gradient_data(gradient), _uint(alpha, 255))

    def shadow(self, x: float, y: float, width: float, height: float, color: int = 0, *,
               radius: float = 0, blur: float = 8, alpha: int = 128) -> None:
        self._draw(self._lib.tidal_pixels_shadow, *_box(x, y, width, height),
                   _number(radius, 0), _number(blur, 0, 256), _rgb(color), _uint(alpha, 255))

    def glass(self, x: float, y: float, width: float, height: float, tint: int = 0xFFFFFF, *,
              radius: float = 0, blur: int = 8, alpha: int = 64) -> None:
        """Blur the backdrop within a rounded rectangle and apply a tint."""
        self._draw(self._lib.tidal_pixels_glass, *_box(x, y, width, height),
                   _number(radius, 0), _uint(blur, 256), _rgb(tint), _uint(alpha, 255))

    def circle(self, cx: float, cy: float, radius: float, color: int, *, alpha: int = 255) -> None:
        self._draw(self._lib.tidal_pixels_circle, _number(cx), _number(cy),
                   _number(radius, 0), _rgb(color), _uint(alpha, 255))

    def glow(self, cx: float, cy: float, radius: float, color: int, *, alpha: int = 255) -> None:
        self._draw(self._lib.tidal_pixels_glow, _number(cx), _number(cy),
                   _number(radius, 0), _rgb(color), _uint(alpha, 255))

    def line(self, x0: float, y0: float, x1: float, y1: float, color: int, *, thickness: float = 1,
             alpha: int = 255) -> None:
        self._draw(self._lib.tidal_pixels_line, _number(x0), _number(y0),
                   _number(x1), _number(y1), _number(thickness, 0), _rgb(color),
                   _uint(alpha, 255))

    def trace(self, values: Iterable[float], x: int, y: int, width: int, height: int, *,
              extent: tuple[float, float], columns: int = 0, thickness: float = 1.75,
              color: int = _ACCENT, alpha: int = 255) -> "PixelTrace":
        """Stroke a regularly sampled signal over the current image. Nonfinite samples mark gaps.

        Pass a terminal plot's width as columns to align its hit targets.
        Keep array('f') data unchanged until the call returns.
        """
        self._ctx
        x, y = _uint(x, 8191), _uint(y, 8191)
        area = GridRect(x, y, _integer(width, 1, 8192 - x), _integer(height, 1, 8192 - y))
        columns = _uint(columns, 8192)
        bounds = _trace_extent(extent)
        if not C.c_float(_number(thickness, 0, 16)).value:
            raise ValueError("Expected a positive float32 thickness")
        color, alpha = _rgb(color), _uint(alpha, 255)
        with _trace_samples(values) as (address, count, borrowed):
            api = _pixel_trace_api(self._lib)
            plot = PixelTrace(area, count, columns, bounds, api.point)
            draw = api.borrow if borrowed else api.draw
            if not draw(self._ctx, C.byref(plot._record()), address, thickness, color, alpha):
                raise ValueError("Invalid pixel trace geometry or stroke")
        return plot

    def _check_path(self, path: VectorPath) -> None:
        if not isinstance(path, VectorPath):
            raise TypeError("Expected a VectorPath")
        if path._lib._handle != self._lib._handle:
            raise ValueError("Path and surface must use the same Tidal Pixels library")

    def _paint_path(self, path: VectorPath, name: str, transform: Optional[Transform], option: float,
                    color: int, alpha: int) -> None:
        self._check_path(path)
        fn = getattr(path._lib, name)
        matrix = _matrix(transform)
        self._draw(fn, path._ctx, matrix, option, _rgb(color), _uint(alpha, 255))

    def fill_path(self, path: VectorPath, color: int, *, transform: Optional[Transform] = None,
                  rule: FillRule = FillRule.EVEN_ODD, alpha: int = 255) -> None:
        """Fill all contours, implicitly closing open ones."""
        self._paint_path(path, "tidal_pixels_fill_path", transform, _fill_rule(rule), color, alpha)

    def stroke_path(self, path: VectorPath, color: int, *, transform: Optional[Transform] = None,
                    width: float = 1, alpha: int = 255) -> None:
        """Stroke with round caps and joins. Width stays in device pixels."""
        self._paint_path(path, "tidal_pixels_stroke_path", transform, _stroke_width(width), color, alpha)

    def fill_gradient(self, path: VectorPath, gradient: Gradient, *, transform: Optional[Transform] = None,
                      rule: FillRule = FillRule.EVEN_ODD, alpha: int = 255) -> None:
        """Fill transformed contours using a gradient fixed in device pixels."""
        self._check_path(path)
        matrix, paint = _matrix(transform), _gradient_data(gradient)
        self._draw(_gradient_api(self._lib).tidal_pixels_fill_gradient, path._ctx,
                   matrix, _fill_rule(rule), paint, _uint(alpha, 255))

    def stroke_gradient(self, path: VectorPath, gradient: Gradient, *, transform: Optional[Transform] = None,
                        width: float = 1, alpha: int = 255) -> None:
        """Stroke transformed contours. Both width and paint stay in device pixels."""
        self._check_path(path)
        matrix, paint = _matrix(transform), _gradient_data(gradient)
        self._draw(_gradient_api(self._lib).tidal_pixels_stroke_gradient, path._ctx,
                   matrix, _stroke_width(width), paint, _uint(alpha, 255))

    def mask(self, data: _Buffer, width: int, height: int, x: int, y: int, color: int, *,
             alpha: int = 255) -> None:
        """Draw one byte of coverage per pixel, e.g. a host-shaped glyph."""
        raw = _bitmap(data, width, height, 1)
        self._draw(self._lib.tidal_pixels_mask, raw, len(raw), width, height,
                   _integer(x, -_MAX, _MAX), _integer(y, -_MAX, _MAX),
                   _rgb(color), _uint(alpha, 255))

    def composite_rgb(self, data: _Buffer, src_width: int, src_height: int, x: float, y: float,
                      width: float, height: float, *, radius: float = 0, alpha: int = 255) -> None:
        """Scale a packed RGB24 image into the destination rectangle."""
        raw = _bitmap(data, src_width, src_height, 3)
        self._draw(self._lib.tidal_pixels_composite, raw, len(raw), src_width, src_height,
                   *_box(x, y, width, height), _number(radius, 0), _uint(alpha, 255))

    def draw_view(self, source: "PixelSurface", view: ImageViewport, x: int = 0, y: int = 0, *,
                  sampling: Sampling = Sampling.AUTO, alpha: int = 255) -> None:
        """Draw a distinct surface at an integer origin, preserving margins and the active clip."""
        if not isinstance(source, PixelSurface) or not isinstance(view, ImageViewport):
            raise TypeError("Expected a PixelSurface source and an ImageViewport")
        if source is self:
            raise ValueError("Source and destination surfaces must be distinct")
        if source._lib._handle != self._lib._handle:
            raise ValueError("Both surfaces must use the same Tidal Pixels library")
        if not isinstance(sampling, Sampling):
            raise TypeError("Expected a Sampling mode")
        fn = _view_api(self._lib).tidal_pixels_draw_view
        if not fn(self._ctx, source._ctx, view._state, _integer(x, -_MAX, _MAX),
                  _integer(y, -_MAX, _MAX), sampling.value, _uint(alpha, 255)):
            raise ValueError("Source dimensions must match the image viewport")

    def composite(self, source: "PixelSurface", x: float, y: float, width: float, height: float, *,
                  radius: float = 0, alpha: int = 255) -> None:
        """Borrow another surface for the draw. Self-compositing uses a snapshot."""
        if not isinstance(source, PixelSurface):
            raise TypeError("Expected a PixelSurface")
        box = _box(x, y, width, height)
        radius, alpha = _number(radius, 0), _uint(alpha, 255)
        # Both owners stay live on this thread for the synchronous call.
        # The native compositor requires disjoint source and destination.
        address, w, h = source._buffer()
        size = 3 * w * h
        data = C.string_at(address, size) if source is self else address
        self._draw(self._lib.tidal_pixels_composite, data, size, w, h,
                   *box, radius, alpha)

    def hint_bar(self, x: int, y: int, width: int, height: int, items: Iterable[Hint],
                 options: HintBarOptions = HintBarOptions(), *, cell_width: int = 10,
                 cell_height: int = 24) -> Optional[PixelHintBarLayout]:
        """Paint within the current clip. Missing or too-small glyphs leave pixels intact
        and return None. Then draw with ui.hint_bar using width // cell_width columns
        and height // cell_height rows. Reuse a sequence of hints for that fallback.
        """
        self._ctx
        paint = getattr(self._lib, "tidal_pixels_hint_bar", None)
        if paint is None:
            raise NotImplementedError("Rebuild Tidal Pixels for shortcut bars")
        x, y = _uint(x, 8192), _uint(y, 8192)
        area = GridRect(x, y, _uint(width, 8192 - x), _uint(height, 8192 - y))
        cw, ch = _integer(cell_width, 1, 8192), _integer(cell_height, 1, 8192)
        args = _bar_call(items, options)
        clip = (C.c_uint32 * 4)()
        shown = paint(self._ctx, (C.c_uint32 * 4)(*area), cw, ch, *args.native(), clip)
        if shown == 0xFFFFFFFE:
            return None
        return PixelHintBarLayout(args.layout(shown), area, GridRect(*clip), cw, ch)

    def present_hint_bar(self, ui: Union[Tidal, Canvas], x: int, y: int, width: int, height: int,
                         items: Iterable[Hint], options: HintBarOptions = HintBarOptions()) -> HintBarLayout:
        """Draw readable shortcuts and optionally queue an RGB overlay in a live App.

        Coordinates and the result are in cells. Dedicate this surface to the bar:
        eligible frames resize and overwrite it. A clipped pixel surface, missing
        glyphs or an unavailable overlay leave the ordinary cell bar in use.
        """
        if not isinstance(ui, (Tidal, Canvas)):
            raise TypeError("Expected a Tidal screen or Canvas")
        self._ctx
        ui._ctx
        return _hint_bar(ui._lib, ui, x, y, width, height, items, options, self)

    def _overlay_bar(self, ui: _Controls, rect: _Words, args: _BarCall, layout: HintBarLayout) -> None:
        paint = getattr(self._lib, "tidal_pixels_hint_bar", None)
        size = getattr(ui._lib, "tidal_overlay_size", None)
        submit = getattr(ui._lib, "tidal_overlay_rgb", None)
        if self._depth or paint is None or size is None or submit is None:
            return
        metrics = (C.c_uint32 * 4)()
        if not size(ui._ctx, rect, metrics):
            return
        w, h, cw, ch = metrics
        try:
            self.resize(w, h)
        except (ValueError, MemoryError):
            return
        # The cell layout is an immutable copy. Reuse the same UTF-8 inputs and
        # output buffers, then verify placement before staging the whole image.
        area = (C.c_uint32 * 4)(0, 0, w, h)
        shown = paint(self._ctx, area, cw, ch, *args.native(), None)
        if shown != layout.shown or args.layout(shown) != layout:
            return
        ctx = ui._ctx
        address, actual_w, actual_h = self._buffer()
        if (actual_w, actual_h) == (w, h):
            submit(ctx, rect, address, 3 * w * h, w, h, layout.background)

    def _set_atlas(self, data: Optional[bytes]) -> None:
        ctx = self._ctx
        replace = getattr(self._lib, "tidal_pixels_set_atlas", None)
        if replace is None:
            raise NotImplementedError("Rebuild Tidal Pixels for text atlases")
        if not replace(ctx, data, 0 if data is None else len(data)):
            raise ValueError("Invalid TKA1 atlas or insufficient memory")

    def set_atlas(self, data: _Buffer) -> None:
        """Copy a TKA1 fallback atlas for this surface. Existing pixels stay unchanged.

        Masks apply at their exact size, for either weight. The atlas survives
        resize. Invalid data leaves the previous atlas in place.
        """
        self._ctx
        with memoryview(data) as view:
            if not 1 <= view.nbytes <= 16 * _MAX:
                raise ValueError("Expected a nonempty atlas of at most 16 MiB")
            # Native validation releases the GIL. Snapshot mutable buffers first.
            snapshot = data if type(data) is bytes else view.tobytes()
        self._set_atlas(snapshot)

    def clear_atlas(self) -> None:
        """Use only the bundled font for future drawing and measurement."""
        self._set_atlas(None)

    def _metrics(self, value: _Text, size: float, bold: bool, tracking: float) -> _TextMetricsData:
        ctx = self._ctx
        query = getattr(self._lib, "tidal_pixels_metrics", None)
        if query is None:
            raise NotImplementedError("Rebuild Tidal Pixels for text metrics")
        out = _TextMetricsData()
        if not query(ctx, *_font(value, size, bold, tracking), C.byref(out)):
            raise ValueError("Expected valid UTF-8 pixel text")
        return out

    def metrics(self, value: _Text, *, size: float = 16, bold: bool = False,
                tracking: float = 0) -> TextMetrics:
        """Measure a single line using this surface's atlas, independent of clipping."""
        m = self._metrics(value, size, bold, tracking)
        return TextMetrics(m.advance, m.baseline, m.left, m.top, m.right, m.bottom, m.fallback, m.missing)

    def measure(self, value: _Text, *, size: float = 16, bold: bool = False,
                tracking: float = 0) -> float:
        """Return the advance in pixels using the same glyphs as text()."""
        if hasattr(self._lib, "tidal_pixels_metrics"):
            advance: float = self._metrics(value, size, bold, tracking).advance
        else:
            # ABI 1 libraries predating atlases expose only the built-in measurement.
            self._ctx
            advance = self._lib.tidal_pixels_measure(*_font(value, size, bold, tracking))
        if advance < 0:
            raise ValueError("Expected valid UTF-8 pixel text")
        return advance

    def text(self, x: float, y: float, value: _Text, color: int = 0xFFFFFF, *, size: float = 16,
             bold: bool = False, tracking: float = 0, alpha: int = 255) -> float:
        """Draw from the top left and return the advance in pixels."""
        font = _font(value, size, bold, tracking)
        advance: float = self._lib.tidal_pixels_text(self._ctx, _number(x), _number(y), *font,
                                                     _rgb(color), _uint(alpha, 255))
        if advance < 0:
            raise ValueError("Expected valid UTF-8 pixel text")
        return advance

    def draw_to(self, ui: Union[Tidal, Canvas], x: int = 0, y: int = 0, width: Optional[int] = None,
                height: Optional[int] = None, *, fit: _Fit = "contain", mode: _ImageMode = "quadrants",
                background: int = 0) -> None:
        """Draw into a screen or local Canvas using the options of draw_rgb()."""
        if not isinstance(ui, (Tidal, Canvas)):
            raise TypeError("Expected a Tidal screen or Canvas")
        ui._draw_rgb(self, x, y, width, height, fit, mode, background)

    def _kitty(self, fn: _Native, image_id: int, *placement: int) -> bytes:
        if not _uint(image_id, 0xFFFFFFFF):
            raise ValueError("Kitty image IDs must be nonzero")
        return self._encoded(fn(self._ctx, image_id, *placement), "Kitty command")

    def kitty(self, image_id: int, cols: int, rows: int) -> bytes:
        """Encode a full Kitty image at the cursor without performing I/O."""
        _pixel_size(cols, rows)
        return self._kitty(self._lib.tidal_pixels_kitty, image_id, cols, rows)

    def remove_kitty(self, image_id: int) -> bytes:
        """Encode deletion of one owned Kitty image."""
        return self._kitty(self._lib.tidal_pixels_remove_kitty, image_id)


class Action(Enum):
    """Return from an App event, tick or wake callback. None also means IGNORE."""

    IGNORE = 0
    REDRAW = 1
    QUIT = 2


_Draw = Callable[[Tidal], None]
_OnEvent = Callable[[Event], Optional[Action]]
_Callback = Callable[[], Optional[Action]]


def _sync_callback(name: str, callback: object) -> None:
    if not callable(callback):
        raise TypeError(f"Expected callable {name}")
    for fn in (callback, getattr(callback, "__call__", None)):
        if inspect.iscoroutinefunction(fn) or inspect.isasyncgenfunction(fn):
            raise TypeError(f"{name} must be synchronous. Use run_async for async data sources")


def _callbacks(draw: _Draw, on_event: _OnEvent, on_tick: Optional[_Callback],
               on_wake: Optional[_Callback] = None) -> None:
    _sync_callback("draw", draw)
    _sync_callback("on_event", on_event)
    if on_tick is not None:
        _sync_callback("on_tick", on_tick)
    if on_wake is not None:
        _sync_callback("on_wake", on_wake)


def _action(value: Optional[Action]) -> Action:
    if value is None:
        return Action.IGNORE
    if not isinstance(value, Action):
        raise TypeError("Expected an Action or None from event, tick or wake callback")
    return value


def _paint(draw: Callable[[Tidal], object], ui: Tidal, frames: Union["App", "TestScreen"]) -> None:
    owner, revision = ui._cleanup, ui._revision
    ui._frames = frames
    try:
        result = draw(ui)
    finally:
        ui._frames = None
        resized = ui._revision != revision
        ui._revision += 1  # Retire borrowed canvases even if the next frame has the same dimensions.
    if not owner.alive or ui._cleanup is not owner or resized:
        raise RuntimeError("draw must leave the borrowed screen open and at its original size")
    if result is not None:
        raise TypeError("draw must return None")


class _FrameData(C.Structure):
    _fields_ = [("seconds", C.c_double), ("focused", C.c_uint32), ("reduced_motion", C.c_uint32)]


@lru_cache(maxsize=4)
def _app_api(lib: C.CDLL) -> C.CDLL:
    """Bind only on entry, using the exact library that owns the screen."""
    u, p = C.c_uint32, C.c_void_p

    def bind(name: str, result: Optional[type], *args: type) -> None:
        fn: _Native = getattr(lib, "tidal_" + name)
        fn.argtypes, fn.restype = args, result

    try:
        bind("app_open_ex", p, u, u, u, u)
        if hasattr(lib, "tidal_app_open_into"):
            bind("app_open_into", u, u, u, u, u, C.POINTER(p), C.POINTER(p))
        bind("app_poll", u, p, u, p, p, u)
        if hasattr(lib, "tidal_app_mouse_pixels"):
            bind("app_mouse_pixels", u, p, p)
        if hasattr(lib, "tidal_app_prepare_sixel_frame"):
            bind("app_prepare_sixel_frame", u, p, p, u, u)
        if hasattr(lib, "tidal_app_prepare_frame"):
            bind("app_prepare_frame", u, p, p, u)
            bind("frame_info", u, p, p)
            bind("request_frame", u, p, u)
        elif hasattr(lib, "tidal_app_images"):
            bind("app_images", u, p, p, u)
        bind("app_present", u, p, p)
        if hasattr(lib, "tidal_app_request_stop"):
            bind("app_request_stop", None, p)
        if hasattr(lib, "tidal_app_watch_signals"):
            bind("app_watch_signals", u, p, C.c_int32, u)
        bind("app_close", u, p)
        bind("waker_create", p)
        bind("waker_notify", u, p)
        bind("waker_destroy", None, p)
    except AttributeError as err:
        raise RuntimeError("Rebuild the native Tidal library for App") from err
    return lib


_MOUSE_PIXELS = {"off": 0, "auto": 0x200, "zero_based": 0x400, "one_based": 0x800}


class App:
    """One native terminal session, entered with 'with' and run once.

    Only notify() and stop() may be called from another thread. The native loop owns
    input, presentation and terminal modes until the context exits.
    controlling_tty=True leaves standard streams available for pipelines.
    It opens the attached Windows console or the foreground /dev/tty on
    Linux and macOS. Inline rows are available only on Linux and macOS.
    images="cells" is portable. "auto" allows image panes on supported
    local Kitty-compatible terminals. Force "kitty" or "sixel" only on
    compatible terminals. For Sixel, set sixel_cell=(width, height) in
    pixels if the terminal cannot report the exact cell size.
    With mouse=True, hover=True also reports motion without a button.
    mouse_pixels="auto" requests subcell input on supported local terminals.
    Set focused_input=True to drop keys, pointer input and pastes while
    the terminal reports focus loss. Focus events, wakes and the default
    Ctrl+C exit still work. Requires a matching native library.
    Set quit_on_ctrl_c=False to receive Ctrl+C in on_event. Provide another exit key.
    On the POSIX main thread, handle_signals=True temporarily takes over
    SIGTERM, SIGHUP and SIGWINCH. For a standalone command, "cli" also
    uses the POSIX signal wakeup fd to interrupt blocked output and leaves
    Windows signal policy unchanged. On all platforms "cli" also ends an
    unfinished bracketed paste and exits when Ctrl+C arrives alone after
    500 ms of silence, even with quit_on_ctrl_c=False. Use the matching
    native library. For embedded hosts and asyncio, leave handle_signals
    off and use interrupt_paste=True to enable just this gesture.
    """

    def __init__(self, *, mouse: bool = False, hover: bool = False, mouse_pixels: _MousePixels = "off",
                 mode: Optional[_Mode] = None, tick_ms: int = 0, max_paste_bytes: int = 65536, max_redraw_fps: int = 0,
                 quit_on_ctrl_c: bool = True, interrupt_paste: bool = False,
                 focused_input: bool = False, controlling_tty: bool = False, inline_rows: int = 0,
                 images: _Images = "cells", sixel_cell: Optional[tuple[int, int]] = None,
                 handle_signals: Union[bool, Literal["cli"]] = False, library: _Library = None) -> None:
        if type(mouse) is not bool or type(hover) is not bool or type(controlling_tty) is not bool:
            raise TypeError("Expected mouse, hover and controlling_tty to be bools")
        if type(mouse_pixels) is not str or mouse_pixels not in _MOUSE_PIXELS:
            raise ValueError("Expected mouse_pixels to be off, auto, zero_based or one_based")
        if not mouse and (hover or mouse_pixels != "off"):
            raise ValueError("Hover and pixel reporting require mouse=True")
        self._rows = _uint(inline_rows, 8192)
        if self._rows and sys.platform == "win32":
            raise ValueError("Inline sessions are unavailable on Windows")
        if self._rows and mouse:
            raise ValueError("Inline sessions do not support mouse input")
        if type(images) is not str or images not in _IMAGE_PROTOCOLS:
            raise ValueError("Expected images to be cells, auto, kitty or sixel")
        if images in ("kitty", "sixel") and (inline_rows or controlling_tty):
            raise ValueError(f"{images.title()} images require a full-screen stdin/stdout session")
        self._images = _IMAGE_PROTOCOLS[images]
        self._prepare_name = "tidal_app_prepare_frame"
        self._prepare_args: tuple[int, ...] = (self._images,)
        if sixel_cell is not None:
            if images != "sixel":
                raise ValueError("sixel_cell requires images='sixel'")
            if not isinstance(sixel_cell, tuple) or len(sixel_cell) != 2:
                raise TypeError("Expected sixel_cell=(width, height) in pixels")
            self._prepare_name = "tidal_app_prepare_sixel_frame"
            self._prepare_args = (_layout_int("cell width", sixel_cell[0], 1, 256),
                                  _layout_int("cell height", sixel_cell[1], 1, 256))
        self._mouse = int(mouse)
        self._hover = hover
        self._mouse_pixels = _MOUSE_PIXELS[mouse_pixels]
        self._tty = int(controlling_tty)
        self._quit_on_ctrl_c = _flag(quit_on_ctrl_c)
        self._focused_input = _flag(focused_input)
        self._cli = type(handle_signals) is str and handle_signals == "cli"
        self._interrupt_paste = _flag(interrupt_paste) or self._cli
        signals = os.name == "posix" if self._cli else _flag(handle_signals)
        self._signals = ExitStack() if signals else None
        self._termination_signal: Optional[int] = None
        self._resize_pending = False
        self._tick_ms = _uint(tick_ms, 0xFFFFFFFF)
        self._max_redraw_fps = _uint(max_redraw_fps, 240)
        self._events = _Events(max_paste_bytes)
        self._mode = mode
        self._library = library
        self._lock = threading.Lock()
        self._owner: Optional[threading.Thread] = None
        self._session: Optional[Union[int, C.c_void_p]] = None
        self._waker: Optional[Union[int, C.c_void_p]] = None
        self._ready = False
        self._stopped = self._started = self._running = False

    def __reduce_ex__(self, protocol: SupportsIndex) -> NoReturn:
        raise TypeError("App sessions cannot be copied or serialized")

    @property
    def termination_signal(self) -> Optional[int]:
        """First handled SIGTERM or SIGHUP, or None. The caller chooses the exit status."""
        return self._termination_signal

    # Python can run these callbacks between arbitrary instructions, even
    # while this thread holds _lock. No stop(), terminal calls or user code.
    def _request_exit(self, signum: int, frame: Optional[FrameType]) -> None:
        if self._termination_signal is None:
            self._termination_signal = signum
        self._stopped = True

    def _request_resize(self, signum: int, frame: Optional[FrameType]) -> None:
        self._resize_pending = True

    def _install_signals(self) -> None:
        assert self._signals is not None
        if sys.platform == "win32" or os.name != "posix":
            raise NotImplementedError("handle_signals requires POSIX")
        if threading.current_thread() is not threading.main_thread():
            raise RuntimeError("handle_signals requires the main thread")
        import asyncio
        import signal
        try:
            asyncio.get_running_loop()
        except RuntimeError:
            pass
        else:
            raise RuntimeError("Leave handle_signals off inside an asyncio loop")
        for sig, handler in ((signal.SIGTERM, self._request_exit), (signal.SIGHUP, self._request_exit),
                             (signal.SIGWINCH, self._request_resize)):
            previous = signal.getsignal(sig)
            if previous is None:
                raise RuntimeError(f"Cannot restore a non-Python handler for {sig.name}")
            self._signals.callback(signal.signal, sig, previous)
            signal.signal(sig, handler)

    def _watch_signals(self) -> None:
        """Let a blocked native write observe signals before Python gets control."""
        assert self._signals is not None
        watch = getattr(self._lib, "tidal_app_watch_signals", None)
        if sys.platform == "win32" or watch is None:
            return  # Older ABI 1 libraries check signals between calls.
        import signal
        # Don't leave a pipe where deliberately closed standard streams were.
        with ExitStack() as low:
            while True:
                reader, writer = os.pipe()
                if min(reader, writer) >= 3:
                    break
                low.callback(os.close, reader)
                low.callback(os.close, writer)
            self._signals.callback(os.close, reader)
            self._signals.callback(os.close, writer)
        os.set_blocking(reader, False)
        os.set_blocking(writer, False)
        mask = (1 << signal.SIGTERM) | (1 << signal.SIGHUP)
        if signal.getsignal(signal.SIGINT) is signal.default_int_handler:
            mask |= 1 << signal.SIGINT
        if not watch(self._session, reader, mask):
            raise OSError("Tidal could not monitor the signal pipe")
        # This mode is only for a CLI that owns the wakeup fd. Register
        # restoration before assignment, including interrupted entry.
        previous = -1
        self._signals.callback(lambda: signal.set_wakeup_fd(previous))
        previous = signal.set_wakeup_fd(writer, warn_on_full_buffer=False)
        if previous != -1:
            raise RuntimeError("The signal wakeup fd is already in use. Leave CLI mode off")

    def __enter__(self) -> "App":
        if self._owner is not None:
            raise RuntimeError("App sessions cannot be reused")
        self._owner = threading.current_thread()
        mode = Mode.detect() if self._mode is None else self._mode
        self._ui = Tidal(1, 1, mode=mode, library=self._library)
        try:
            if self._signals is not None:
                self._install_signals()
            self._lib = _app_api(self._ui._lib)
            self._prepare = getattr(self._lib, self._prepare_name, None)
            if self._prepare is not None:
                self._frame = _FrameData()
            elif self._images == _IMAGE_PROTOCOLS["sixel"]:
                raise RuntimeError("Rebuild Tidal for Sixel image placement")
            elif self._images and not hasattr(self._lib, "tidal_app_images"):
                if self._images == _IMAGE_PROTOCOLS["kitty"]:
                    raise RuntimeError("Rebuild Tidal for Kitty image placement")
                self._images = 0  # Auto on older ABI 1 builds uses cells.
            if (self._hover or self._mouse_pixels) and not hasattr(self._lib, "tidal_app_mouse_pixels"):
                if self._hover:
                    raise NotImplementedError("Rebuild Tidal for mouse hover")
                self._mouse_pixels = 0
            if self._mouse_pixels:
                self._pixel_words = (C.c_uint32 * 4)()
            flags = self._tty | (0x100 if self._hover else 0) | self._mouse_pixels
            if not self._quit_on_ctrl_c:
                flags |= 0x10  # TIDAL_HANDLE_CTRL_C
            if self._interrupt_paste:
                flags |= 0x40  # TIDAL_INTERRUPT_PASTE. No native signal handlers.
            if self._focused_input:
                flags |= 0x80  # TIDAL_FOCUSED_INPUT
            flags |= self._max_redraw_fps << 16  # TIDAL_MAX_REDRAW_FPS
            args = (self._mouse, self._tick_ms, flags, self._rows)
            open_into = getattr(self._lib, "tidal_app_open_into", None)
            if open_into is not None:
                # KeyboardInterrupt can arrive after native entry into raw mode
                # but before Python stores the return value. Install both slots
                # first so _close() can recover them even in that interval.
                self._session = C.c_void_p()
                self._waker = C.c_void_p()
                opened = open_into(*args, C.byref(self._session), C.byref(self._waker))
            else:
                # Earlier ABI 1 libraries return each handle directly.
                self._waker = self._lib.tidal_waker_create()
                if not self._waker:
                    raise OSError("Could not create a terminal waker")
                self._session = self._lib.tidal_app_open_ex(*args)
                opened = bool(self._session)
            if not opened:
                if self._focused_input:
                    raise OSError("Could not open an exclusive TTY with focused_input=True. "
                                  "Use a foreground terminal and a matching native library")
                if self._tty:
                    raise OSError("Could not open an exclusive TTY. Run in a foreground terminal "
                                  "or an attached Windows console")
                raise OSError("Could not open an exclusive TTY with the requested options")
            if self._cli and self._signals is not None:
                self._watch_signals()
            # Publish the waker only once both native resources are available.
            with self._lock:
                self._ready = True
            return self
        except BaseException:
            self._close()
            raise

    def __exit__(self, exc_type: Optional[type[BaseException]], exc: Optional[BaseException],
                 traceback: Optional[TracebackType]) -> None:
        if threading.current_thread() is not self._owner or self._running:
            raise RuntimeError("Exit App on its owner thread after run() returns")
        try:
            self._close()
        except OSError as cleanup:
            if exc is None:
                raise
            # Keep the original exception catchable, including cancellation.
            if hasattr(exc, "add_note"):
                exc.add_note(f"Terminal cleanup also failed: {cleanup}")
            else:  # Python 3.9 and 3.10
                raise exc.with_traceback(traceback) from cleanup

    def _close(self) -> None:
        # A notifier or stop request borrows handles only under this lock.
        with self._lock:
            self._ready = False
            waker, self._waker = self._waker, None
        try:
            session, self._session = self._session, None
            if session and not self._lib.tidal_app_close(session):
                raise OSError("Tidal could not fully restore the terminal")
        finally:
            try:
                if waker:
                    self._lib.tidal_waker_destroy(waker)
                self._events.reset()
                self._ui.close()
            finally:
                if self._signals is not None:
                    self._signals.close()

    def _notify_locked(self) -> None:
        if not self._lib.tidal_waker_notify(self._waker):
            raise OSError("Tidal could not wake the terminal")

    def notify(self) -> bool:
        """Wake on_wake from any thread, even while unfocused. Publish work first.

        Pending notifications coalesce. False before entry or after stop/exit.
        True means signalled, not that the receiver has processed the work.
        """
        with self._lock:
            if not self._ready or self._stopped:
                return False
            self._notify_locked()
            return True

    def stop(self) -> None:
        """Request exit from any thread. Already running callbacks can finish.

        On Linux and macOS, also interrupt a stalled managed frame write
        when the library has a private output descriptor.
        """
        with self._lock:
            self._stopped = True
            if self._ready:
                request = getattr(self._lib, "tidal_app_request_stop", None)
                if request is not None:
                    request(self._session)
                self._notify_locked()

    def _validate(self, draw: _Draw, on_event: _OnEvent, on_tick: Optional[_Callback],
                  on_wake: Optional[_Callback] = None) -> None:
        _callbacks(draw, on_event, on_tick, on_wake)
        if self._tick_ms and on_tick is None:
            raise TypeError("A positive tick_ms requires an on_tick callback")
        if not self._tick_ms and on_tick is not None:
            raise ValueError("Set tick_ms to enable on_tick")

    def run(self, draw: _Draw, on_event: _OnEvent, *, on_tick: Optional[_Callback] = None,
            on_wake: Optional[_Callback] = None) -> None:
        """Run until QUIT, stop(), EOF, a handled exit signal or (by default) Ctrl+C.

        draw(ui) paints the borrowed screen and returns None. on_event(event)
        and optional on_tick() and on_wake() return an Action or None.
        Supply on_tick iff tick_ms > 0. Supply on_wake when using notify().
        """
        if not self._session or threading.current_thread() is not self._owner:
            raise RuntimeError("Use run() on the thread that entered the App context")
        if self._started:
            raise RuntimeError("Call run() only once per App")
        self._validate(draw, on_event, on_tick, on_wake)
        self._started = self._running = True
        try:
            self._loop(draw, on_event, on_tick, on_wake)
        finally:
            with self._lock:
                self._ready = False
            self._running = False

    def _frame_info(self) -> Optional[FrameInfo]:
        if self._prepare is None:
            return None
        if not self._lib.tidal_frame_info(self._ui._ctx, C.byref(self._frame)):
            raise RuntimeError("No active terminal frame")
        return FrameInfo(self._frame.seconds, bool(self._frame.focused), bool(self._frame.reduced_motion))

    def _request_frame(self, fps: int) -> bool:
        if self._prepare is None:
            raise NotImplementedError("Rebuild Tidal for on-demand frames")
        result = self._lib.tidal_request_frame(self._ui._ctx, fps)
        if result == 0xFFFFFFFF:
            raise RuntimeError("No active terminal frame")
        return bool(result)

    def _read_pixel(self) -> Optional[MousePixel]:
        # The native metadata expires at the next poll. Return an owned value.
        if self._lib.tidal_app_mouse_pixels(self._session, self._pixel_words):
            return MousePixel(*struct.unpack_from("<4I", self._pixel_words))
        return None

    def _loop(self, draw: _Draw, on_event: _OnEvent, on_tick: Optional[_Callback],
              on_wake: Optional[_Callback]) -> None:
        words = (C.c_uint32 * 6)()
        read_pixel = self._read_pixel if self._mouse_pixels else None
        redraw = 0
        while not self._stopped:
            if self._resize_pending:
                # A resize and restore during a callback can leave the same
                # dimensions but a damaged terminal. Force a full frame.
                self._resize_pending = False
                self._ui.invalidate()
                redraw = 1
            # Re-enter Python during idle waits so the main thread can
            # dispatch pending signals, even with ticks off or focus lost.
            step = self._lib.tidal_app_poll(self._session, redraw, words, self._waker, 200)
            redraw = 0
            if self._stopped or step == 0:
                return
            if step == 1:
                event = self._events.decode(words, read_pixel)
                if event is None:
                    continue
                if self._focused_input and isinstance(event, FocusEvent):
                    event = self._events.interrupt(event)
                action = on_event(event)
            elif step == 2:
                if on_tick is None:
                    raise RuntimeError("Received tick without on_tick")
                action = on_tick()
            elif step == 3:
                self._ui.resize(*_EVENT.unpack_from(words)[:2])
                if self._prepare is not None:
                    if not self._prepare(self._session, self._ui._ctx, *self._prepare_args):
                        if self._images == _IMAGE_PROTOCOLS["sixel"]:
                            raise OSError("Could not prepare the frame. Rebuild Tidal with Sixel support")
                        raise OSError("Tidal could not prepare the terminal frame")
                elif self._images and not self._lib.tidal_app_images(
                        self._session, self._ui._ctx, self._images):
                    raise OSError("Tidal could not prepare image placement")
                _paint(draw, self._ui, self)
                if self._stopped:
                    return
                if not self._lib.tidal_app_present(self._session, self._ui._ctx):
                    if self._termination_signal is not None:
                        return  # Still check terminal restoration on context exit.
                    raise OSError("Tidal terminal presentation failed")
                continue
            elif step == 4:
                if on_wake is None:
                    raise RuntimeError("Supply on_wake when using App.notify()")
                action = on_wake()
            elif step == 5:  # Idle timeout
                continue
            else:
                raise OSError("Tidal terminal poll failed")
            action = _action(action)
            if action is Action.QUIT:
                return
            redraw = int(action is Action.REDRAW)


_Update = TypeVar("_Update")


@dataclass(frozen=True)
class AsyncUI(Generic[_Update]):
    """Synchronous callbacks created on the UI thread by run_async."""
    draw: _Draw
    on_event: _OnEvent
    on_update: Optional[Callable[[_Update], Optional[Action]]] = None
    on_tick: Optional[_Callback] = None


async def run_async(factory: Callable[[ExitStack], AsyncUI[_Update]],
                    updates: Optional[AsyncIterable[_Update]] = None, *,
                    mouse: bool = False, hover: bool = False, mouse_pixels: _MousePixels = "off",
                    mode: Optional[_Mode] = None, tick_ms: int = 0, max_paste_bytes: int = 65536, max_redraw_fps: int = 0,
                    quit_on_ctrl_c: bool = True, interrupt_paste: bool = False,
                    focused_input: bool = False, controlling_tty: bool = False, inline_rows: int = 0,
                    images: _Images = "cells", sixel_cell: Optional[tuple[int, int]] = None,
                    handle_signals: Literal[False] = False, library: _Library = None) -> None:
    """Run a terminal on a dedicated thread. Pass App options as keywords.

    With interrupt_paste=True an isolated Ctrl+C after 500 ms of silence
    exits an unfinished paste and the UI without touching signal handlers.
    factory(resources) returns AsyncUI. Use resources.enter_context for widgets.
    The UI and update task start with separate shallow copies of the caller's
    context variables. Rebinding a variable stays local to that side.
    An optional async iterable runs on the caller loop after terminal startup.
    Each item waits for on_update to return before requesting the next one.
    Exhaustion leaves the UI interactive. Exit closes the iterator if possible.
    Cancellation waits for callbacks, terminal restoration and producer cleanup.
    If iterator.aclose() has started, exit waits for it without cancelling it.
    If both sides fail, the UI exception wins. The update failure is reported
    in an exception note (Python 3.11+) or to the asyncio exception handler.
    """
    import asyncio
    from collections import deque
    from concurrent.futures import ThreadPoolExecutor
    from contextvars import copy_context

    _sync_callback("factory", factory)
    app = App(mouse=mouse, hover=hover, mouse_pixels=mouse_pixels, mode=mode, tick_ms=tick_ms,
              max_redraw_fps=max_redraw_fps, max_paste_bytes=max_paste_bytes,
              quit_on_ctrl_c=quit_on_ctrl_c, interrupt_paste=interrupt_paste,
              focused_input=focused_input, controlling_tty=controlling_tty, inline_rows=inline_rows, images=images,
              sixel_cell=sixel_cell, handle_signals=handle_signals, library=library)
    if handle_signals is not False:
        raise ValueError("Leave handle_signals off with run_async")
    if updates is not None and not hasattr(updates, "__aiter__"):
        raise TypeError("Expected an async iterable of updates")
    loop = asyncio.get_running_loop()
    ready, received = asyncio.Event(), asyncio.Event()
    pending: deque[_Update] = deque()  # A single outstanding item, including None.

    def terminal() -> None:
        try:
            run_session()
        except StopIteration as exc:
            # asyncio Futures cannot transport StopIteration.
            raise RuntimeError("A UI callback raised StopIteration") from exc

    def run_session() -> None:
        with ExitStack() as resources:
            ui = factory(resources)
            if not isinstance(ui, AsyncUI):
                raise TypeError("factory must return AsyncUI")
            app._validate(ui.draw, ui.on_event, ui.on_tick)
            if updates is not None or ui.on_update is not None:
                _sync_callback("on_update", ui.on_update)
                if updates is None:
                    raise ValueError("Supply updates with on_update")

            def receive() -> Optional[Action]:
                if pending and ui.on_update is not None:
                    action = _action(ui.on_update(pending.popleft()))
                    if action is not Action.QUIT:
                        loop.call_soon_threadsafe(received.set)
                    return action
                return None

            if not app._stopped:
                with app:
                    loop.call_soon_threadsafe(ready.set)
                    app.run(ui.draw, ui.on_event, on_tick=ui.on_tick, on_wake=receive)

    closing = False
    cancelled: Optional[asyncio.CancelledError] = None

    async def publish(source: AsyncIterable[_Update]) -> None:
        # A cancelled task loses its exception chain when joined. Preserve
        # a failed read interrupted during the generator's own finally block.
        try:
            await pump(source)
        except asyncio.CancelledError as exc:
            cause = exc.__cause__
            if cause is None and not exc.__suppress_context__ and cancelled is None:
                cause = exc.__context__
            if not isinstance(cause, Exception) or isinstance(cause, (StopIteration, StopAsyncIteration)):
                raise
        else:
            return
        # Raise outside the handler so we don't link the exceptions in a cycle.
        raise cause

    async def pump(source: AsyncIterable[_Update]) -> None:
        nonlocal closing
        await ready.wait()
        iterator = source.__aiter__()
        failed = False
        try:
            while True:
                try:
                    item = await iterator.__anext__()
                except StopAsyncIteration:
                    return
                received.clear()
                pending.append(item)
                if not app.notify():
                    return
                await received.wait()
        except Exception:
            failed = True
            raise
        finally:
            if hasattr(iterator, "aclose"):
                # Both this transition and producer.cancel() run on the caller
                # loop. Never interrupt cleanup already underway after EOF/error.
                closing = True
                try:
                    await iterator.aclose()
                except asyncio.CancelledError:
                    # Cleanup may await a cancelled child. A source failure
                    # already unwinding through finally takes precedence.
                    if not failed:
                        raise

    # A dedicated worker leaves the default executor available for async I/O.
    # Never cancel its future. Only App.stop can wake the native terminal.
    with ThreadPoolExecutor(max_workers=1, thread_name_prefix="tidal") as pool:
        # create_task copies the current context for the producer. Enter a fresh
        # copy for the entire UI session, regardless of thread inheritance.
        owner = loop.run_in_executor(pool, copy_context().run, terminal)
        producer = None
        tasks: tuple[asyncio.Future[None], ...] = (owner,)
        try:
            if updates is not None:
                producer = asyncio.create_task(publish(updates))
                tasks = (owner, producer)
            await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
            if producer and producer.done():
                if producer.cancelled():
                    raise asyncio.CancelledError
                if producer.exception() is None:
                    await asyncio.wait((owner,))
        except asyncio.CancelledError as exc:
            cancelled = exc
        finally:
            if producer and not closing:
                producer.cancel()
            try:
                app.stop()
            finally:
                # A second cancel must not detach a still-running terminal.
                finished = asyncio.gather(*tasks, return_exceptions=True)
                while not finished.done():
                    try:
                        await asyncio.shield(finished)
                    except asyncio.CancelledError as exc:
                        cancelled = exc
        primary = owner.exception()
        if primary is not None and producer and not producer.cancelled():
            failure = producer.exception()
            if failure is not None and failure is not primary:
                _report_update_failure(primary, failure)
        owner.result()
        if producer and not producer.cancelled():
            producer.result()
        if cancelled is not None:
            raise cancelled


def _report_update_failure(primary: BaseException, failure: BaseException) -> None:
    """Preserve the UI cause without linking potentially related exceptions across tasks."""
    import asyncio
    message = "Tidal update source or cleanup also failed"
    if sys.version_info >= (3, 11):
        import traceback
        # Iterator teardown can leave normal shutdown as the implicit context.
        closing = isinstance(failure.__context__, (GeneratorExit, asyncio.CancelledError))
        try:
            trace = traceback.format_exception(failure, chain=not closing or failure.__cause__ is not None)
            BaseException.add_note(primary, message + ":\n" + "".join(trace).rstrip())
            return
        except Exception:
            # Even a custom exception with malformed notes must not mask the UI failure.
            pass
    asyncio.get_running_loop().call_exception_handler({"message": message, "exception": failure})


# Native controls share the same absolute cell geometry and event format.
@dataclass(frozen=True)
class Theme:
    """Six immutable 0xRRGGBB colors, shared by native and Python controls."""
    bg: int = _BG
    fg: int = _FG
    muted: int = 0x959FBC
    edge: int = 0x303A55
    accent: int = _ACCENT
    selected: int = 0x24223D

    DUSK: ClassVar["Theme"]
    HIGH_CONTRAST_DARK: ClassVar["Theme"]
    HIGH_CONTRAST_LIGHT: ClassVar["Theme"]

    @classmethod
    def preset(cls, name: Literal["default", "dusk", "high_contrast_dark", "high_contrast_light",
                                  "paper", "harbor"], *, library: _Library = None) -> "Theme":
        """Load one of the built-in palettes. Customize it with dataclasses.replace."""
        index = _choice(name, ("default", "dusk", "high_contrast_dark", "high_contrast_light",
                               "paper", "harbor"))
        lib = _library(library)
        if not hasattr(lib, "tidal_theme_preset"):
            raise NotImplementedError("Rebuild Tidal for Theme.preset")
        out = (C.c_uint32 * 6)()
        if not lib.tidal_theme_preset(index, out):
            raise ValueError("Tidal rejected theme preset")
        return cls(*out)

    def style(self, role: Literal["text", "muted", "accent", "border", "surface", "control",
                                  "keycap", "selection", "progress"], *, hovered: bool = False,
              selected: bool = False, focused: bool = False, pressed: bool = False,
              disabled: bool = False, library: _Library = None) -> Style:
        """Resolve a role and state flags. Disabled takes precedence over pressed and focused."""
        index = _choice(role, ("text", "muted", "accent", "border", "surface", "control",
                               "keycap", "selection", "progress"))
        state = _design_state(hovered, selected, focused, pressed, disabled)
        lib = _library(library)
        if not hasattr(lib, "tidal_design_style"):
            raise NotImplementedError("Rebuild Tidal for Theme.style")
        out = (C.c_uint32 * 3)()
        if not lib.tidal_design_style(_colors(self), index, state, out):
            raise ValueError("Tidal rejected design style")
        return Style(out[0], out[1], Attr(out[2]))

    @classmethod
    def from_colors(cls, bg: int, fg: int, accent: int, *, high_contrast: bool = False,
                    library: _Library = None) -> "Theme":
        """Keep bg and adapt the palette for RGB and indexed terminals.

        Target 4.5:1 text contrast, or 7:1 with high_contrast. Raise ValueError
        if the fixed background cannot support the requested contrast.
        """
        colors = _rgb(bg), _rgb(fg), _rgb(accent), _flag(high_contrast)
        api = _style_api(_library(library))
        if not hasattr(api, "tidal_theme_from_colors"):
            raise NotImplementedError("Rebuild Tidal for Theme.from_colors")
        out = (C.c_uint32 * 6)()
        if not api.tidal_theme_from_colors(*colors, out):
            raise ValueError("Cannot meet the requested contrast with this background")
        return cls(*out)


Theme.DUSK = Theme(bg=0x101321, fg=0xE5E8F4, muted=0x9DA8CA,
                   edge=0x343E59, accent=0xFFC18F, selected=0x252C45)
Theme.HIGH_CONTRAST_DARK = Theme(bg=0x000000, fg=0xFFFFFF, muted=0xBCD6ED,
                                 edge=0x626E79, accent=0x7CFFF6, selected=0x101528)
Theme.HIGH_CONTRAST_LIGHT = Theme(bg=0xFFFFFF, fg=0x081420, muted=0x30184A,
                                  edge=0x72798A, accent=0x001756, selected=0xE5F0FF)


def _colors(theme: Optional[Theme]) -> Optional[_Words]:
    if theme is None:
        return None
    if not isinstance(theme, Theme):
        raise TypeError("Expected a Theme")
    return (C.c_uint32 * 6)(_rgb(theme.bg), _rgb(theme.fg), _rgb(theme.muted),
                            _rgb(theme.edge), _rgb(theme.accent), _rgb(theme.selected))


def _area(ui: Tidal, x: int, y: int, width: Optional[int], height: Optional[int]) -> tuple[int, int, int, int]:
    if not isinstance(ui, Tidal):
        raise TypeError("Expected a Tidal screen")
    ui._ctx
    x, y = _uint(x), _uint(y)
    w, h = max(0, ui.width - x), max(0, ui.height - y)
    if width is not None:
        w = min(w, _uint(width))
    if height is not None:
        h = min(h, _uint(height))
    return x, y, w, h


def _flag(value: object) -> int:
    if type(value) is not bool:
        raise TypeError("Expected a bool")
    return int(value)


def _button_state(focused: bool, pressed: bool, disabled: bool) -> int:
    focus, hold, inactive = _flag(focused), _flag(pressed), _flag(disabled)
    return 3 if inactive else 2 if hold else focus


def _event_words(event: Event) -> bytes:
    if isinstance(event, FocusEvent):
        return _EVENT.pack(3, 0, _flag(event.focused), 0, 0, 0)
    if not isinstance(event, (KeyEvent, MouseEvent)):
        raise TypeError("Expected a Tidal input event")
    mods = _flag(event.ctrl) | (_flag(event.alt) << 1) | (_flag(event.shift) << 2)
    if isinstance(event, KeyEvent):
        code = _KEYS.index(event.code)
        if code and event.text != "":
            raise ValueError("Only char events carry text")
        return _EVENT.pack(1, code, 0 if code else _scalar(event.text), mods, 0, 0)
    pixel = event.pixel
    if pixel is not None and max(pixel.x, pixel.y, pixel.cell_w, pixel.cell_h) > 65535:
        raise ValueError("Mouse pixel values must fit in 16 bits")
    return _EVENT.pack(2, _BUTTONS.index(event.button), _MOUSE_KINDS.index(event.kind),
                       mods, _uint(event.x), _uint(event.y))


@dataclass(frozen=True)
class Shortcut:
    """One exact key binding, or a caption-only reminder without an action or key."""
    action: Optional[str] = None
    key: Optional[KeyEvent] = None
    label: str = ""
    caption: Optional[str] = None
    compact: Optional[str] = None
    priority: int = 0
    disabled: bool = False
    pointer: bool = True


@lru_cache(maxsize=4)
def _shortcut_api(lib: C.CDLL) -> C.CDLL:
    u = C.c_uint32
    try:
        lib.tidal_key_caption.argtypes = (u, u, u, C.c_void_p, u)
        lib.tidal_key_caption.restype = u
        lib.tidal_caption_valid.argtypes = (C.c_char_p, u)
        lib.tidal_caption_valid.restype = u
    except AttributeError as err:
        raise NotImplementedError("Rebuild Tidal for shortcut bindings") from err
    return lib


@dataclass(frozen=True, init=False)
class Shortcuts:
    """Immutable bindings for one scope. The application owns focus and dispatch."""
    entries: tuple[Shortcut, ...]
    hints: tuple[Hint, ...]
    disabled: tuple[int, ...]

    def __init__(self, entries: Iterable[Shortcut], *, library: _Library = None) -> None:
        items = tuple(islice(entries, 65))
        if not 1 <= len(items) <= 64:
            raise ValueError("Expected 1..64 shortcuts")
        lib = _shortcut_api(_library(library))
        buf = C.create_string_buffer(24)
        seen: set[KeyEvent] = set()
        hints = []
        for item in items:
            if not isinstance(item, Shortcut):
                raise TypeError("Expected a Shortcut")
            _flag(item.disabled)
            _flag(item.pointer)
            key, caption = item.key, item.caption
            if (key is None) != (item.action is None):
                raise ValueError("Supply both action and key, or neither for a reminder")
            if key is not None:
                if not isinstance(key, KeyEvent) or type(item.action) is not str:
                    raise TypeError("Expected a string action and a KeyEvent")
                if not item.action:
                    raise ValueError("Expected a nonempty shortcut action")
                _, code, cp, mods, _, _ = _EVENT.unpack(_event_words(key))
                size = lib.tidal_key_caption(code, cp, mods, buf, len(buf))
                if not size:
                    raise ValueError("Invalid shortcut key")
                if key in seen:
                    raise ValueError("Duplicate shortcut key")
                seen.add(key)
                if caption is None:
                    caption = buf.raw[:size].decode("utf-8")
            if item.caption is not None:
                if type(item.caption) is not str:
                    raise TypeError("Expected a string caption")
                data = _encode(item.caption)
                if not lib.tidal_caption_valid(data, len(data)):
                    raise ValueError("Expected a visible shortcut caption without controls")
            if caption is None:
                raise ValueError("A reminder needs a caption")
            hints.append(Hint(caption, item.label, item.compact, item.priority))
        _hint_items(hints)
        object.__setattr__(self, "entries", items)
        object.__setattr__(self, "hints", tuple(hints))
        object.__setattr__(self, "disabled", tuple(i for i, item in enumerate(items) if item.disabled))

    def draw(self, ui: Union[Tidal, Canvas], x: int, y: int, width: int, height: int,
             options: HintBarOptions = HintBarOptions()) -> HintBarLayout:
        """Draw this scope. Set disabled on Shortcut so keyboard and pointer agree."""
        if not isinstance(options, HintBarOptions):
            raise TypeError("Expected HintBarOptions")
        if options.disabled:
            raise ValueError("Set disabled on Shortcut instead of HintBarOptions")
        if self.disabled:
            options = replace(options, disabled=self.disabled)
        return ui.hint_bar(x, y, width, height, self.hints, options)

    def match_unhandled(self, event: Event) -> Optional[str]:
        """Look up a key declined by the focused control. Hidden keys remain active."""
        if isinstance(event, KeyEvent):
            for entry in self.entries:
                if not entry.disabled and entry.key == event:
                    return entry.action
        return None

    def action_at(self, index: Optional[int]) -> Optional[str]:
        """Resolve a completed click after checking both ends with HintBarLayout.hit()."""
        if type(index) is not int or not 0 <= index < len(self.entries):
            return None
        entry = self.entries[index]
        return entry.action if entry.pointer and not entry.disabled else None


def _pixel_event(event: Event) -> tuple[_Words, Optional[_Words]]:
    # Input words are little-endian. The optional pixel record is host-endian.
    data = _EVENT.pack(4, 0, 0, 0, 0, 0) if isinstance(event, PasteEvent) else _event_words(event)
    words = (C.c_uint32 * 6).from_buffer_copy(data)
    pixel = None
    if isinstance(event, MouseEvent) and event.pixel is not None:
        p = event.pixel
        pixel = (C.c_uint32 * 4)(p.x, p.y, p.cell_w, p.cell_h)
    return words, pixel


@lru_cache(maxsize=16)
def _widget_api(lib: C.CDLL, kind: str) -> SimpleNamespace:
    api = SimpleNamespace()
    prefix = "picker" if kind == "multi_picker" else kind
    u, p, b = C.c_uint32, C.c_void_p, C.c_char_p

    def bind(name: str, result: Optional[type], *args: type, optional: bool = False) -> None:
        try:
            fn: _Native = getattr(lib, f"tidal_{prefix}_{name}")
        except AttributeError as err:
            if optional:
                def missing(*_args: object) -> NoReturn:
                    raise NotImplementedError(f"Rebuild Tidal for {kind}.{name}")
                setattr(api, name, missing)
                return
            raise RuntimeError(f"Rebuild Tidal for {kind}") from err
        fn.argtypes, fn.restype = args, result
        setattr(api, name, fn)

    if kind == "pane":
        bind("project", u, p, C.c_double, C.c_double, p)
        bind("unproject", u, p, C.c_double, C.c_double, u, p)
        bind("pointer", u, p, p, p, u, p)
        return api
    if kind == "gesture":
        bind("init", u, p, u, u)
        bind("sync", u, p, p)
        bind("cancel", u, p)
        bind("event", u, p, p, p, C.c_uint64)
        return api
    if kind == "slider":
        bind("init", u, p, u, u, u)
        bind("set", u, p, u)
        bind("sync", u, p, p, u)
        bind("cancel", u, p)
        bind("event", u, p, p, p)
        bind("draw", u, p, p, p, u, u, p)
        return api
    if kind == "split":
        bind("layout", u, p, p, u, u, u, u, u, p)
        bind("event", u, p, p, u)
        return api
    if kind == "trace":
        bind("draw", u, p, p, p, u, p, p, p)
        # Keep the GIL while borrowing a Python-owned mutable array.
        api.borrow = C.PYFUNCTYPE(u, *api.draw.argtypes)(("tidal_trace_draw", lib))
        bind("hit", u, p, u, u, u, p)
        bind("band", u, p, u, u, p)
        bind("dot", u, p, u, C.c_float, p)
        bind("value", u, p, u, u, p)
        return api
    if kind == "series":
        bind("nearest", u, p, p, u, C.c_double, optional=True)
        bind("points", u, p, p, p, p, u, p, u, optional=True)
        return api
    if kind == "brush":
        bind("set_directional", u, p, u, u, u, optional=True)
        bind("sync", u, p, p, u)
        bind("set", u, p, u, u)
        bind("cancel", u, p)
        bind("event", u, p, p, p)
        return api
    bind("destroy", None, p)
    if kind == "ansi_index":
        bind("create", p, b, u, u)
        bind("width", u, p)
        bind("find", u, p, b, u, p)
        bind("find_ex", u, p, b, u, u, p, optional=True)
        bind("draw", u, p, p, u, u, u, u, u, u, u, u, u, p)
        return api
    if kind == "layer":
        bind("capture", p, p, p, p)
        bind("draw", u, p, p, p, u, u, u)
        return api
    if kind == "diff":
        bind("create", p, b, u)
        bind("set_split", u, p, u)
        bind("select_row", u, p, u, optional=True)
        bind("select_at", u, p, u, u, optional=True)
        bind("find", u, p, b, u, u, optional=True)
        bind("clear_match", None, p, optional=True)
        bind("event", u, p, p)
        bind("draw", u, p, p, p, p)
        bind("draw_dusk", u, p, p, p, optional=True)
        bind("get_row", u, p, u, p, optional=True)
        bind("paired_row", u, p, optional=True)
        bind("get_info", u, p, p)
        return api
    if kind == "document":
        bind("create", p, b, u, u, u)
        bind("data", p, p)
        bind("rows", u, p)
        bind("reflow", u, p, u, u)
        bind("row", u, p, u, p)
        bind("locate", u, p, u, p)
        bind("hit", u, p, u, u, p)
        bind("set_spans", u, p, p, u)
        bind("selection", u, p, u, u, p)
        bind("find", u, p, b, u, u, p, u)
        bind("draw", u, p, p, p, u, u, u, u, p)
        return api
    if kind == "grid":
        bind("create", p, u, p, u, u)
        bind("set_rows", u, p, u)
        bind("append_rows", u, p, u, optional=True)
        bind("cancel_drag", u, p, optional=True)
        bind("freeze", u, p, u)
        bind("select", u, p, u, u, u)
        bind("set_sort", u, p, u, u)
        bind("set_width", u, p, u, u)
        bind("width", u, p, u)
        bind("get_state", u, p, p)
        bind("cursor_bounds", u, p, p, optional=True)
        bind("event", u, p, p, p)
        bind("begin", u, p, p, p, p, p, u)
        bind("commit", u, p, u)
        bind("paint", u, p, p, u, p, u, p, u, p, u, p)
        return api
    if kind == "focus":
        bind("create", p, u)
        bind("sync", u, p, p, p, u, u)
        bind("sync_path", u, p, p, p, u, p, u, optional=True)
        bind("invalidate", None, p, optional=True)
        bind("current", u, p)
        bind("captured", u, p, optional=True)
        bind("pressed", u, p, optional=True)
        bind("confirmed", u, p, optional=True)
        bind("button_caption", u, p, u, b, u, optional=True)
        bind("set", u, p, u)
        bind("neighbor", u, p, u, optional=True)
        bind("bounds", u, p, u, p)
        bind("event", u, p, p, p)
        return api
    bind("event", u, p, p)
    if kind == "field":
        bind("draw", u, p, p, p, b, u, u, p)
    elif kind == "palette":
        bind("draw", u, p, p, p, p)
    else:
        bind("draw", u, p, p, p, u, p)
    if kind in ("field", "textarea"):
        bind("create", p, b, u, u)
        bind("set", u, p, b, u)
        bind("insert", u, p, b, u)
        bind("select", u, p, u, u, optional=True)
        bind("selected", u, p, p, u, optional=True)
        bind("cancel_paste", None, p, optional=True)
        bind("revision", C.c_uint64, p, optional=True)
        if kind == "field":
            bind("draw_styled", u, p, p, p, b, u, p, u, optional=True)
            bind("can_submit", u, p, optional=True)
        else:
            bind("draw_styled", u, p, p, p, p, u, optional=True)
            bind("submission_state", u, p, optional=True)
            bind("submission", u, p, p, u, optional=True)
            bind("acknowledge_rejection", u, p, optional=True)
            bind("set_wrap", u, p, u, optional=True)
            bind("wrap", u, p, optional=True)
            bind("height", u, p, u, u, optional=True)
            bind("modified", u, p, optional=True)
            bind("mark_saved", u, p, C.c_uint64, optional=True)
            bind("find", u, p, b, u, u, optional=True)
            bind("move_to", u, p, u, u, u, optional=True)
            bind("paste", u, p, b, u, u)
        bind("text", u, p, p, u)
        bind("state", u, p, p)
    else:
        if kind in ("picker", "multi_picker"):
            bind("confirmation", u, p, optional=True)
            bind("draw_styled", u, p, p, p, p, u, optional=True)
        if kind == "multi_picker":
            bind("create_multi", p, b, u, optional=True)
            bind("checked", u, p, p, u, optional=True)
            bind("is_checked", u, p, u, optional=True)
            bind("set_checked", u, p, u, u, optional=True)
            bind("set_review_enabled", u, p, u, optional=True)
            bind("reviewing", u, p, optional=True)
            api.create = api.create_multi
        else:
            bind("create", p, b, u)
        bind("reset", None, p)
        bind("query", u, p, p, u)
        bind("selected", u, p)
        bind("count", u, p)
    return api


class SplitLayout(NamedTuple):
    """Three absolute (x, y, width, height) rectangles in terminal cells."""
    first: tuple[int, int, int, int]
    divider: tuple[int, int, int, int]
    second: tuple[int, int, int, int]


def _layout_int(name: str, value: int, low: int, high: int) -> int:
    if type(value) is not int:
        raise TypeError(f"{name} must be an integer")
    if not low <= value <= high:
        raise ValueError(f"{name} must be in {low}..{high}")
    return value


def _layout_rect(name: str, area: _Area) -> _Words:
    if not isinstance(area, (tuple, list)) or len(area) != 4:
        raise TypeError(f"Expected {name} (x, y, width, height)")
    return (C.c_uint32 * 4)(*(_layout_int(name, n, 0, 8192) for n in area))


_Axis = Literal["columns", "rows"]


def _axis(axis: _Axis) -> int:
    if type(axis) is not str or axis not in ("columns", "rows"):
        raise ValueError("axis must be 'columns' or 'rows'")
    return int(axis == "rows")


class Split:
    """One resizable divider. Keep it across frames and lay it out before input.

    The native state lives entirely in this object. No screen or close() needed.
    """
    __slots__ = ("_owner", "_lib", "_api", "_storage")

    def __init__(self, position: int = 0, *, library: _Library = None) -> None:
        self._owner = threading.current_thread()
        self._lib = _library(library)
        self._api = _widget_api(self._lib, "split")
        self._storage = (C.c_uint32 * 12)()  # position, dragging, reserved[10]
        self.position = position

    def __reduce_ex__(self, protocol: SupportsIndex) -> NoReturn:
        raise TypeError("Use Split(split.position) to start an independent divider")

    @property
    def _state(self) -> _Words:
        if threading.current_thread() is not self._owner:
            raise RuntimeError("Use Split only on its creating thread")
        return self._storage

    @property
    def position(self) -> int:
        """First pane's preference in basis points. Zero uses initial_percent.

        Assigning a position clears the drag and geometry until the next layout.
        """
        return self._state[0]

    @position.setter
    def position(self, value: int) -> None:
        self._state[:] = [_layout_int("position", value, 0, 9999), *(0,) * 11]

    @property
    def dragging(self) -> bool:
        return bool(self._state[1])

    def layout(self, area: _Area, *, axis: _Axis = "columns", min_first: int = 1,
               min_second: int = 1, initial_percent: int = 50,
               narrow: Literal["first", "second"] = "first") -> SplitLayout:
        """Measure an absolute (x, y, width, height) and update input geometry.

        Choose columns or rows. If the minima plus one divider cell do not
        fit, narrow selects which pane gets the full area.
        """
        bounds = _layout_rect("area", area)
        if type(narrow) is not str or narrow not in ("first", "second"):
            raise ValueError("narrow must be 'first' or 'second'")
        out = (C.c_uint32 * 4 * 3)()
        if not self._api.layout(self._state, bounds, _axis(axis),
                                _layout_int("min_first", min_first, 1, 8192),
                                _layout_int("min_second", min_second, 1, 8192),
                                _layout_int("initial_percent", initial_percent, 1, 99),
                                int(narrow == "second"), out):
            raise ValueError("Split area must fit within 8192 columns and 8192 rows")
        return SplitLayout(*(tuple(part) for part in out))

    def handle(self, event: Event, *, focused: bool = False) -> bool:
        """Return whether the event was consumed. Only resize keys need focus.

        Forward mouse, Escape, focus and paste events even without focus.
        Losing focus or receiving a paste cancels a drag without consuming it.
        """
        data = _EVENT.pack(4, 0, 0, 0, 0, 0) if isinstance(event, PasteEvent) else _event_words(event)
        words = (C.c_uint32 * 6).from_buffer_copy(data)
        result = self._api.event(self._state, words, _flag(focused))
        if result not in (0, 1):
            raise ValueError("Invalid split event or state")
        return bool(result)


class GridRect(NamedTuple):
    x: int
    y: int
    width: int
    height: int


DesignPart = Literal["body", "title", "secondary", "accent", "rule", "row", "marker",
                     "line_number", "match", "success", "warning", "danger", "field",
                     "button", "tab", "header", "footer"]
_PARTS = ("body", "title", "secondary", "accent", "rule", "row", "marker",
          "line_number", "match", "success", "warning", "danger", "field",
          "button", "tab", "header", "footer")


@dataclass(frozen=True)
class PartPatch:
    """Override one part after interaction styling. None preserves a color."""
    part: DesignPart
    fg: Optional[int] = None
    bg: Optional[int] = None
    opacity: int = 255
    add: int = 0
    remove: int = 0


class Workspace(NamedTuple):
    """Absolute cell bounds. The list has zero width in detail-only mode."""
    list: GridRect
    detail: Optional[GridRect]


class RowLayout(NamedTuple):
    """Absolute label and metadata bounds, and the untruncated label width."""
    label: GridRect
    meta: GridRect
    label_cells: int
    clipped: bool


@dataclass(frozen=True)
class StatusFact:
    """One single-line phrase. Higher priority wins. Trailing phrases align right."""
    text: _Text
    short: Optional[_Text] = None
    part: DesignPart = "secondary"
    priority: int = 0
    trailing: bool = False
    reserve_cells: int = 0


_StatusForm = Literal["hidden", "full", "short"]
_STATUS_FORMS: tuple[_StatusForm, ...] = ("hidden", "full", "short")


class StatusSlot(NamedTuple):
    """Absolute text bounds excluding reserved space. Hidden bounds are all zero."""
    bounds: GridRect
    form: _StatusForm


class _StatusFactData(C.Structure):
    _fields_ = [("text", C.c_char_p), ("text_len", C.c_uint32),
                ("short_text", C.c_char_p), ("short_len", C.c_uint32),
                ("part", C.c_uint32), ("priority", C.c_uint32),
                ("trailing", C.c_uint32), ("reserve_cells", C.c_uint32)]


class _SystemData(C.Structure):
    _fields_ = [("density", C.c_uint32), ("flags", C.c_uint32),
                ("theme", C.c_uint32 * 6), ("inset_cells", C.c_uint32),
                ("gap_cells", C.c_uint32), ("styles", C.POINTER(C.c_uint32 * 6)),
                ("count", C.c_uint32)]


class _HeadingData(C.Structure):
    _fields_ = [("title", C.c_char_p), ("title_len", C.c_uint32),
                ("context", C.c_char_p), ("context_len", C.c_uint32),
                ("meta", C.c_char_p), ("meta_len", C.c_uint32), ("inset", C.c_uint32)]


class _RowData(C.Structure):
    _fields_ = [("label", C.c_char_p), ("label_len", C.c_uint32),
                ("meta", C.c_char_p), ("meta_len", C.c_uint32),
                ("state", C.c_uint32), ("strong", C.c_uint32), ("minimum", C.c_uint32),
                ("match_start", C.c_uint32), ("match_end", C.c_uint32)]


def _design_fn(lib: C.CDLL, name: str) -> _Native:
    try:
        return cast(_Native, getattr(lib, "tidal_" + name))
    except AttributeError as err:
        raise NotImplementedError("Rebuild Tidal for " + name) from err


def _design_state(hovered: bool, selected: bool, focused: bool, pressed: bool, disabled: bool) -> int:
    return sum(_flag(value) << bit for bit, value in
               enumerate((hovered, selected, focused, pressed, disabled)))


def _workspace_area(area: _Area) -> _Words:
    rect = _layout_rect("area", area)
    if rect[0] + rect[2] > 8192 or rect[1] + rect[3] > 8192:
        raise ValueError("Workspace must fit within 8192 columns and rows")
    return rect


@dataclass(frozen=True)
class DesignSystem:
    """Immutable workspace settings. A missing theme selects Harbor.

    styles is a tuple of PartPatch values, at most one per part. Pass
    library= to pure operations when using a custom native library.
    """
    theme: Optional[Theme] = None
    density: Literal["regular", "compact", "spacious"] = "regular"
    inset_cells: Optional[int] = None
    gap_cells: Optional[int] = None
    styles: tuple[PartPatch, ...] = ()

    def __post_init__(self) -> None:
        if type(self.styles) is not tuple or any(not isinstance(p, PartPatch) for p in self.styles):
            raise TypeError("Expected a tuple of PartPatch values")
        if len({p.part for p in self.styles}) != len(self.styles):
            raise ValueError("Duplicate style for one design part")

    def style(self, part: DesignPart, *, hovered: bool = False, selected: bool = False,
              focused: bool = False, pressed: bool = False, disabled: bool = False,
              library: _Library = None) -> Style:
        """Resolve a part and interaction state to a complete cell style."""
        fn = _design_fn(_library(library), "system_style")
        state = _design_state(hovered, selected, focused, pressed, disabled)
        out = (C.c_uint32 * 3)()
        if not fn(_system_arg(self), _choice(part, _PARTS), state, out):
            raise ValueError("Tidal rejected design style")
        return Style(out[0], out[1], Attr(out[2]))

    def spacing(self, width: int, *, library: _Library = None) -> tuple[int, int]:
        """Return (inset per side, gap between panes), clamped to the available width."""
        fn = _design_fn(_library(library), "system_spacing")
        out = (C.c_uint32 * 2)()
        if not fn(_system_arg(self), _uint(width, 8192), out):
            raise ValueError("Tidal rejected spacing")
        return out[0], out[1]

    def split(self, area: _Area, *, breakpoint: int = 80, minimum: int = 30,
              maximum: int = 52, percent: int = 40, detail_only: bool = False,
              library: _Library = None) -> Workspace:
        """Lay out a list and optional detail pane without a screen."""
        fn = _design_fn(_library(library), "workspace_split")
        options = (C.c_uint32 * 5)(_uint(breakpoint, 8192), _layout_int("minimum", minimum, 1, 8192),
                                    _layout_int("maximum", maximum, minimum, 8192),
                                    _uint(percent, 100), _flag(detail_only))
        out = (C.c_uint32 * 9)()
        if not fn(_workspace_area(area), _system_arg(self), options, out):
            raise ValueError("Tidal rejected workspace split")
        return Workspace(GridRect(*out[:4]), GridRect(*out[4:8]) if out[8] else None)

    def measure_status(self, area: _Area, facts: Iterable[StatusFact], *,
                       library: _Library = None) -> tuple[StatusSlot, ...]:
        """Fit up to 64 complete phrases without drawing. No inset is added."""
        return _workspace_status(_library(library), None, area, self, facts)

    def measure_row(self, area: _Area, label: _Text, *, meta: _Text = "", strong: bool = False,
                    minimum: int = 12, match: tuple[int, int] = (0, 0), hovered: bool = False,
                    selected: bool = False, focused: bool = False, pressed: bool = False,
                    disabled: bool = False, library: _Library = None) -> RowLayout:
        """Measure without drawing. match is a half-open UTF-8 byte range in label."""
        return _workspace_row(_library(library), None, _workspace_area(area), self, label, meta,
                              strong, minimum, match, hovered, selected, focused, pressed, disabled)


def _system_arg(system: Optional[DesignSystem]) -> Optional[_ByRef]:
    if system is None:
        return None
    if not isinstance(system, DesignSystem):
        raise TypeError("Expected a DesignSystem")
    data = _SystemData()
    data.density = _choice(system.density, ("regular", "compact", "spacious"))
    if system.theme is not None:
        data.flags |= 1
        data.theme = _colors(system.theme)
    if system.inset_cells is not None:
        data.flags |= 2
        data.inset_cells = _uint(system.inset_cells, 8192)
    if system.gap_cells is not None:
        data.flags |= 4
        data.gap_cells = _uint(system.gap_cells, 8192)
    if system.styles:
        patches = ((C.c_uint32 * 6) * len(system.styles))()
        for row, patch in zip(patches, system.styles):
            row[:] = (_choice(patch.part, _PARTS), 0xFFFFFFFF if patch.fg is None else _rgb(patch.fg),
                      0xFFFFFFFF if patch.bg is None else _rgb(patch.bg), _uint(patch.opacity, 255),
                      _attrs(patch.add), _attrs(patch.remove))
        data.styles = patches  # ctypes keeps the array alive with the structure.
        data.count = len(patches)
    return C.byref(data)


def _workspace_status(lib: C.CDLL, ui: Optional[_Controls], area: _Area, system: Optional[DesignSystem],
                      facts: Iterable[StatusFact]) -> tuple[StatusSlot, ...]:
    fn = _design_fn(lib, "workspace_status")
    if isinstance(facts, (str, bytes)):
        raise TypeError("Expected an iterable of StatusFact values")
    items = tuple(islice(facts, 65))
    if len(items) > 64:
        raise ValueError("Expected at most 64 status facts")
    data = (_StatusFactData * len(items))()
    remaining = _MAX
    for i, fact in enumerate(items):
        if not isinstance(fact, StatusFact):
            raise TypeError("Expected a StatusFact")
        text = _encode(fact.text, remaining)
        short = b"" if fact.short is None else _encode(fact.short, remaining - len(text))
        remaining -= len(text) + len(short)
        data[i] = _StatusFactData(text, len(text), short, len(short), _choice(fact.part, _PARTS),
                                  _uint(fact.priority, 255), _flag(fact.trailing), _uint(fact.reserve_cells, 8192))
    out = (C.c_uint32 * 5 * len(items))()
    # An iterator may have resized or closed the screen.
    settings = _system_arg(system)
    rect = _workspace_area(area) if ui is None else ui._rect(*area)
    if not fn(None if ui is None else ui._ctx, rect, settings, data, len(items), out):
        raise ValueError("Tidal rejected workspace status")
    return tuple(StatusSlot(GridRect(*slot[:4]), _STATUS_FORMS[slot[4]]) for slot in out)


def _workspace_row(lib: C.CDLL, ctx: Optional[int], area: _Words, system: Optional[DesignSystem],
                   label: _Text, meta: _Text, strong: bool, minimum: int, match: tuple[int, int],
                   hovered: bool, selected: bool, focused: bool, pressed: bool, disabled: bool) -> RowLayout:
    fn = _design_fn(lib, "workspace_row")
    name = _encode(label)
    suffix = _encode(meta, _MAX - len(name))
    if not isinstance(match, tuple) or len(match) != 2:
        raise TypeError("Expected a (start, end) byte range")
    start, end = _uint(match[0], len(name)), _uint(match[1], len(name))
    if (start or end) and start >= end:
        raise ValueError("Expected a nonempty match or (0, 0)")
    state = _design_state(hovered, selected, focused, pressed, disabled)
    row = _RowData(name, len(name), suffix, len(suffix), state, _flag(strong),
                   _uint(minimum, 8192), start, end)
    out = (C.c_uint32 * 10)()
    if not fn(ctx, area, _system_arg(system), C.byref(row), out):
        raise ValueError("Tidal rejected workspace row")
    return RowLayout(GridRect(*out[:4]), GridRect(*out[4:8]), out[8], bool(out[9]))


@dataclass(frozen=True)
class TrackSpec:
    """One column or row. Priority zero is required. Higher optional priorities fit first."""
    min: int = 1
    max: int = 0
    weight: int = 1
    priority: int = 0


class Arrangement(NamedTuple):
    """Absolute rectangles in input order. Hidden tracks have all-zero rectangles."""
    rects: tuple[GridRect, ...]
    fits: bool
    shown: int
    gap: int
    spare: int


@lru_cache(maxsize=4)
def _arrange_api(lib: C.CDLL) -> _Native:
    u, p = C.c_uint32, C.c_void_p
    try:
        fn = lib.tidal_arrange
    except AttributeError as err:
        raise NotImplementedError("Rebuild Tidal for track layout") from err
    fn.argtypes, fn.restype = (p, u, u, p, u, p, p), u
    return fn


def arrange(bounds: _Area, axis: _Axis, gap: int, tracks: Iterable[TrackSpec], *,
            library: _Library = None) -> Arrangement:
    """Fit 1..64 tracks into (x, y, width, height) without a screen.

    Choose "columns" or "rows". Set min=max for a fixed size. A zero max
    leaves the track uncapped. Zero min and weight each mean one. The gap
    can shrink before tracks are hidden. If no arrangement fits, all
    rectangles are empty and spare is the entire extent on the chosen axis.
    """
    area = _layout_rect("bounds", bounds)
    direction = _axis(axis)
    spacing = _layout_int("gap", gap, 0, 8192)
    if isinstance(tracks, (str, bytes)):
        raise TypeError("Expected an iterable of TrackSpec values")
    items = tuple(islice(tracks, 65))
    if not 1 <= len(items) <= 64:
        raise ValueError("Expected 1..64 tracks")
    specs = (C.c_uint32 * 4 * len(items))()
    for spec, item in zip(specs, items):
        if not isinstance(item, TrackSpec):
            raise TypeError("Expected a TrackSpec")
        spec[:] = (_layout_int("min", item.min, 0, 8192), _layout_int("max", item.max, 0, 8192),
                   _layout_int("weight", item.weight, 0, 65535), _layout_int("priority", item.priority, 0, 255))
        if item.max and item.max < item.min:
            raise ValueError("A nonzero max must be at least min")
    rects = (C.c_uint32 * 4 * len(items))()
    out = (C.c_uint32 * 4)()
    compute = _arrange_api(_library(library))
    if not compute(area, direction, spacing, specs, len(items), rects, out):
        raise ValueError("Track bounds must fit within 8192 columns and rows")
    return Arrangement(tuple(GridRect(*rect) for rect in rects), bool(out[0]), out[1], out[2], out[3])


class FlowLayout(NamedTuple):
    """Absolute rectangles in input order and the space occupied by visible lines."""
    rects: tuple[GridRect, ...]
    height: int
    lines: int
    shown: int
    row_gap: int


@lru_cache(maxsize=4)
def _flow_api(lib: C.CDLL) -> _Native:
    u, p = C.c_uint32, C.c_void_p
    try:
        fn = lib.tidal_flow
    except AttributeError as err:
        raise NotImplementedError("Rebuild Tidal for flow layout") from err
    fn.argtypes, fn.restype = (p, u, u, u, p, u, p, p), u
    return fn


def flow(bounds: _Area, items: Iterable[Union[tuple[int, int], list[int]]], *,
         gap: int = 1, row_gap: int = 0, align: Literal["left", "center", "right"] = "left",
         library: _Library = None) -> FlowLayout:
    """Wrap 1..64 (width, height) pairs inside (x, y, width, height).

    Align each line horizontally and its items at the top. Overwide items
    take a line alone. The uniform row gap shrinks before clipping. Shown
    includes partially visible items. Hidden and zero-size items get
    all-zero rectangles.
    """
    area = _layout_rect("bounds", bounds)
    spacing = _layout_int("gap", gap, 0, 8192)
    vertical = _layout_int("row_gap", row_gap, 0, 8192)
    alignment = _choice(align, _ALIGNMENTS)
    if isinstance(items, (str, bytes)):
        raise TypeError("Expected an iterable of (width, height) pairs")
    sizes = tuple(islice(items, 65))
    if not 1 <= len(sizes) <= 64:
        raise ValueError("Expected 1..64 flow items")
    specs = (C.c_uint32 * 2 * len(sizes))()
    for spec, size in zip(specs, sizes):
        if not isinstance(size, (tuple, list)) or len(size) != 2:
            raise TypeError("Expected a (width, height) pair")
        spec[:] = (_layout_int("width", size[0], 0, 8192), _layout_int("height", size[1], 0, 8192))
    rects = (C.c_uint32 * 4 * len(sizes))()
    out = (C.c_uint32 * 4)()
    compute = _flow_api(_library(library))
    if not compute(area, spacing, vertical, alignment, specs, len(sizes), rects, out):
        raise ValueError("Flow bounds must fit within 8192 columns and rows")
    return FlowLayout(tuple(GridRect(*rect) for rect in rects), out[0], out[1], out[2], out[3])


def _key_code(code: str) -> int:
    if not isinstance(code, str):
        raise TypeError("Expected a KeyEvent code string")
    try:
        return _KEYS.index(code)
    except ValueError:
        raise ValueError(f"Unknown key code: {code!r}") from None


_TILE_NONE = 0xFFFFFFFF


@lru_cache(maxsize=4)
def _tiles_api(lib: C.CDLL) -> C.CDLL:
    u, p = C.c_uint32, C.c_void_p
    try:
        lib.tidal_tiles_layout.argtypes, lib.tidal_tiles_layout.restype = (p, u, p, u, u, p), u
        lib.tidal_tiles_rect.argtypes, lib.tidal_tiles_rect.restype = (p, u, p), u
        lib.tidal_tiles_hit.argtypes, lib.tidal_tiles_hit.restype = (p, u, u), u
        lib.tidal_tiles_step.argtypes, lib.tidal_tiles_step.restype = (p, u, u), u
    except AttributeError as err:
        raise NotImplementedError("Rebuild Tidal for tile layout") from err
    return lib


@dataclass(frozen=True, init=False)
class Tiles:
    """Virtual grid in absolute cells. Paint indices in range(first, end).

    Columns and rows describe page capacity, even with few items. A zero
    maximum leaves its axis uncapped. No surface or item records are retained.
    """
    area: GridRect
    count: int
    first: int
    end: int
    columns: int
    rows: int
    gap_x: int
    gap_y: int
    _api: C.CDLL = field(repr=False, compare=False)
    _data: _Words = field(repr=False, compare=False)

    def __init__(self, area: _Area, count: int, *, min_width: int, min_height: int,
                 gap_x: int = 0, gap_y: int = 0, max_columns: int = 0, max_rows: int = 0,
                 first: int = 0, reveal: Optional[int] = None,
                 library: Union[_Library, Tidal] = None) -> None:
        if isinstance(library, Tidal):
            library._ctx
            api = _tiles_api(library._lib)
        else:
            api = _tiles_api(_library(library))
        bounds = _layout_rect("area", area)
        options = (C.c_uint32 * 6)(
            _layout_int("min_width", min_width, 1, 8192), _layout_int("min_height", min_height, 1, 8192),
            _layout_int("gap_x", gap_x, 0, 8192), _layout_int("gap_y", gap_y, 0, 8192),
            _layout_int("max_columns", max_columns, 0, 8192), _layout_int("max_rows", max_rows, 0, 8192))
        target = _TILE_NONE if reveal is None else _uint(reveal, _TILE_NONE - 1)
        out = (C.c_uint32 * 11)()
        if not api.tidal_tiles_layout(bounds, _uint(count, _TILE_NONE), options,
                                      _uint(first, _TILE_NONE), target, out):
            raise ValueError("Tile bounds must fit within 8192 columns and rows")
        object.__setattr__(self, "_api", api)
        object.__setattr__(self, "_data", out)
        object.__setattr__(self, "area", GridRect(*out[:4]))
        for name, value in zip(("count", "first", "end", "columns", "rows", "gap_x", "gap_y"), out[4:]):
            object.__setattr__(self, name, value)

    def rect(self, index: int) -> Optional[GridRect]:
        """Absolute rectangle of a visible item, or None."""
        out = (C.c_uint32 * 4)()
        if self._api.tidal_tiles_rect(self._data, _uint(index, _TILE_NONE), out):
            return GridRect(*out)
        return None

    def hit(self, x: int, y: int) -> Optional[int]:
        """Index at an absolute cell, or None in gaps and empty space."""
        index = self._api.tidal_tiles_hit(self._data, _uint(x, _TILE_NONE), _uint(y, _TILE_NONE))
        return None if index == _TILE_NONE else index

    def step(self, index: int, code: str) -> Optional[int]:
        """Return a new index, possibly off this page, or None for no move."""
        target = self._api.tidal_tiles_step(self._data, _uint(index, _TILE_NONE), _key_code(code))
        return None if target == _TILE_NONE else target


_MapMode = Literal["free", "inside", "clamp"]


def _map_coordinate(value: float) -> float:
    return _number(value, -(1 << 40), 1 << 40)


class PaneMap:
    """Map a stretched raster to its final visible (x, y, width, height) in cells.

    Use the actual raster dimensions. Pixel and cell centers start at 0.5.
    """
    __slots__ = ("_api", "_map")

    def __init__(self, area: _Area, width: int, height: int, *, library: _Library = None) -> None:
        x, y, w, h = _layout_rect("area", area)
        if not w or not h or x + w > 8192 or y + h > 8192:
            raise ValueError("Pane area must be nonempty and fit within 8192 columns and rows")
        self._map = (C.c_uint32 * 6)(x, y, w, h, _layout_int("width", width, 1, 65535),
                                     _layout_int("height", height, 1, 65535))
        self._api = _widget_api(_library(library), "pane")

    @property
    def area(self) -> GridRect:
        return GridRect(*self._map[:4])

    @property
    def width(self) -> int:
        return self._map[4]

    @property
    def height(self) -> int:
        return self._map[5]

    def project(self, x: float, y: float) -> _Point:
        """Map local raster pixels to fractional absolute cells without clipping."""
        out = (C.c_double * 2)()
        if not self._api.project(self._map, _map_coordinate(x), _map_coordinate(y), out):
            raise ValueError("Invalid pane projection")
        return out[0], out[1]

    def _to_raster(self, fn: _Native, mode: str,
                   *args: Union[float, _Words, None]) -> Optional[tuple[float, float]]:
        modes = ("free", "inside", "clamp")
        if type(mode) is not str or mode not in modes:
            raise ValueError("Expected mode='free', 'inside' or 'clamp'")
        out = (C.c_double * 2)()
        if fn(self._map, *args, modes.index(mode), out):
            return out[0], out[1]
        if mode == "inside":
            return None
        raise ValueError("Invalid pane coordinates")

    @overload
    def unproject(self, x: float, y: float, *, mode: Literal["free", "clamp"] = "free") -> _Point: ...
    @overload
    def unproject(self, x: float, y: float, *, mode: _MapMode) -> Optional[_Point]: ...

    def unproject(self, x: float, y: float, *, mode: _MapMode = "free") -> Optional[_Point]:
        """Map absolute cells to local pixels. Inside misses return None. Clamp stays in bounds."""
        return self._to_raster(self._api.unproject, mode, _map_coordinate(x), _map_coordinate(y))

    @overload
    def pointer(self, event: MouseEvent, *, mode: Literal["free", "clamp"]) -> _Point: ...
    @overload
    def pointer(self, event: MouseEvent, *, mode: _MapMode = "inside") -> Optional[_Point]: ...

    def pointer(self, event: MouseEvent, *, mode: _MapMode = "inside") -> Optional[_Point]:
        """Use the center of the reported pixel or cell. By default return None outside."""
        if not isinstance(event, MouseEvent):
            raise TypeError("Expected a MouseEvent")
        return self._to_raster(self._api.pointer, mode, *_pixel_event(event))


class GestureResult(Enum):
    IGNORED = 0
    PRESSED = 1
    DRAGGED = 2
    CLICKED = 3
    RELEASED = 4
    CANCELLED = 5


class Gesture:
    """Classify primary clicks and drags for one target on the creating thread.

    Use a fresh monotonic millisecond timestamp per event. Forward movement
    and release even outside the target. No timers or close() are needed.
    """
    __slots__ = ("_owner", "_api", "_storage")

    def __init__(self, repeat_ms: int = 400, slop_px: int = 3, *, library: _Library = None) -> None:
        self._owner = threading.current_thread()
        self._api = _widget_api(_library(library), "gesture")
        self._storage = (C.c_uint32 * 20)()
        if not self._api.init(self._storage, _uint(repeat_ms, 0xFFFFFFFF), _uint(slop_px, 65535)):
            raise ValueError("Invalid gesture options")

    def __reduce_ex__(self, protocol: SupportsIndex) -> NoReturn:
        raise TypeError("Use a separate Gesture for each target")

    @property
    def _state(self) -> _Words:
        if threading.current_thread() is not self._owner:
            raise RuntimeError("Use Gesture only on its creating thread")
        return self._storage

    @property
    def held(self) -> bool:
        return bool(self._state[6])

    @property
    def dragging(self) -> bool:
        return bool(self._state[7])

    @property
    def clicks(self) -> int:
        """Click count (1..3), prospective while held and zero after a drag or cancellation."""
        return self._state[8]

    def sync(self, x: int, y: int, width: int, height: int) -> GestureResult:
        """Publish the clipped absolute cell rectangle. A geometry change resets the sequence."""
        area = _layout_rect("area", (x, y, width, height))
        result = self._api.sync(self._state, area)
        if result == 0xFFFFFFFF:
            raise ValueError("Invalid gesture area")
        return GestureResult(result)

    def cancel(self) -> GestureResult:
        """Forget a held gesture and any completed click sequence."""
        return GestureResult(self._api.cancel(self._state))

    def handle(self, event: Event, now_ms: int) -> GestureResult:
        """Classify one event. Use final pointer coordinates for CLICKED and RELEASED."""
        words, pixel = _pixel_event(event)
        result = self._api.event(self._state, words, pixel, _uint(now_ms, 0xFFFFFFFFFFFFFFFF))
        if result == 0xFFFFFFFF:
            raise ValueError("Invalid gesture event")
        return GestureResult(result)


class SliderResult(Enum):
    IGNORED = 0
    PREVIEW = 1
    CHANGED = 2
    CANCELLED = 3


class Slider:
    """Integer steps from 0 to maximum. Keep on the creating thread.

    Draw each frame or sync a custom track. Forward keyboard events only when
    focused, plus captured moves, releases and focus loss. Escape rolls back.
    """
    __slots__ = ("_owner", "_lib", "_api", "_storage")

    def __init__(self, maximum: int, value: int = 0, page: int = 0, *, library: _Library = None) -> None:
        self._owner = threading.current_thread()
        self._lib = _library(library)
        self._api = _widget_api(self._lib, "slider")
        self._storage = (C.c_uint32 * 12)()
        if not self._api.init(self._storage, _uint(maximum), _uint(value), _uint(page)):
            raise ValueError("Expected a positive maximum and value and page in 0..maximum")

    def __reduce_ex__(self, protocol: SupportsIndex) -> NoReturn:
        raise TypeError("Use a separate Slider for each control")

    @property
    def _state(self) -> _Words:
        if threading.current_thread() is not self._owner:
            raise RuntimeError("Use Slider only on its creating thread")
        return self._storage

    @property
    def maximum(self) -> int:
        return self._state[4]

    @property
    def value(self) -> int:
        """Current step, including any drag preview."""
        return self._state[5]

    @property
    def page(self) -> int:
        return self._state[6]

    @property
    def dragging(self) -> bool:
        return bool(self._state[8])

    @property
    def fraction(self) -> float:
        return self.value / self.maximum

    def set(self, value: int) -> None:
        """Replace the value and abandon any active drag."""
        if not self._api.set(self._state, _uint(value)):
            raise ValueError("Slider value must be in 0..maximum")

    def sync(self, area: _Area, *, axis: _Axis = "columns") -> SliderResult:
        """Set the visible track for custom rendering. Changed geometry rolls back a drag."""
        result = self._api.sync(self._state, _layout_rect("area", area), _axis(axis))
        if result == 0xFFFFFFFF:
            raise ValueError("Invalid slider area")
        return SliderResult(result)

    def draw(self, ui: Tidal, x: int = 0, y: int = 0, width: Optional[int] = None,
             height: Optional[int] = None, *, axis: _Axis = "columns", focused: bool = True,
             theme: Optional[Theme] = None) -> SliderResult:
        """Clip, sync and draw. Value increases to the right or, for rows, upwards."""
        rect = (C.c_uint32 * 4)(*_area(ui, x, y, width, height))
        if self._lib._handle != ui._lib._handle:
            raise ValueError("Slider and screen must use the same native library")
        state, direction, focus, colors = self._state, _axis(axis), _flag(focused), _colors(theme)
        return SliderResult(self._api.draw(state, ui._ctx, rect, direction, focus, colors))

    def handle(self, event: Event) -> SliderResult:
        """Return PREVIEW during a drag and CHANGED on commit."""
        return SliderResult(self._api.event(self._state, *_pixel_event(event)))

    def cancel(self) -> SliderResult:
        """Roll back an active preview."""
        return SliderResult(self._api.cancel(self._state))


_ScaleKind = Literal["linear", "log"]


class _ScaleData(C.Structure):
    _fields_ = [("domain_start", C.c_double), ("domain_end", C.c_double),
                ("range_start", C.c_double), ("range_end", C.c_double),
                ("kind", C.c_uint32), ("reserved", C.c_uint32)]


@lru_cache(maxsize=4)
def _scale_api(lib: C.CDLL) -> C.CDLL:
    u, d, p = C.c_uint32, C.c_double, C.c_void_p

    def bind(name: str, *args: type) -> None:
        fn: _Native = getattr(lib, "tidal_scale_" + name)
        fn.argtypes, fn.restype = args, u

    try:
        bind("init", p, u, d, d, d, d)
        bind("project", p, d, p)
        bind("invert", p, d, p)
        bind("ticks", p, p, u)
        bind("map", p, p, p, u, u)
    except AttributeError as err:
        raise NotImplementedError("Rebuild Tidal for chart scales") from err
    return lib


def _scale_sample(value: float) -> float:
    if type(value) not in (int, float):
        raise TypeError("Expected a numeric scale sample")
    try:
        return float(value)
    except OverflowError:
        return math.nan  # An integer outside the finite double range.


def _scale_buffer(samples: _Doubles) -> Optional[_ByRef]:
    return C.byref(C.c_double.from_buffer(samples)) if samples else None


class _SeriesPoint(C.Structure):
    _fields_ = [("x", C.c_double), ("y", C.c_double),
                ("index", C.c_uint32), ("move", C.c_uint32)]


@dataclass(frozen=True)
class SeriesPoint:
    """Projected coordinates and source row. Start a new stroke when move is true."""
    x: float
    y: float
    index: int
    move: bool


class Scale:
    """Map a bounded domain to screen positions. Either interval can descend.

    A log domain must be positive. Scalar misses return None. Batch misses
    become NaN in a new array('d') so gaps stay at the original indices.
    """
    __slots__ = ("_lib", "_data")

    def __init__(self, domain_start: float, domain_end: float, range_start: float, range_end: float,
                 *, kind: _ScaleKind = "linear", library: _Library = None) -> None:
        if type(kind) is not str or kind not in ("linear", "log"):
            raise ValueError("Expected kind='linear' or 'log'")
        endpoints = (domain_start, domain_end, range_start, range_end)
        for value in endpoints:
            _number(value, -sys.float_info.max, sys.float_info.max)
        self._lib = _scale_api(_library(library))
        self._data = _ScaleData()
        if not self._lib.tidal_scale_init(C.byref(self._data), int(kind == "log"), *endpoints):
            raise ValueError("Each interval needs distinct endpoints and log domains must be positive")

    @property
    def kind(self) -> _ScaleKind:
        return "log" if self._data.kind else "linear"

    @property
    def domain(self) -> tuple[float, float]:
        return self._data.domain_start, self._data.domain_end

    @property
    def range(self) -> tuple[float, float]:
        return self._data.range_start, self._data.range_end

    def _one(self, fn: _Native, value: float) -> Optional[float]:
        out = C.c_double()
        return out.value if fn(C.byref(self._data), _scale_sample(value), C.byref(out)) else None

    def project(self, value: float) -> Optional[float]:
        """Map a domain value to a position, or None outside the domain."""
        return self._one(self._lib.tidal_scale_project, value)

    def invert(self, position: float) -> Optional[float]:
        """Map a position back to a value, or None outside the range."""
        return self._one(self._lib.tidal_scale_invert, position)

    def ticks(self, capacity: int = 6) -> list[float]:
        """Return up to 256 tick values in domain order."""
        size = min(_uint(capacity, 0xFFFFFFFF), 256)
        out = (C.c_double * size)()
        count = self._lib.tidal_scale_ticks(C.byref(self._data), out, size)
        if count > size:
            raise RuntimeError("Tidal rejected the scale tick request")
        return out[:count]

    @staticmethod
    def _samples(values: Iterable[float]) -> _Doubles:
        # Snapshot before mapping or validating order. No caller-owned
        # buffer reaches the native call, which releases the GIL.
        if isinstance(values, memoryview) or (type(values) is array and values.typecode == "d"):
            with memoryview(values) as view:
                if view.ndim != 1 or view.format not in ("d", "@d", "=d") or view.itemsize != 8:
                    raise TypeError("Expected a one-dimensional native float64 view")
                _uint(len(view), _MAX)
                out = array("d")
                out.frombytes(view.cast("B") if view.c_contiguous else view.tobytes())
        else:
            if isinstance(values, (str, bytes, bytearray)):
                raise TypeError("Expected an iterable of numeric scale samples")
            out = array("d", map(_scale_sample, islice(values, _MAX + 1)))
            _uint(len(out), _MAX)
        return out

    def _many(self, values: Iterable[float], inverse: bool) -> _Doubles:
        out = self._samples(values)
        if out:
            ptr = _scale_buffer(out)
            if not self._lib.tidal_scale_map(C.byref(self._data), ptr, ptr, len(out), int(inverse)):
                raise RuntimeError("Tidal rejected the scale samples")
        return out

    def project_many(self, values: Iterable[float]) -> _Doubles:
        """Project up to 1,048,576 samples in a single native call."""
        return self._many(values, False)

    def invert_many(self, positions: Iterable[float]) -> _Doubles:
        """Recover domain values for up to 1,048,576 positions."""
        return self._many(positions, True)

    def nearest(self, xs: Iterable[float], position: float) -> Optional[int]:
        """Closest visible source index in screen space. Ties favor earlier rows."""
        fn = _widget_api(self._lib, "series").nearest
        x = self._samples(xs)
        index = fn(C.byref(self._data), _scale_buffer(x), len(x), _scale_sample(position))
        if index > len(x):
            raise ValueError("Expected finite nondecreasing x values")
        return index if index < len(x) else None

    def points(self, yscale: "Scale", xs: Iterable[float], ys: Iterable[float]) -> list[SeriesPoint]:
        """Project ordered pairs, keeping first, min, max and last per rounded x column.

        Return points in source order. A missing or out-of-domain y breaks the line.
        """
        if not isinstance(yscale, Scale):
            raise TypeError("Expected a Scale for the y axis")
        fn = _widget_api(self._lib, "series").points
        x, y = self._samples(xs), self._samples(ys)
        if len(x) != len(y):
            raise ValueError("Expected equal numbers of x and y values")
        args = C.byref(self._data), C.byref(yscale._data), _scale_buffer(x), _scale_buffer(y), len(x)
        # Size for a typical plot. Retry once for exceptionally wide ranges.
        span = abs(self._data.range_end - self._data.range_start)
        capacity = min(len(x), 4 * (2 + int(min(span, 4094))))
        out = (_SeriesPoint * capacity)()
        count = fn(*args, out, capacity)
        if count > len(x):
            raise ValueError("Expected finite nondecreasing x values")
        if count > capacity:
            out = (_SeriesPoint * count)()
            if fn(*args, out, count) != count:
                raise RuntimeError("Inconsistent series point count")
        return [SeriesPoint(pt.x, pt.y, pt.index, bool(pt.move)) for pt in islice(out, count)]


class SampleRange(NamedTuple):
    """Half-open sample indices. Use values[first:end] on the original series."""
    first: int
    end: int


_F32_MAX = float.fromhex("0x1.fffffep127")


def _trace_extent(extent: tuple[float, float]) -> tuple[float, float]:
    low, high = (_number(v, -_F32_MAX, _F32_MAX) for v in extent)
    if low > high:
        raise ValueError("Expected extent minimum <= maximum")
    return C.c_float(low).value, C.c_float(high).value


class _TraceData(C.Structure):
    _fields_ = [("area", C.c_uint32 * 4), ("count", C.c_uint32), ("has_extent", C.c_uint32),
                ("low", C.c_float), ("high", C.c_float)]


class _TraceOptions(C.Structure):
    _fields_ = [("styles", C.c_uint32 * 6), ("first", C.c_uint32), ("end", C.c_uint32),
                ("has_extent", C.c_uint32), ("low", C.c_float), ("high", C.c_float)]


def _sample_range(first: int, end: int) -> tuple[int, int]:
    if _uint(first, 0xFFFFFFFF) > _uint(end, 0xFFFFFFFF):
        raise ValueError("Expected first <= end")
    return first, end


def _sample(value: float) -> float:
    if type(value) not in (float, int):
        raise TypeError("Expected numeric trace samples")
    if abs(value) > _F32_MAX and not (type(value) is float and math.isinf(value)):
        raise ValueError("Sample outside the float32 range")
    return value


@contextmanager
def _trace_samples(values: Iterable[float]) -> Iterator[tuple[int, int, bool]]:
    if type(values) is memoryview or (type(values) is array and values.typecode == "f"):
        with memoryview(values) as view:
            if view.ndim != 1 or view.format not in ("f", "@f", "=f") or view.itemsize != 4:
                raise TypeError("Expected a one-dimensional native float32 view")
            count = _uint(len(view), _MAX)
            if (count and view.c_contiguous and not view.readonly and type(view.obj) is array
                    and view.obj.typecode == "f" and getattr(sys, "_is_gil_enabled", lambda: True)()):
                address = C.addressof(C.c_ubyte.from_buffer(view))
                if address % C.alignment(C.c_float) == 0:
                    yield address, count, True
                    return
            # Read-only, strided, unaligned or potentially externally shared.
            samples = array("f")
            samples.frombytes(view.tobytes())
    else:
        if isinstance(values, (str, bytes, bytearray)):
            raise TypeError("Expected an iterable of numeric trace samples")
        samples = array("f", map(_sample, islice(values, _MAX + 1)))
        if len(samples) > _MAX:
            raise ValueError("Expected at most 1,048,576 trace samples")
    yield samples.buffer_info()[0], len(samples), False


class _PixelTraceData(C.Structure):
    _fields_ = [("area", C.c_uint32 * 4), ("columns", C.c_uint32), ("count", C.c_uint32),
                ("low", C.c_float), ("high", C.c_float)]


@lru_cache(maxsize=4)
def _pixel_trace_api(lib: C.CDLL) -> SimpleNamespace:
    u, p, f = C.c_uint32, C.c_void_p, C.c_float
    bind = _pixels_binder(lib)
    try:
        draw = bind("trace", u, p, p, p, f, u, u)
        point = bind("trace_point", u, p, u, f, p)
    except AttributeError as err:
        raise NotImplementedError("Rebuild Tidal Pixels for signal traces") from err
    borrow = C.PYFUNCTYPE(u, *draw.argtypes)(("tidal_pixels_trace", lib))
    return SimpleNamespace(draw=draw, borrow=borrow, point=point)


@dataclass(frozen=True)
class PixelTrace:
    """Pixel geometry only. Neither the image nor the source samples are retained."""
    area: GridRect
    count: int
    columns: int
    extent: tuple[float, float]
    _point: Callable[..., int] = field(repr=False, compare=False)

    def _record(self) -> _PixelTraceData:
        return _PixelTraceData(self.area, self.columns, self.count, *self.extent)

    def point(self, index: int, value: float) -> Optional[tuple[float, float]]:
        """Absolute pixel center before canvas clipping, or None outside the plot."""
        out = (C.c_float * 2)()
        if self._point(C.byref(self._record()), _uint(index, 0xFFFFFFFF), _sample(value), out):
            return out[0], out[1]
        return None


class TracePlot:
    """Geometry from one trace draw, independent of the screen and source values.

    All coordinates are absolute. Each cell contains two by four Braille dots.
    """
    __slots__ = ("_api", "_data")

    def __init__(self, api: SimpleNamespace, data: _TraceData) -> None:
        self._api, self._data = api, data

    @property
    def area(self) -> GridRect:
        return GridRect(*self._data.area)

    @property
    def count(self) -> int:
        return cast(int, self._data.count)

    @property
    def extent(self) -> Optional[tuple[float, float]]:
        return (self._data.low, self._data.high) if self._data.has_extent else None

    def _hit(self, x: int, y: int, dots: int) -> Optional[SampleRange]:
        out = (C.c_uint32 * 2)()
        if self._api.hit(C.byref(self._data), _uint(x, 0xFFFFFFFF), _uint(y, 0xFFFFFFFF), dots, out):
            return SampleRange(*out)
        return None

    def at(self, x: int, y: int) -> Optional[SampleRange]:
        return self._hit(x, y, 0)

    def dot_at(self, x: int, y: int) -> Optional[SampleRange]:
        return self._hit(x, y, 1)

    def band(self, index: int) -> Optional[GridRect]:
        """Cell rectangle for one sample's hit target."""
        return self.selection(index, index + 1) if _uint(index, 0xFFFFFFFF) < self.count else None

    def selection(self, first: int, end: int) -> Optional[GridRect]:
        """Union of cell hit targets for [first, end), clipped to the series."""
        out = (C.c_uint32 * 4)()
        if self._api.band(C.byref(self._data), *_sample_range(first, end), out):
            return GridRect(*out)
        return None

    def dot(self, index: int, value: float) -> Optional[tuple[int, int]]:
        """Project a visible sample to its absolute dot position."""
        out = (C.c_uint32 * 2)()
        if self._api.dot(C.byref(self._data), _uint(index, 0xFFFFFFFF), _sample(value), out):
            return out[0], out[1]
        return None

    def _value(self, y: int, dots: int) -> Optional[float]:
        value = C.c_float()
        if self._api.value(C.byref(self._data), _uint(y, 0xFFFFFFFF), dots, C.byref(value)):
            return value.value
        return None

    def value_at(self, y: int) -> Optional[float]:
        return self._value(y, 0)

    def value_at_dot(self, y: int) -> Optional[float]:
        return self._value(y, 1)


class BrushResult(Enum):
    IGNORED = 0
    PREVIEW = 1
    CHANGED = 2
    CANCELLED = 3


class Brush:
    """Sample selection for one timeline. Use on the creating thread.

    Forward absolute pointer events, including captured motion and releases.
    Cancel on lost capture or source replacement. A preview is not committed.
    """
    __slots__ = ("_owner", "_lib", "_api", "_storage")

    def __init__(self, *, library: _Library = None) -> None:
        self._owner = threading.current_thread()
        self._lib = _library(library)
        self._api = _widget_api(self._lib, "brush")
        self._storage = (C.c_uint32 * 16)()

    def __reduce_ex__(self, protocol: SupportsIndex) -> NoReturn:
        raise TypeError("Use a separate Brush for each timeline")

    @property
    def _state(self) -> _Words:
        if threading.current_thread() is not self._owner:
            raise RuntimeError("Use Brush only on its creating thread")
        return self._storage

    @property
    def range(self) -> Optional[SampleRange]:
        """Selected samples, including an active preview."""
        first, end = self._state[:2]
        return SampleRange(first, end) if first != end else None

    @property
    def cursor(self) -> Optional[int]:
        return self._state[2] if self.range is not None else None

    @property
    def dragging(self) -> bool:
        return bool(self._state[3])

    def sync(self, area: tuple[int, int, int, int], count: int) -> Optional[SampleRange]:
        """Publish custom geometry or initialize before set(). trace() syncs automatically."""
        if not self._api.sync(self._state, _layout_rect("area", area), _uint(count, _MAX)):
            raise ValueError("Invalid brush area or sample count")
        return self.range

    def set(self, first: int, end: int, *, reverse: bool = False) -> None:
        """Clamp [first, end) to the source. Equal endpoints clear. Reverse puts the cursor first."""
        args = self._state, *_sample_range(first, end)
        ok = self._api.set_directional(*args, 1) if _flag(reverse) else self._api.set(*args)
        if not ok:
            raise ValueError("Invalid brush selection")

    def cancel(self) -> BrushResult:
        """Roll back an active preview."""
        return BrushResult(self._api.cancel(self._state))

    def handle(self, event: Event) -> BrushResult:
        """Use navigation keys or drag to select. Shift extends and Escape cancels."""
        result = self._api.event(self._state, *_pixel_event(event))
        if result == 0xFFFFFFFF:
            raise ValueError("Invalid brush event or mouse pixel coordinates")
        return BrushResult(result)


_Side = Literal["below", "above", "right", "left"]


class Popup(NamedTuple):
    """Visible rectangle and actual side after placement."""
    area: GridRect
    side: _Side


@lru_cache(maxsize=4)
def _popup_api(lib: C.CDLL) -> C.CDLL:
    u, p = C.c_uint32, C.c_void_p
    try:
        lib.tidal_place_popup.argtypes, lib.tidal_place_popup.restype = (p, p, p, p), u
        lib.tidal_focus_hit.argtypes, lib.tidal_focus_hit.restype = (p, u, u), u
    except AttributeError as err:
        raise NotImplementedError("Rebuild Tidal for popup placement and focus hits") from err
    return lib


def place_popup(bounds: _Area, anchor: _Area, width: int, height: int, *,
                side: _Side = "below",
                align: Literal["start", "center", "end"] = "start", gap: int = 0,
                policy: Literal["flip", "around", "fixed"] = "flip",
                library: _Library = None) -> Optional[Popup]:
    """Fit a popup beside an absolute cell rectangle. Return None if hidden."""
    def choice(name: str, value: str, choices: Sequence[str]) -> int:
        if type(value) is not str or value not in choices:
            raise ValueError(f"Expected {name} in {choices}")
        return choices.index(value)

    sides: tuple[_Side, ...] = ("below", "above", "right", "left")
    outer = _layout_rect("bounds", bounds)
    target = _layout_rect("anchor", anchor)
    options = (C.c_uint32 * 6)(
        _layout_int("width", width, 0, 8192), _layout_int("height", height, 0, 8192),
        choice("side", side, sides), choice("align", align, ("start", "center", "end")),
        _layout_int("gap", gap, 0, 8192), choice("policy", policy, ("flip", "around", "fixed")))
    out = (C.c_uint32 * 5)()
    if not _popup_api(_library(library)).tidal_place_popup(outer, target, options, out):
        raise ValueError("Popup bounds and anchor must fit within 8192 columns and 8192 rows")
    return Popup(GridRect(*out[:4]), sides[out[4]]) if out[2] and out[3] else None


@dataclass(frozen=True)
class Region:
    """An absolute cell rectangle with a stable ID. Pointer-only targets skip keyboard focus."""
    id: int
    x: int
    y: int
    width: int
    height: int
    disabled: bool = False
    capture: bool = False
    modal: bool = False
    pointer_only: bool = False

    @property
    def area(self) -> tuple[int, int, int, int]:
        return self.x, self.y, self.width, self.height


@dataclass(frozen=True)
class Route:
    """Deliver the original event to target before checking consumed.

    IDs are None when absent. Mouse x and y are clamped local coordinates
    for custom controls. Native widgets take the original absolute event.
    """
    target: Optional[int]
    focused: Optional[int]
    captured: Optional[int]
    consumed: bool
    inside: bool
    x: int
    y: int


def _focus_id(value: int) -> int:
    if isinstance(value, IntEnum):
        value = int(value)
    if not _uint(value, 0xFFFFFFFF):
        raise ValueError("Focus IDs must be nonzero")
    return value


def _modal_path(modal_ids: Iterable[int]) -> tuple[int, ...]:
    path: list[int] = []
    for value in modal_ids:
        if len(path) == 16:
            raise ValueError("Focus supports up to 16 nested dialogs")
        scope = _focus_id(value)
        if scope in path:
            raise ValueError("Expected distinct modal IDs")
        path.append(scope)
    return tuple(path)


class Focus(_Owned):
    """Route input by stable control ID. Sync in Tab and paint order each frame."""
    __slots__ = ("_api", "_capacity", "_scope", "_active", "_changed")

    def __init__(self, capacity: int = 64, *, library: _Library = None) -> None:
        if not _uint(capacity, 1024):
            raise ValueError("Focus needs at least one region slot")
        self._capacity = capacity
        self._scope: Optional[tuple[weakref.finalize[[int], _Owned], tuple[int, ...]]] = None
        self._active: Optional[int] = None
        self._changed = next(_input_order)
        self._lib = _library(library)
        self._api = _widget_api(self._lib, "focus")
        handle = self._api.create(capacity)
        if not handle:
            raise MemoryError("Focus allocation failed")
        self._adopt(handle, self._api.destroy)

    @property
    def current(self) -> Optional[int]:
        return self._api.current(self._ctx) or None

    @property
    def captured(self) -> Optional[int]:
        """Pointer capture owner even outside its region, or None after capture ends."""
        return self._api.captured(self._ctx) or None

    @property
    def pressed(self) -> Optional[int]:
        """ID under a held left press inside its captured region, or None."""
        return self._api.pressed(self._ctx) or None

    @property
    def confirmed(self) -> Optional[int]:
        """Read immediately after route() for Enter, Space or a captured click.

        Compare with an explicit button ID. Editors can also receive these events.
        """
        return self._api.confirmed(self._ctx) or None

    def button_caption(self, control_id: int, label: _Text) -> Literal["hidden", "partial", "full"]:
        """Check a centered button's original label against the last synced regions.

        Register overlays in paint order. This checks geometry without reading cells.
        Require "full" together with confirmed for irreversible actions.
        """
        data = _encode(label)
        target = _focus_id(control_id)
        result = self._api.button_caption(self._ctx, target, data, len(data))
        return ("hidden", "partial", "full")[result]

    def _remember(self, current: Optional[int], *, scope_changed: bool = False) -> Optional[int]:
        if scope_changed or self._active != current:
            self._active = current
            self._changed = next(_input_order)
        return current

    def sync(self, ui: Tidal, regions: Iterable[Region], *, modal: bool = False) -> Optional[int]:
        """Replace geometry, reconcile focus and return the focused ID.

        With modal=True, only modal regions receive input. The next
        non-modal sync restores the previous focus if still eligible.
        This corresponds to path (1,) or () when mixing with sync_path.
        """
        return self._sync(ui, regions, modal=modal)

    def sync_path(self, ui: Tidal, regions: Iterable[Region], modal_ids: Iterable[int]) -> Optional[int]:
        """Sync up to 16 distinct dialog IDs, outermost first. Return the focused ID.

        Mark only the innermost dialog's regions modal. Pass an empty path to
        return to the root. Older libraries raise NotImplementedError.
        """
        return self._sync(ui, regions, modal_ids=modal_ids, use_path=True)

    def _sync(self, ui: Tidal, regions: Iterable[Region], *, modal: bool = False,
              modal_ids: Iterable[int] = (), use_path: bool = False) -> Optional[int]:
        self._ctx
        try:
            self._check_screen(ui)
            path = _modal_path(modal_ids) if use_path else ((1,) if _flag(modal) else ())
            packed = (C.c_uint32 * 6 * self._capacity)()
            count = 0
            for region in regions:
                if count == self._capacity:
                    raise ValueError("Too many focus regions")
                if not isinstance(region, Region):
                    raise TypeError("Expected a Region")
                flags = (_flag(region.disabled) | _flag(region.capture) << 1 |
                         _flag(region.modal) << 2 | _flag(region.pointer_only) << 3)
                packed[count][:] = [_focus_id(region.id), *map(_uint, region.area), flags]
                count += 1
            if use_path:
                ids = (C.c_uint32 * len(path))(*path)
                ok = self._api.sync_path(self._ctx, ui._ctx, packed, count, ids, len(path))
            else:
                ok = self._api.sync(self._ctx, ui._ctx, packed, count, len(path))
        except BaseException:
            # Mirror ABI rejection on invalid input, failed iteration or missing symbols.
            # Never route a subsequent click against the previous frame.
            if self._cleanup.alive:
                self._api.sync(self._ctx, None, None, 0, 0)
            self._scope = None
            self._remember(None, scope_changed=True)
            raise
        if not ok:
            self._scope = None
            self._remember(None, scope_changed=True)
            message = "Expected unique region IDs and modal regions only in a modal frame"
            if any(row[5] & 8 for row in packed[:count]):
                message += ". Pointer-only regions also require a matching native library"
            raise ValueError(message)
        # The finalizer identifies this native screen without keeping it alive.
        # A resize can preserve a paste owner, a replacement screen cannot.
        previous, self._scope = self._scope, (ui._cleanup, path)
        return self._remember(self.current, scope_changed=previous != self._scope)

    def invalidate(self) -> None:
        """Retire the last valid layout until the next sync.

        Routes consume input without a target. Cancel capture, confirmation and
        in-flight paste, retaining the preferred focus and modal return target.
        This does not discard input still buffered by the terminal.
        """
        self._api.invalidate(self._ctx)
        self._remember(None, scope_changed=True)

    def set(self, control_id: int) -> bool:
        """Focus an eligible keyboard target. Return False for pointer-only regions."""
        control_id = _focus_id(control_id)
        if not self._api.set(self._ctx, control_id):
            return False
        self._remember(control_id)
        return True

    def neighbor(self, code: str) -> Optional[int]:
        """Preview the next eligible ID for an arrow key without moving focus."""
        key = _key_code(code)
        return self._api.neighbor(self._ctx, key) or None

    def move_focus(self, code: str) -> bool:
        """Move to the arrow-key neighbor, returning False at an edge or for other keys."""
        target = self.neighbor(code)
        return target is not None and self.set(target)

    def bounds(self, control_id: int) -> Optional[tuple[int, int, int, int]]:
        """Return clipped (x, y, width, height), or None if inactive."""
        out = (C.c_uint32 * 4)()
        return tuple(out) if self._api.bounds(self._ctx, _focus_id(control_id), out) else None

    def hit(self, x: int, y: int) -> Optional[int]:
        """Topmost eligible ID at this absolute cell, ignoring capture and preserving focus."""
        return _popup_api(self._lib).tidal_focus_hit(
            self._ctx, _uint(x, 0xFFFFFFFF), _uint(y, 0xFFFFFFFF)) or None

    def route(self, event: Event) -> Route:
        out = (C.c_uint32 * 7)()

        def dispatch(words: bytes) -> None:
            if not self._api.event(self._ctx, words, out):
                raise RuntimeError("Sync focus regions before routing input")

        if isinstance(event, PasteEvent):
            # Send an orphan end if focus changed during assembly, even if
            # the original ID has returned. Hand-built pastes are atomic.
            if getattr(event, "_started", self._changed) >= self._changed:
                dispatch(_EVENT.pack(4, 0, 0, 0, 0, 0))
            dispatch(_EVENT.pack(6, 0, 0, 0, 0, 0))
        else:
            dispatch(_event_words(event))
        target, focused, captured, consumed, inside, x, y = out
        self._remember(focused or None)
        return Route(target or None, focused or None, captured or None,
                     bool(consumed), bool(inside), x, y)


class _Widget(_Owned):
    def _open(self, library: _Library, kind: str, data: bytes, *args: int) -> None:
        self._lib = _library(library)
        self._api = _widget_api(self._lib, kind)
        handle = self._api.create(data, len(data), *args)
        if not handle:
            raise ValueError(f"Cannot create {kind}: invalid input or insufficient memory")
        self._adopt(handle, self._api.destroy)

    def _read(self, fn: Callable[..., int], n: Optional[int] = None) -> str:
        if n is None:
            n = fn(self._ctx, None, 0)
        if n > _MAX:
            raise RuntimeError("Invalid widget text length")
        if not n:
            return ""
        buf = C.create_string_buffer(n)
        if fn(self._ctx, buf, n) != n:
            raise RuntimeError("Widget changed while reading")
        return buf.raw.decode("utf-8")

    def _draw(self, ui: Tidal, area: tuple[int, int, int, int], theme: Optional[Theme], *flags: object) -> None:
        self._check_screen(ui)
        colors = _colors(theme)
        rect = (C.c_uint32 * 4)(*area)
        if not self._api.draw(self._ctx, ui._ctx, rect, *flags, colors):
            raise RuntimeError("Widget drawing failed")

    def _draw_input(self, ui: Tidal, area: tuple[int, int, int, int], theme: Optional[Theme],
                    system: Optional[DesignSystem], focused: bool, disabled: bool, *extra: object) -> None:
        if not _flag(disabled) and system is None:
            self._draw(ui, area, theme, *extra, _flag(focused))
            return
        if theme is not None:
            if system is not None:
                raise ValueError("Pass either theme or system")
            system = DesignSystem(theme=theme)
        self._check_screen(ui)
        state = _design_state(False, False, focused, False, disabled)
        if not self._api.draw_styled(self._ctx, ui._ctx, _workspace_area(area), *extra,
                                     _system_arg(system), state):
            raise ValueError("Tidal rejected styled input")

    def _dispatch(self, words: bytes) -> int:
        result: int = self._api.event(self._ctx, words)
        if result == 0xFFFFFFFF:
            raise RuntimeError("Widget input failed")
        return result

    def _edit_event(self, event: Event) -> Event:
        # Python assembles complete pastes, so the native control has never
        # seen PasteBegin. Cancel pointer capture, then use its normal
        # truncated-paste path to block Enter on the old value.
        if isinstance(event, FocusEvent) and event.paste_interrupted:
            self._dispatch(_event_words(event))
            return PasteEvent(b"", truncated=True)
        return event


@dataclass(frozen=True)
class DiffInfo:
    """Patch statistics and viewport. Row and hunk indices are zero-based."""
    files: int
    hunks: int
    additions: int
    deletions: int
    rows: int
    selected: Optional[int]
    hunk: Optional[int]
    split: bool
    offset: int


_DiffKind = Literal["header", "context", "added", "removed", "note"]
_DIFF_KINDS: tuple[_DiffKind, ...] = ("header", "context", "added", "removed", "note")


@dataclass(frozen=True)
class DiffRow:
    """A copied unified row. Index and hunk start at zero, source lines at one.

    Path is a patch label. Both strings can contain NUL or terminal controls.
    """
    index: int
    kind: _DiffKind
    text: str
    path: str
    hunk: int
    old_line: Optional[int]
    new_line: Optional[int]


class _DiffRowData(C.Structure):
    # Raw addresses keep embedded NULs intact until we copy by byte count.
    _fields_ = [("text", C.c_void_p), ("path", C.c_void_p),
                ("text_len", C.c_uint32), ("path_len", C.c_uint32),
                ("kind", C.c_uint32), ("hunk", C.c_uint32),
                ("old_line", C.c_uint32), ("new_line", C.c_uint32)]


def _diff_string(address: Optional[int], length: int) -> str:
    if not length:
        return ""
    if not address or length > 8 * _MAX:
        raise RuntimeError("Invalid diff row string")
    return C.string_at(address, length).decode("utf-8")


class DiffView(_Widget):
    """Read-only copy of a UTF-8 unified patch. Keep it between draws on the owner thread."""

    def __init__(self, patch: _Text, *, split: bool = False, library: _Library = None) -> None:
        if hasattr(self, "_cleanup"):
            raise RuntimeError("DiffView is already initialized")
        _flag(split)
        self._open(library, "diff", _encode(patch, 8 * _MAX))
        if split:
            try:
                self.set_split(True)
            except BaseException:
                self.close()
                raise

    @property
    def info(self) -> DiffInfo:
        """Read effective split after drawing. Selection always indexes unified rows."""
        out = (C.c_uint32 * 9)()
        if not self._api.get_info(self._ctx, out):
            raise RuntimeError("Cannot read diff state")
        files, hunks, added, deleted, rows, selected, hunk, split, offset = out
        return DiffInfo(files, hunks, added, deleted, rows, selected - 1 if selected else None,
                        hunk - 1 if hunk else None, bool(split), offset)

    @property
    def paired_index(self) -> Optional[int]:
        """Zero-based row opposite the selection in a split replacement, or None."""
        target: int = self._api.paired_row(self._ctx)
        return target - 1 if target else None

    def row(self, index: int) -> Optional[DiffRow]:
        """Copy a zero-based unified row without moving, even in split mode.

        Return None past the last row. Older libraries raise NotImplementedError.
        """
        out = _DiffRowData()
        if not self._api.get_row(self._ctx, _uint(index, 0xFFFFFFFE) + 1, C.byref(out)):
            return None
        if not 1 <= out.kind <= len(_DIFF_KINDS) or not out.hunk:
            raise RuntimeError("Invalid diff row metadata")
        return DiffRow(index, _DIFF_KINDS[out.kind - 1],
                       _diff_string(out.text, out.text_len), _diff_string(out.path, out.path_len),
                       out.hunk - 1, out.old_line or None, out.new_line or None)

    def set_split(self, enabled: bool) -> None:
        """Request paired rows. Widths below 72 cells fall back to unified rows."""
        if not self._api.set_split(self._ctx, _flag(enabled)):
            raise MemoryError("Cannot build paired diff rows")

    def select_row(self, row: int) -> bool:
        """Select a zero-based unified row, or return False outside the patch."""
        return bool(self._api.select_row(self._ctx, _uint(row, 0xFFFFFFFE) + 1))

    def select_at(self, x: int, y: int) -> bool:
        """Select at absolute screen coordinates from the last draw, including on a Canvas."""
        return bool(self._api.select_at(self._ctx, _uint(x), _uint(y)))

    def find(self, query: _Text, *, backward: bool = False) -> bool:
        """Wrap once over changed and context lines. A miss clears the highlight."""
        data = _encode(query, 0xFFFFFFFF)
        found = self._api.find(self._ctx, data, len(data), _flag(backward))
        if found == 0xFFFFFFFF:
            raise ValueError("Expected a UTF-8 diff query")
        return bool(found)

    def clear_match(self) -> None:
        """Remove the search highlight without moving."""
        self._api.clear_match(self._ctx)

    def handle(self, event: Event) -> bool:
        """Navigate by keyboard. Return True to redraw. Route pointer presses to select_at."""
        if isinstance(event, PasteEvent):
            self._ctx
            return False
        return bool(self._dispatch(_event_words(event)))

    def draw(self, ui: Union[Tidal, Canvas], x: int = 0, y: int = 0,
             width: Optional[int] = None, height: Optional[int] = None, *,
             theme: Optional[Theme] = None, dusk: bool = False) -> None:
        """Paint a local rectangle. Use dusk=True for syntax colors and inline changes."""
        if not isinstance(ui, (Tidal, Canvas)):
            raise TypeError("Expected a Tidal screen or Canvas")
        if _flag(dusk) and theme is not None:
            raise ValueError("Choose a custom theme or dusk=True")
        colors = _colors(theme)
        area = ui._rect(x, y, ui.width if width is None else width, ui.height if height is None else height)
        self._check_screen(ui._ui if isinstance(ui, Canvas) else ui)
        if dusk:
            ok = self._api.draw_dusk(self._ctx, ui._ctx, area)
        else:
            ok = self._api.draw(self._ctx, ui._ctx, area, colors)
        if not ok:
            raise RuntimeError("Cannot draw diff")


class DocumentRange(NamedTuple):
    """Half-open UTF-8 byte offsets in the original document."""
    start: int
    end: int


class DocumentRow(NamedTuple):
    """Displayed bytes [start, end). next skips dropped spaces or a hard break."""
    start: int
    end: int
    next: int


class DocumentPosition(NamedTuple):
    row: int
    column: int


class DocumentHit(NamedTuple):
    """The complete source glyph at a cell, plus its application-defined tag."""
    start: int
    end: int
    tag: int


class DocumentSpan(NamedTuple):
    """Style a half-open UTF-8 byte range. The first span touching a glyph wins."""
    start: int
    end: int
    fg: int = _FG
    bg: int = _BG
    attrs: int = 0
    tag: int = 0


_Lookup = TypeVar("_Lookup", DocumentRow, DocumentPosition, DocumentHit)
_DocSpan = C.c_uint32 * 6


def _span_words(span: DocumentSpan) -> tuple[int, int, int, int, int, int]:
    if not isinstance(span, DocumentSpan):
        raise TypeError("Expected a DocumentSpan")
    return (_uint(span.start, _MAX), _uint(span.end, _MAX), _rgb(span.fg), _rgb(span.bg),
            _attrs(span.attrs), _uint(span.tag, 0xFFFFFFFF))


class Document(_Owned):
    """Indexed read-only UTF-8. Keep it across paints and reflow on width changes.

    Rows and columns are zero-based document coordinates. Offsets are UTF-8
    bytes at scalar boundaries. Use on the creating thread with 'with' or close().
    """
    __slots__ = ("_api", "_length", "_width", "_wrap")

    def __init__(self, text: Union[str, bytes], width: int, *, wrap: _DocWrap = "word",
                 library: _Library = None) -> None:
        if hasattr(self, "_cleanup"):
            raise RuntimeError("Document is already initialized")
        data = _encode(text)
        options = _uint(width, 8192), _wrap(wrap)
        self._lib = _library(library)
        self._api = _widget_api(self._lib, "document")
        handle = self._api.create(data, len(data), *options)
        if not handle:
            raise ValueError("Cannot create document: invalid UTF-8 or insufficient memory")
        self._adopt(handle, self._api.destroy)
        self._length, self._width, self._wrap = len(data), width, wrap

    @property
    def byte_length(self) -> int:
        self._ctx
        return self._length

    @property
    def width(self) -> int:
        self._ctx
        return self._width

    @property
    def wrap(self) -> _DocWrap:
        self._ctx
        return self._wrap

    @property
    def rows(self) -> int:
        return _wrapped_rows(self._api.rows(self._ctx))

    def _slice(self, start: int, end: int) -> str:
        ctx = self._ctx
        if start == end:
            return ""
        data = self._api.data(ctx)
        if not data or not 0 <= start < end <= self._length:
            raise RuntimeError("Invalid document byte range")
        return C.string_at(data + start, end - start).decode("utf-8")

    @property
    def text(self) -> str:
        """Copy the original text, including whitespace and line endings."""
        return self._slice(0, self._length)

    def reflow(self, width: int, *, wrap: Optional[_DocWrap] = None) -> int:
        """Rebuild the row index. Width zero hides rows without dropping spans or text."""
        if wrap is None:
            wrap = self._wrap
        options = _uint(width, 8192), _wrap(wrap)
        count: int = self._api.reflow(self._ctx, *options)
        if count == 0xFFFFFFFF:
            raise ValueError("Document reflow failed")
        self._width, self._wrap = width, wrap
        return count

    def _lookup(self, fn: Callable[..., int], kind: type[_Lookup], *args: int) -> Optional[_Lookup]:
        out = (C.c_uint32 * 3)()
        result = fn(self._ctx, *args, out)
        if result == 0xFFFFFFFF:
            raise ValueError("Invalid document coordinate or UTF-8 byte offset")
        return kind(*out[:len(kind._fields)]) if result else None

    def row(self, index: int) -> Optional[DocumentRow]:
        """Return the indexed row or None outside the layout."""
        return self._lookup(self._api.row, DocumentRow, _uint(index, 0xFFFFFFFF))

    def locate(self, offset: int) -> Optional[DocumentPosition]:
        """Map a byte offset to a glyph start or row end. Empty or hidden layouts return None."""
        return self._lookup(self._api.locate, DocumentPosition, _uint(offset, self._length))

    def hit(self, column: int, row: int) -> Optional[DocumentHit]:
        """Map either half of a wide glyph back to its bytes. Return None on a miss."""
        return self._lookup(self._api.hit, DocumentHit, _uint(column, 0xFFFFFFFF), _uint(row, 0xFFFFFFFF))

    def set_spans(self, spans: Iterable[DocumentSpan]) -> None:
        """Replace all styles and tags. Pass an empty iterable to clear them."""
        self._ctx
        items = list(islice(spans, 65537))
        if len(items) > 65536:
            raise ValueError("Expected at most 65,536 document spans")
        records = (_DocSpan * len(items))()
        for target, span in zip(records, items):
            target[:] = _span_words(span)
        if not self._api.set_spans(self._ctx, records, len(items)):
            raise ValueError("Expected sorted, non-overlapping, nonempty spans on UTF-8 boundaries")

    def selection(self, anchor: int, cursor: int) -> DocumentRange:
        """Order the endpoints and expand to whole glyphs and CRLF. A caret snaps left."""
        out = (C.c_uint32 * 2)()
        if not self._api.selection(self._ctx, _uint(anchor, self._length), _uint(cursor, self._length), out):
            raise ValueError("Expected document offsets on UTF-8 boundaries")
        return DocumentRange(*out)

    def selected_text(self, anchor: int, cursor: int) -> str:
        """Copy only the selected bytes, in document order and without soft line breaks."""
        return self._slice(*self.selection(anchor, cursor))

    def find(self, query: Union[str, bytes], *, start: int = 0, limit: int = 256) -> list[DocumentRange]:
        """Return exact, non-overlapping simple-folded matches. Resume at the last end."""
        data = _encode(query, 512)
        out = (C.c_uint32 * 2 * _uint(limit, 4096))()
        count = self._api.find(self._ctx, data, len(data), _uint(start, self._length), out, limit)
        if count == 0xFFFFFFFF:
            raise ValueError("Expected a valid UTF-8 query and start offset")
        return [DocumentRange(*out[i]) for i in range(count)]

    def draw(self, ui: Tidal, x: int = 0, y: int = 0, width: Optional[int] = None,
             height: Optional[int] = None, *, first: int = 0, fg: int = _FG, bg: int = _BG,
             attrs: int = 0, highlight: Optional[Union[DocumentRange, DocumentSpan]] = None) -> int:
        """Paint visible rows without clearing or reflowing. Return the number painted.

        A DocumentRange reverses the base style. A DocumentSpan supplies a
        custom highlight. Neither changes the hit tags.
        """
        self._check_screen(ui)
        area = (C.c_uint32 * 4)(*_area(ui, x, y, width, height))
        fg, bg, attrs = _rgb(fg), _rgb(bg), _attrs(attrs)
        if isinstance(highlight, DocumentRange):
            highlight = DocumentSpan(*highlight, fg, bg, attrs ^ Attr.REVERSE)
        mark = None if highlight is None else _DocSpan(*_span_words(highlight))
        count: int = self._api.draw(self._ctx, ui._ctx, area, _uint(first, 0xFFFFFFFF), fg, bg, attrs, mark)
        if count == 0xFFFFFFFF:
            raise ValueError("Invalid document area or highlight range")
        return count


class FieldResult(Enum):
    """Only SUBMITTED confirms the current field value."""
    IGNORED = 0
    MOVED = 1
    EDITED = 2
    REJECTED = 3
    SUBMITTED = 4
    CANCELLED = 5


@dataclass(frozen=True)
class FieldState:
    """Caret and half-open selection in UTF-8 bytes. rejected blocks submission."""
    cursor: int
    selection_start: int
    selection_end: int
    rejected: bool


class _Editable(_Widget):
    def cancel_paste(self) -> None:
        """Abandon a pending native paste. Submission stays blocked until corrected."""
        self._api.cancel_paste(self._ctx)

    @property
    def selected_text(self) -> str:
        """The selection in document order, or an empty string at a caret."""
        return self._read(self._api.selected)

    def select_bytes(self, anchor: int, cursor: Optional[int] = None) -> None:
        """Select UTF-8 bytes in either direction, expanding to whole graphemes.

        One offset sets a left-biased caret. A byte inside a code point
        or beyond the text raises ValueError without moving the cursor.
        """
        start = _uint(anchor, _MAX)
        end = start if cursor is None else _uint(cursor, _MAX)
        if not self._api.select(self._ctx, start, end):
            raise ValueError("Expected UTF-8 byte offsets on code point boundaries")


class Field(_Editable):
    """Single-line input with selection and atomic pasted edits."""

    def __init__(self, text: _Text = "", *, max_bytes: int = 512, library: _Library = None) -> None:
        if not _uint(max_bytes, 65536):
            raise ValueError("A field needs at least one byte")
        self._open(library, "field", _encode(text, max_bytes), max_bytes)
        self._max_bytes = max_bytes

    def _value(self, value: _Text) -> bytes:
        # Even a failed Python encoding must block Enter on the old value.
        try:
            return _encode(value, self._max_bytes)
        except ValueError:
            return b"\xff"

    @property
    def text(self) -> str:
        return self._read(self._api.text)

    @text.setter
    def text(self, value: _Text) -> None:
        data = self._value(value)
        if not self._api.set(self._ctx, data, len(data)):
            raise ValueError(f"Expected single-line UTF-8 within {self._max_bytes} bytes")

    @property
    def state(self) -> FieldState:
        words = (C.c_uint32 * 4)()
        if not self._api.state(self._ctx, words):
            raise RuntimeError("Cannot read field state")
        return FieldState(words[0], words[1], words[2], bool(words[3]))

    @property
    def revision(self) -> int:
        """Compare edit tokens within this field. Check can_submit before using delayed results."""
        return cast(int, self._api.revision(self._ctx))

    @property
    def can_submit(self) -> bool:
        """Whether Enter could submit the current text, including an empty value."""
        return bool(self._api.can_submit(self._ctx))

    def submission(self) -> Optional[str]:
        """Read the value for an external action, or None for a pending paste or rejection."""
        return self.text if self.can_submit else None

    def insert(self, value: Union[str, bytes]) -> FieldResult:
        """Replace the selection in one operation. An empty insertion is ignored."""
        data = self._value(value)
        return FieldResult(self._api.insert(self._ctx, data, len(data)))

    def handle(self, event: Event) -> FieldResult:
        event = self._edit_event(event)
        if isinstance(event, PasteEvent):
            if type(event.data) is not bytes:
                raise TypeError("Expected pasted bytes")
            return self.insert(b"\xff" if _flag(event.truncated) else event.data)
        return FieldResult(self._dispatch(_event_words(event)))

    def draw(self, ui: Tidal, x: int = 0, y: int = 0, width: Optional[int] = None, height: int = 1, *,
             placeholder: _Text = "", focused: bool = True, theme: Optional[Theme] = None,
             system: Optional[DesignSystem] = None, disabled: bool = False) -> None:
        """Draw the first row and remember its absolute mouse coordinates.

        Pass either theme or system. Disabled overrides focused for painting
        only. Skip handle() while disabled.
        """
        data = _encode(placeholder)
        if isinstance(placeholder, bytes):
            data.decode("utf-8")
        area = _area(ui, x, y, width, height)
        self._draw_input(ui, area, theme, system, focused, disabled, data, len(data))


class Edit(Enum):
    IGNORED = 0
    MOVED = 1
    EDITED = 2
    REJECTED = 3


class SubmissionState(Enum):
    """Whether the current TextArea document is safe to submit."""
    READY = 1
    PENDING_PASTE = 2
    REJECTED = 3


@dataclass(frozen=True)
class TextAreaState:
    """Logical row and cell column, zero-based. Selection is a half-open UTF-8 byte range."""
    row: int
    column: int
    line_count: int
    selection_start: int
    selection_end: int


class TextArea(_Editable):
    """Bounded multiline editor with selection, undo and a private clipboard."""

    def __init__(self, text: _Text = "", *, max_bytes: int = 65536, wrap: Optional[_DocWrap] = None,
                 library: _Library = None) -> None:
        if not _uint(max_bytes, _MAX):
            raise ValueError("A text area needs at least one byte")
        self._open(library, "textarea", _encode(text), max_bytes)
        if wrap is not None:
            try:
                self.wrap = wrap
            except BaseException:
                self.close()
                raise

    @property
    def wrap(self) -> Optional[_DocWrap]:
        """Use word, glyph or prose wrapping, or None for horizontal scrolling.

        Wrapping preserves text, selection and undo history. Redraw after
        changing the mode so mouse input uses the new visual rows.
        """
        mode: int = self._api.wrap(self._ctx)
        if mode >= len(_WRAPS):
            raise RuntimeError("Cannot read editor wrap mode")
        return _WRAPS[mode]

    @wrap.setter
    def wrap(self, value: Optional[_DocWrap]) -> None:
        if value is not None and type(value) is not str:
            raise TypeError("Expected a wrap mode string or None")
        if value not in _WRAPS:
            raise ValueError("Expected word, glyph, prose or None for editor wrapping")
        if not self._api.set_wrap(self._ctx, _WRAPS.index(value)):
            raise MemoryError("Cannot allocate editor wrap index")

    def height_for_width(self, width: int, max_rows: Optional[int] = None) -> int:
        """Count rows including the caret without changing the viewport.

        Width is 0..8192 cells. Zero width or a zero row limit gives zero.
        """
        limit = 0xFFFFFFFF if max_rows is None else _uint(max_rows, 0xFFFFFFFF)
        rows = self._api.height(self._ctx, _uint(width, 8192), limit)
        if rows == 0xFFFFFFFF:
            raise RuntimeError("Cannot measure editor height")
        return int(rows)

    @property
    def text(self) -> str:
        return self._read(self._api.text)

    @text.setter
    def text(self, value: _Text) -> None:
        """Start a clean document, clearing history and invalidating previous revisions."""
        data = _encode(value)
        if not self._api.set(self._ctx, data, len(data)):
            raise ValueError("Text area rejected the document")

    @property
    def submission_state(self) -> SubmissionState:
        """Check the current document even before the next draw."""
        value = self._api.submission_state(self._ctx)
        try:
            return SubmissionState(value)
        except ValueError as err:
            raise RuntimeError(f"Invalid editor submission state {value}") from err

    @property
    def can_submit(self) -> bool:
        """Whether submission() would return a string, including an empty one."""
        return self.submission_state is SubmissionState.READY

    def submission(self) -> Optional[str]:
        """Read the document for submission, or None for pending or rejected input."""
        read = self._api.submission
        n = read(self._ctx, None, 0)
        return None if n == 0xFFFFFFFF else self._read(read, n)

    def acknowledge_rejection(self) -> bool:
        """Clear a rejection after review. Return whether it cleared, without submitting."""
        return bool(self._api.acknowledge_rejection(self._ctx))

    @property
    def revision(self) -> int:
        """Opaque snapshot token for this document. Undo and redo restore it."""
        token = self._api.revision(self._ctx)
        if not token:
            raise RuntimeError("Cannot read editor revision")
        return int(token)

    @property
    def modified(self) -> bool:
        """Whether the current revision differs from the last saved revision."""
        result = self._api.modified(self._ctx)
        if result == 0xFFFFFFFF:
            raise RuntimeError("Cannot read editor modification status")
        return bool(result)

    def mark_saved(self, revision: Optional[int] = None) -> None:
        """Record a successful save without writing any files.

        Pass the revision captured with the saved text for a delayed write.
        Omit it to mark the current revision. Assigning text expires old tokens.
        """
        token = self.revision if revision is None else _uint(revision, (1 << 64) - 1)
        if not token or not self._api.mark_saved(self._ctx, token):
            raise ValueError("Invalid or expired editor revision")

    def find(self, query: _Text, *, backward: bool = False, ignore_case: bool = False,
             wrap: bool = True) -> bool:
        """Select the next match as whole graphemes. Leave the editor untouched on a miss.

        Start after the selection, or before it for backward search. By default
        wrap once. ignore_case uses Unicode simple case folding.
        """
        data = _encode(query, 512)
        options = _flag(backward) | (_flag(ignore_case) << 1) | (0 if _flag(wrap) else 4)
        result = self._api.find(self._ctx, data, len(data), options)
        if result == 0xFFFFFFFF:
            raise ValueError("Expected a valid UTF-8 query")
        return bool(result)

    @property
    def state(self) -> TextAreaState:
        words = (C.c_uint32 * 5)()
        if not self._api.state(self._ctx, words):
            raise RuntimeError("Cannot read editor state")
        return TextAreaState(*words)

    def move_to(self, row: int, column: int, *, extend: bool = False) -> None:
        """Move to a zero-based logical row and cell column, clamped to the document."""
        if type(row) is not int or type(column) is not int:
            raise TypeError("Expected an integer row and cell column")
        if row < 0 or column < 0:
            raise ValueError("Expected nonnegative row and cell column")
        if not self._api.move_to(self._ctx, min(row, 0xFFFFFFFF), min(column, 0xFFFFFFFF), _flag(extend)):
            raise RuntimeError("Cannot move text area cursor")

    def insert(self, value: _Text) -> None:
        """Replace the selection as one undoable operation."""
        data = _encode(value)
        if not self._api.insert(self._ctx, data, len(data)):
            raise ValueError("Text area rejected the insertion")

    def handle(self, event: Event) -> Edit:
        event = self._edit_event(event)
        if not isinstance(event, PasteEvent):
            return Edit(self._dispatch(_event_words(event)))
        if type(event.data) is not bytes:
            raise TypeError("Expected pasted bytes")
        discard = _flag(event.truncated) or len(event.data) > _MAX
        data = b"" if discard else event.data
        result = self._api.paste(self._ctx, data, len(data), int(discard))
        if result == 0xFFFFFFFF:
            raise RuntimeError("Text area paste failed")
        return Edit(result)

    def draw(self, ui: Tidal, x: int = 0, y: int = 0, width: Optional[int] = None,
             height: Optional[int] = None, *, focused: bool = True,
             theme: Optional[Theme] = None, system: Optional[DesignSystem] = None,
             disabled: bool = False) -> None:
        """Draw with a theme or a design system, including its field patch.

        Disabled overrides focused for painting only. Skip handle() while disabled.
        """
        self._draw_input(ui, _area(ui, x, y, width, height), theme, system, focused, disabled)


class Choice(Enum):
    """Only CHOSEN confirms a choice. Read selected, or checked on MultiPicker."""
    IGNORED = 0
    CHANGED = 1
    CANCELLED = 2
    REJECTED = 3
    CHOSEN = 4
    DISABLED = 5


class PickConfirmation(Enum):
    """What plain Enter would do now, before host focus and validation checks."""
    CURRENT = 1
    CHECKED = 2
    PENDING_PASTE = 3
    REJECTED = 4
    TOO_SMALL = 5
    STALE = 6
    NO_MATCHES = 7
    UNREADABLE = 8


_QUERY_BYTES = 1024


class _Filter(_Widget):
    @property
    def query(self) -> str:
        return self._read(self._api.query)

    @property
    def count(self) -> int:
        """Number of matches, or rows in the open review including removals."""
        return cast(int, self._api.count(self._ctx))

    @property
    def selected(self) -> Optional[int]:
        """Zero-based original index or None when there are no matches."""
        index = self._api.selected(self._ctx)
        return index - 1 if index else None

    def reset(self) -> None:
        self._api.reset(self._ctx)

    def handle(self, event: Event) -> Choice:
        event = self._edit_event(event)
        if isinstance(event, PasteEvent):
            if type(event.data) is not bytes:
                raise TypeError("Expected pasted bytes")
            # Force the native rejection latch for truncated/oversized input.
            # A following Enter must never accept the previous selection.
            data = b"\xff" if _flag(event.truncated) or len(event.data) > _QUERY_BYTES else event.data
            self._dispatch(_EVENT.pack(4, 0, 0, 0, 0, 0))
            for byte in data:
                self._dispatch(_EVENT.pack(5, 0, byte, 0, 0, 0))
            result = self._dispatch(_EVENT.pack(6, 0, 0, 0, 0, 0))
        else:
            result = self._dispatch(_event_words(event))
        # Single returns 4 + original index. Multi returns 4 + the label limit.
        if isinstance(self, _Picker) and result >= 4:
            return Choice.CHOSEN
        return Choice(result)


def _field(out: bytearray, value: str, limit: int, *, required: bool = False) -> None:
    if type(value) is not str:
        raise TypeError("Expected a string field")
    if len(value) >= limit or "\0" in value or (required and not value):
        raise ValueError("Invalid or oversized field")
    data = value.encode()
    if len(out) + len(data) + 1 > limit:
        raise ValueError(f"Registry exceeds {limit} bytes")
    out.extend(data)
    out.append(0)


_MAX_LABELS = 131072


class _Picker(_Filter):
    _kind = "picker"

    def __init__(self, labels: Iterable[str], *, library: _Library = None) -> None:
        if isinstance(labels, str):
            raise TypeError("Expected a collection of labels")
        data = bytearray()
        for index, label in enumerate(labels):
            if index >= _MAX_LABELS:
                raise ValueError("Too many labels")
            _field(data, label, 16 * _MAX)
        self._open(library, self._kind, bytes(data))

    @property
    def confirmation(self) -> PickConfirmation:
        """Return the Enter target or reason it is blocked, without changing checks.

        Requires a native library with tidal_picker_confirmation.
        """
        value = self._api.confirmation(self._ctx)
        try:
            return PickConfirmation(value)
        except ValueError as err:
            raise RuntimeError(f"Invalid picker confirmation state {value}") from err

    @property
    def can_confirm(self) -> bool:
        """Whether plain Enter would accept the current row or existing checks."""
        return self.confirmation in (PickConfirmation.CURRENT, PickConfirmation.CHECKED)

    def draw(self, ui: Tidal, x: int = 0, y: int = 0, width: Optional[int] = None,
             height: Optional[int] = None, *, focused: bool = True,
             theme: Optional[Theme] = None, system: Optional[DesignSystem] = None,
             disabled: bool = False) -> None:
        """Draw the picker using its classic theme or a shared design system.

        Disabled overrides focused for painting only. Skip handle() while
        disabled. Pass either theme or system, never both.
        """
        area = _area(ui, x, y, width, height)
        self._draw_input(ui, area, theme, system, focused, disabled)


class Picker(_Picker):
    """Search a copied list of UTF-8 labels, retaining duplicate indices."""


class MultiPicker(_Picker):
    """Filter and check labels by original index. Filtering preserves checks.

    F2 toggles in place. Tab or Shift+Tab toggles and moves. Ctrl+T toggles
    all matches. Space filters. Read checked on Choice.CHOSEN. Enter
    checks the current row if none are checked in search. In review, Enter
    requires at least one check. reset() clears all checks and leaves review.
    """
    _kind = "multi_picker"

    def set_review_enabled(self, enabled: bool) -> None:
        """Let F3 show checked rows in input order. Off by default.

        F2 removes or restores the highlighted check. Esc or F3 returns
        to search. Redraw after switching views before confirming.
        Older native libraries raise NotImplementedError.
        """
        if not self._api.set_review_enabled(self._ctx, _flag(enabled)):
            raise RuntimeError("Cannot change MultiPicker review mode")

    @property
    def reviewing(self) -> bool:
        """True while the checked rows are open. False on older libraries."""
        ctx = self._ctx
        return hasattr(self._lib, "tidal_picker_reviewing") and bool(self._api.reviewing(ctx))

    @property
    def checked_count(self) -> int:
        """Number of checked rows, without copying indices."""
        count: int = self._api.checked(self._ctx, None, 0)
        if count > _MAX_LABELS:
            raise RuntimeError("Cannot read checked count")
        return count

    @property
    def checked(self) -> tuple[int, ...]:
        """Snapshot of zero-based checked indices in original label order."""
        count = self.checked_count
        if not count:
            return ()
        out = (C.c_uint32 * count)()
        if self._api.checked(self._ctx, out, count) != count:
            raise RuntimeError("Checks changed while reading")
        return tuple(out)

    def is_checked(self, index: int) -> bool:
        """Query an original label index, even if filtered out."""
        result = self._api.is_checked(self._ctx, _uint(index, 0xFFFFFFFF))
        if result not in (0, 1):
            raise ValueError("Index outside picker labels")
        return bool(result)

    def set_checked(self, index: int, checked: bool = True) -> None:
        """Check or uncheck one original label without moving the cursor."""
        if not self._api.set_checked(self._ctx, _uint(index, 0xFFFFFFFF), _flag(checked)):
            raise ValueError("Index outside picker labels")


class _FocusedInput:
    """Mirror the native filter in tests and protect prompts on older libraries."""

    def __init__(self) -> None:
        self._focused = True
        self._paste_cutoff = -1
        self._buttons: set[str] = set()

    def filter(self, event: Event, events: _Events) -> Optional[Event]:
        if isinstance(event, FocusEvent):
            if self._focused != event.focused:
                # A typed focus change can interrupt a raw paste between
                # feed() calls. Only reject one started while focused.
                if events.started is not None and events.started >= self._paste_cutoff:
                    event = events.interrupt(event)
                self._paste_cutoff = next(_input_order)
                self._buttons.clear()
            self._focused = event.focused
            return event
        if not self._focused:
            return None
        if isinstance(event, PasteEvent) and getattr(event, "_started", self._paste_cutoff) < self._paste_cutoff:
            return None
        if isinstance(event, MouseEvent):
            if event.button in ("left", "middle", "right"):
                if event.kind == "press":
                    self._buttons.add(event.button)
                elif event.button not in self._buttons:
                    return None
                elif event.kind == "release":
                    self._buttons.remove(event.button)
            elif event.button == "none" and event.kind in ("move", "release"):
                if event.kind == "release" and not self._buttons:
                    return None
                self._buttons.clear()
        return event


def _run_pick(picker: _Picker, controlling_tty: bool, inline_rows: int, mode: Optional[_Mode],
              handle_signals: Union[bool, Literal["cli"]], library: _Library) -> bool:
    if not picker.count:
        raise ValueError("Expected at least one label")
    chosen = False
    foreground = _FocusedInput()

    def update(event: Event) -> Action:
        nonlocal chosen
        received = foreground.filter(event, app._events)
        if received is None:
            return Action.IGNORE
        event = received
        # Allow one copied line, including its terminator. Pass invalid input
        # through to the widget so Enter cannot confirm a stale selection.
        if isinstance(event, PasteEvent) and event.data.endswith((b"\r", b"\n")):
            line = event.data[:-2] if event.data.endswith(b"\r\n") else event.data[:-1]
            if line:
                event = PasteEvent(line, event.truncated)
        result = picker.handle(event)
        if result in (Choice.CHOSEN, Choice.CANCELLED):
            chosen = result is Choice.CHOSEN
            return Action.QUIT
        return Action.IGNORE if result is Choice.IGNORED else Action.REDRAW

    def draw(ui: Tidal) -> None:
        picker.draw(ui, focused=foreground._focused)

    # Only the native reader can retire a split paste opener and adjacent
    # Enter on a Win32 focus record. ABI 1 gained picker_confirmation just
    # after the focus flag. Keep the Python filter for earlier libraries.
    native_guard = hasattr(picker._lib, "tidal_picker_confirmation")
    with App(mouse=inline_rows == 0, controlling_tty=controlling_tty, inline_rows=inline_rows,
             mode=mode, max_paste_bytes=_QUERY_BYTES + 2, focused_input=native_guard,
             handle_signals=handle_signals, library=library) as app:
        app.run(draw, update)
    if app.termination_signal is not None:
        raise SystemExit(128 + app.termination_signal)
    return chosen


def pick(labels: Iterable[str], *, controlling_tty: bool = False, inline_rows: int = 0,
         mode: Optional[_Mode] = None, handle_signals: Union[bool, Literal["cli"]] = False,
         library: _Library = None) -> Optional[int]:
    """Search a nonempty list and return the original zero-based index.

    Enter confirms. Esc, Ctrl+C or EOF returns None. Terminal failures raise
    OSError. Set controlling_tty=True to leave stdin and stdout free for pipes.
    Input is ignored between reported focus loss and regain. Ctrl+C still exits.
    Inline rows disable the mouse and require Linux or macOS. Signal handling
    follows App. In "cli" mode an isolated Ctrl+C after 500 ms of silence
    in an unfinished paste also cancels. With True or "cli", handled SIGTERM
    and SIGHUP raise SystemExit(128 + signum) after terminal restoration.
    """
    with Picker(labels, library=library) as picker:
        if _run_pick(picker, controlling_tty, inline_rows, mode, handle_signals, library):
            return picker.selected
        return None


def pick_many(labels: Iterable[str], *, controlling_tty: bool = False, inline_rows: int = 0,
              mode: Optional[_Mode] = None, handle_signals: Union[bool, Literal["cli"]] = False,
              library: _Library = None) -> Optional[tuple[int, ...]]:
    """Return checked zero-based indices in input order, or None on cancellation.

    Tab toggles and advances. Enter confirms all checks, including hidden
    ones, or selects the current row if none are checked in search. With
    a matching library F3 opens checked rows, F2 removes or restores one,
    and Esc returns to search. Input, terminal options and signal handling
    are the same as for pick().
    """
    with MultiPicker(labels, library=library) as picker:
        if hasattr(picker._lib, "tidal_picker_set_review_enabled"):
            picker.set_review_enabled(True)
        if _run_pick(picker, controlling_tty, inline_rows, mode, handle_signals, library):
            return picker.checked
        return None


@dataclass(frozen=True)
class Command:
    title: str
    shortcut: str = ""
    disabled: str = ""
    aliases: tuple[str, ...] = ()


class CommandPalette(_Filter):
    """Search command titles and aliases. The host decides what to execute."""

    def __init__(self, commands: Iterable[Command], *, library: _Library = None) -> None:
        data = bytearray()
        aliases = 0
        for index, command in enumerate(commands):
            if index >= 8192:
                raise ValueError("Too many commands")
            if not isinstance(command, Command) or isinstance(command.aliases, str):
                raise TypeError("Expected Command objects with a collection of aliases")
            _field(data, command.title, _MAX, required=True)
            _field(data, command.shortcut, _MAX)
            _field(data, command.disabled, _MAX)
            for alias in command.aliases:
                aliases += 1
                if aliases > 65536:
                    raise ValueError("Too many command aliases")
                _field(data, alias, _MAX, required=True)
            _field(data, "", _MAX)
        self._open(library, "palette", bytes(data))

    def draw(self, ui: Tidal, x: int = 0, y: int = 0, width: Optional[int] = None,
             height: Optional[int] = None, *, theme: Optional[Theme] = None) -> None:
        self._draw(ui, _area(ui, x, y, width, height), theme)


@lru_cache(maxsize=4)
def _search_api(lib: C.CDLL) -> C.CDLL:
    u, p, b = C.c_uint32, C.c_void_p, C.c_char_p
    try:
        lib.tidal_find.argtypes, lib.tidal_find.restype = (b, u, b, u, p), u
        lib.tidal_filter.argtypes, lib.tidal_filter.restype = (p, u, p, u, b, u, p, u), u
        if hasattr(lib, "tidal_excerpt"):
            lib.tidal_excerpt.argtypes, lib.tidal_excerpt.restype = (b, u, u, u, u, p), u
        if hasattr(lib, "tidal_draw_excerpt"):
            lib.tidal_draw_excerpt.argtypes = (p, p, b, u, u, u, p, p, p)
            lib.tidal_draw_excerpt.restype = u
        if hasattr(lib, "tidal_filter_from"):
            lib.tidal_filter_from.argtypes = (p, u, p, u, u, b, u, p, u)
            lib.tidal_filter_from.restype = u
    except AttributeError as err:
        raise NotImplementedError("Rebuild Tidal for Unicode filtering") from err
    return lib


def find(label: Union[str, bytes], query: Union[str, bytes], *,
         library: _Library = None) -> Optional[tuple[int, int]]:
    """Return the first simple case-insensitive match as a half-open UTF-8 byte span."""
    data, needle = _encode(label, 64 * _MAX), _encode(query, 512)
    span = (C.c_uint32 * 2)()
    found = _search_api(_library(library)).tidal_find(data, len(data), needle, len(needle), span)
    if found == 0xFFFFFFFF:
        raise ValueError("Expected a valid UTF-8 query")
    return (span[0], span[1]) if found else None


@dataclass(frozen=True)
class SearchExcerpt:
    """One row around a search hit. All ranges are half-open.

    start/end and hit_start/hit_end are absolute UTF-8 byte offsets in
    the source. before, match and after are the exact visible substrings.
    highlight_start/highlight_end are row-relative cells including any
    leading marker offset. When no hit cluster fits, a single highlighted
    ellipsis may stand in for the empty match.

    text is a preview with ellipses, ↵ for CRLF, CR or LF and ⇥ for tab.
    A combining mark can join a substituted character or marker in that
    string. Use draw_excerpt() to preserve the reported cell positions.
    """
    start: int
    end: int
    hit_start: int
    hit_end: int
    highlight_start: int
    highlight_end: int
    cells: int
    leading: bool
    trailing: bool
    full_hit: bool
    before: str
    match: str
    after: str
    text: str


def _excerpt_input(text: _Text, hit: tuple[int, int]) -> tuple[bytes, int, int]:
    data = _encode(text)
    if not isinstance(hit, tuple) or len(hit) != 2:
        raise TypeError("Expected a (start, end) byte range")
    return data, _uint(hit[0], len(data)), _uint(hit[1], len(data))


def _read_excerpt(data: bytes, out: _Words) -> SearchExcerpt:
    start, end, hit_start, hit_end, left, right, cells, leading, trailing, full = out
    before = data[start:hit_start].decode("utf-8")
    match = data[hit_start:hit_end].decode("utf-8")
    after = data[hit_end:end].decode("utf-8")
    line = (before + match + after).replace("\r\n", "↵").replace("\r", "↵").replace("\n", "↵").replace("\t", "⇥")
    preview = ("…" if leading else "") + line + ("…" if trailing else "")
    return SearchExcerpt(start, end, hit_start, hit_end, left, right, cells, bool(leading),
                         bool(trailing), bool(full), before, match, after, preview)


def excerpt(text: _Text, hit: tuple[int, int], limit: int, *, library: _Library = None) -> SearchExcerpt:
    """Fit a nonempty find() byte range into 0..8192 cells of context.

    Supply valid UTF-8 up to 1 MiB. Expand the hit to whole graphemes
    and display glyphs, prioritizing the hit over omission markers.
    """
    data, start, end = _excerpt_input(text, hit)
    lib = _search_api(_library(library))
    if not hasattr(lib, "tidal_excerpt"):
        raise NotImplementedError("Rebuild Tidal for search excerpts")
    out = (C.c_uint32 * 10)()
    if not lib.tidal_excerpt(data, len(data), start, end, _uint(limit, 8192), out):
        raise ValueError("Expected valid UTF-8 text and a nonempty hit on UTF-8 boundaries")
    return _read_excerpt(data, out)


def _append_label(data: bytearray, offsets: _Indices, label: _Text) -> None:
    if len(offsets) > _MAX:
        raise ValueError("FilterIndex accepts at most 1,048,576 labels")
    raw = _encode(label, 64 * _MAX)
    end = len(data) + len(raw)
    if end > 64 * _MAX:
        raise ValueError("FilterIndex labels exceed 64 MiB")
    offsets.append(end)
    try:
        data.extend(raw)
    except (MemoryError, BufferError):
        offsets.pop()
        raise


class FilterIndex:
    """Pack labels once and filter them in source order on the creating thread."""
    __slots__ = ("_lib", "_owner", "_packed", "_scratch")

    def __init__(self, labels: Iterable[Union[str, bytes]] = (), *, library: _Library = None) -> None:
        if array("I").itemsize != 4:
            raise RuntimeError("FilterIndex requires 32-bit unsigned int")
        self._owner = threading.current_thread()
        self._lib = _search_api(_library(library))
        self.rebuild(labels)

    def __reduce_ex__(self, protocol: SupportsIndex) -> NoReturn:
        raise TypeError("Build a separate FilterIndex for an independent copy")

    def _check(self) -> None:
        # ctypes releases the GIL while the library borrows our packed arrays.
        if threading.current_thread() is not self._owner:
            raise RuntimeError("Use FilterIndex only on its creating thread")

    def __len__(self) -> int:
        self._check()
        return len(self._packed[1]) - 1

    def append(self, label: Union[str, bytes]) -> int:
        """Append one label and return its original zero-based row number."""
        self._check()
        data, offsets = self._packed
        _append_label(data, offsets, label)
        return len(self) - 1

    def clear(self) -> None:
        self.rebuild(())

    def rebuild(self, labels: Iterable[Union[str, bytes]]) -> None:
        """Replace all rows after successfully packing the iterable."""
        self._check()
        if isinstance(labels, (str, bytes, bytearray)):
            raise TypeError("Expected an iterable of labels")
        data, offsets = bytearray(), array("I", [0])
        for label in labels:
            _append_label(data, offsets, label)
        self._packed, self._scratch = (data, offsets), array("I")

    def filter(self, query: Union[str, bytes], *, first: int = 0) -> _Indices:
        """Return independent original row numbers for matches in [first, len(self))."""
        scratch, total = self._filter(query, first, _MAX)
        return scratch[:total]

    def filter_into(self, query: Union[str, bytes], rows: _Indices, *, first: int = 0) -> int:
        """Write matching row numbers from first into an array('I'). Return the total,
        even when truncated. Leave unused entries untouched. An empty array counts only.
        """
        if type(rows) is not array or rows.typecode != "I":
            raise TypeError("Expected an array('I') for matching rows")
        # Pin the output length, but keep foreign writes private while ctypes
        # releases the GIL. Only copy the matching prefix after validation.
        with memoryview(rows) as out:
            scratch, total = self._filter(query, first, len(out))
            written = min(total, len(out))
            with memoryview(scratch) as matches:
                out[:written] = matches[:written]
            return total

    def _filter(self, query: Union[str, bytes], first: int, limit: int) -> tuple[_Indices, int]:
        self._check()
        needle = _encode(query, 512)
        data, offsets = self._packed
        count = len(offsets) - 1
        remaining = count - _uint(first, count)
        if first:
            search = getattr(self._lib, "tidal_filter_from", None)
            if search is None:
                raise NotImplementedError("Rebuild Tidal for incremental filtering with first > 0")
        else:
            search = self._lib.tidal_filter
        bounds = (count, first) if first else (count,)
        capacity = min(remaining, limit)
        scratch = self._scratch
        if capacity > len(scratch):
            size = min(_MAX, max(capacity, 2 * len(scratch)))
            self._scratch = scratch = array("I", [0]) * size
        # Scope buffer exports to the call. Retaining an error traceback must
        # not keep the label storage pinned against later append operations.
        total = search(
            C.byref(C.c_char.from_buffer(data)) if data else None, len(data),
            C.byref(C.c_uint32.from_buffer(offsets)), *bounds,
            needle, len(needle), C.byref(C.c_uint32.from_buffer(scratch)) if capacity else None,
            capacity)
        if total > remaining:
            raise ValueError("Expected a valid UTF-8 query")
        return scratch, total


_GridOrder = Literal["ascending", "descending"]
_GridText = Union[str, bytes]
_GRID_ORDERS: tuple[Optional[_GridOrder], ...] = (None, "ascending", "descending")


@dataclass(frozen=True)
class GridState:
    """Active cell, half-open selection and applied sort. An empty grid has no selection."""
    rows: int
    columns: int
    frozen: int
    row: int
    column: int
    row_start: int
    row_end: int
    column_start: int
    column_end: int
    sort_column: Optional[int]
    order: Optional[_GridOrder]
    dragging: bool

    @property
    def selection(self) -> tuple[range, range]:
        return range(self.row_start, self.row_end), range(self.column_start, self.column_end)


@dataclass(frozen=True)
class GridEffect:
    """Activate identifies a cell. Sort requests an order. Resized reports the new width."""
    kind: Literal["ignored", "handled", "changed", "activate", "sort", "resized"]
    row: Optional[int] = None
    column: Optional[int] = None
    order: Optional[_GridOrder] = None
    width: Optional[int] = None


class GridSpan(NamedTuple):
    column: int
    x: int
    width: int
    separator: Optional[int]


@dataclass(frozen=True)
class GridFrame:
    """Visible geometry in absolute cells. The last visible row is end - 1."""
    first: int
    end: int
    frozen: int
    header: GridRect
    body: GridRect
    track: GridRect
    thumb: GridRect
    spans: tuple[GridSpan, ...]

    @property
    def rows(self) -> range:
        return range(self.first, self.end)

    @property
    def _label_count(self) -> int:
        return len(self.spans) * (self.header.height + len(self.rows))


_PaintSurface = tuple[weakref.ReferenceType[Tidal], object]


def _stale_surface(surface: Optional[_PaintSurface]) -> bool:
    if surface is None:  # Preserve keyboard-only grid batches before the first paint.
        return False
    ref, token = surface
    ui = ref()
    return ui is None or not ui._cleanup.alive or ui._size_token is not token


class DataGrid(_Owned):
    """Native virtual grid. Keep your records and sort order in Python."""
    __slots__ = ("_api", "_columns", "_busy", "_data", "_offsets", "_surface")

    def __init__(self, rows: int, widths: Sequence[int], *, frozen: int = 0,
                 library: _Library = None) -> None:
        if hasattr(self, "_cleanup"):
            raise RuntimeError("DataGrid is already initialized")
        self._columns = len(widths)
        if not 1 <= self._columns <= 256 or isinstance(widths, (str, bytes, bytearray)):
            raise ValueError("Expected 1..256 column widths")
        sizes = (C.c_uint32 * self._columns)(*(_uint(widths[i], 8192) for i in range(self._columns)))
        if not all(sizes):
            raise ValueError("Column widths must be in 1..8192")
        self._busy = False
        self._surface: Optional[_PaintSurface] = None
        self._data = bytearray()
        self._offsets = (C.c_uint32 * 1)()
        self._lib = _library(library)
        self._api = _widget_api(self._lib, "grid")
        handle = self._api.create(_uint(rows, 0xFFFFFFFF), sizes, self._columns,
                                  _uint(frozen, self._columns))
        if not handle:
            raise MemoryError("DataGrid allocation failed")
        self._adopt(handle, self._api.destroy)

    def _idle(self) -> int:
        if self._busy:
            raise RuntimeError("Cannot change DataGrid during drawing")
        return self._ctx

    def close(self) -> None:
        if self._cleanup.alive:
            self._idle()
            super().close()
            del self._data, self._offsets

    @property
    def state(self) -> GridState:
        words = (C.c_uint32 * 12)()
        if not self._api.get_state(self._ctx, words):
            raise RuntimeError("Cannot read DataGrid state")
        order = _GRID_ORDERS[words[10]]
        return GridState(words[0], words[1], words[2], words[3], words[4],
                         words[5], words[6], words[7], words[8],
                         words[9] if order else None, order, bool(words[11]))

    @property
    def cursor_bounds(self) -> Optional[GridRect]:
        """Absolute cells of the current cursor in the last committed layout.

        None while drawing, after invalidation or resize, or outside the visible
        cells. This checks geometry only. Older libraries raise NotImplementedError.
        """
        rect = (C.c_uint32 * 4)()
        if not self._api.cursor_bounds(self._ctx, rect) or _stale_surface(self._surface):
            return None
        return GridRect(*rect)

    def width(self, column: int) -> int:
        """Configured width, excluding the separator and before clipping."""
        return cast(int, self._api.width(self._ctx, _uint(column, self._columns - 1)))

    def set_width(self, column: int, width: int) -> None:
        if not self._api.set_width(self._idle(), _uint(column), _uint(width, 8192)):
            raise ValueError("Invalid grid column or width")

    def set_rows(self, rows: int) -> None:
        """Invalidate pointer targets after replacing records, even at the same size."""
        if not self._api.set_rows(self._idle(), _uint(rows, 0xFFFFFFFF)):
            raise ValueError("Invalid grid row count")

    def append_rows(self, additional: int) -> None:
        """Grow a stable row prefix without interrupting selection or drags. Redraw for new rows."""
        if not self._api.append_rows(self._idle(), _uint(additional, 0xFFFFFFFF)):
            raise ValueError("Grid row count would exceed 4294967295")

    def cancel_drag(self) -> bool:
        """Roll back an active drag on lost pointer capture. True requests a redraw."""
        return bool(self._api.cancel_drag(self._idle()))

    def freeze(self, columns: int) -> None:
        if not self._api.freeze(self._idle(), _uint(columns, self._columns)):
            raise ValueError("Invalid frozen column count")

    def select(self, row: int, column: int, *, extend: bool = False) -> None:
        if not self._api.select(self._idle(), _uint(row, 0xFFFFFFFF), _uint(column), _flag(extend)):
            raise ValueError("Cell outside the grid")

    def set_sort(self, column: Optional[int] = None, order: Optional[_GridOrder] = None) -> None:
        """Mark an applied sort (ascending by default). Call without arguments to clear."""
        if column is None:
            if order is not None:
                raise ValueError("A sort order requires a column")
            column = 0
        elif order is None:
            order = "ascending"
        if order is not None and (type(order) is not str or order not in _GRID_ORDERS):
            raise ValueError("Expected 'ascending' or 'descending'")
        if not self._api.set_sort(self._idle(), _uint(column), _GRID_ORDERS.index(order)):
            raise ValueError("Invalid grid sort column")

    def handle(self, event: Event) -> GridEffect:
        """Route focused keys and absolute mouse events, including drag releases."""
        data = _EVENT.pack(4, 0, 0, 0, 0, 0) if isinstance(event, PasteEvent) else _event_words(event)
        targets_cell = isinstance(event, MouseEvent) or (isinstance(event, KeyEvent) and event.code == "enter")
        if targets_cell and _stale_surface(self._surface):
            # Lost capture. Roll back a drag without acting on stale coordinates.
            data = _event_words(FocusEvent(False))
        words = (C.c_uint32 * 6).from_buffer_copy(data)
        out = (C.c_uint32 * 3)()
        kind = self._api.event(self._idle(), words, out)
        row, column, value = out
        if kind < 3:
            return GridEffect(("ignored", "handled", "changed")[kind])
        if kind == 3:
            return GridEffect("activate", row, column)
        if kind == 4:
            return GridEffect("sort", column=column, order=_GRID_ORDERS[value])
        if kind == 5:
            return GridEffect("resized", column=column, width=value)
        raise ValueError("Invalid grid event")

    @contextmanager
    def _frame(self, ui: Tidal, area: tuple[int, int, int, int],
               paint: Optional[tuple[Optional[_Words], int, Optional[_Words]]] = None) -> Iterator[GridFrame]:
        self._check_screen(ui)
        identity = ui._cleanup, ui._revision
        rect = (C.c_uint32 * 4)(*area)
        words = (C.c_uint32 * 21)()  # Five scalars, then four host-endian rectangles.
        spans = (C.c_uint32 * 4 * self._columns)()
        if self._surface is not None and self._surface[1] is not ui._size_token:
            self.handle(FocusEvent(False))  # Same rectangle on a new surface still loses capture.
        if not self._api.begin(self._idle(), ui._ctx, rect, words, spans, self._columns):
            raise ValueError("Invalid grid layout")
        ticket, first, end, count, frozen = words[:5]
        visible = tuple(GridSpan(col, x, w, None if sep == 0xFFFFFFFF else sep)
                        for col, x, w, sep in spans[:count])
        header, body, track, thumb = (GridRect(*words[i:i + 4]) for i in range(5, 21, 4))
        frame = GridFrame(first, end, frozen, header, body, track, thumb, visible)
        self._busy = True
        try:
            yield frame
            # Recheck ownership and liveness after arbitrary Python callbacks.
            self._check_screen(ui)
            if identity != (ui._cleanup, ui._revision):
                raise RuntimeError("Surface changed during grid drawing")
            if paint is None:
                ok = self._api.commit(self._ctx, ticket)
            else:
                n = frame._label_count
                length = self._offsets[n]
                ok = self._api.paint(self._ctx, ui._ctx, ticket,
                                     C.byref(C.c_char.from_buffer(self._data)) if length else None,
                                     length, self._offsets, n, *paint)
            if not ok:
                raise RuntimeError("Cannot publish grid layout")
            if self._surface is None or self._surface[1] is not ui._size_token:
                self._surface = weakref.ref(ui), ui._size_token
        finally:
            self._busy = False

    def layout(self, ui: Tidal, x: int = 0, y: int = 0, width: Optional[int] = None,
               height: Optional[int] = None) -> ContextManager[GridFrame]:
        """Paint your own cells in a with block. Only normal exit enables hit testing."""
        return self._frame(ui, _area(ui, x, y, width, height))

    def draw(self, ui: Tidal, headers: Sequence[_GridText], cell: Callable[[int, int], _GridText],
             x: int = 0, y: int = 0, width: Optional[int] = None, height: Optional[int] = None, *,
             alignments: Optional[Sequence[Literal["left", "center", "right"]]] = None,
             focused: bool = True, theme: Optional[Theme] = None) -> GridFrame:
        """Batch visible labels in row-major order. Indices refer to the current record order."""
        if not callable(cell):
            raise TypeError("Expected a cell(row, column) function")
        if isinstance(headers, (str, bytes, bytearray)) or len(headers) != self._columns:
            raise ValueError("Expected one header per grid column")
        align = None
        if alignments is not None:
            if len(alignments) != self._columns:
                raise ValueError("Expected one alignment per grid column")
            try:
                align = (C.c_uint32 * self._columns)(
                    *(_ALIGNMENTS.index(alignments[i]) for i in range(self._columns)))
            except ValueError:
                raise ValueError("Expected 'left', 'center' or 'right' for each column") from None
        paint = align, _flag(focused), _colors(theme)
        with self._frame(ui, _area(ui, x, y, width, height), paint) as frame:
            count = frame._label_count
            if count >= len(self._offsets):
                capacity = min(_MAX + 1, max(count + 1, 2 * len(self._offsets)))
                self._offsets = (C.c_uint32 * capacity)()
            # Reuse both high-water buffers. Only the populated prefix crosses the ABI.
            offset = index = 0

            def add(value: _Text) -> None:
                nonlocal offset, index
                raw = _encode(value, 16 * _MAX)
                end = offset + len(raw)
                if end > 16 * _MAX:
                    raise ValueError("Visible grid labels exceed 16 MiB")
                self._data[offset:end] = raw
                index += 1
                self._offsets[index] = offset = end

            if frame.header.height:
                for span in frame.spans:
                    add(headers[span.column])
            for row in frame.rows:
                for span in frame.spans:
                    add(cell(row, span.column))
        return frame


class VirtualList:
    """Fixed-height rows backed by a caller-owned data source. No row cache."""

    def __init__(self, length: int) -> None:
        self._index = self._first = 0
        self._area = (0, 0, 0, 0)
        self._surface: Optional[_PaintSurface] = None
        self._in_label = False
        self._painted: Optional[range] = None
        self._activation_ready = False
        self.set_length(length)

    def set_length(self, length: int) -> None:
        """Clamp selection. Also call after reordering to invalidate old mouse hits."""
        self._length = _uint(length, sys.maxsize)
        self._painted = None
        self.select(self._index)

    @property
    def selected(self) -> Optional[int]:
        return self._index if self._length else None

    @property
    def activation_index(self) -> Optional[int]:
        """Row for Enter or another action. Check the query is valid separately.

        A usable viewport permits keyboard selection across filter changes.
        A stale click, a resize or a closed surface blocks activation until redraw.
        """
        return self.selected if self._activation_ready and not _stale_surface(self._surface) else None

    @property
    def visible(self) -> range:
        return range(self._first, min(self._length, self._first + self._area[3]))

    def select(self, index: int) -> bool:
        """Clamp and scroll just enough to reveal index. Return whether it moved."""
        old = self._index
        self._index = min(_uint(index, sys.maxsize), max(0, self._length - 1))
        height = self._area[3]
        self._first = min(self._first, self._index, max(0, self._length - height))
        if height:
            self._first = max(self._first, self._index + 1 - height)
        if self._in_label and old != self._index:
            self._painted = None  # A callback moved the cursor during this frame.
        return old != self._index

    def handle(self, event: Event) -> bool:
        """Move selection only. The application decides how to activate a row."""
        if not isinstance(event, (KeyEvent, MouseEvent)) or event.alt or event.ctrl or event.shift:
            return False
        x, y, w, h = self._area
        i = self._index
        if isinstance(event, KeyEvent):
            page = max(1, h)
            target = {"up": i - 1, "down": i + 1, "home": 0, "end": self._length,
                      "page_up": i - page, "page_down": i + page}.get(event.code)
        elif event.kind == "press" and x <= event.x < x + w and y <= event.y < y + h:
            if self._painted is None or _stale_surface(self._surface):
                if event.button == "left":
                    self._activation_ready = False
                return False
            if not self._painted:
                return False
            target = {"wheel_up": i - 3, "wheel_down": i + 3}.get(event.button)
            if event.button == "left" and event.y - y < len(self._painted):
                target = self._painted[event.y - y]
        else:
            return False
        return target is not None and self.select(max(0, min(target, self._length)))

    def draw(self, ui: Tidal, label: Callable[[int], _Text], x: int = 0, y: int = 0,
             width: Optional[int] = None, height: Optional[int] = None, *, focused: bool = True,
             theme: Optional[Theme] = Theme()) -> None:
        """Draw bounded single-line previews. Request only visible records.

        Labels may exceed the Tidal.text size limit. Only a prefix large enough
        for the available columns is encoded. Use absolute screen coordinates.
        """
        if self._in_label:
            self._painted = None
            raise RuntimeError("Cannot redraw VirtualList during a label callback")
        # Don't expose a partial frame if validation or a label callback fails.
        self._activation_ready = False
        self._painted = painting = range(0)
        x, y, w, h = _area(ui, x, y, width, height)
        revision = ui._revision
        _flag(focused)
        if theme is None:
            theme = Theme()
        if not isinstance(theme, Theme):
            raise TypeError("Expected a Theme")
        self._area = (x, y, w, h if w else 0)
        self.select(self._index)
        visible = self.visible
        ui.fill(x, y, w, h, fg=theme.fg, bg=theme.bg)
        # As in Picker, prioritize the label over the marker on narrow rows.
        pad = 2 if w >= 4 else 0
        for offset, index in enumerate(visible):
            active = index == self.selected
            fg, bg = (theme.accent, theme.selected) if active else (theme.fg, theme.bg)
            attrs = 0
            if active:
                attrs = Attr.BOLD | (Attr.REVERSE if focused else Attr.UNDERLINE)
                ui.fill(x, y + offset, w, 1, fg=fg, bg=bg, attrs=attrs)
                if pad:
                    ui.text(x, y + offset, ">", fg=fg, bg=bg, attrs=attrs)
            self._in_label = True
            try:
                value = label(index)
            finally:
                self._in_label = False
            # A callback can replace the records or resize the screen mid-draw.
            if self._painted is not painting or ui._revision != revision:
                self._painted = None
                self._activation_ready = False
                return
            # src/unicode.zig bounds one glyph to 10 scalars / 40 bytes.
            # Include one more glyph for lookahead. Native text still clips
            # to cells, so a byte cut in the invisible tail cannot be shown.
            if type(value) is str:
                value = value[:(w - pad + 1) * 10]
            elif type(value) is bytes:
                value = value[:(w - pad + 1) * 40]
            used = ui.text(x + pad, y + offset, value, max_width=w - pad, fg=fg, bg=bg, attrs=attrs)
            if not used and value and w == 1:
                ui.text(x, y + offset, "…", fg=fg, bg=bg, attrs=attrs)
        if self._surface is None or self._surface[1] is not ui._size_token:
            self._surface = weakref.ref(ui), ui._size_token
        self._painted = visible
        self._activation_ready = bool(w and h)


class TestScreen:
    """Drive App callbacks with a manual clock. Feed raw VT or typed events.

    With max_redraw_fps, events still return their handler's action.
    Call advance() to present a pending redraw at its deadline.
    As in App, on_tick runs before the first draw and on regaining focus.
    Use tick() for subsequent intervals. Pass physical dimensions to the
    constructor and resize(). Positive inline_rows caps the prompt height,
    uses relative output and ignores mouse reports. As in App, mouse=True
    requires full screen. Full-screen tests accept injected mouse events
    regardless of whether terminal mouse reporting was requested.
    """

    __test__ = False  # Do not let test runners collect the harness itself.

    def __init__(self, width: int, height: int, draw: _Draw, on_event: _OnEvent, *,
                 on_tick: Optional[_Callback] = None, on_wake: Optional[_Callback] = None,
                 mode: _Mode = Mode.RGB, max_paste_bytes: int = 65536, quit_on_ctrl_c: bool = True,
                 focused_input: bool = False, reduced_motion: bool = False, inline_rows: int = 0,
                 mouse: bool = False, max_redraw_fps: int = 0, library: _Library = None) -> None:
        _callbacks(draw, on_event, on_tick, on_wake)
        self._rows = _uint(inline_rows, 8192)
        if _flag(mouse) and self._rows:
            raise ValueError("Inline sessions do not support mouse input")
        self._physical_height = height
        self._draw_failed = False
        self._reduced = bool(_flag(reduced_motion))
        cap = _uint(max_redraw_fps, 240)
        self._interval_ns = (1_000_000_000 + cap - 1) // cap if cap else 0
        self._earliest_ns = 0
        self._pending_draw = False
        self._clock_ns = self._due_ns = 0
        self._fps: Optional[int] = None
        self._quit_on_ctrl_c = _flag(quit_on_ctrl_c)
        self._foreground = _FocusedInput() if _flag(focused_input) else None
        self._draw, self._event, self._tick, self._wake = draw, on_event, on_tick, on_wake
        self._decoder = Decoder(max_paste_bytes=max_paste_bytes, library=library)
        if self._rows:
            # Ignore mouse reports before they can suppress an adjacent Enter.
            # Older libraries ignore TIDAL_INLINE_INPUT. _dispatch also filters
            # typed mouse events and reports from those older decoders.
            decoder = self._decoder
            decoder._lib.tidal_parser_step(decoder._state, 259, decoder._out)
        self._ui = Tidal(width, self._viewport_height(height), mode=mode, library=library)
        self._done = False
        self._focused = True
        try:
            self._restart()
        except BaseException:
            self.close()
            raise

    def __reduce_ex__(self, protocol: SupportsIndex) -> NoReturn:
        raise TypeError("Test screens cannot be copied or serialized")

    def __enter__(self) -> "TestScreen":
        self._ui._ctx
        return self

    def __exit__(self, *exc: object) -> None:
        self.close()

    def close(self) -> None:
        self._ui.close()
        self._fps = None

    @property
    def done(self) -> bool:
        return self._done

    def _check(self) -> None:
        self._ui._ctx
        if self._done:
            raise RuntimeError("The test app has quit")

    @property
    def requested_fps(self) -> Optional[int]:
        """Fastest request from the latest draw, or None when idle."""
        return self._fps

    def _frame_info(self) -> FrameInfo:
        return FrameInfo(self._clock_ns / 1_000_000_000, self._focused, self._reduced)

    def _request_frame(self, fps: int) -> bool:
        if self._reduced or not self._focused:
            return False
        if self._fps is None or fps > self._fps:
            self._fps = fps
            self._due_ns = self._clock_ns + (1_000_000_000 + fps - 1) // fps
        return True

    def advance(self, seconds: float) -> Action:
        """Advance by seconds, drawing at most one due frame. Ticks remain manual."""
        self._check()
        seconds = _number(seconds, 0, sys.float_info.max)
        whole = int(seconds)
        delta = whole * 1_000_000_000 + round((seconds - whole) * 1_000_000_000)
        if self._clock_ns + delta > int(sys.float_info.max) * 1_000_000_000:
            raise ValueError("Frame clock overflow")
        self._clock_ns += delta
        requested = self._fps is not None and self._clock_ns >= self._due_ns
        if (requested or self._pending_draw) and self._clock_ns >= self._earliest_ns:
            return self._apply(Action.REDRAW)
        return Action.IGNORE

    def _apply(self, action: Action, *, force: bool = False) -> Action:
        if action is Action.QUIT:
            self._pending_draw = False
            self._fps = None
            self._done = True
        elif action is Action.REDRAW:
            if not force and self._clock_ns < self._earliest_ns:
                # Return the handler's request now. A single future draw
                # will see the latest model, even if no more input arrives.
                self._pending_draw = True
                return action
            self._pending_draw = False
            self._fps = None
            try:
                _paint(self._draw, self._ui, self)
            except BaseException:
                self._fps = None
                self._draw_failed = True
                raise
            self._draw_failed = False
            self._earliest_ns = self._clock_ns + self._interval_ns
        return action

    def _restart(self) -> Action:
        # Startup and refocus already require a frame, even for an ignored tick.
        if self._tick is not None and _action(self._tick()) is Action.QUIT:
            return self._apply(Action.QUIT)
        return self._apply(Action.REDRAW, force=True)

    def _dispatch(self, events: Iterable[Event]) -> Action:
        # Like App, coalesce a burst of input into a single completed draw.
        result = Action.IGNORE
        paused = not self._focused
        focus_changed = False
        interrupt = KeyEvent("char", "c", ctrl=True)
        for event in events:
            if self._rows and isinstance(event, MouseEvent):
                continue  # Inline prompts have no absolute mouse origin.
            if self._quit_on_ctrl_c and event == interrupt:
                return self._apply(Action.QUIT)
            if self._foreground is not None:
                received = self._foreground.filter(event, self._decoder._events)
                if received is None:
                    continue
                event = received
            if isinstance(event, FocusEvent):
                if self._focused != event.focused:
                    focus_changed = True
                    decoder = self._decoder
                    # Keep 258 for libraries predating TIDAL_RETIRE_FOCUS.
                    decoder.retire_pointer()
                    if self._foreground is not None:
                        decoder._lib.tidal_parser_step(decoder._state, 260, decoder._out)
                self._focused = event.focused
                if self._focused:
                    self._ui.invalidate()
                else:
                    paused = True
                result = Action.REDRAW
            action = _action(self._event(event))
            if action is Action.QUIT:
                return self._apply(action)
            if action is Action.REDRAW:
                result = action
        return self._restart() if paused and self._focused else self._apply(result, force=focus_changed)

    def send(self, event: Event) -> Action:
        self._check()
        if isinstance(event, PasteEvent):
            if type(event.data) is not bytes or type(event.truncated) is not bool:
                raise TypeError("Expected pasted bytes and a bool truncation flag")
            limit = self._decoder._events.limit
            if len(event.data) > limit:
                event = _paste_event(event.data[:limit], True, getattr(event, "_started", None))
        else:
            _event_words(event)  # Validate hand-built events before calling application code.
        return self._dispatch((event,))

    def feed(self, data: Union[bytes, bytearray]) -> Action:
        self._check()
        # Validate the entire read before updating the parser's input targets.
        events = self._decoder.iter_feed(data)
        if not data:
            return self._dispatch(events)
        return self._dispatch(self._read(events))

    def _read(self, events: Iterator[Event]) -> Iterator[Event]:
        decoder = self._decoder
        begin = getattr(decoder._lib, "tidal_parser_begin_read", None)
        if begin is not None and not begin(decoder._state, self._ui._ctx):
            raise RuntimeError("Tidal input read failed")
        # A Tab or click can change the owner before a split paste opener.
        # Remember that owner before the coalesced redraw can change targets.
        yield from events
        end = getattr(decoder._lib, "tidal_parser_end_read", None)
        if end is not None and self._ui._cleanup.alive and not end(decoder._state, self._ui._ctx):
            raise RuntimeError("Tidal input read failed")

    def timeout(self) -> Action:
        """Resolve a pending Escape or incomplete key sequence."""
        self._check()
        return self._dispatch(self._decoder.timeout())

    def tick(self) -> Action:
        """Run one additional tick while focused, without waiting."""
        self._check()
        if self._tick is None:
            raise RuntimeError("Supply on_tick to enable manual ticks")
        return self._apply(_action(self._tick())) if self._focused else Action.IGNORE

    def wake(self) -> Action:
        """Deliver one worker notification synchronously, even while unfocused."""
        self._check()
        if self._wake is None:
            raise RuntimeError("Supply on_wake to enable manual wakes")
        return self._apply(_action(self._wake()))

    def _viewport_height(self, height: int) -> int:
        return min(_uint(height, 8192), self._rows) if self._rows else height

    def resize(self, width: int, height: int) -> None:
        self._check()
        rows = self._viewport_height(height)
        previous = self._ui.width, self._ui.height
        self._ui.resize(width, rows)
        if self._rows and previous == (width, rows):
            # A failed draw may have cleared the grid at its new size.
            if height == self._physical_height and not self._draw_failed:
                return
            # Even a resize below the prompt may move its origin.
            self._ui.invalidate()
        self._physical_height = height
        self._decoder.retire_pointer()
        self._apply(Action.REDRAW, force=True)

    def cell_at(self, x: int, y: int) -> Optional[Cell]:
        return self._ui.cell_at(x, y)

    @property
    def text_cursor(self) -> Optional[tuple[int, int]]:
        return self._ui.text_cursor

    def snapshot(self) -> str:
        return self._ui.snapshot()

    def snapshot_svg(self, *, vector_dots: bool = False) -> str:
        """Export the current test frame as SVG without committing output."""
        return self._ui.snapshot_svg(vector_dots=vector_dots)

    def assert_snapshot(self, expected: str) -> None:
        """Compare every row including trailing spaces. Works under python -O."""
        actual = self.snapshot()
        if actual != expected:
            from difflib import unified_diff
            lines = unified_diff(expected.split("\n"), actual.split("\n"),
                                 fromfile="expected", tofile="actual", lineterm="")
            raise AssertionError("\n".join(lines))

    def render(self) -> bytes:
        """Commit a cell diff for an ANSI assertion without writing it."""
        return self._ui.render_inline() if self._rows else self._ui.render()
