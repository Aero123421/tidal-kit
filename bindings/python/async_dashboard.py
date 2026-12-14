"""Async disk monitor. Press q or Esc to exit. Pipes receive one reading."""
import asyncio
from contextlib import ExitStack
import shutil
import signal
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
    await run_async(build, readings, interrupt_paste=True)


def disk_space():
    total, _, free = shutil.disk_usage(".")
    return f"{free / 2**30:.1f} GiB free of {total / 2**30:.1f} GiB"


async def samples():
    while True:
        yield await asyncio.to_thread(disk_space)
        await asyncio.sleep(2)


async def run_cli() -> int:
    """Only the standalone CLI owns signal handlers on the main loop."""
    if sys.platform == "win32":
        await dashboard(samples())
        return 0

    loop = asyncio.get_running_loop()
    owner = asyncio.current_task()
    assert owner is not None
    status = 0

    def stop(signum: int) -> None:
        nonlocal status
        if not status:
            status = 128 + signum
            owner.cancel()

    with ExitStack() as handlers:
        for sig in (signal.SIGTERM, signal.SIGHUP):
            previous = signal.getsignal(sig)
            if previous is None:
                raise RuntimeError(f"Cannot restore a native handler for {sig.name}")
            handlers.callback(signal.signal, sig, previous)
            loop.add_signal_handler(sig, stop, sig)
            handlers.callback(loop.remove_signal_handler, sig)
        try:
            await dashboard(samples())
        except asyncio.CancelledError:
            if not status:
                raise
    return status


if __name__ == "__main__":
    if sys.stdin.isatty() and sys.stdout.isatty():
        try:
            sys.exit(asyncio.run(run_cli()))
        except KeyboardInterrupt:
            raise SystemExit(130)
    else:
        print(disk_space())
