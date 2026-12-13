"""Check the public native image ABI on a private Linux/macOS pseudo-terminal.

Run after zig build native. Each worker owns its own PTY, including all mode
changes. A separator written synchronously after each present makes the byte
budget observable even for a completely silent frame.
"""
import argparse
import base64
import ctypes as c
import fcntl
import os
from pathlib import Path
import pty
import re
import select
import struct
import subprocess
import sys
import termios
import time
import unittest

if not __debug__:
    raise RuntimeError("pane tests require Python assertions")

ROOT = Path(__file__).resolve().parents[1]
FRAME = b"\x1e"
DONE = b"\x1f"
START, END = b"\x1b[?2026h", b"\x1b[?2026l"
APC = b"\x1b_G"
BLOCK = "▀".encode()
COMMAND = re.compile(rb"(?:\x1b\[(\d+);(\d+)H)?\x1b_G([^;\x1b]+);([^\x1b]*)\x1b\\")
RGB = bytes(range(256)) * (224 * 64 * 3 // 256)
ICON = b"\xff\x00\x00\x00\xff\x00\x00\x00\xff\xff\xff\xff"
AUTO, KITTY = 1, 2


def api(path):
    lib = c.CDLL(path)
    ptr, u = c.c_void_p, c.c_uint32

    def bind(name, result, *args):
        fn = getattr(lib, "tidal_" + name)
        fn.argtypes, fn.restype = args, result

    bind("create", ptr, u, u)
    bind("resize", u, ptr, u, u)
    bind("clear", None, ptr, u)
    bind("destroy", None, ptr)
    bind("set_mode", u, ptr, u)
    bind("text", u, ptr, u, u, u, ptr, u, u, u, u)
    bind("measure_image", u, ptr, u, u, u, u, ptr)
    bind("draw_rgb", u, ptr, u, u, u, u, ptr, u, u, u, u, u, u)
    bind("snapshot", u, ptr, ptr, u)
    bind("render", u, ptr)
    bind("output", ptr, ptr)
    bind("app_open_ex", ptr, u, u, u, u)
    bind("app_poll", u, ptr, u, ptr, ptr, u)
    bind("app_images", u, ptr, ptr, u)
    bind("app_present", u, ptr, ptr)
    bind("app_close", u, ptr)
    return lib


def geometry(fd, w, h):
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", h, w, w * 8, h * 16))


def interrupt(lib, app, ctx):
    # Replace only the output descriptor for one present. A nonblocking pipe
    # with no consumer accepts a prefix then fails in the middle of a transfer.
    saved = os.dup(1)
    reader, writer = os.pipe()
    try:
        os.set_blocking(writer, False)
        os.dup2(writer, 1)
        os.close(writer)
        try:
            assert lib.tidal_app_present(app, ctx) == 0
        finally:
            os.dup2(saved, 1)
        with os.fdopen(reader, "rb", closefd=False) as stream:
            partial = stream.read()
        assert START in partial and APC + b"a=T" in partial and END not in partial
    finally:
        os.close(reader)
        os.close(saved)


def worker(path, case):
    lib = api(path)
    inline = 4 if case == "inline" else 0
    app = lib.tidal_app_open_ex(0, 0, 0, inline)
    ctx = lib.tidal_create(1, 1)
    assert app and ctx
    words = (c.c_uint32 * 6)()
    assert not lib.tidal_app_images(app, ctx, KITTY)
    os.write(1, FRAME)

    def measure(x, y, w, h):
        out = (c.c_uint32 * 5)(*([0xdeadbeef] * 5))
        if not lib.tidal_measure_image(ctx, x, y, w, h, out):
            assert list(out) == [0xdeadbeef] * 5
            return None
        return tuple(out)

    def draw(protocol=KITTY, width=64):
        assert lib.tidal_app_poll(app, 1, words, None, 0) == 3
        assert words[:2] == [width, inline or 16]
        if not draw.started:
            assert not lib.tidal_app_images(app, ctx, KITTY)  # mismatched grid
            draw.started = True
        assert lib.tidal_resize(ctx, *words[:2])
        assert not lib.tidal_app_images(app, ctx, 99)
        if inline:
            assert not lib.tidal_app_images(app, ctx, KITTY)
        if protocol:
            assert lib.tidal_app_images(app, ctx, protocol)
        lib.tidal_clear(ctx, 0)
        assert lib.tidal_text(ctx, 0, 0, 8, b"Pictures", 8, 0xffffff, 0, 0) == 8

    draw.started = False

    def image(x=2, data=ICON, cols=4, rows=2, w=2, h=2, mode=1):
        buf = c.create_string_buffer(data)
        assert lib.tidal_draw_rgb(ctx, x, 1, cols, rows, buf, len(data), w, h, 1, mode, 0)
        c.memset(buf, 0, len(data))  # the application owns the source again

    def present():
        assert lib.tidal_app_present(app, ctx)
        assert not lib.tidal_app_images(app, ctx, KITTY)
        os.write(1, FRAME)

    try:
        if case == "frames":
            edited = b"\xff" + RGB[1:]
            for data, x, width in ((RGB, 2, 64), (RGB, 2, 64), (edited, 2, 64),
                                   (edited, 6, 64), (edited, 6, 52)):
                geometry(1, width, 16)
                draw(width=width)
                image(x, data, 28, 4, 224, 64)
                image(40)
                present()
            draw(width=52)
            image(6, edited, 28, 4, 224, 64)
            image(40)
            assert lib.tidal_text(ctx, 8, 2, 4, b"MENU", 4, 0xffffff, 0, 0) == 4
            present()
            draw(width=52)
            present()
            draw(width=52)
            image(40)
            present()
        elif case == "toggle":
            for mode in (0, 2, 0):
                draw()
                assert lib.tidal_set_mode(ctx, mode)
                expected = (32, 32, 16, 16, 0) if mode == 2 else (32, 32, 32, 32, 2)
                assert measure(2, 1, 4, 2) == expected
                image()
                present()
        elif case == "dpi":
            for scale in (8, 12):
                fcntl.ioctl(1, termios.TIOCSWINSZ, struct.pack("HHHH", 16, 64, scale * 64, scale * 32))
                draw()
                assert measure(62, 14, 20, 10) == (2 * scale, 4 * scale, 2 * scale, 4 * scale, 2)
                image(2, RGB, 28, 4, 224, 64)
                present()
                assert measure(62, 14, 20, 10) == (16, 32, 8, 16, 0)
        elif case == "metrics":
            for width, height in ((0, 0), (65535, 65535), (65535, 16), (777, 327)):
                fcntl.ioctl(1, termios.TIOCSWINSZ, struct.pack("HHHH", 16, 64, width, height))
                draw()
                assert measure(64, 0, 1, 1) is None
                assert measure(0, 0, 0, 1) is None
                assert measure(0, 0, 64, 16) == measure(0, 0, 0xffffffff, 0xffffffff)
                w, h, rw, rh, kind = measure(0, 0, 64, 16)
                assert (w, h, kind) == ((width, height, 2) if width else (512, 256, 1))
                assert 0 < rw <= 4096 and 0 < rh <= 4096 and rw * rh <= 1048576
                if width == 65535 and height == 65535:
                    assert rw == rh == 1024
                if width == 777:
                    assert measure(11, 7, 10, 5) == (121, 102, 121, 102, 2)
                present()
        elif case == "interrupted":
            draw()
            image(0, b"\xaa" * (512 * 240 * 3), 64, 15, 512, 240)
            interrupt(lib, app, ctx)
            # Retry the same DRAW after replacing its failed sink.
            assert lib.tidal_app_images(app, ctx, KITTY)
            lib.tidal_clear(ctx, 0)
            image()
            present()
        elif case == "limits":
            draw()
            for i in range(9):
                assert measure(6 * i, 1, 4, 2)[4] == (2 if i < 8 else 0)
                image(6 * i)
            present()
            for method in ("snapshot", "render"):
                draw()
                image()
                if method == "snapshot":
                    size = lib.tidal_snapshot(ctx, None, 0)
                    buf = c.create_string_buffer(size)
                    assert lib.tidal_snapshot(ctx, buf, size) == size
                    out = buf.raw
                else:
                    size = lib.tidal_render(ctx)
                    assert 0 < size < 65536
                    out = c.string_at(lib.tidal_output(ctx), size)
                assert BLOCK in out and APC not in out
                present()
        elif case == "abandon":
            draw()
            image()
            assert lib.tidal_app_close(app)
            assert measure(2, 1, 4, 2) == (32, 32, 16, 16, 0)
            app = lib.tidal_app_open_ex(0, 0, 0, 0)
            assert app and lib.tidal_app_poll(app, 1, words, None, 0) == 3
            present()  # same context, no opt-in on the new terminal
        else:
            if case == "mono":
                assert lib.tidal_set_mode(ctx, 2)
            draw({"cells": 0, "mono": KITTY, "ramp": KITTY}.get(case, AUTO))
            image(mode=2 if case == "ramp" else 1)
            present()
    finally:
        lib.tidal_destroy(ctx)
        assert lib.tidal_app_close(app)
    os.write(1, DONE)


def decode(wire):
    """Return the ordered RGB placements and targeted deletions in a frame."""
    sent, removed = {}, []
    active = None
    commands = COMMAND.findall(wire)
    assert len(commands) == wire.count(APC), "unterminated graphics command"
    for row, col, header, data in commands:
        fields = dict(kv.split("=", 1) for kv in header.decode("ascii").split(","))
        assert fields["q"] == "2"
        if fields.get("a") == "d":
            assert not data and not active and fields["d"] == "I"
            removed.append(int(fields["i"]))
            continue
        if fields.get("a") == "T":
            assert not active and fields["f"] == "24" and fields["C"] == "1"
            ident = int(fields["i"])
            assert ident and ident not in sent
            placement = (int(col) - 1, int(row) - 1, int(fields["c"]), int(fields["r"]))
            pixels = int(fields["s"]), int(fields["v"])
            active = bytearray()
        assert active is not None and 0 < len(data) <= 4096
        active.extend(base64.b64decode(data, validate=True))
        if fields["m"] == "0":
            assert len(active) == pixels[0] * pixels[1] * 3
            sent[ident] = (*placement, *pixels, bytes(active))
            active = None
        else:
            assert fields["m"] == "1"
    assert active is None
    return sent, removed


class Panes(unittest.TestCase):
    def frames(self, case, **overrides):
        master, slave = pty.openpty()
        self.addCleanup(os.close, master)
        self.addCleanup(os.close, slave)
        geometry(slave, 64, 16)
        original = termios.tcgetattr(slave)
        env = dict(os.environ, TERM="xterm-kitty")
        for key in ("TERM_PROGRAM", "KITTY_WINDOW_ID", "SSH_CLIENT", "SSH_TTY",
                    "SSH_CONNECTION", "NO_COLOR", "TMUX", "STY", "ZELLIJ"):
            env.pop(key, None)
        env.update(overrides)
        command = [sys.executable, __file__, "--worker", str(library), case]
        with subprocess.Popen(command, stdin=slave, stdout=slave, stderr=subprocess.PIPE, env=env) as child:
            wire = bytearray()
            deadline = time.monotonic() + 10
            try:
                while not wire.endswith(DONE):
                    if select.select([master], [], [], .1)[0]:
                        wire.extend(os.read(master, 65536))
                    elif child.poll() is not None:
                        self.fail(child.stderr.read().decode() or f"worker exit {child.returncode}")
                    self.assertLess(len(wire), 2 << 20)
                    if time.monotonic() > deadline:
                        self.fail("PTY worker hung")
                self.assertEqual(child.wait(timeout=5), 0)
            finally:
                if child.poll() is None:
                    child.kill()
        self.assertEqual(termios.tcgetattr(slave), original)
        setup, *frames, cleanup = bytes(wire[:-1]).split(FRAME)
        self.assertIn(b"\x1b[?25l", setup)
        self.assertIn(b"\x1b[?25h", cleanup)
        if case == "inline":
            self.assertNotIn(b"\x1b[?1049", wire)
        else:
            self.assertTrue(setup.startswith(b"\x1b[?1049h"))
            self.assertTrue(cleanup.endswith(b"\x1b[?1049l"))
        return frames, cleanup

    def test_frames(self):
        frames, cleanup = self.frames("frames")
        first, idle, dirty, moved, resized, overlay, retired, last = frames
        self.assertEqual(idle, b"")
        for frame in frames:
            if frame:
                self.assertTrue(frame.startswith(START) and frame.endswith(END))
                self.assertEqual((frame.count(START), frame.count(END)), (1, 1))
        self.assertIn(b"Pictures", first)
        sent, removed = decode(first)
        self.assertFalse(removed)
        left, right, icon = sent
        for tile, start in ((left, 0), (right, 112)):
            expected = b"".join(RGB[i:i + 336] for i in range(start * 3, len(RGB), 672))
            self.assertEqual(sent[tile], (2 + start // 8, 1, 14, 4, 112, 64, expected))
        self.assertEqual(sent[icon], (40, 1, 4, 2, 2, 2, ICON))
        changed, deleted = decode(dirty)
        self.assertEqual(deleted, [])
        self.assertEqual(list(changed), [left])
        self.assertEqual(changed[left][-1], b"\xff" + sent[left][-1][1:])
        self.assertLess(len(dirty), len(first) // 2)
        shifted, deleted = decode(moved)
        self.assertCountEqual(deleted, [left, right])
        self.assertEqual([item[0] for item in shifted.values()], [6, 20])
        fresh, deleted = decode(resized)
        self.assertCountEqual(deleted, sent)
        self.assertEqual(fresh, {**shifted, icon: sent[icon]})
        self.assertIn(b"Pictures", resized)
        self.assertIn(b"MENU", overlay)
        self.assertIn(BLOCK, overlay)
        self.assertEqual(decode(overlay), ({}, [left, right]))
        self.assertEqual(decode(retired), ({}, [icon]))
        active, _ = decode(last)
        self.assertEqual(len(active), 1)
        self.assertEqual(decode(cleanup), ({}, list(active)))

    def test_color_selected_inside_draw(self):
        (rgb, mono, again), _ = self.frames("toggle")
        before, _ = decode(rgb)
        self.assertEqual(len(before), 1)
        self.assertEqual(decode(mono), ({}, list(before)))
        self.assertIn(b"@@", mono)
        self.assertEqual(decode(again), (before, []))

    def test_dpi_change(self):
        (native, scaled), _ = self.frames("dpi")
        tiled, _ = decode(native)
        self.assertEqual(len(tiled), 2)
        replacement, removed = decode(scaled)
        self.assertCountEqual(removed, tiled)
        self.assertEqual(list(replacement.values()), [(2, 1, 28, 4, 224, 64, RGB)])

    def test_metric_queries_neither_reserve_nor_paint(self):
        (first, square, thin, fractional), cleanup = self.frames("metrics")
        self.assertIn(b"Pictures", first)
        self.assertNotIn(APC, first + cleanup)
        self.assertEqual((square, thin, fractional), (b"", b"", b""))

    def test_limits_and_headless(self):
        (full, snapshot, render), _ = self.frames("limits")
        sent, _ = decode(full)
        self.assertEqual(len(sent), 8)
        self.assertEqual(full.count(BLOCK), 8)
        self.assertCountEqual(decode(snapshot)[1], sent)
        self.assertIn(BLOCK, snapshot)
        self.assertNotIn(APC, render)

    def test_interrupted(self):
        (retry,), cleanup = self.frames("interrupted")
        self.assertTrue(retry.startswith(b"\x1b\\" + END))
        self.assertEqual(retry.count(START), 1)
        self.assertEqual(retry.count(END), 2)
        self.assertTrue(retry.endswith(END))
        sent, deleted = decode(retry)
        self.assertTrue(deleted)
        self.assertEqual(list(sent.values()), [(2, 1, 4, 2, 2, 2, ICON)])
        self.assertEqual(decode(cleanup), ({}, list(sent)))

    def test_detection(self):
        for term in ("xterm-kitty", "xterm-ghostty"):
            with self.subTest(term=term):
                (frame,), _ = self.frames("auto", TERM=term)
                self.assertEqual([im[-1] for im in decode(frame)[0].values()], [ICON])

    def test_fallback(self):
        for case, env in [("auto", {"TMUX": "1"}), ("auto", {"SSH_TTY": "/dev/pts/1"}),
                          ("auto", {"NO_COLOR": "1"}), ("auto", {"TERM": "xterm-256color"}),
                          ("inline", {}), ("cells", {}), ("mono", {}), ("ramp", {}), ("abandon", {})]:
            with self.subTest(case=case, env=env):
                (frame,), cleanup = self.frames(case, **env)
                self.assertNotIn(APC, frame + cleanup)
                self.assertNotIn(START, frame + cleanup)
                self.assertIn(b"Pictures", frame)
                if case in ("mono", "ramp"):
                    self.assertIn(b"@@", frame)
                else:
                    self.assertIn(BLOCK, frame)


if __name__ == "__main__":
    if sys.argv[1:2] == ["--worker"]:
        worker(*sys.argv[2:])
    else:
        parser = argparse.ArgumentParser()
        parser.add_argument("--prefix", type=Path, default=ROOT / "zig-out")
        options, rest = parser.parse_known_args()
        library = options.prefix.resolve() / "lib" / ("libtidal.dylib" if sys.platform == "darwin" else "libtidal.so")
        unittest.main(argv=[sys.argv[0], *rest])
