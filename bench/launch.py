"""Measure startup to a complete first frame and resident memory on Linux.

    python3 -I bench/launch.py --prefix dist/linux-x64 --rounds 60

Uses a fresh private PTY per run. No real terminal, npm or network required.
"""
import argparse
import fcntl
from hashlib import sha256
import json
import math
import os
from pathlib import Path
import platform
import select
import struct
import subprocess
import sys
import termios
import time


APPS = {
    "jobs": ([], b"Job queue"),
    "projects": ([], b"Project review"),
    "compose": ([], b"Compose"),
    "plot": (["--images=cells"], b"Blackbody spectra"),
    "inspect": (["--images=cells"], b"Alder Inlet"),
    "studio": (["--cells", "--still"], b"Tidal Studio"),
}
ENV = {"TERM": "xterm-256color", "LANG": "C.UTF-8", "TIDAL_REDUCED_MOTION": "1"}
WIDTH, HEIGHT = 96, 24


def attach():
    fcntl.ioctl(0, termios.TIOCSCTTY, 0)


def received(master, *, length=None, marker=None):
    # Once per app, establish the exact frame length with a quiet interval.
    # Timed trials use that length and compare every byte after the timer stops.
    data = bytearray()
    deadline = time.monotonic() + 5
    while True:
        remaining = deadline - time.monotonic()
        if remaining <= 0 or len(data) > 1024 * 1024:
            raise TimeoutError("Incomplete or oversized terminal output")
        calibrating = length is None and marker is None and bool(data)
        wait = min(remaining, 0.25) if calibrating else remaining
        if not select.select([master], [], [], wait)[0]:
            if calibrating:
                return data
            raise TimeoutError(f"Terminal stopped after {len(data)} bytes")
        chunk = os.read(master, 65536)
        if not chunk:
            raise EOFError("Terminal closed")
        data.extend(chunk)
        if (length is not None and len(data) >= length) or (marker and marker in data):
            return data


def resident_kib(pid):
    # /proc/<pid>/status can undercount small allocations. Read the VM rollup.
    with open(f"/proc/{pid}/smaps_rollup", encoding="ascii") as rollup:
        for line in rollup:
            if line.startswith("Rss:"):
                return int(line.split()[1])
    raise RuntimeError("Kernel did not report RSS in smaps_rollup")


def launch(exe, args, expected=None):
    master, slave = os.openpty()
    child = None
    try:
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", HEIGHT, WIDTH, 0, 0))
        saved = termios.tcgetattr(slave)
        start = time.monotonic_ns()
        child = subprocess.Popen([exe, *args], env=ENV, stdin=slave, stdout=slave, stderr=slave,
                                 start_new_session=True, preexec_fn=attach)
        frame = received(master, length=len(expected) if expected is not None else None)
        elapsed = time.monotonic_ns() - start
        if expected is not None and frame != expected:
            raise ValueError(f"First frame differs for {exe.name}")
        rss = resident_kib(child.pid)
        os.write(master, b"\x03")
        received(master, marker=b"\x1b[?1049l")
        if child.wait(timeout=5) != 0 or termios.tcgetattr(slave) != saved:
            raise RuntimeError(f"Exit or terminal restoration failed for {exe.name}")
        return frame, (elapsed, rss)
    finally:
        if child and child.poll() is None:
            child.kill()
            child.wait()
        os.close(master)
        os.close(slave)


def measure(prefix, rounds):
    programs = list(APPS)
    frames, samples = {}, {name: [] for name in programs}
    for name, (args, marker) in APPS.items():
        frame, _ = launch(prefix / "bin" / name, args)
        if b"\x1b[?1049h" not in frame or marker not in frame or b"\x1b[0m" not in frame:
            raise ValueError(f"Missing app content for {name}")
        frames[name] = frame
    for i in range(rounds):
        start = i % len(programs)
        for name in programs[start:] + programs[:start]:
            _, sample = launch(prefix / "bin" / name, APPS[name][0], frames[name])
            samples[name].append(sample)

    apps = {}
    for name, cases in samples.items():
        times, memory = map(sorted, zip(*cases))
        binary = (prefix / "bin" / name).read_bytes()
        apps[name] = dict(args=APPS[name][0], sha256=sha256(binary).hexdigest(),
                          bytes=len(binary), frameBytes=len(frames[name]),
                          frameSha256=sha256(frames[name]).hexdigest(),
                          p50ms=round(times[math.ceil(rounds * .50) - 1] / 1e6, 3),
                          p95ms=round(times[math.ceil(rounds * .95) - 1] / 1e6, 3),
                          p50rssKiB=memory[math.ceil(rounds * .50) - 1], trials=cases)
    return dict(arch=platform.machine(), kernel=platform.release(), python=platform.python_version(),
                runnerSha256=sha256(Path(__file__).read_bytes()).hexdigest(),
                env=ENV, width=WIDTH, height=HEIGHT, rounds=rounds,
                scope="Warm executable cache. Python Popen to last byte on a PTY. Excludes display.",
                columns=["launchNs", "rssKiB"], apps=apps)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prefix", type=Path, default=Path(__file__).resolve().parents[1] / "zig-out")
    parser.add_argument("--rounds", type=int, default=60)
    options = parser.parse_args()
    if sys.platform != "linux" or not 1 <= options.rounds <= 1000:
        parser.error("Use Linux and 1 to 1000 rounds")
    print(json.dumps(measure(options.prefix.resolve(), options.rounds), indent=2))
