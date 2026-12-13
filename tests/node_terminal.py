"""Linux PTY tests against the public Node session, never the parent terminal."""
import fcntl
import os
from pathlib import Path
import pty
import select
import signal
import struct
import subprocess
import sys
import tempfile
import termios
import time

ROOT = Path(__file__).resolve().parents[1]


def probe(action):
    master, slave = pty.openpty()
    fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 38, 190, 0, 0))
    original = termios.tcgetattr(slave)
    env = dict(os.environ, TERM="xterm-256color", COLORTERM="truecolor")
    env.pop("NO_COLOR", None)
    block = action in ("stalled", "signal")
    proc = subprocess.Popen(["node", "examples/session.mjs", "--kitty" if block else "--cells"],
                            cwd=ROOT, env=env, stdin=slave, stdout=slave, stderr=subprocess.PIPE)
    try:
        data = bytearray()
        def until(token):
            deadline = time.monotonic() + 8
            while token not in data:
                if time.monotonic() > deadline or proc.poll() is not None:
                    raise AssertionError((token, proc.returncode, data[-100:]))
                if select.select([master], [], [], .1)[0]:
                    data.extend(os.read(master, 65536))
        if block:
            until(b"\x1b_Ga=T")
            time.sleep(.08)  # Leave the real PTY queue full.
            start = time.monotonic()
            if action == "stalled":
                os.write(master, b"q")
            else:
                proc.send_signal(signal.SIGTERM)
            proc.wait(timeout=2)
            print("PASS blocked reader",action,round((time.monotonic()-start)*1000),"ms")
        else:
            until(b"Sample replay")
            os.write(master, b"/\x1b[200~partial")
            until(b"Enter confirm")
            time.sleep(.66)
            os.write(master, b"\x03")
            until(b"\x1b[?1049l")
            proc.wait(timeout=3)
            print("PASS interrupted paste and mode cleanup")
        assert proc.returncode == 0, proc.stderr.read()[:350]
        assert termios.tcgetattr(slave) == original
    finally:
        if proc.poll() is None:
            proc.kill()
        proc.wait()
        proc.stderr.close()
        os.close(slave)
        os.close(master)


def typing_during_upload():
    # A character sent just after a file change could beat the decoder.
    # Send it only after the PTY has started receiving the replacement image.
    sys.path.insert(0, str(ROOT / "tests"))
    from session_view import SYNC_END, TRANSMIT, area, record, session

    desktop, mobile = [(ROOT / "examples/review" / name).read_bytes()
                       for name in ("desktop.png", "mobile.png")]
    with tempfile.TemporaryDirectory() as tmp:
        log, slot = Path(tmp) / "live.jsonl", Path(tmp) / "slot.png"
        cmd = ["node", "bindings/js/cli.js", "session", "--kitty", "--max-fps", "120",
               "--live-images", "--events", log, slot]
        slot.write_bytes(desktop)
        log.write_bytes(record(agent="Browser", text="Initial", image=1))

        def run(size, wait, send, append, output):
            assert area(wait(TRANSMIT, SYNC_END)) == 1280 * 820
            send(b"/")
            wait(b"Enter confirm")
            for image, pixels, key in ((mobile, 390 * 790, "東"), (desktop, 1280 * 820, "京")):
                slot.write_bytes(image)
                append(record(agent="Browser", text="Updated", image=1))
                before = wait(TRANSMIT)
                assert SYNC_END not in output[output.rindex(TRANSMIT):]
                marker = key.encode()
                send(marker[:1])
                send(marker[1:])
                tail = wait(SYNC_END)
                assert area(before + tail) == pixels
                assert marker not in tail
                assert TRANSMIT not in wait(marker)
            send(b"\x03")

        session(log, cmd, run)
    print("PASS input during Kitty upload, completed frame, no repeated upload")


def image_panes():
    from session_view import DELETE, SYNC_END, TRANSMIT, session

    # Exercise public runApp with both draw calls, including a live occluder
    # and a second image which must survive the first being covered.
    script = """
        import { runApp } from "./bindings/js/index.js";
        import { PixelSurface } from "./bindings/js/pixels.js";
        const image = await PixelSurface.create(2, 2);
        let state = "a";
        try {
          await runApp({
            images: "kitty",
            draw(ui) {
              ui.clear();
              const box = { x: 2, y: 2, width: 6, height: 3, fit: "stretch" };
              image.clear(0x112233).drawTo(ui, box).clear(0);
              ui.drawRGB(1, 1, Uint8Array.of(17, 34, 51),
                { ...box, x: ui.width - 8, width: state === "w" ? 4 : 6 });
              if (state === "m") ui.text(3, 3, "Menu");
              if (state === "s" && !ui.snapshot().includes("▀")) throw Error("missing cell fallback");
              ui.text(0, 0, state);
            },
            onEvent(e) { if (e.type === "key") state = e.text; },
          });
        } finally { image.destroy(); }
    """

    def run(size, wait, send, append, output):
        def frame(n, removed):
            data = wait(SYNC_END)
            assert data.count(TRANSMIT) == n and data.count(DELETE) == removed, data[-500:]
            assert data.count(b"\x1b7") == data.count(b"\x1b8") == 1
            return data

        first = frame(2, 0)
        assert b"\x1b[3;3H" + TRANSMIT in first and b";ESIzESIzESIzESIz\x1b\\" in first
        assert b"\x1b[3;113H" + TRANSMIT in first
        send(b"i")  # Same images. Only a one-character label changes.
        wait(b"mi")
        send(b"m")
        popup = frame(0, 1)
        assert b"Menu" in popup and "▀".encode() in popup
        send(b"r")
        frame(1, 0)
        send(b"w")  # Change only the right-hand image pane's geometry.
        frame(1, 1)
        size(72, 20)
        assert b"\x1b[3;65H" + TRANSMIT in frame(2, 2)
        send(b"s")
        frame(0, 2)
        send(b"r")
        frame(2, 0)
        send(b"\x03")
        frame(0, 2)

    session(None, ["node", "--input-type=module", "-e", script], run)
    print("PASS Node image panes, popover fallback, idle diff, resize, cursor and cleanup")


if __name__ == "__main__":
    if sys.platform == "linux" and os.path.isdir("/proc/self/fd"):
        for kind in ("stalled", "signal", "paste"):
            probe(kind)
        typing_during_upload()
        image_panes()
    else:
        print("SKIP Linux procfs terminal tests")
