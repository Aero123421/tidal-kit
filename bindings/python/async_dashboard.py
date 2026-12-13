"""Async disk monitor. Press q or Esc to exit. Pipes receive one reading."""
import asyncio
import shutil
import sys
from collections import deque
from concurrent.futures import ThreadPoolExecutor

from tidal import Action, App, Attr, KeyEvent


async def dashboard(readings):
    """Display the latest string from an async iterable until the user quits."""
    loop = asyncio.get_running_loop()
    ready = asyncio.Event()
    pending = deque(maxlen=1)  # One producer and one consumer. New progress replaces old.
    app = App()

    def terminal():
        label = "Waiting for a reading"

        def draw(ui):
            ui.clear()
            ui.text(0, 0, label, attrs=Attr.BOLD)
            ui.text(0, 1, "q or Esc to quit")

        def update(event):
            if event in (KeyEvent("escape"), KeyEvent("char", "q")):
                return Action.QUIT

        def receive():
            nonlocal label
            if pending:
                label = pending.pop()
                return Action.REDRAW

        with app:
            loop.call_soon_threadsafe(ready.set)
            app.run(draw, update, on_wake=receive)

    async def publish():
        await ready.wait()
        async for reading in readings:
            pending.append(reading)
            if not app.notify():
                return

    # A dedicated thread leaves the default asyncio executor free for I/O.
    with ThreadPoolExecutor(max_workers=1) as pool:
        owner = loop.run_in_executor(pool, terminal)
        producer = asyncio.create_task(publish())
        try:
            done, _ = await asyncio.wait((owner, producer), return_when=asyncio.FIRST_COMPLETED)
            if producer in done:
                producer.result()  # Propagate errors. Keep a successful final reading visible.
                await asyncio.shield(owner)
        finally:
            producer.cancel()
            app.stop()
            await asyncio.gather(producer, return_exceptions=True)
            await asyncio.shield(owner)  # Wait for terminal restoration, including on cancellation.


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
