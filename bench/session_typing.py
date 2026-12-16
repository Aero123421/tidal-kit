"""Measure input echo on a POSIX PTY while a live Kitty image changes."""
from hashlib import sha256
import json
import platform
import subprocess
import math
from pathlib import Path
import sys
import tempfile
import time

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "tests"))
from session_view import ROOT, SYNC_END, TRANSMIT, area, record, session


def measure(folder, cap, pixels, max_fps=None):
    pages = [(ROOT / "examples/review" / name).read_bytes() for name in ("desktop.png", "mobile.png")]
    log, slot = folder / "events.jsonl", folder / "live.png"
    slot.write_bytes(pages[0])
    log.write_bytes(record(agent="Browser", text="Initial", image=1))
    cmd = ["node", "bindings/js/cli.js", "session", "--kitty", "--live-images", "--events", log, slot]
    if cap:
        cmd.extend(["--preview-max", cap])
    if max_fps is not None:
        cmd.extend(["--max-fps", str(max_fps)])
    samples = []

    def run(size, wait, send, append, output):
        if area(wait(TRANSMIT, SYNC_END)) != pixels[0]:
            raise RuntimeError("Incomplete initial image")
        send(b"/")
        wait(b"Enter confirm")
        for i in range(12):
            side = (i + 1) % 2
            slot.write_bytes(pages[side])
            append(record(agent="Browser", text=f"Frame {i}", image=1))
            frame = bytearray()
            for j in range(8):
                # Unique multibyte markers cannot occur in Kitty base64.
                marker = chr(0x6000 + 8 * i + j).encode()
                start = time.monotonic_ns()
                send(marker)
                chunk = wait(marker)
                samples.append((time.monotonic_ns() - start) / 1e6)
                frame.extend(chunk)
            # Key echoes can split one upload across synchronized blocks.
            # Drain any remaining tiles before overwriting the live slot.
            while area(frame) < pixels[side]:
                frame.extend(wait(TRANSMIT, SYNC_END))
            if area(frame) != pixels[side] or frame.count(TRANSMIT) != frame.count(b"m=0;"):
                raise RuntimeError(f"Incomplete image update {i}")
        send(b"\x03")

    output = session(log, cmd, run)
    samples.sort()

    def percentile(p):
        return round(samples[math.ceil(p * len(samples)) - 1], 2)

    return dict(previewMax=cap or "default", maxFps=max_fps or 120, keys=len(samples), replacements=12,
                p50ms=percentile(.50), p95ms=percentile(.95), maxms=percentile(1),
                ptyBytes=len(output))


if __name__ == "__main__":
    cases = [
        (None, (1280 * 820, 390 * 790), 30),
        (None, (1280 * 820, 390 * 790), None),
        ("480x360", (480 * 307, 177 * 360), 30),
        ("480x360", (480 * 307, 177 * 360), 120),
    ]
    trials = []
    # Each configuration runs once in each position. Each measurement starts
    # a new CLI with an empty log and an independent pseudo-terminal.
    for i in range(len(cases)):
        for args in cases[i:] + cases[:i]:
            with tempfile.TemporaryDirectory() as directory:
                trials.append(dict(round=i + 1, **measure(Path(directory), *args)))

    paths = ["bench/session_typing.py", "tests/session_view.py", "bindings/js/cli.js",
             "bindings/js/session-starter.js", "bindings/js/app.js", "bindings/js/tty-output.js",
             "bindings/js/attachments.js", "bindings/js/session.js", "bindings/js/sources.js", "bindings/js/tidal.wasm",
             "bindings/js/image-worker.js", "bindings/js/image-cells.js", "bindings/js/pixels.js",
             "bindings/js/image-panes.js", "bindings/js/fit-kitty.js", "bindings/js/index.js", "bindings/js/abi.js",
             "bindings/js/pixel.wasm", "examples/review/desktop.png", "examples/review/mobile.png"]
    print(json.dumps({
        "version": json.loads((ROOT / "bindings/js/package.json").read_bytes())["version"],
        "node": subprocess.check_output(["node", "--version"], text=True).strip(),
        "platform": sys.platform, "arch": platform.machine(), "columns": 120, "rows": 32,
        "sha256": {name: sha256((ROOT / name).read_bytes()).hexdigest() for name in paths},
        "trials": trials,
    }, indent=2))
