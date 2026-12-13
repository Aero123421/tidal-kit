"""Async disk monitor. Press q or Esc to exit. Pipes receive one reading."""
import asyncio
import shutil
import sys

from tidal import Action, AsyncUI, Attr, KeyEvent, run_async


def build(resources):
    label = "Waiting for a reading"

    def draw(ui):
        ui.clear()
        ui.text(0, 0, label, attrs=Attr.BOLD)
        ui.text(0, 1, "q or Esc to quit")

    def update(event):
        if event in (KeyEvent("escape"), KeyEvent("char", "q")):
            return Action.QUIT

    def receive(reading):
        nonlocal label
        label = reading
        return Action.REDRAW

    return AsyncUI(draw, update, on_update=receive)


async def dashboard(readings):
    """Display disk readings until the user quits."""
    await run_async(build, readings)


def disk_space():
    total, _, free = shutil.disk_usage(".")
    return f"{free / 2**30:.1f} GiB free of {total / 2**30:.1f} GiB"


async def samples():
    while True:
        yield await asyncio.to_thread(disk_space)
        await asyncio.sleep(2)


if __name__ == "__main__":
    if sys.stdin.isatty() and sys.stdout.isatty():
        asyncio.run(dashboard(samples()))
    else:
        print(disk_space())
