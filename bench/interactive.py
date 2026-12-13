"""Run an editor, a paged list and a worker through one private Linux PTY.

    zig build native -Doptimize=ReleaseSafe
    python3 -I bench/interactive.py --seconds 30 --prefix zig-out

The parent measures input-to-output round trips without retaining frames.
The child checks the content, revision and selected row on every cycle.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
import json
import math
import os
from pathlib import Path
from queue import SimpleQueue
import select
import struct
import subprocess
import sys
import time


ROOT = Path(__file__).resolve().parents[1]
BINDING = ROOT / "bindings/python/tidal.py"
SIZES = [(96, 24), (32, 6), (144, 48), (57, 16)]
DRAFT = "海辺 · CAFÉ\n👩‍💻 e\u0301 予定"
CLOCK = time.monotonic


def require(ok, message):
    if not ok:
        raise RuntimeError(message)


def marker(step):
    # No marker can occur in the test document or in an escape sequence.
    return chr(0x3400 + (step % 4096))


def size_marker(index):
    return chr(0x4800 + index)


def client(library):
    sys.path.insert(0, str(BINDING.parent))
    from tidal import Action, App, Edit, KeyEvent, MouseEvent, PasteEvent, TextArea, VirtualList

    results = SimpleQueue()
    rows = VirtualList(100_000)
    step = edits = 0
    with App(mouse=True, library=library) as app, TextArea(library=library) as draft, \
            ThreadPoolExecutor(max_workers=1) as pool:
        def save(ticket, revision, value):
            # Only the thread-safe notification touches the app on this worker.
            results.put((ticket, revision, value == DRAFT))
            app.notify()

        def wake():
            nonlocal step
            ticket, revision, exact = results.get_nowait()
            require(ticket == step and exact, "lost worker result or malformed paste")
            draft.mark_saved(revision)
            require(draft.modified, "delayed save cleared a newer edit")
            require(draft.handle(KeyEvent("char", "z", ctrl=True)) == Edit.EDITED, "undo failed")
            require(draft.text == DRAFT and not draft.modified, "undo missed saved revision")
            rows.set_length(100_000)
            rows.select(0)
            step += 1
            return Action.REDRAW

        def event(e):
            nonlocal step, edits
            if step % 2:
                if isinstance(e, MouseEvent) or e == KeyEvent("down"):
                    rows.handle(e)
                elif e == KeyEvent("enter"):
                    require(rows.activation_index == 2, "mouse and key selected the wrong row")
                    draft.text = ""
                    step += 1
                    edits = 0
            elif isinstance(e, PasteEvent):
                require(not edits and draft.handle(e) == Edit.EDITED, "paste rejected or repeated")
                require(draft.find("café", ignore_case=True) and draft.selected_text == "CAFÉ",
                        "search or selection mismatch")
                edits = 1
            elif e == KeyEvent("char", "x"):
                require(edits == 1, "key delivered before paste")
                version, value = draft.revision, draft.text
                require(draft.handle(e) == Edit.EDITED and draft.text == DRAFT.replace("CAFÉ", "x"),
                        "wrong replacement")
                edits = 2
                pool.submit(save, step, version, value)
            return Action.REDRAW

        def draw(ui):
            ui.clear()
            draft.draw(ui, y=1, height=2, focused=not step % 2)
            rows.draw(ui, lambda i: f"job {i:06d}  解析", y=3, focused=bool(step % 2))
            ui.text(0, 0, marker(step))
            ui.text(2, 0, size_marker(SIZES.index((ui.width, ui.height))))

        app.run(draw, event, on_wake=wake)


def usage(pid):
    proc = Path("/proc") / str(pid)
    fields = (proc / "stat").read_text().rsplit(")", 1)[1].split()
    rss = int((proc / "statm").read_text().split()[1]) * os.sysconf("SC_PAGE_SIZE")
    return dict(rss=rss, fds=len(list((proc / "fd").iterdir())),
                cpuSeconds=round((int(fields[11]) + int(fields[12])) / os.sysconf("SC_CLK_TCK"), 3))


def run(seconds, rate, library, progress):
    import fcntl
    import pty
    import termios

    master, slave = pty.openpty()
    before = termios.tcgetattr(slave)
    wire = 0
    child = None

    def resize(index):
        w, h = SIZES[index]
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", h, w, 0, 0))

    def send(packet):
        require(os.write(master, packet) == len(packet), "short test input write")

    def wait(token):
        nonlocal wire
        pending = bytearray()
        deadline = CLOCK() + 15
        while True:
            ready = select.select([master], [], [], max(0, deadline - CLOCK()))[0]
            if not ready or CLOCK() > deadline:
                raise RuntimeError(f"missing {token!r}, exit={child.poll()}, tail={pending[-180:]!r}")
            data = os.read(master, 65536)
            wire += len(data)
            pending.extend(data)
            if token in pending:
                return
            # Retain a split marker and enough context for a diagnostic.
            del pending[:-180]

    try:
        resize(0)
        child = subprocess.Popen([sys.executable, "-I", __file__, "--client", str(library)],
                                 stdin=slave, stdout=slave, stderr=slave,
                                 env=dict(os.environ, TERM="xterm-256color", COLORTERM="truecolor", NO_COLOR=""))
        wait(marker(0).encode())
        begin = b"\033[200~" + DRAFT.encode()
        finish = b"\033[201~x"
        select_row = b"\033[<0;3;5M\033[<0;3;5m\033[B\r"
        samples = []
        cycles = resizes = 0
        # 100 microsecond buckets through 1 second, including an overflow bucket.
        latency = [0] * 10001
        slowest = 0
        start = sample_at = CLOCK()
        while CLOCK() - start < seconds or not cycles:
            if cycles and cycles % 20 == 0:
                resizes += 1
                index = resizes % len(SIZES)
                resize(index)
                send(b"\033[I")
                wait(size_marker(index).encode())
            turn = CLOCK()
            if cycles % 7 == 0:
                # Cut through a multibyte scalar inside a bracketed paste.
                send(begin[:7])
                time.sleep(.003)
                packet = begin[7:] + finish
            else:
                packet = begin + finish
            # Time from the final input write to the second acknowledgement.
            # Exclude the intentional input gap and any resize handshake.
            then = CLOCK()
            send(packet)
            wait(marker(2 * cycles + 1).encode())
            send(select_row)
            wait(marker(2 * cycles + 2).encode())
            elapsed = CLOCK() - then
            slowest = max(slowest, elapsed)
            latency[min(10000, int(elapsed * 10000))] += 1
            cycles += 1
            if CLOCK() >= sample_at:
                samples.append(dict(seconds=round(CLOCK() - start, 3), cycles=cycles, **usage(child.pid)))
                if progress:
                    print(json.dumps(samples[-1]), file=sys.stderr, flush=True)
                sample_at = CLOCK() + 300
            # Never compensate for a slow turn by bursting input.
            time.sleep(max(0, 1 / rate - (CLOCK() - turn)))
        duration = CLOCK() - start
        samples.append(dict(seconds=round(duration, 3), cycles=cycles, **usage(child.pid)))
        send(b"\x03")
        wait(b"\033[?1049l")
        require(child.wait(timeout=15) == 0, "child failed")
        require(termios.tcgetattr(slave) == before, "terminal settings not restored")
        require(len({s["fds"] for s in samples}) == 1, "descriptor count changed")
    finally:
        if child and child.poll() is None:
            child.kill()
            child.wait()
        os.close(master)
        os.close(slave)

    def percentile(fraction):
        rank = math.ceil(fraction * cycles)
        for bucket, count in enumerate(latency):
            rank -= count
            if rank <= 0:
                upper = (bucket + 1) / 10 if bucket < 10000 else math.inf
                return round(min(slowest * 1000, upper), 3)

    return dict(python=sys.version.split()[0], arch=os.uname().machine, terminalRestored=True,
                requestedSeconds=seconds, targetCyclesPerSecond=rate, grids=SIZES,
                elapsedSeconds=round(duration, 3), cycles=cycles, resizes=resizes, outputBytes=wire,
                twoRoundTripsMs=dict(p50=percentile(.5), p95=percentile(.95),
                                     p99=percentile(.99), maximum=round(slowest * 1000, 3)),
                samples=samples)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prefix", type=Path, default=ROOT / "zig-out")
    parser.add_argument("--seconds", type=int, default=15)
    parser.add_argument("--rate", type=int, default=4)
    parser.add_argument("--progress", action="store_true", help="also print five-minute samples on stderr")
    parser.add_argument("--client", help=argparse.SUPPRESS, type=Path)
    args = parser.parse_args()
    if sys.platform != "linux":
        parser.error("The sampler uses Linux /proc and private PTYs")
    if args.client:
        client(args.client)
    else:
        if not 1 <= args.seconds <= 86400 or not 1 <= args.rate <= 100:
            parser.error("seconds must be in 1..86400 and rate in 1..100")
        library = (args.prefix / "lib/libtidal.so").resolve(strict=True)
        inputs = {f.name: sha256(f.read_bytes()).hexdigest() for f in [BINDING, library, Path(__file__)]}
        report = run(args.seconds, args.rate, library, args.progress)
        print(json.dumps(dict(sha256=inputs, **report), indent=2))
