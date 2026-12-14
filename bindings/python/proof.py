"""Check localized pixel labels in a terminal or as a build step."""
import argparse
import json
import math
from dataclasses import dataclass
from pathlib import Path
import re
import sys

from tidal import App, Field, PixelSurface, TextMetrics, Tidal
from proof_view import ProofView, INK, PAPER

DEFAULTS = ("København H", "Zürich HB", "Gare de Lyon", "München Hbf", "Zürich Flughafen")
MAX_LABEL_BYTES = 256
MAX_WIDTH = 2048


def valid(text):
    """The Field enforces single-line UTF-8 and length. Labels also need visible text."""
    return bool(text.strip())


@dataclass(frozen=True)
class Label:
    text: str
    metrics: TextMetrics
    x: int
    y: int
    width: int
    height: int

    def fits(self, limit):
        return self.width <= limit and self.metrics.missing == 0


class Sheet:
    """Measure at the requested size. Zoom only after rasterizing the label."""
    def __init__(self, surface, labels, width, size, tracking, bold):
        self.surface = surface
        self.width = width
        self.size = size
        self.tracking = tracking
        self.bold = bold
        self.labels = [self.measure(s) for s in labels]

    @property
    def style(self):
        return dict(size=self.size, tracking=self.tracking, bold=self.bold)

    def measure(self, text):
        m = self.surface.metrics(text, **self.style)
        # Include overhanging ink, the pen advance (even for trailing spaces)
        # and the full em. Round outwards before testing the available width.
        x = -math.floor(min(0, m.left))
        y = -math.floor(min(0, m.top))
        w = x + math.ceil(max(m.advance, m.right))
        h = y + math.ceil(max(self.size, m.bottom))
        return Label(text, m, x, y, w, h)

    def set_weight(self):
        self.bold = not self.bold
        self.labels = [self.measure(label.text) for label in self.labels]

    def report(self):
        def row(label):
            m = label.metrics
            return dict(text=label.text, required=label.width, height=label.height,
                        advance=m.advance, baseline=m.baseline + label.y,
                        ink=[m.left + label.x, m.top + label.y, m.right + label.x, m.bottom + label.y],
                        fallback=m.fallback, missing=m.missing,
                        overflow=max(0, label.width - self.width), fits=label.fits(self.width))
        return dict(width=self.width, **self.style, labels=[row(label) for label in self.labels])

    def paint(self, label, width, spill=None):
        p = self.surface
        p.resize(width, label.height)
        p.clear(PAPER)
        if spill and width > self.width:
            # A contrasting strip makes the cut visible even through a glyph.
            p.rect(self.width, 0, width - self.width, label.height, spill[0])
            p.text(label.x, label.y, label.text, spill[1], **self.style)
        with p.clip(0, 0, min(width, self.width), label.height):
            p.clear(PAPER)
            p.text(label.x, label.y, label.text, INK, **self.style)
        return p


def read_file(path, limit):
    with path.open("rb") as file:
        data = file.read(limit + 1)
    if len(data) > limit:
        raise ValueError(f"Input exceeds {limit} bytes")
    return data


def options(argv):
    cli = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    mode = cli.add_mutually_exclusive_group()
    mode.add_argument("--check", action="store_true", help="report JSON, exit 1 on overflow or a missing glyph")
    mode.add_argument("--png", action="store_true", help="write one fitting label to redirected stdout")
    mode.add_argument("--snapshot", nargs=2, type=int, metavar=("COLS", "ROWS"))
    cli.add_argument("--file", type=Path, help="UTF-8 file with one label per line")
    cli.add_argument("--atlas", type=Path, help="TKA1 coverage built with src/fonts/coverage.py")
    cli.add_argument("--width", type=int, default=320, help="available pixels, 8..2048 (default 320)")
    cli.add_argument("--size", type=int, default=48, help="pixels per em, 8..128 (default 48)")
    cli.add_argument("--bold", action="store_true")
    cli.add_argument("--tracking", type=float, default=0, help="letter spacing in pixels, -4..16")
    cli.add_argument("--images", default="auto", metavar="MODE", help="auto, cells, kitty or sixel:WIDTHxHEIGHT")
    cli.add_argument("labels", nargs="*")
    args = cli.parse_args(argv)
    if not 8 <= args.width <= MAX_WIDTH or not 8 <= args.size <= 128 or not -4 <= args.tracking <= 16:
        cli.error("Use width 8..2048, size 8..128 and tracking -4..16")
    if args.snapshot and not (1 <= args.snapshot[0] <= 1024 and 1 <= args.snapshot[1] <= 256):
        cli.error("Expected 1..1024 columns and 1..256 rows")
    args.cell = None
    if args.images not in ("auto", "cells", "kitty"):
        cell = re.fullmatch(r"sixel:([0-9]{1,3})x([0-9]{1,3})", args.images)
        if not cell or not all(1 <= int(n) <= 256 for n in cell.groups()):
            cli.error("Use auto, cells, kitty or sixel:WIDTHxHEIGHT with cell dimensions 1..256")
        args.images = "sixel"
        args.cell = tuple(map(int, cell.groups()))
    if args.file:
        if args.labels:
            cli.error("Supply either a file or labels")
        raw = read_file(args.file, 65536).decode("utf-8-sig").replace("\r\n", "\n")
        args.labels = raw.removesuffix("\n").split("\n")
    elif not args.labels and not args.png:
        args.labels = DEFAULTS
    if not 1 <= len(args.labels) <= 128:
        cli.error("Supply 1..128 labels")
    # Share the editor's Unicode rules in every mode, including --check.
    with Field(max_bytes=MAX_LABEL_BYTES) as field:
        for i, label in enumerate(args.labels, 1):
            try:
                field.text = label
            except ValueError:
                cli.error(f"Label {i} must be a single line of at most {MAX_LABEL_BYTES} UTF-8 bytes without controls")
            if not valid(label):
                cli.error(f"Label {i} must be nonblank")
    if args.png and (len(args.labels) != 1 or sys.stdout.isatty()):
        cli.error("For --png, supply one label and redirect stdout to a file or pipe")
    return args


def main(argv):
    args = options(argv)
    with PixelSurface(1, 1) as pixels:
        if args.atlas:
            pixels.set_atlas(read_file(args.atlas, 16 << 20))
        sheet = Sheet(pixels, args.labels, args.width, args.size, args.tracking, args.bold)
        if args.png:
            item = sheet.labels[0]
            if not item.fits(sheet.width):
                print(f"Label needs {item.width} px, limit {sheet.width} px, "
                      f"{item.metrics.missing} missing glyphs", file=sys.stderr)
                return 1
            sys.stdout.buffer.write(sheet.paint(item, sheet.width).encode_png())
            return 0
        if not args.check:
            with PixelSurface(1, 1) as board, Field(max_bytes=MAX_LABEL_BYTES) as field:
                view = ProofView(sheet, board, field, valid, MAX_WIDTH)
                if args.snapshot:
                    with Tidal(*args.snapshot) as screen:
                        view.draw(screen)
                        sys.stdout.buffer.write((screen.snapshot() + "\n").encode("utf-8"))
                    return 0
                redirected = not (sys.stdin.isatty() and sys.stdout.isatty())
                with App(mouse=True, mouse_pixels="auto", images=args.images, sixel_cell=args.cell,
                         controlling_tty=redirected, handle_signals="cli") as app:
                    app.run(view.draw, view.event)
                if app.termination_signal is not None:
                    return 128 + app.termination_signal
                if not view.accepted:
                    return 0
        result = sheet.report()
        print(json.dumps(result, allow_nan=False, separators=(",", ":")))
        return 0 if all(row["fits"] for row in result["labels"]) else 1


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except BrokenPipeError:
        sys.exit(1)
    except (OSError, ValueError, RuntimeError) as error:
        raise SystemExit(f"proof: {error}") from None
    except KeyboardInterrupt:
        sys.exit(130)
