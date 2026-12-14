"""Preview a PNG or sample tide chart. Default output is plain text."""
import argparse
import math
from pathlib import Path
import sys

from tidal import Action, App, Attr, KeyEvent, Mode, MouseEvent, PixelSurface, Tidal


def tide(chart):
    """Draw a one-day illustration from synthetic hourly samples."""
    w, h = chart.width, chart.height
    chart.gradient(0, 0, w, h, 0x081027, 0x1C3755)
    points = []
    for hour in range(25):
        level = 0.50 + 0.34 * math.sin(math.pi * (hour - 1) / 6.2)
        points.append((8 + (w - 16) * hour / 24, h * (1 - level)))

    for x, y in points[::6]:
        chart.line(x, 8, x, h - 8, 0x516984, thickness=2)
    for (x, y), (x1, y1) in zip(points, points[1:]):
        chart.line(x, y, x1, y1, 0x6BEBD2, thickness=6)
    x, y = points[16]
    chart.glow(x, y, 27, 0xFFC461)
    chart.circle(x, y, 10, 0xFFC461)
    chart.circle(x, y, 5, 0xFFFFFF)


def interact(image, title, images, sixel_cell=None):
    fits = ("contain", "cover", "stretch")
    fit = 0
    style = "quadrants"
    modes: tuple[str, ...] = ()

    def draw(ui):
        nonlocal modes, style
        ui.clear()
        if ui.width < 30 or ui.height < 5:
            modes = ()
            ui.text(0, 0, "Need 30 x 5    q quits")
            return
        heading = f"{title}   {image.width}x{image.height} px"
        sizing = f"Fit: {fits[fit]}"
        if len(heading) + len(sizing) + 2 > ui.width:
            heading = title
        ui.text(0, 0, heading, attrs=Attr.BOLD)
        ui.text(ui.width - len(sizing), 0, sizing)

        rows = ui.height - 3
        try:
            target = ui.measure_image(y=1, height=rows)
        except NotImplementedError:  # Earlier ABI 1 libraries
            target = None
        pixels = target is not None and target.kind != "cells"
        # Quadrants and half blocks look identical when a pane uses graphics.
        modes = ("quadrants", "mono") if pixels else ("quadrants", "half", "mono")
        if ui.mode == Mode.MONO:
            modes = ("mono",)
        if style not in modes:
            style = modes[0]
        image.draw_to(ui, y=1, height=rows, fit=fits[fit], mode=style)
        if pixels and style != "mono":
            size = f"{target.width}x{target.height} px"
            status = f"Target: {size} ({target.kind})"
            if len(status) > ui.width:
                status = f"{target.kind.title()}: {size}"
        elif target is None and style != "mono":
            status = f"Cell style: {style}"
        else:
            size = f"{ui.width}x{rows}"
            status = f"Target: {size}  Cells: {style}"
            if len(status) > ui.width:
                status = f"{size}  Cells: {style}"
        ui.text(0, ui.height - 2, status, fg=0x6BEBD2)
        change = ""
        if len(modes) > 1:
            following = modes[(modes.index(style) + 1) % len(modes)]
            change = "  m to " + ("pixels" if pixels and following != "mono" else following)
        # Keep shortcuts in place when cycling through longer mode names.
        compact = change and ui.width < len("q quit  f/click fit  m to quadrants")
        fit_key = "f" if compact else "f/click"
        ui.text(0, ui.height - 1, f"q quit  {fit_key} fit{change}")

    def on_event(event):
        nonlocal fit, style
        if isinstance(event, KeyEvent):
            if event.code == "escape" or event.text == "q":
                return Action.QUIT
            if event.text == "m" and len(modes) > 1:
                style = modes[(modes.index(style) + 1) % len(modes)]
            elif event.text == "f" or event.code == "right":
                fit = (fit + 1) % len(fits)
            elif event.code == "left":
                fit = (fit - 1) % len(fits)
            else:
                return
        elif isinstance(event, MouseEvent) and event.button == "left" and event.kind == "press":
            fit = (fit + 1) % len(fits)
        else:
            return
        return Action.REDRAW

    redirected = not (sys.stdin.isatty() and sys.stdout.isatty())
    with App(mouse=True, images=images, sixel_cell=sixel_cell, controlling_tty=redirected,
             handle_signals="cli") as app:
        app.run(draw, on_event)
    if app.termination_signal is not None:
        raise SystemExit(128 + app.termination_signal)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("png", type=Path, nargs="?", help="local PNG, up to 16 MiB")
    output = parser.add_mutually_exclusive_group()
    output.add_argument("--ansi", action="store_true", help="emit one RGB terminal frame")
    output.add_argument("--ppm", action="store_true", help="emit a binary PPM image")
    output.add_argument("-i", "--interactive", action="store_true",
                        help="open the attached terminal viewer even with redirected streams (q to quit)")
    parser.add_argument("--images", choices=("auto", "cells", "kitty", "sixel"),
                        help="interactive display (default auto, force kitty or sixel only on compatible terminals)")
    parser.add_argument("--sixel-cell", type=int, nargs=2, metavar=("WIDTH", "HEIGHT"),
                        help="override the Sixel cell size in pixels (1–256 per axis)")
    args = parser.parse_args()
    if args.images and not args.interactive:
        parser.error("--images requires --interactive")
    if args.sixel_cell:
        if args.images != "sixel":
            parser.error("--sixel-cell requires --images=sixel")
        if not all(1 <= n <= 256 for n in args.sixel_cell):
            parser.error("--sixel-cell needs width and height from 1 to 256")

    with PixelSurface(384, 144) as image:
        if args.png:
            with args.png.open("rb") as file:
                data = file.read(16 * 1024 * 1024 + 1)
            image.load_png(data, background=0x081027)
        else:
            tide(image)
        if args.interactive:
            interact(image, "PNG preview" if args.png else "Tide level", args.images or "auto",
                     tuple(args.sixel_cell) if args.sixel_cell else None)
            return
        if args.ppm:
            header = f"P6\n{image.width} {image.height}\n255\n".encode("ascii")
            sys.stdout.buffer.write(header + image.rgb())
            return

        with Tidal(64, 13, mode="rgb" if args.ansi else "mono") as ui:
            image.draw_to(ui, height=12)
            label = "PNG preview" if args.png else "Tide level   /   sample day, 00:00 to 24:00"
            ui.text(0, 12, f"{label}   |   {image.width} x {image.height} px")
            if args.ansi:
                sys.stdout.buffer.write(ui.render() + b"\r\n")
            else:
                print(ui.snapshot())


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, RuntimeError) as error:
        raise SystemExit(f"preview: {error}") from None
    except KeyboardInterrupt:
        raise SystemExit(130)
