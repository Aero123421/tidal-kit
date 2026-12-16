"""Linux PTY tests against the public Node session, never the parent terminal."""
import fcntl
import os
from pathlib import Path
import pty
import re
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
    block = action in ("stalled", "signal", "stderr")
    command = ["node", "examples/session.mjs", "--kitty" if block else "--cells"]
    stdout, stderr = slave, subprocess.PIPE
    if action == "resize":
        command = ["node", "--input-type=module", "-e", """
            import { runApp } from "./bindings/js/index.js";
            import assert from "node:assert/strict";
            // Initialize Node's own stream listeners before measuring ours.
            void process.stdout; void process.stderr;
            const before = process.listeners("SIGWINCH");
            await runApp({
              draw(ui) {
                ui.clear();
                ui.text(0, 0, "Header");
                ui.text(0, ui.height - 1, "Footer");
              },
            });
            assert.deepEqual(process.listeners("SIGWINCH"), before);
        """]
    if action == "stderr":
        command = ["node", "--input-type=module", "-e", """
            import { runApp } from "./bindings/js/index.js";
            import { randomBytes } from "node:crypto";
            const pixels = randomBytes(1024 * 512 * 3);
            let moves = 0;
            await runApp({
              terminal: "stderr", images: "kitty", mouse: true, hover: true,
              draw(ui) { ui.drawRGB(1024, 512, pixels, {fit: "stretch"}); },
              onEvent(event, {stop}) {
                if (event.type === "mouse" && event.kind === "move" && event.button === "none" &&
                    event.x === moves % 2 && event.y === 1) moves++;
                if (event.type === "key" && event.text === "海" && moves === 256) stop();
              },
            });
        """]
        stdout, stderr = subprocess.PIPE, slave
    proc = subprocess.Popen(command, cwd=ROOT, env=env, stdin=slave, stdout=stdout, stderr=stderr)
    try:
        data = bytearray()
        def until(token):
            deadline = time.monotonic() + 8
            while token not in data:
                if time.monotonic() > deadline or proc.poll() is not None:
                    raise AssertionError((token, proc.returncode, data[-100:]))
                if select.select([master], [], [], .1)[0]:
                    data.extend(os.read(master, 65536))
        if action == "resize":
            until(b"Footer")
            data.clear()
            # Freeze only this child while the PTY shrinks and returns to
            # its prior size. Node observes a single, same-size SIGWINCH.
            proc.send_signal(signal.SIGSTOP)
            _, status = os.waitpid(proc.pid, os.WUNTRACED)
            assert os.WIFSTOPPED(status)
            for rows, cols in ((5, 20), (38, 190)):
                fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))
            proc.send_signal(signal.SIGWINCH)
            proc.send_signal(signal.SIGCONT)
            until(b"Footer")
            assert b"Header" in data
            os.write(master, b"\x03")
            until(b"\x1b[?1049l")
            proc.wait(timeout=3)
            print("PASS same-size SIGWINCH repaints plain cells and releases listeners")
        elif block:
            until(b"\x1b_Ga=T")
            time.sleep(.08)  # Leave the real PTY queue full.
            start = time.monotonic()
            if action == "stalled":
                os.write(master, b"q")
            elif action == "stderr":
                assert b"\x1b[?1006h\x1b[?1003h" in data
                assert b"\x1b[?1002" not in data and b"\x1b[?1016" not in data
                # The key must still reach the application before output drains.
                burst = b"\x1b[<35;1;2M\x1b[<35;2;2M" * 128 + "海".encode()
                assert os.write(master, burst) == len(burst)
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
        assert proc.returncode == 0, (proc.stderr or proc.stdout).read()[:350]
        if action == "stderr":
            assert proc.stdout.read() == b""
        assert termios.tcgetattr(slave) == original
    finally:
        if proc.poll() is None:
            proc.kill()
        proc.wait()
        (proc.stderr or proc.stdout).close()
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
                # An echo cannot split a tile or a synchronized block.
                # A change in drain rate may pause the remaining tiles
                # again, even if there is only one input event.
                frame = before + wait(SYNC_END)
                assert marker not in frame
                assert frame.count(TRANSMIT) == frame.count(b"m=0;")
                assert TRANSMIT not in wait(marker)
                while area(frame) < pixels:
                    part = wait(TRANSMIT, SYNC_END)
                    assert part.count(TRANSMIT) == part.count(b"m=0;")
                    frame += part
                assert area(frame) == pixels
                ids = re.findall(rb"\x1b_Ga=T,[^;]*?,i=(\d+),", frame)
                assert len(set(ids)) == len(ids) == frame.count(TRANSMIT)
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
        const chart = new Uint8Array(224 * 64 * 3).fill(127);
        let state = "a";
        try {
          await runApp({
            images: "kitty",
            draw(ui) {
              ui.clear();
              const box = { x: 2, y: 2, width: 6, height: 3, fit: "stretch" };
              if (["h", "p", "k"].includes(state)) {
                ui.drawRGB(224, 64, chart, { ...box, width: 28, height: 4 });
                if (state !== "h") ui.text(4, 3, state === "k" ? "DEF" : "ABC");
              } else image.clear(0x112233).drawTo(ui, box).clear(0);
              // Inspection must leave the queued image intact.
              if (ui.region(box).cellAt(0, 0) !== null || ui.cellAt(0, 0)?.text !== " ")
                throw Error("invalid pending image cell");
              const m = ui.region(box).measureImage();
              if (m.kind !== "estimated" || m.width !== 48 || m.height !== 48 ||
                  m.rasterWidth !== 48 || m.rasterHeight !== 48) throw Error("invalid image metrics");
              ui.drawRGB(1, 1, Uint8Array.of(17, 34, 51),
                { ...box, x: ui.width - 8, width: state === "w" ? 4 : 6 });
              if (state === "m") ui.text(3, 3, "Menu");
              if (state === "s" && (!ui.snapshot().includes("▀") ||
                  !ui.snapshotSvg({ vectorDots: true }).includes("<svg")))
                throw Error("missing cell fallback");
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
        # A 224×64 chart over 28×4 cells has two tiles. An opaque label
        # rearranges only the left tile; the right tile and second pane stay put.
        send(b"h")
        chart = frame(2, 1)
        first_id = chart.split(TRANSMIT, 1)[1].split(b",i=", 1)[1].split(b",", 1)[0]
        send(b"p")
        covered = frame(0, 1)
        assert b"ABC" in covered and "▀".encode() not in covered
        assert b"a=d,d=i,i=" + first_id + b"," in covered
        assert covered.count(b"\x1b_Ga=p,i=" + first_id + b",") == 4
        assert b"\x1b[4;8H\x1b_Ga=p,i=" + first_id + b",p=3,x=40,y=16,w=72,h=16,c=9,r=1," in covered
        send(b"k")
        assert b"\x1b_G" not in wait(b"DEF")  # same mask, changed label only
        send(b"h")
        uncovered = frame(0, 1)
        assert b"\x1b[3;3H\x1b_Ga=p,i=" + first_id + b",p=1,x=0,y=0,w=112,h=64,c=14,r=4," in uncovered
        send(b"r")
        frame(1, 2)
        send(b"w")  # Change only the right-hand image pane's geometry.
        frame(1, 1)
        size(72, 20)
        assert b"\x1b[3;65H" + TRANSMIT in frame(2, 2)
        # Both snapshots retain pending graphics. Only the right pane
        # changes width from 4 to 6, so only that upload should be replaced.
        send(b"s")
        exported = frame(1, 1)
        assert b"\x1b[3;65H" + TRANSMIT in exported and "▀".encode() not in exported
        send(b"r")
        unchanged = wait(b"mr")
        assert TRANSMIT not in unchanged and DELETE not in unchanged
        send(b"\x03")
        frame(0, 2)

    session(None, ["node", "--input-type=module", "-e", script], run)
    print("PASS Node image panes, cropped and fallback popovers, idle diff, resize, cursor and cleanup")


def measured_pointer():
    from session_view import SYNC_END, TRANSMIT, session

    script = """
        import { runApp } from "./bindings/js/index.js";
        let status = "";
        await runApp({
          images: "kitty", mouse: true, hover: true, mousePixels: "zero-based",
          draw(ui, frame) {
            ui.clear();
            const box = { x: 1, y: 2, width: 4, height: 2, fit: "stretch" };
            const m = ui.measureImage(box), c = frame.cellPixels;
            if (m.kind !== (c ? "measured" : "estimated") ||
                m.width !== 4 * (c?.width ?? 8) || m.height !== 2 * (c?.height ?? 16))
              throw Error("image and pointer geometry differ");
            const rgb = new Uint8Array(m.width * m.height * 3).fill(127);
            ui.drawRGB(m.width, m.height, rgb, box);
            ui.text(0, 0, status);
          },
          onEvent(e) {
            if (e.type !== "mouse") throw Error("unexpected input: " + e.type);
            if (e.cancelled && !e.pixel) status = "CANCEL";
            else if (e.kind === "press" && e.x === 1 && e.y === 2 &&
                     e.pixel?.x === 19 && e.pixel.y === 42) status = "HOLD";
            else if (e.kind === "move" && e.x === 0 && e.y === 2 &&
                     e.pixel?.x === 11 && e.pixel.y === 40) status = "MOVE";
            else throw Error("bad coordinates " + JSON.stringify(e));
          },
        });
    """

    def run(size, wait, send, append, output):
        def image(w, h):
            frame = wait(TRANSMIT, SYNC_END)
            assert f"s={w},v={h},".encode() in frame, frame[-300:]

        wait(b"\x1b[16t")
        image(32, 32)
        send(b"\x1b[6;21;")
        send(b"10t")
        wait(b"\x1b[?1016$p")
        image(40, 42)
        send(b"\x1b[?1016;2$y")
        wait(b"\x1b[?1016h\x1b[?1016$p")
        send(b"\x1b[?1016;1$y\x1b[<0;19;42M")
        wait(b"HOLD")
        # Font zoom can change pixel metrics without a grid size change.
        for cols, rows in [(120, 32), (80, 20)]:
            size(cols, rows)
            wait(b"\x1b[16t", b"CANCEL")
            image(32, 32)
            send(b"\x1b[6;20;12t")
            image(48, 40)
        send(b"\x1b[<35;11;40M")
        wait(b"MOVE")
        send(b"\x03")
        wait(b"\x1b[?1016l", b"\x1b[0m")

    data = session(None, ["node", "--input-type=module", "-e", script], run)
    assert data.count(b"\x1b[16t") == 3
    assert data.count(b"\x1b[?1016h") == data.count(b"\x1b[?1016l") == 1
    print("PASS measured Node image panes, pixel pointer, zoom, resize and reset")


def reduced_motion():
    """Either preference sets initial playback. Space overrides it."""
    from session_view import session

    pixels = ["--input-type=module", "-e",
              'import { start } from "./bindings/js/pixel-starter.js"; await start();']
    # The changed footer can reuse the common p of play and pause.
    for script, primary, alias, initial, toggled in (
        (pixels, "YeS", "", b"Space play", b"ause"),
        (pixels, "", "1", b"Space play", b"ause"),
        (pixels, "0", "", b"Space pause", b"lay"),
        (["bindings/js/demo.js"], "", "on", b"HOLD", b"LIVE"),
        (["bindings/js/demo.js"], "", "", b"LIVE", b"HOLD"),
    ):
        def run(size, wait, send, append, output):
            # The key and its label can use separate SGR styles.
            first = re.sub(rb"\x1b\[[0-9;:]*m", b"", wait(b"quit"))
            assert initial in first, (script, primary, alias, first[-180:])
            send(b" ")
            wait(toggled)
            send(b"q")

        session(None, ["env", f"TIDAL_REDUCED_MOTION={primary}", f"REDUCE_MOTION={alias}",
                       "KITTY_WINDOW_ID=", "TERM_PROGRAM=", "node", *script], run)
    print("PASS Node demo and pixel starter honor reduced motion and allow playback")


def data_grid():
    """Run the guide's grid, sort by the second column and select the next record."""
    from session_view import session

    def recipe(name):
        guide = (ROOT / "bindings/js" / name).read_text(encoding="utf-8")
        return next(block.split("\n```", 1)[0] for block in guide.split("```js\n")[1:]
                    if block.startswith("import { runApp, themes }"))

    script = recipe("README.md")
    assert script == recipe("README.ja.md")
    script = script.replace('from "tidal-kit"', 'from "./bindings/js/index.js"')
    script += '\nif (picked?.[0] !== "East") throw Error("Incorrect grid selection");'

    def run(size, wait, send, append, output):
        wait(b"West")
        send(b"\x1b[Cs")
        wait("↑".encode())
        send(b"\x1b[B\r")

    session(None, ["node", "--input-type=module", "-e", script], run)
    print("PASS Node data grid guide, sort and activation")


def failed_command():
    """A rejected activation must unwind through runApp, including TTY reset."""
    from session_view import session

    script = """
        import assert from "node:assert/strict";
        import { runApp, Focus, button } from "./bindings/js/index.js";
        const focus = new Focus();
        await assert.rejects(runApp({
          mouse: true,
          draw(ui) {
            ui.draw(button("Publish", {
              id: "publish",
              async onActivate() { await Promise.resolve(); throw Error("failed"); },
            }), { focus });
          },
          onEvent(e) { focus.dispatch(e); },
        }), /onActivate must be synchronous/);
    """

    def run(size, wait, send, append, output):
        wait(b"Publish")
        send(b"\r")

    output = session(None, ["node", "--unhandled-rejections=strict", "--input-type=module", "-e", script], run)
    assert b"\x1b[?1002l" in output
    print("PASS rejected command, synchronous callback error and terminal reset")


def input_after_slow_draw():
    """Readable continuations must win over an expired partial-sequence timer."""
    from session_view import session

    script = """
        import assert from "node:assert/strict";
        import { writeSync } from "node:fs";
        import { runApp } from "./bindings/js/index.js";
        const pause = new Int32Array(new SharedArrayBuffer(4));
        const expected = ["up", "down", "海", "paste:abc", "escape", "k", "A"];
        let busy = 0;
        await runApp({
          draw(ui) {
            ui.text(0, 0, "ready");
            if (!busy) return;
            writeSync(1, "<drawing>");
            Atomics.wait(pause, 0, 0, busy);
            busy = 0;
          },
          onEvent(e, { stop }) {
            if (e.text === "x" || e.text === "u") {
              busy = e.text === "u" ? 650 : 180;
              return;
            }
            if (e.text === "i") {
              setTimeout(() => setImmediate(() => writeSync(1, "<idle>")), 120);
              return;
            }
            const key = e.type === "paste" ? "paste:" + e.text : e.text || e.code;
            assert.equal(e.alt ?? false, false);
            assert.equal(key, expected.shift());
            writeSync(1, "<ok>");
            if (!expected.length) stop();
          },
        });
        assert.deepEqual(expected, []);
    """

    def run(size, wait, send, append, output):
        wait(b"ready")
        for start, tail in ((b"x\x1b[", b"A"), (b"x\x1bO", b"B"),
                            (b"u\xe6", b"\xb5\xb7"), (b"x\x1b[200~abc\x1b[20", b"1~")):
            send(start)
            wait(b"<drawing>")
            send(tail)
            wait(b"<ok>")
        # An expired standalone Escape is a key. Keep it separate from k,
        # even if k is queued before the drawing callback returns.
        send(b"x\x1b")
        wait(b"<drawing>")
        time.sleep(.08)
        send(b"k")
        wait(b"<ok>", b"<ok>")
        # With an idle event loop an abandoned CSI still expires.
        send(b"i\x1b[")
        wait(b"<idle>")
        send(b"A")
        wait(b"<ok>")

    session(None, ["node", "--input-type=module", "-e", script], run)
    print("PASS queued CSI, SS3, UTF-8 and paste continuations, Escape and idle expiry")


def paste_ownership():
    """A partial paste must never move from a hidden editor into its sibling."""
    from session_view import session

    script = """
        import assert from "node:assert/strict";
        import { runApp, Focus, column, view } from "./bindings/js/index.js";
        const focus = new Focus();
        let a, b, count = 0;
        await runApp({
          draw(ui) {
            a ??= ui.textArea();
            b ??= ui.textArea();
            const wide = ui.width >= 80;
            ui.draw(column({}, view(a, {id:"a"}), ...(wide ? [view(b, {id:"b"})] : [])), { focus });
            ui.text(0, 10, !wide ? "narrow" : focus.id === "b" ? "waiting" : "ready");
          },
          onEvent(e, { stop }) {
            focus.dispatch(e);
            if (e.type !== "paste") return;
            assert.equal(b.value, "");
            if (++count === 1) {
              assert.equal(e.text, "old text");
              assert.equal(a.value, "");
            } else {
              assert.equal(a.value, "fresh");
              stop();
            }
          },
        });
    """

    def run(size, wait, send, append, output):
        wait(b"ready")
        send(b"\t\x1b[200~old ")
        wait(b"waiting")
        size(45, 20)
        wait(b"narrow")
        send(b"text\x1b[201~\x1b[200~fresh\x1b[201~")

    session(None, ["node", "--input-type=module", "-e", script], run)
    print("PASS paste across resize, focus change and fresh paste")


def failed_session_callback():
    """A rejected note must not bypass the normal raw mode cleanup path."""
    from session_view import session

    script = """
        import assert from "node:assert/strict";
        import { runApp } from "./bindings/js/index.js";
        import { SessionView } from "./bindings/js/session.js";
        const chat = new SessionView(undefined, {
          async onSubmit() { throw Error("failed"); },
        });
        chat.transcript.push({ text: "Chat ready" });
        await assert.rejects(runApp({
          mouse: true,
          draw(ui) { chat.draw(ui); },
          onEvent(e) { chat.handle(e); },
        }), /onSubmit must be synchronous/);
    """

    def run(size, wait, send, append, output):
        wait(b"Chat ready")
        send(b":hello\r")

    output = session(None, ["node", "--unhandled-rejections=strict", "--input-type=module", "-e", script], run)
    assert b"\x1b[?1002l" in output
    print("PASS rejected session callback and terminal reset")


def inline_picker():
    """Exercise the exact documented Node prompt on a shell's stderr."""
    bindings = ROOT / "bindings/js"

    def recipe(name):
        source = (bindings / name).read_text(encoding="utf-8")
        return next(code.split("\n```", 1)[0] for code in source.split("```js\n")[1:]
                    if "\nconst files = process.argv.slice(2);" in code.split("\n```", 1)[0])

    code = recipe("README.md")
    assert code == recipe("README.ja.md")
    for mode in ("keyboard", "mouse", "interrupt", "cancel"):
        master, slave = pty.openpty()

        def own_terminal():
            os.setsid()
            fcntl.ioctl(2, termios.TIOCSCTTY, 0)

        def size(cols, rows):
            fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))

        size(50, 11)
        before = termios.tcgetattr(slave)
        flags = fcntl.fcntl(slave, fcntl.F_GETFL)
        args = ["node", "--input-type=module", "-e", code, "choose.mjs", "alpha.csv", "海.csv", "ink.csv"]
        proc = subprocess.Popen(args, cwd=bindings, stdin=slave, stdout=subprocess.PIPE,
                                stderr=slave, preexec_fn=own_terminal, env=dict(os.environ, TERM="xterm-256color"))
        data = bytearray()
        offset = 0

        def wait(marker):
            nonlocal offset
            deadline = time.monotonic() + 6
            while True:
                start = data.find(marker, offset)
                if start >= 0:
                    offset = start + len(marker)
                    return
                if time.monotonic() > deadline or not select.select([master], [], [], .2)[0]:
                    if time.monotonic() > deadline or proc.poll() is not None:
                        raise AssertionError((mode, marker, data[-300:]))
                    continue
                data.extend(os.read(master, 65536))

        try:
            wait(b"alpha.csv")
            wait(b"\x1b[3A")
            expected = b""
            if mode == "keyboard":
                size(50, 8)  # same logical height but the block may have moved
                wait(b"alpha.csv")
                wait(b"\x1b[3A")
                size(18, 2)
                wait(b"alpha.csv")
                wait(b"\x1b[1A")
                size(50, 1)
                wait(b"alpha.csv")
                os.write(master, "\x1b[O\r\x1b[I\x1b[200~海\x1b[201~".encode())
                wait("海".encode())
                os.write(master, b"\r")
                expected = '"海.csv"\n'.encode()
            elif mode == "mouse":
                os.write(master, b"\x1b[<65;4;2M\x1b[<0;4;3M\x1b[<0;4;3m\r")
                expected = b'"alpha.csv"\n'
            elif mode == "cancel":
                os.write(master, b"\x1b")
            else:
                proc.send_signal(signal.SIGTERM)
            wait(b"\x1b[?25h")
            assert proc.wait(timeout=4) == 0, data[-500:]
            assert proc.stdout.read() == expected, mode
            assert termios.tcgetattr(slave) == before and fcntl.fcntl(slave, fcntl.F_GETFL) == flags
            assert b"\r\x1b[J" in data and b"\x1b[?2004l" in data
            assert not re.search(rb"\x1b\[(?:\?1049|\?100[236]|[0-9;]*[Hf]|[23]J)", data)
            row = 0
            for movement in re.findall(rb"\n|\x1b\[\d+A", data):
                row += 1 if movement == b"\n" else -int(movement[2:-1])
                assert 0 <= row < 4
            assert row == 0
        finally:
            if proc.poll() is None:
                proc.kill()
            proc.wait()
            proc.stdout.close()
            os.close(slave)
            os.close(master)
    print("PASS inline picker resize, one-row paste, inherited mouse, signals, cancellation and clean stdout")


def stderr_picker():
    """Run the README picker with separate data, keyboard and UI channels."""
    bindings = ROOT / "bindings/js"
    def picker(readme):
        source = (bindings / readme).read_text(encoding="utf-8")
        return next(block.split("\n```", 1)[0] for block in source.split("```js\n")[1:]
                    if block.startswith("import { readFileSync }"))
    recipe = picker("README.md")
    assert recipe == picker("README.ja.md")
    script = """
        import { runApp } from "tidal-kit";
        import assert from "node:assert/strict";
        const terminal = "stderr";
        await assert.rejects(runApp({terminal:"invalid", draw:assert.fail}), /Unknown terminal/);
        await assert.rejects(runApp({draw:assert.fail}), /interactive/);
        await assert.rejects(runApp({terminal, draw(){ throw Error("paint failed") }}), /paint failed/);
        assert.equal(process.stdin.isRaw, false);
        await runApp({
          terminal, images: "kitty",
          draw(ui) {
            ui.drawRGB(1, 1, Uint8Array.of(30, 90, 170), {y:1, width:4, height:2});
            ui.text(0, 0, "Width " + ui.width);
          },
        });
        assert.equal(process.stdin.isRaw, false);
        console.log("done");
    """
    for mode in ("pipe", "file", "filter", "stale", "reject", "cancel", "signal",
                 "reference", "reference-cancel"):
        master, slave = pty.openpty()
        def configure():
            os.setsid()
            fcntl.ioctl(2, termios.TIOCSCTTY, 0)
        def resize(cols):
            fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 8, cols, 0, 0))
        resize(40)
        attrs = termios.tcgetattr(slave)
        flags = fcntl.fcntl(slave, fcntl.F_GETFL)
        data = bytearray()
        def wait(marker):
            until = time.monotonic() + 5
            while marker not in data:
                if select.select([master], [], [], .1)[0]:
                    data.extend(os.read(master, 65536))
                elif time.monotonic() >= until or proc.poll() is not None:
                    raise AssertionError((mode, marker, data[-500:]))
        items = "Lagoon\n海風\nCoral\n海Kſ\n".encode()
        with tempfile.NamedTemporaryFile() as file:
            file.write(items)
            file.flush()
            cmd = ["node", "--input-type=module", "-e", script if mode == "signal" else recipe]
            if mode.startswith("reference"):
                cmd = ["node", str(ROOT / "examples/reference.mjs")]
            elif mode == "pipe":
                cmd = ["sh", "-c", 'exec "$@" 3<&0 </dev/tty', "sh", *cmd, "pick.mjs", "--pipe"]
            elif mode != "signal":
                cmd.extend(["pick.mjs", file.name])
            env = dict(os.environ, TERM="xterm-kitty")
            env.pop("NO_COLOR", None)
            proc = subprocess.Popen(cmd, stdin=subprocess.PIPE if mode == "pipe" else slave,
                                    stderr=slave, stdout=subprocess.PIPE, cwd=bindings, env=env,
                                    preexec_fn=configure)
            try:
                if mode == "pipe":
                    proc.stdin.write(items)
                    proc.stdin.close()
                if mode == "signal":
                    wait(b"Width 40")
                    wait(b"\x1b_Ga=T")
                    resize(35)
                    wait(b"Width 35")
                    proc.send_signal(signal.SIGTERM)
                    wait(b"\x1b_Ga=d")
                    expected = b"done\n"
                elif mode.startswith("reference"):
                    wait(b"tidal_document_find")
                    resize(90)
                    wait(b"include/tidal.h")
                    if mode == "reference":
                        os.write(master, b"/\x1b[200~tidal_version\x1b[201~\r\r")
                        expected = b"uint32_t tidal_version(void);\n"
                    else:
                        os.write(master, b"q")
                        expected = b""
                else:
                    wait(b"Coral")
                    if mode == "filter":
                        # Query and submit in one read, before a new frame.
                        os.write(master, b"ks\r")
                        expected = "海Kſ\n".encode()
                    elif mode == "stale":
                        # An old row press and release must not redirect Enter
                        # to the unseen first result of a new filter.
                        os.write(master, b"\x1b[200~ks\x1b[201~\x1b[<0;3;2M\x1b[<0;3;2m\r")
                        wait(b"ks")
                        os.write(master, b"\x1b")
                        expected = b""
                    elif mode == "reject":
                        os.write(master, b"\x1b[200~" + b"x" * 513 + b"\x1b[201~\x1b[D\r")
                        wait(b"Input rejected")
                        os.write(master, b"zzz\r")
                        wait(b"No matches")
                        os.write(master, b"\x1b")
                        expected = b""
                    else:
                        os.write(master, b"\x1b" if mode == "cancel" else b"\x1b[B\r")
                        expected = b"" if mode == "cancel" else "海風\n".encode()
                wait(b"\x1b[?1049l")
                assert proc.wait(timeout=4) == 0, data[-500:]
                while select.select([master], [], [], .02)[0]:
                    data.extend(os.read(master, 65536))
                assert proc.stdout.read() == expected
                count = 2 if mode == "signal" else 1
                assert data.count(b"\x1b[?1049h") == data.count(b"\x1b[?1049l") == count
                assert termios.tcgetattr(slave) == attrs
                assert fcntl.fcntl(slave, fcntl.F_GETFL) == flags
            finally:
                if proc.poll() is None:
                    proc.kill()
                proc.wait()
                proc.stdout.close()
                os.close(slave)
                os.close(master)
    print("PASS stderr chooser, redirected data, keyboard, resize, Kitty, signals and cleanup")


def job_control():
    assert os.getsid(0) == os.getpid() and not os.isatty(0)
    # Only the isolated supervisor gets a controlling tty. Its group stands
    # in for a shell which can foreground or background an individual job.
    signal.signal(signal.SIGHUP, signal.SIG_IGN)
    signal.signal(signal.SIGTTOU, signal.SIG_IGN)
    master, slave = pty.openpty()
    fcntl.ioctl(slave, termios.TIOCSCTTY, 0)
    shell = os.getpgrp()
    script = r"""
        import assert from "node:assert/strict";
        import { runApp } from "./bindings/js/index.js";
        const which = process.argv[1], controller = new AbortController();
        const out = which === "stdio" ? process.stderr : process.stdout;
        const existing = () => assert.fail("host signal handler ran");
        if (which === "owned") process.on("SIGTSTP", existing);
        const before = process.listeners("SIGTSTP");
        let keys = "", capture = "OFF", redraw;
        const ping = () => {
          if (which === "abort") controller.abort();
          else redraw();
          out.write("alive\n");
        };
        process.on("SIGUSR2", ping);
        try {
          await runApp({
            jobControl: true, terminal: which === "stdio" ? "stdio" : "stderr",
            signal: controller.signal, mouse: true, focus: true,
            draw(ui, frame) {
              redraw = frame.redraw;
              ui.clear();
              ui.text(0, 0, 'Header ' + ui.width + ' ' + capture + ' ' + keys);
            },
            onEvent(e, {stop}) {
              if (e.cancelled) { assert.equal(capture, "held"); capture = "released"; }
              else if (e.kind === "press") capture = "held";
              else if (e.type === "key" && e.text === "q") stop();
              else if (e.type === "key" && e.text === "z" && e.ctrl) keys += "Z";
              else assert.fail("replayed " + JSON.stringify(e));
            }
          });
        } catch (e) {
          if (!["owned","background","detached"].includes(which)) throw e;
          assert.match(e.message, /jobControl/);
          out.write("rejected\n");
        }
        assert.deepEqual(process.listeners("SIGTSTP"), before);
        assert.equal(process.stdin.isRaw, false);
        process.off("SIGUSR2", ping);
        out.write("done\n");
    """

    def read(fd, marker):
        data = bytearray()
        end = time.monotonic() + 5
        while marker not in data:
            assert select.select([fd], [], [], max(0, end - time.monotonic()))[0], (case, marker, data[-100:])
            part = os.read(fd, 65536)
            assert part, (case, "EOF", data[-100:])
            data.extend(part)
        return data

    def launch():
        if case == "detached":
            os.setsid()
        else:
            os.setpgrp()
            if case != "background":
                os.tcsetpgrp(0, os.getpgrp())
            if case == "stderr":  # CLI pipeline with stdin reopened as </dev/tty.
                fd = os.open("/dev/tty", os.O_RDONLY)
                os.dup2(fd, 0)
                os.close(fd)
        signal.signal(signal.SIGTTOU, signal.SIG_DFL)
        signal.signal(signal.SIGHUP, signal.SIG_DFL)

    def stopped():
        end = time.monotonic() + 5
        while time.monotonic() < end:
            pid, status = os.waitpid(proc.pid, os.WUNTRACED | os.WNOHANG)
            if pid:
                if not os.WIFSTOPPED(status):
                    proc.returncode = os.waitstatus_to_exitcode(status)
                    raise AssertionError((case, status, report.read()))
                assert os.WSTOPSIG(status) == signal.SIGSTOP
                return
            time.sleep(.01)
        raise TimeoutError(case)

    try:
        for case in ("owned", "detached", "background", "stdio", "stderr", "term", "fg-term", "abort"):
            fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 12, 54, 0, 0))
            attrs = termios.tcgetattr(slave)
            flags = fcntl.fcntl(slave, fcntl.F_GETFL)
            streams = (slave, subprocess.PIPE) if case == "stdio" else (subprocess.PIPE, slave)
            proc = subprocess.Popen(["node", "--input-type=module", "-e", script, case], cwd=ROOT,
                                    stdin=slave, stdout=streams[0], stderr=streams[1], preexec_fn=launch)
            report = proc.stdout or proc.stderr
            try:
                expected = b"done\n"
                if case in ("owned", "background", "detached"):
                    expected = b"rejected\n" + expected
                else:
                    read(master, b"Header 54 OFF")
                    os.write(master, b"\x1a\x1b[<0;4;1M\x1b[200~partial")
                    read(master, b"held Z")
                    proc.send_signal(signal.SIGTSTP)
                    stopped()
                    os.tcsetpgrp(slave, shell)
                    assert termios.tcgetattr(slave) == attrs
                    assert fcntl.fcntl(slave, fcntl.F_GETFL) == flags
                    cleanup = read(master, b"\x1b[?1049l")
                    assert b"\x1b[?25h" in cleanup and b"\x1b[?1002l" in cleanup
                    if case != "stdio":
                        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 16, 64, 0, 0))
                    if case == "fg-term":
                        os.tcsetpgrp(slave, proc.pid)
                    if case.endswith("term"):
                        proc.send_signal(signal.SIGTERM)
                    proc.send_signal(signal.SIGCONT)
                    if not case.endswith("term"):
                        proc.send_signal(signal.SIGUSR2)
                        read(report.fileno(), b"alive\n")
                    if case in ("stdio", "stderr"):
                        assert not select.select([master], [], [], .22)[0]
                        assert termios.tcgetattr(slave) == attrs
                        # No stale line from the shell, orphan release or
                        # pre-suspend paste may reach the resumed callbacks.
                        os.write(master, b"x\r")
                        read(master, b"x\r\n")
                        os.tcsetpgrp(slave, proc.pid)
                        proc.send_signal(signal.SIGCONT)
                        frame = read(master, b"Header 54 released Z" if case == "stdio" else b"Header 64 released Z")
                        assert b"\x1b[?1049h" in frame and b"\x1b[?1002h" in frame
                        assert not termios.tcgetattr(slave)[3] & (termios.ECHO | termios.ICANON)
                        os.write(master, b"\x1b[<0;4;1mq")
                        read(master, b"\x1b[?1049l")
                assert proc.wait(timeout=5) == 0, (case, report.read())
                assert report.read() == expected, case
                assert not select.select([master], [], [], 0)[0], case
                assert termios.tcgetattr(slave) == attrs
                assert fcntl.fcntl(slave, fcntl.F_GETFL) == flags
            finally:
                if proc.poll() is None:
                    proc.kill()
                proc.wait()
                report.close()
                os.tcsetpgrp(slave, shell)
    finally:
        os.close(slave)
        os.close(master)
    print("PASS Linux Node foreground ownership, suspension, background cancellation, resume and cleanup")


if __name__ == "__main__":
    if sys.platform == "linux" and os.path.isdir("/proc/self/fd"):
        if sys.argv[1:] == ["--job-control"]:
            job_control()
            sys.exit(0)
        subprocess.run([sys.executable, "-I", __file__, "--job-control"], start_new_session=True,
                       stdin=subprocess.DEVNULL, timeout=60, check=True)
        for kind in ("stalled", "signal", "stderr", "paste", "resize"):
            probe(kind)
        input_after_slow_draw()
        typing_during_upload()
        image_panes()
        measured_pointer()
        reduced_motion()
        data_grid()
        failed_command()
        failed_session_callback()
        paste_ownership()
        inline_picker()
        stderr_picker()
    else:
        print("SKIP Linux procfs terminal tests")
