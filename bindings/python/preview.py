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


def interact(image, title, images):
    fits = ("contain", "cover", "stretch")
    modes = ("quadrants", "half", "mono")
    fit = mode = 0

    def draw(ui):
        ui.clear()
        if ui.width < 30 or ui.height < 5:
            ui.text(0, 0, "Need 30 x 5    q quits")
            return
        shape = f"{image.width} x {image.height} px"
        style = "mono" if ui.mode == Mode.MONO else modes[mode]
        ui.text(0, 0, f"{title}   /   {shape}   /   Images: {images}", attrs=Attr.BOLD)
        image.draw_to(ui, y=1, height=ui.height - 3, fit=fits[fit], mode=style)
        fallback = images != "cells" and style != "mono"
        status = f"Fit: {fits[fit]} Cells: {style}"
        if fallback:
            status += " (fallback)"
        if len(status) > ui.width:
            label = "fallback" if fallback else "cells"
            status = f"{fits[fit]}  {label} {style}"
        ui.text(0, ui.height - 2, status, fg=0x6BEBD2)
        keys = "q quit   f/click fit"
        if ui.mode != Mode.MONO:
            keys += "   m cells"
        ui.text(0, ui.height - 1, keys)

    def on_event(event):
        nonlocal fit, mode
        if isinstance(event, KeyEvent):
            if event.code == "escape" or event.text == "q":
                return Action.QUIT
            if event.text == "m":
                mode = (mode + 1) % len(modes)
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
    with App(mouse=True, images=images, controlling_tty=redirected) as app:
        app.run(draw, on_event)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("png", type=Path, nargs="?", help="local PNG, up to 16 MiB")
    output = parser.add_mutually_exclusive_group()
    output.add_argument("--ansi", action="store_true", help="emit one RGB terminal frame")
    output.add_argument("--ppm", action="store_true", help="emit a binary PPM image")
    output.add_argument("-i", "--interactive", action="store_true",
                        help="open the attached terminal viewer even with redirected streams (q to quit)")
    parser.add_argument("--images", choices=("auto", "cells", "kitty"),
                        help="interactive display (default auto, force kitty only on compatible terminals)")
    args = parser.parse_args()
    if args.images and not args.interactive:
        parser.error("--images requires --interactive")

    with PixelSurface(384, 144) as image:
        if args.png:
            with args.png.open("rb") as file:
                data = file.read(16 * 1024 * 1024 + 1)
            image.load_png(data, background=0x081027)
        else:
            tide(image)
        if args.interactive:
            interact(image, "PNG preview" if args.png else "Tide level", args.images or "auto")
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
    except (OSError, ValueError) as error:
        raise SystemExit(f"preview: {error}") from None
    except KeyboardInterrupt:
        raise SystemExit(130)
