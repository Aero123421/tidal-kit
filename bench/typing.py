"""Measure one key at a time through a Linux PTY using the Compose examples."""
import argparse
import fcntl
import hashlib
import json
import math
import os
from pathlib import Path
import platform
import select
import subprocess
import tempfile
import termios
import time

ROOT = Path(__file__).resolve().parents[1]
WARMUP = 16
KEYS = 256
# The initial payload and every input marker are disjoint. Do not time paste.
DRAFTS = {
    "short": b"Draft ",
    "many_lines": (b"x" * 63 + b"\n") * 960,
    "single_line": b"x" * (60 * 1024),
}


def attach():
    os.setsid()
    fcntl.ioctl(0, termios.TIOCSCTTY, 0)


def send(master, data):
    data = memoryview(data)
    while data:
        if not select.select([], [master], [], 5)[1]:
            raise TimeoutError("Compose stopped reading")
        data = data[os.write(master, data[:1024]):]


def expect(master, marker):
    reply = bytearray()
    deadline = time.monotonic() + 5
    while marker not in reply:
        remaining = deadline - time.monotonic()
        if remaining <= 0 or not select.select([master], [], [], remaining)[0]:
            raise TimeoutError(f"No complete {marker!r} in the terminal response")
        part = os.read(master, 65536)
        if not part:
            raise EOFError("Compose closed the terminal")
        reply.extend(part)


def run(program, draft):
    master, slave = os.openpty()
    try:
        termios.tcsetwinsize(slave, (24, 80))
        original = termios.tcgetattr(slave)
        env = dict(os.environ, TERM="xterm-256color", NO_COLOR="1")
        with tempfile.TemporaryFile() as out:
            child = subprocess.Popen([program], stdin=slave, stdout=out, stderr=subprocess.PIPE,
                                     env=env, preexec_fn=attach)
            try:
                # Wait for bracketed paste to be enabled. Even in NO_COLOR the
                # footer can change text attributes between a key and its label.
                expect(master, b"\x1b[?2004h")
                if termios.tcgetattr(slave)[3] & termios.ECHO:
                    raise RuntimeError("Echo would invalidate this measurement")
                initial = draft + "界".encode()
                send(master, b"\x1b[200~" + initial + b"\x1b[201~")
                expect(master, "界".encode())
                expected = bytearray(initial)
                samples = []
                for i in range(WARMUP + KEYS):
                    marker = chr(0x4e00 + i).encode()
                    expected.extend(marker)
                    start = time.perf_counter_ns()
                    if os.write(master, marker) != len(marker):
                        raise OSError("Partial key write")
                    expect(master, marker)
                    elapsed = time.perf_counter_ns() - start
                    if i >= WARMUP:
                        samples.append(elapsed)
                send(master, b"\x13")
                _, err = child.communicate(timeout=5)
                out.seek(0)
                if child.returncode or err or out.read() != expected:
                    raise RuntimeError(f"Submitted bytes or exit status differ for {program}")
                if termios.tcgetattr(slave) != original:
                    raise RuntimeError("Terminal settings were not restored")
                return samples
            finally:
                if child.poll() is None:
                    child.kill()
                    child.wait()
                child.stderr.close()
    finally:
        os.close(master)
        os.close(slave)


def summary(ns):
    values = sorted(ns)
    return {f"p{p}": round(values[math.ceil(p / 100 * len(ns)) - 1] / 1000, 2)
            for p in (50, 95, 99, 100)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--zig", type=Path, default=ROOT / "dist/linux-x64/bin/compose")
    parser.add_argument("--rust", type=Path)
    parser.add_argument("--go", type=Path)
    parser.add_argument("--rounds", type=int, default=3)
    args = parser.parse_args()
    if args.rounds < 1:
        parser.error("expected at least one round")
    binaries = {key: path.resolve() for key, path in vars(args).items() if isinstance(path, Path)}
    order = list(binaries)
    results = {key: {case: [] for case in DRAFTS} for key in order}
    for _ in range(args.rounds):
        for key in order:
            for case, draft in DRAFTS.items():
                results[key][case].extend(run(binaries[key], draft))
        order = order[1:] + order[:1]
    print(json.dumps({
        "metric": "microseconds from UTF-8 input write to observed glyph on the PTY master",
        "scope": "80x24 NO_COLOR. Includes scheduling and observer. Excludes terminal display, startup and paste.",
        "platform": [platform.system(), platform.release(), platform.machine(), platform.python_version()],
        "sha256": {key: hashlib.sha256(path.read_bytes()).hexdigest() for key, path in binaries.items()},
        "setup": {"rounds": args.rounds, "warmup": WARMUP, "keysPerRun": KEYS,
                  "prefixBytesBeforeMarker": {key: len(value) for key, value in DRAFTS.items()}},
        "latencyUs": {key: {case: summary(samples) for case, samples in cases.items()}
                      for key, cases in results.items()},
    }, indent=2))


if __name__ == "__main__":
    main()
