"""Run python3 bindings/python/demo.py after zig build native.

Plays for five seconds in a terminal. Redirect output for one ANSI frame.
"""
import math
import shutil
import sys
import time

from tidal import _example_cli, _example_write
from tidal import Attr, Tidal


def draw(ui, t):
    w, h = ui.width, ui.height
    ui.clear()
    if w < 28 or h < 10:
        ui.text(0, 0, "Resize to 28 x 10")
        return
    ui.panel(0, 0, w, h, fg=0x394261)
    ui.text(2, 1, "TIDAL", attrs=Attr.BOLD, fg=0x69E1E5)
    ui.text(9, 1, "/  波形", fg=0xABA4F9)
    ui.text(w - 10, 1, "PYTHON", fg=0x8B99B2)
    for i, color in enumerate((0x7759C9, 0xBD89FC, 0x74EADE)):
        last = None
        for x in range(4, 2 * w - 4):
            u = (x - 4) / (2 * w - 9)
            wave = math.sin(13 * u - 3 * t + 0.6 * i) * math.sin(math.pi * u)
            y = 12 + round((0.5 + wave * 0.45) * (4 * h - 25))
            if last is not None:
                ui.line(x - 1, last, x, y, color)
            last = y
    ui.progress(2, h - 2, w - 4, t / 5, fg=0xFF997E, bg=0x29314A)


def main():
    out = sys.stdout.buffer
    if not out.isatty():
        with Tidal(64, 16) as ui:
            draw(ui, 3)
            _example_write(ui.render())
        return
    with Tidal(64, 16) as ui:
        try:
            _example_write(b"\x1b[?1049h\x1b[?25l\x1b[?7l")
            start = time.monotonic()
            while True:
                t = time.monotonic() - start
                w, h = shutil.get_terminal_size()
                ui.resize(min(w, 100), min(h, 26))
                draw(ui, t)
                _example_write(ui.render())
                out.flush()
                if t >= 5:
                    break
                time.sleep(1 / 30)
        finally:
            _example_write(b"\x1b[0m\x1b[?7h\x1b[?25h\x1b[?1049l")
            out.flush()


if __name__ == "__main__":
    _example_cli(main)
