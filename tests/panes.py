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
import zlib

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
MENU = (4, 2, b"ABC", 1)
RELABELED = (4, 2, b"XYZ", 1)
SEAM = (15, 3, b"M N", 1)  # A space painted across the tile seam is opaque.
LEFT = (2, 1, b"-" * 14, 4)
SCALES = {"masked": (8, 16), "estimated": (8, 16), "small": (3, 5)}


def scenes(sx, sy):
    """The same menu sequence at different source pixels per cell."""
    w, h = 28 * sx, 4 * sy
    pixels = bytes(c for y in range(h) for x in range(w) for c in (x, y, x ^ y))
    # Change one pixel underneath ABC. It must become visible on uncover.
    pos = (sy * w + 2 * sx) * 3
    edited = pixels[:pos] + b"\xff" + pixels[pos + 1:]
    for menu in (None, None, MENU, MENU, RELABELED, SEAM, None, MENU):
        yield pixels, menu
    for menu in (MENU, MENU, None, LEFT, LEFT, None, MENU):
        yield edited, menu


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
    bind("set_text_cursor", u, ptr, u, u, u)
    bind("measure_image", u, ptr, u, u, u, u, ptr)
    bind("draw_rgb", u, ptr, u, u, u, u, ptr, u, u, u, u, u, u)
    bind("snapshot", u, ptr, ptr, u)
    bind("snapshot_svg", u, ptr, u, ptr, u)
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

    def image(x=2, data=ICON, cols=4, rows=2, w=2, h=2, mode=1, y=1):
        buf = c.create_string_buffer(data)
        assert lib.tidal_draw_rgb(ctx, x, y, cols, rows, buf, len(data), w, h, 1, mode, 0)
        c.memset(buf, 0, len(data))  # the application owns the source again

    def cover(x, y, text, lines):
        for row in range(y, y + lines):
            n = len(text)
            assert lib.tidal_text(ctx, x, row, n, text, n, 0xffffff, 0x102030, 0) == n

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
        elif case in SCALES:
            sx, sy = SCALES[case]
            if case == "estimated":
                fcntl.ioctl(1, termios.TIOCSWINSZ, struct.pack("HHHH", 16, 64, 0, 0))
            for pixels, menu in scenes(sx, sy):
                draw()
                assert measure(2, 1, 28, 4) == (224, 64, 224, 64, 1 if case == "estimated" else 2)
                image(2, pixels, 28, 4, 28 * sx, 4 * sy)
                if menu:
                    cover(*menu)
                assert lib.tidal_set_text_cursor(ctx, 1, 11, 1)
                present()
        elif case == "stack":
            for icon in (True, True, False):
                draw()
                image(2, RGB + RGB[::-1], 28, 8, 224, 128)
                if icon:
                    image(14, y=4)  # One upper layer crossing four tiles.
                present()
        elif case == "edges":
            for width in (31, 33):  # 16 and 17 disjoint visible runs
                draw()
                image(2, RGB[:width * 6], width, 1, width, 2)
                for offset in range(1, width, 2):
                    cover(2 + offset, 1, b"X", 1)
                present()
            for w, h, menu in ((55, 12, MENU), (56, 11, MENU), (56, 12, (2, 1, b"X" * 28, 4))):
                for mask in (None, menu):
                    draw()
                    image(2, RGB[:w * h * 3], 28, 4, w, h)
                    if mask:
                        cover(*mask)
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
            cover(*MENU)
            # The parent leaves our real PTY full until present reports
            # the embedded session's no-progress timeout. Release the parent
            # via a different stream, then retry the same DRAW.
            assert lib.tidal_app_present(app, ctx) == 0
            os.write(2, b"!")
            os.write(1, FRAME)
            assert lib.tidal_app_images(app, ctx, KITTY)
            lib.tidal_clear(ctx, 0)
            image()
            image(8, RGB, 28, 4, 224, 64)
            cover(10, 2, b"ABC", 1)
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
                image(8, RGB, 28, 4, 224, 64)
                cover(10, 2, b"ABC", 1)
                if method == "snapshot":
                    size = lib.tidal_snapshot(ctx, None, 0)
                    assert 0 < size < 65536
                    buf = c.create_string_buffer(size)
                    assert lib.tidal_snapshot(ctx, buf, size) == size
                    out = buf.raw
                    svg_size = lib.tidal_snapshot_svg(ctx, 1, None, 0)
                    assert 0 < svg_size < 1024 * 1024
                    svg = c.create_string_buffer(svg_size)
                    assert lib.tidal_snapshot_svg(ctx, 1, svg, svg_size) == svg_size
                    assert b"<svg" in svg.raw and b"ABC" in svg.raw and APC not in svg.raw
                else:
                    size = lib.tidal_render(ctx)
                    assert 0 < size < 65536
                    out = c.string_at(lib.tidal_output(ctx), size)
                assert out.count(BLOCK) >= 28 * 4 - 3 and b"ABC" in out and APC not in out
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


def decode(wire, clips=None, *, compression=False):
    """Return uploads and retirements. Optionally record replacement placements."""
    sent, removed = {}, []
    active = None
    commands = COMMAND.findall(wire)
    assert len(commands) == wire.count(APC), "unterminated graphics command"
    for row, col, header, data in commands:
        pairs = header.decode("ascii").split(",")
        fields = dict(kv.split("=", 1) for kv in pairs)
        assert len(fields) == len(pairs)
        assert fields["q"] == "2"
        if fields.get("a") == "d":
            assert not data and active is None and set(fields) == {"a", "d", "i", "q"}
            ident = int(fields["i"])
            assert ident > 0
            if fields["d"] == "I":
                removed.append(ident)
            else:
                assert fields["d"] == "i" and clips is not None and ident not in clips
                clips[ident] = []  # Placements cleared, image data still live.
            continue
        if fields.get("a") == "p":
            assert not data and active is None and fields["C"] == "1"
            assert set(fields) == {"a", "i", "p", "x", "y", "w", "h", "c", "r", "C", "q"}
            ident = int(fields["i"])
            assert clips is not None and ident in clips
            assert int(fields["p"]) == len(clips[ident]) + 1 <= 16
            dest = int(col) - 1, int(row) - 1, int(fields["c"]), int(fields["r"])
            source = tuple(int(fields[k]) for k in ("x", "y", "w", "h"))
            assert min(*dest, *source) >= 0 and min(*dest[2:], *source[2:]) > 0
            clips[ident].append((*dest, *source))
            continue
        if fields.get("a") == "T":
            assert active is None and fields["f"] == "24" and fields["C"] == "1"
            assert fields["p"] == "1"
            ident = int(fields["i"])
            assert ident and ident not in sent and (clips is None or ident not in clips)
            placement = (int(col) - 1, int(row) - 1, int(fields["c"]), int(fields["r"]))
            pixels = int(fields["s"]), int(fields["v"])
            compressed = fields.get("o") == "z"
            assert not compressed or compression
            active = bytearray()
        else:
            assert set(fields) == {"q", "m"} and not (row or col)
        assert active is not None and 0 < len(data) <= 4096
        active.extend(base64.b64decode(data, validate=True))
        if fields["m"] == "0":
            if compressed:
                active = zlib.decompress(active)
            assert len(active) == pixels[0] * pixels[1] * 3
            sent[ident] = (*placement, *pixels, bytes(active))
            active = None
        else:
            assert fields["m"] == "1"
    assert active is None
    return sent, removed


def crop(rgb, stride, x, y, w, h):
    start = 3 * (y * stride + x)
    return b"".join(rgb[p:p + 3 * w] for p in range(start, start + h * stride * 3, 3 * stride))


def cells(x, y, w, h):
    return {(i, j) for j in range(y, y + h) for i in range(x, x + w)}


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
                stall = case == "interrupted"
                while not wire.endswith(DONE):
                    if select.select([master], [], [], .1)[0]:
                        wire.extend(os.read(master, 65536))
                        if stall and APC + b"a=T" in wire:
                            # Stop reading mid-transfer. A private terminal
                            # writer would bypass a redirected stdout pipe.
                            stall = False
                            self.assertTrue(select.select([child.stderr], [], [], 6)[0], "write did not time out")
                            self.assertEqual(child.stderr.read(1), b"!")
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
        for frame in frames:
            if case != "interrupted" and (APC in frame or START in frame):
                self.assertTrue(frame.startswith(START) and frame.endswith(END))
                self.assertEqual((frame.count(START), frame.count(END)), (1, 1))
        return frames, cleanup

    def test_frames(self):
        frames, cleanup = self.frames("frames")
        first, idle, dirty, moved, resized, overlay, retired, last = frames
        self.assertEqual(idle, b"")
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
        self.assertNotIn(BLOCK, overlay)
        clips = {}
        self.assertEqual(decode(overlay, clips), ({}, []))
        self.assertEqual(list(clips), [left])
        self.assertCountEqual(clips[left], [
            (6, 1, 14, 1, 0, 0, 112, 16), (6, 2, 2, 1, 0, 16, 16, 16),
            (12, 2, 8, 1, 48, 16, 64, 16), (6, 3, 14, 2, 0, 32, 112, 32),
        ])
        uploads, removed = decode(retired)
        self.assertFalse(uploads)
        self.assertCountEqual(removed, sent)
        active, _ = decode(last)
        self.assertEqual(len(active), 1)
        self.assertEqual(decode(cleanup), ({}, list(active)))

    def assert_visible(self, cache, clips, expected):
        """Every exposed cell maps to its own pixels, with no overlap."""
        painted = set()
        for ident, (x, y, w, h, width, height, _) in cache.items():
            sx, sy = width // w, height // h
            whole = (x, y, w, h, 0, 0, width, height)
            for col, row, cols, rows, px, py, pw, ph in clips.get(ident, [whole]):
                piece = cells(col, row, cols, rows)
                self.assertTrue(piece <= cells(x, y, w, h) and not piece & painted)
                painted.update(piece)
                self.assertEqual((px, py, pw, ph), ((col - x) * sx, (row - y) * sy, cols * sx, rows * sy))
        self.assertEqual(painted, expected)

    def test_cached_placements(self):
        for case, (sx, sy) in SCALES.items():
            with self.subTest(case=case):
                frames, cleanup = self.frames(case)
                inputs = list(scenes(sx, sy))
                self.assertEqual(len(frames), len(inputs))
                cache, visible, previous = {}, {}, set()
                for wire, (pixels, menu) in zip(frames, inputs):
                    covered = cells(menu[0], menu[1], len(menu[2]), menu[3]) if menu else set()
                    clips = {}
                    sent, removed = decode(wire, clips)
                    self.assertFalse(removed)
                    if not cache:
                        expected = [(2, 1, 14, 4), (16, 1, 14, 4)] if case == "masked" else [(2, 1, 28, 4)]
                        self.assertEqual([tile[:4] for tile in sent.values()], expected)
                    # Reconstruct the terminal's image cache and placements.
                    # Cover-only changes must affect exactly the touched tiles.
                    dirty, remap = set(), set()
                    for ident, tile in (cache or sent).items():
                        x, y, w, h = tile[:4]
                        area = cells(x, y, w, h)
                        expected = crop(pixels, 28 * sx, (x - 2) * sx, 0, w * sx, h * sy)
                        if not cache or expected != tile[-1]:
                            dirty.add(ident)
                        if area & (previous ^ covered) or (ident in dirty and area & covered):
                            remap.add(ident)
                        updated = sent.get(ident, tile)
                        self.assertEqual(updated, (x, y, w, h, w * sx, h * sy, expected))
                    self.assertEqual(set(sent), dirty)
                    self.assertEqual(set(clips), remap)
                    cache.update(sent)
                    for ident in sent:
                        visible.pop(ident, None)
                    visible.update(clips)
                    self.assert_visible(cache, visible, cells(2, 1, 28, 4) - covered)
                    previous = covered
                    if menu == RELABELED:
                        self.assertIn(b"XYZ", wire)  # Same footprint, no placement traffic.
                        self.assertNotIn(APC, wire)
                    elif not (dirty or remap):
                        self.assertEqual(wire, b"")
                        continue
                    self.assertNotIn(BLOCK, wire)
                    self.assertTrue(wire.startswith(START) and wire.endswith(END))
                    if sent or any(clips.values()):
                        self.assertTrue(wire.endswith(b"\x1b[12;2H" + END))  # IME cursor restored
                self.assertIn(b"ABC", frames[2])
                self.assertIn(b"48;2;16;32;48", frames[2])
                self.assertEqual(decode(cleanup), ({}, list(cache)))

    def test_stacked_images(self):
        (initial, repeat, reveal), cleanup = self.frames("stack")
        clips = {}
        tiles, removed = decode(initial, clips)
        self.assertFalse(removed)
        self.assertEqual(len(tiles), 5)
        icon, value = tiles.popitem()
        self.assertEqual(value, (14, 4, 4, 2, 2, 2, ICON))
        self.assertEqual(set(clips), set(tiles))
        for x, y, w, h, pw, ph, rgb in tiles.values():
            self.assertEqual((w, h, pw, ph), (14, 4, 112, 64))
            self.assertEqual(rgb, crop(RGB + RGB[::-1], 224, (x - 2) * 8, (y - 1) * 16, pw, ph))
        area = cells(2, 1, 28, 8)
        self.assert_visible(tiles, clips, area - cells(14, 4, 4, 2))
        self.assertEqual(repeat, b"")
        clips = {}
        self.assertEqual(decode(reveal, clips), ({}, [icon]))
        self.assertEqual(set(clips), set(tiles))
        self.assert_visible(tiles, clips, area)
        self.assertEqual(decode(cleanup), ({}, list(tiles)))

    def test_mask_budget_and_nonintegral_sources(self):
        frames, cleanup = self.frames("edges")
        clips = {}
        sent, retired = decode(frames[0], clips)
        self.assertFalse(retired)
        self.assertEqual(len(sent), 1)
        ident, = sent
        self.assertEqual(sent[ident], (2, 1, 31, 1, 31, 2, RGB[:31 * 6]))
        self.assertEqual(list(clips), [ident])
        self.assertCountEqual(clips[ident], [(2 + i, 1, 1, 1, i, 0, 1, 2) for i in range(0, 31, 2)])
        self.assertEqual(decode(frames[1]), ({}, [ident]))
        self.assertEqual(frames[1].count(BLOCK), 17)
        for pos, (w, h) in enumerate(((55, 12), (56, 11), (56, 12))):
            plain, covered = frames[2 + 2 * pos:4 + 2 * pos]
            images, removed = decode(plain)
            self.assertFalse(removed)
            self.assertEqual(list(images.values()), [(2, 1, 28, 4, w, h, RGB[:w * h * 3])])
            self.assertEqual(decode(covered), ({}, list(images)))
            if pos < 2:
                self.assertIn(b"ABC", covered)
                self.assertIn(BLOCK, covered)
            else:
                self.assertNotIn(BLOCK, covered)
                self.assertIn(b"X" * 28, covered)
        self.assertNotIn(APC, cleanup)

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
        (full, snapshot, render), cleanup = self.frames("limits")
        sent, _ = decode(full)
        self.assertEqual(len(sent), 8)
        self.assertEqual(full.count(BLOCK), 8)
        # Size queries and both exports preview cells without consuming the
        # queued images. The real terminal still gets their original pixels.
        clips = {}
        uploads, removed = decode(snapshot, clips)
        self.assertCountEqual(removed, sent)
        self.assertNotIn(BLOCK, snapshot)
        icon, left, right = uploads
        self.assertEqual(uploads[icon], (2, 1, 4, 2, 2, 2, ICON))
        for ident, start in ((left, 0), (right, 112)):
            self.assertEqual(uploads[ident][-1], crop(RGB, 224, start, 0, 112, 64))
        self.assert_visible({left: uploads[left], right: uploads[right]}, clips,
                            cells(8, 1, 28, 4) - cells(10, 2, 3, 1))
        # Committing an ANSI render does consume the pending pictures.
        self.assertEqual(decode(render), ({}, list(uploads)))
        self.assertIn(BLOCK, render)
        self.assertNotIn(APC, cleanup)

    def test_interrupted(self):
        (partial, retry), cleanup = self.frames("interrupted")
        self.assertIn(START, partial)
        self.assertIn(APC + b"a=T", partial)
        self.assertNotIn(END, partial)
        self.assertTrue(retry.startswith(b"\x1b\\" + END))
        self.assertEqual(retry.count(START), 1)
        self.assertEqual(retry.count(END), 2)
        self.assertTrue(retry.endswith(END))
        clips = {}
        sent, deleted = decode(retry, clips)
        self.assertTrue(deleted)
        icon, left, right = sent
        self.assertEqual(sent[icon], (2, 1, 4, 2, 2, 2, ICON))
        self.assertEqual(list(clips), [left])
        self.assert_visible({left: sent[left], right: sent[right]}, clips,
                            cells(8, 1, 28, 4) - cells(10, 2, 3, 1))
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
