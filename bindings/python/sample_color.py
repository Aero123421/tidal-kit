"""Pick a pixel in a PNG. Print #RRGGBB on Enter, or pass --at X Y for a script."""
import argparse
from pathlib import Path
from typing import Optional

from tidal import _example_cli, _example_tty
from tidal import (Action, App, Attr, FocusEvent, ImageViewport, KeyEvent, Mode, MouseEvent,
                   PaneMap, PixelSurface, ink)

PAPER = 0x101419
MUTED = 0xABC0CC
STEPS = {"left": (-1, 0), "right": (1, 0), "up": (0, -1), "down": (0, 1)}


class Picker:
    def __init__(self, image, canvas):
        self.image, self.canvas = image, canvas
        self.x, self.y = image.width // 2, image.height // 2
        self.view = ImageViewport(image.width, image.height, 1, 1)
        self.pane: Optional[PaneMap] = None
        self.painted = None
        self.accepted = False
        self.window_focused = True
        self.dragging = False

    @property
    def color(self):
        return self.image.color_at(self.x, self.y)

    def _cursor(self):
        return self.view.project(self.x + 0.5, self.y + 0.5)

    def _reveal(self):
        x, y = self._cursor()
        if not (0 <= x < self.view.width and 0 <= y < self.view.height):
            self.view.move_to(self.x + 0.5, self.y + 0.5)

    def _paint(self, cells: bool) -> None:
        view, canvas = self.view, self.canvas
        pose = view.width, view.height, view.zoom, view.center_x, view.center_y, cells, self.window_focused
        if self.painted and pose == self.painted[0]:
            if cells or not self.window_focused:
                return
            # Moving the marker doesn't require resampling a whole photograph.
            with canvas.clip(*self.painted[1]):
                canvas.clear(PAPER)
                canvas.draw_view(self.image, view)
        else:
            canvas.resize(view.width, view.height)
            canvas.clear(PAPER)
            canvas.draw_view(self.image, view)
            if cells or not self.window_focused:
                self.painted = pose, None
                return

        x, y = self._cursor()
        r = 10
        self.painted = pose, (int(x) - r - 4, int(y) - r - 4, 2*r + 9, 2*r + 9)
        for color, width in ((0, 3), (0xFFFFFF, 1)):
            for dx, dy in ((0, 1), (0, -1), (-1, 0), (1, 0)):
                canvas.line(x + 3*dx, y + 3*dy, x + r*dx, y + r*dy, color, thickness=width)

    def draw(self, ui):
        ui.clear(PAPER)
        self.pane = None
        color = self.color
        label = f" #{color:06X} " if ui.width >= 9 else f"#{color:06X}"
        ui.text(0, 0, label, bg=color, fg=ink(color, 0, 0xFFFFFF, ui.mode), attrs=Attr.BOLD)
        if ui.width < 12 or ui.height < 3:
            if ui.height > 1:
                ui.text(0, 1, "q quit", bg=PAPER)
            return

        cols, rows = ui.width, ui.height - 2
        area = (0, 1, cols, rows)
        metrics = ui.measure_image(*area)
        if metrics is None:
            return
        self.pane = PaneMap(area, metrics.raster_width, metrics.raster_height)
        self.view.resize(self.pane.width, self.pane.height)
        self._reveal()
        cells = metrics.kind == "cells"
        self._paint(cells)
        self.canvas.draw_to(ui, *area, fit="stretch")
        if cells and self.window_focused:
            x, y = self.pane.project(*self._cursor())
            ui.text(int(x), int(y), "+", bg=color, fg=ink(color, 0, 0xFFFFFF, ui.mode),
                    attrs=Attr.BOLD | (Attr.REVERSE if ui.mode == Mode.MONO else 0))

        details = (f"{self.x}, {self.y}", f"{self.view.zoom:g}x",
                   f"RGB  {color >> 16}  {color >> 8 & 255}  {color & 255}")
        end = cols
        size = f"{self.image.width} x {self.image.height} px"
        if cols >= 76:
            end -= len(size) + 1
            ui.text(end, 0, size, fg=MUTED, bg=PAPER)
        start = len(label) + 2
        for item in details:
            if start + len(item) > end:
                break
            ui.text(start, 0, item, bg=PAPER)
            start += len(item) + 4
        footer = "Enter pick  q quit"
        for hint in ("   +/- zoom  0 fit", "   Arrows move", "   Drag to sample"):
            if len(footer + hint) + 2 <= cols:
                footer += hint
        ui.text(1, rows + 1, footer if cols >= 19 else "Enter  q", fg=MUTED, bg=PAPER)

    def event(self, event):
        if isinstance(event, FocusEvent):
            self.window_focused = event.focused
            if not self.window_focused:
                self.dragging = False
            return Action.REDRAW
        if not self.window_focused:
            return
        if isinstance(event, MouseEvent):
            if event.kind == "move" and not self.dragging:
                return
            self.dragging = event.button == "left" and event.kind != "release"
        if isinstance(event, KeyEvent):
            if event.code == "enter":
                self.accepted = True
                return Action.QUIT
            if event.code == "escape" or event.text == "q":
                return Action.QUIT
            if event.code in STEPS:
                dx, dy = STEPS[event.code]
                n = 10 if event.shift else 1
                self.x = min(self.image.width - 1, max(0, self.x + n*dx))
                self.y = min(self.image.height - 1, max(0, self.y + n*dy))
            elif event.text in ("+", "=", "-"):
                factor = 0.5 if event.text == "-" else 2
                self._reveal()
                self.view.zoom_at(self.view.zoom * factor, *self._cursor())
            elif event.text == "0":
                self.view.reset()
            else:
                return
        elif self.pane and isinstance(event, MouseEvent) and event.kind != "release":
            pixel = self.pane.pointer(event)
            if pixel is None:
                return
            point = self.view.pixel_at(*pixel)
            if point is None:
                return
            if event.button in ("wheel_up", "wheel_down"):
                factor = 2 if event.button == "wheel_up" else 0.5
                self.view.zoom_at(self.view.zoom * factor, *pixel)
            elif event.button != "left":
                return
            self.x, self.y = point
        else:
            return
        return Action.REDRAW


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("png", type=Path, help="8-bit PNG, transparency over white")
    parser.add_argument("--at", type=int, nargs=2, metavar=("X", "Y"), help="zero-based source pixel")
    args = parser.parse_args()
    with PixelSurface(1, 1) as image:
        with args.png.open("rb") as file:
            image.load_png_exact(file.read(16 * 1024 * 1024 + 1))
        if args.at:
            color = image.color_at(*args.at)
        else:
            redirected = not _example_tty()
            with PixelSurface(1, 1) as canvas:
                picker = Picker(image, canvas)
                with App(mouse=True, mouse_pixels="auto", images="auto", controlling_tty=redirected,
                         handle_signals="cli") as app:
                    app.run(picker.draw, picker.event)
                if app.termination_signal is not None:
                    raise SystemExit(128 + app.termination_signal)
                if not picker.accepted:
                    return 1
                color = picker.color
    print(f"#{color:06X}")
    return 0


if __name__ == "__main__":
    _example_cli(main)
