"""Exercise the Node session CLI on a POSIX PTY with an offline JSONL producer."""
import base64
import fcntl
import hashlib
import json
import os
from pathlib import Path
import pty
import re
import select
import signal
import struct
import subprocess
import tempfile
import termios
import time
import zlib

ROOT = Path(__file__).resolve().parents[1]
OSC52 = b"\x1b]52;"
TRANSMIT = b"\x1b_Ga=T"
DELETE = b"\x1b_Ga=d"
SYNC_END = b"\x1b[?2026l"


def record(**entry):
    return json.dumps(entry, ensure_ascii=False).encode() + b"\n"


def session(log, cmd, run, *, reader_bytes_per_second=None):
    master, slave = pty.openpty()
    before = termios.tcgetattr(slave)
    env = {**os.environ, "TERM": "xterm-256color", "COLORTERM": "truecolor"}
    env.pop("NO_COLOR", None)
    output = bytearray()
    cursor = 0
    proc = None

    def size(cols, rows):
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))
        if proc:
            # A child attached to this PTY need not own its foreground process group.
            proc.send_signal(signal.SIGWINCH)

    def wait(*markers):
        # Synchronize on output, not on expected polling/decoding times. Keep
        # trailing bytes for the next assertion even when PTY reads coalesce.
        nonlocal cursor
        start = cursor
        deadline = time.monotonic() + 12
        for marker in markers:
            scan = cursor
            while True:
                found = output.find(marker, scan)
                if found >= 0:
                    cursor = found + len(marker)
                    break
                # A Kitty upload can span hundreds of PTY reads. Retain only
                # enough overlap for a marker split across two reads.
                scan = max(cursor, len(output) - len(marker) + 1)
                remaining = deadline - time.monotonic()
                if remaining <= 0 or not select.select([master], [], [], min(.25, remaining))[0]:
                    if remaining <= 0 or proc.poll() is not None:
                        raise AssertionError((cmd, marker, proc.poll(), bytes(output[-300:])))
                    continue
                chunk = os.read(master, 4096 if reader_bytes_per_second else 65536)
                if reader_bytes_per_second:
                    time.sleep(len(chunk) / reader_bytes_per_second)
                output.extend(chunk)
        return output[start:cursor]

    def send(data):
        assert os.write(master, data) == len(data)

    def append(data):
        with log.open("ab") as stream:
            stream.write(data)

    try:
        size(120, 32)
        proc = subprocess.Popen(cmd, cwd=ROOT, env=env, stdin=slave, stdout=slave, stderr=subprocess.PIPE)
        run(size, wait, send, append, output)
        wait(b"\x1b[?2004l", b"\x1b[?25h", b"\x1b[?1049l")
        assert proc.wait(timeout=5) == 0
        assert termios.tcgetattr(slave) == before
        return output
    finally:
        if proc:
            if proc.poll() is None:
                proc.kill()
            proc.wait()
            error = proc.stderr.read()
            if error:
                print(error[:500])
            proc.stderr.close()
        os.close(master)
        os.close(slave)


def restart(log, mode):
    # Session rebuilds the transcript. Review keeps its rolling activity
    # history just as it does when a log is replaced by rename.
    log.write_bytes(record(agent="Build", text="RUNNING"))
    cmd = ["node", "bindings/js/cli.js", mode, "--cells", "--events", log]

    def run(size, wait, send, append, output):
        wait(b"RUNNING")
        log.write_bytes(record(agent="Build", text="success"))
        wait(b"success")
        size(110, 28)
        frame = wait(b"success")
        assert (b"RUNNING" in frame) == (mode == "review"), frame
        append(record(agent="Build", text="next-stage"))
        wait(b"next-stage")
        send(b"q")

    session(log, cmd, run)
    print("PASS", mode, "same-size JSONL restart and subsequent append")


def exercise(log, with_images):
    # The first poll reads two entries plus the beginning of a split UTF-8 scalar.
    needle = "q確認y"
    original = needle + " folded-result"
    update = record(id="stream", agent="Writer", text="更新 tail-start", state="running",
                    **({"image": 1} if with_images else {}))
    split = update.index("更".encode()) + 1
    log.write_bytes(
        record(agent="Browser", kind="tool", text=original, **({"image": 2} if with_images else {}))
        + record(agent="Editor", text="second-entry", **({"image": 1} if with_images else {}))
        + b"bad-json\n" + update[:split]
    )
    cmd = ["node", "bindings/js/cli.js", "session", "--events", log]
    if with_images:
        cmd += ["--clipboard", "--kitty", "examples/review/desktop.png", "examples/review/mobile.png"]

    def run(size, wait, send, append, output):
        wait(b"\x1b[?1049h", b"\x1b[?2004h", b"1 skipped", b"second-entry")
        if with_images:
            wait(TRANSMIT, SYNC_END)
        assert b"folded-result" not in output
        send(b"/")
        wait(b"Enter confirm")
        # Even quit and copy shortcuts inside a paste are just search text.
        send(b"\x1b[200~" + needle.encode() + b"\x1b[201~")
        wait(needle.encode())
        send(b"\r")
        if with_images:
            wait(b"mobile")
        wait(b"folded-result")
        if with_images:
            wait(DELETE, TRANSMIT, SYNC_END)
        append(update[split:])
        wait("更新".encode(), b"tail-start")
        append(record(id="stream", delta=" delta-piece", state="done"))
        wait(b"delta-piece")

        # A resize forces a complete frame, proving the user is still reading
        # the first entry and the streamed delta did not create a fourth one.
        size(84, 24)
        wait(b"Read   1 / 3", b"folded-result", b"delta-piece")
        if with_images:
            wait(DELETE)
        assert OSC52 not in output
        # A background copy or quit must not act on the current entry.
        send(b"\x1b[Oyq\x1b[Iy")
        if with_images:
            wait(b"Copy requested", OSC52 + b"c;" + base64.b64encode(original.encode()) + b"\x1b\\")
        else:
            wait(b"Clipboard off")

        send(b"\x1b[F")  # End resumes following.
        wait(b"Live   3 / 3")
        append(record(agent="Reviewer", text="live-update"))
        wait(b"live-update")
        size(30, 8)
        wait("34 × 9".encode())
        size(120, 32)
        wait(b"Live   4 / 4")
        if with_images:
            wait(b"desktop.png", TRANSMIT, SYNC_END)
        send(b":")
        wait(b"Enter confirm")
        send(b"\x1b[200~q\ny\x1b[201~\r")
        wait(b"Local note", b"q y")
        if with_images:
            # Cell text can arrive before the last image tile. Force a new
            # placement and wait for the complete frame before checking clean
            # shutdown. node_terminal.py covers exit during a blocked write.
            size(128, 34)
            wait(b"Local note", TRANSMIT, SYNC_END)
        send(b"q" if with_images else b"\x03")
        if with_images:
            wait(DELETE)
    output = session(log, cmd, run)
    assert output.count(OSC52) == int(with_images)
    assert (TRANSMIT in output) == with_images
    print("PASS session", "kitty + opt-in copy" if with_images else "text + clipboard off",
          "paste, search, stream, follow, resize, note and cleanup")


def area(frame):
    tiles = re.findall(rb"\x1b_Ga=T,f=24,s=(\d+),v=(\d+),", frame)
    return sum(int(w) * int(h) for w, h in tiles)


def live_patch(log):
    # A one-pixel edit must leave every unaffected Kitty tile in place.
    def chunk(tag, payload):
        return struct.pack(">I", len(payload)) + tag + payload + struct.pack(">I", zlib.crc32(tag + payload))

    width, height = 448, 224
    slot = log.with_suffix(".png")
    header = chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
    pixels = bytearray((width * 3 + 1) * height)

    def write(red):
        pixels[1] = red
        slot.write_bytes(b"\x89PNG\r\n\x1a\n" + header + chunk(b"IDAT", zlib.compress(pixels)) + chunk(b"IEND", b""))

    write(0)
    log.write_bytes(record(agent="Browser", text="Initial", image=1))
    cmd = ["node", "bindings/js/cli.js", "session", "--live-images", "--kitty", "--events", log, slot]

    def run(size, wait, send, append, output):
        assert area(wait(TRANSMIT, SYNC_END)) == width * height
        write(255)
        append(record(agent="Browser", text="Edited", image=1))
        delta = wait(TRANSMIT, SYNC_END)
        assert DELETE not in delta
        assert delta.count(TRANSMIT) == delta.count(b"m=0;") == 1
        assert 0 < area(delta) < width * height
        send(b"q")

    session(log, cmd, run)
    print("PASS one-pixel live edit retains the pane and replaces only the affected tile")


def replacement(log, live=False, replay=False):
    slot = log.with_suffix(".png")
    desktop = (ROOT / "examples/review/desktop.png").read_bytes()
    mobile = (ROOT / "examples/review/mobile.png").read_bytes()
    slot.write_bytes(mobile if replay else desktop)
    first = record(agent="Browser", text="first", image=1)
    second = record(agent="Browser", text="replacement", image=1)
    # Separate repeated slot references across multiple 64 KiB read chunks.
    log.write_bytes(first + (record(kind="tool", text="x" * 65536) + second if replay else b""))
    cmd = ["node", "bindings/js/cli.js", "session", "--events", log, "--kitty", slot]
    if live:
        cmd.append("--live-images")

    def run(size, wait, send, append, output):
        frame = wait(TRANSMIT, SYNC_END)
        assert area(frame) == (390 * 790 if replay else 1280 * 820)
        send(b"\x1b[H")
        if replay:
            wait(b"Read   1 / 3", b"Capture expired", DELETE)
            send(b"q")
            return
        wait(b"Read")
        slot.write_bytes(mobile)
        append(second)
        wait(b"replacement")
        if live:
            assert area(wait(TRANSMIT, SYNC_END)) == 390 * 790
        else:
            send(b"\x1b[F")
            assert area(wait(TRANSMIT, SYNC_END)) == 390 * 790
            send(b"\x1b[H")
            assert area(wait(TRANSMIT, SYNC_END)) == 1280 * 820
            send(b"r")
            wait(b"Capture fixed")
        # Inspect the actual Kitty tile dimensions again on a fresh layout.
        size(127, 35)
        label = b"Live " + slot.name.encode() if live else b"#" + hashlib.sha256(desktop).hexdigest()[:8].encode()
        frame = wait(b"Read   1 / 2", label, TRANSMIT, SYNC_END)
        assert area(frame) == (390 * 790 if live else 1280 * 820)
        send(b"q")

    session(log, cmd, run)
    print("PASS session", "expired replay" if replay else "explicit live slot" if live else "immutable capture")


def preview(log):
    cli = ["node", "bindings/js/cli.js", "session", "--preview-max"]
    for args in ([], ["0x360"], ["480"], ["480x961"], ["1281x360"], ["480x360px"]):
        result = subprocess.run(cli + args, cwd=ROOT, capture_output=True, timeout=5)
        assert result.returncode == 1 and b"--preview-max WIDTHxHEIGHT" in result.stderr

    log.write_bytes(record(agent="Browser", text="wide", image=1))
    slot = log.with_suffix(".png")
    slot.write_bytes((ROOT / "examples/review/desktop.png").read_bytes())
    cmd = cli + ["480x360", "--max-fps", "120", "--kitty", "--live-images", "--events", log, slot]

    def run(size, wait, send, append, output):
        # Z changes placement only. The same box-filtered capture is reused.
        assert area(wait(TRANSMIT, SYNC_END)) == 480 * 307
        send(b"z")
        assert area(wait(TRANSMIT, SYNC_END)) == 480 * 307
        send(b"z")
        assert area(wait(TRANSMIT, SYNC_END)) == 480 * 307
        send(b"/")
        wait(b"Enter confirm")
        # Find pins the first entry. Its live slot still receives updates.
        slot.write_bytes((ROOT / "examples/review/mobile.png").read_bytes())
        append(record(agent="Browser", text="portrait", image=1))
        assert area(wait(TRANSMIT, SYNC_END)) == 177 * 360
        send("検索".encode())
        assert TRANSMIT not in wait("検索".encode())
        send(b"\x03")

    session(log, cmd, run)
    print("PASS session preview dimensions, zoom, typing and invalid limits")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        for mode in ("session", "review"):
            restart(Path(directory) / "restart.jsonl", mode)
        preview(Path(directory) / "preview.jsonl")
        live_patch(Path(directory) / "patch.jsonl")
        for images in (False, True):
            exercise(Path(directory) / "events.jsonl", images)
        for mode in ({}, {"live": True}, {"replay": True}):
            replacement(Path(directory) / "capture.jsonl", **mode)
