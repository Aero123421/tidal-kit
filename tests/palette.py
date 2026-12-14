"""Validate palette exports, input recovery, resizing and graphic cleanup."""
import argparse
import json
import os
from pathlib import Path
import subprocess
import sys
import unittest
from xml.etree import ElementTree

sys.path.insert(0, str(Path(__file__).resolve().parent))
from integration import ROOT, TIMEOUT, TerminalTest, paste

NAME = "palette.exe" if os.name == "nt" else "palette"
binary = ROOT / "zig-out" / "bin" / NAME
BASE = {"bg": "#171a20", "fg": "#f5f1e7", "muted": "#a5a49f",
        "edge": "#484343", "accent": "#ff9364", "selected": "#382b2a"}


def theme(*args):
    return subprocess.check_output([binary, "--print", *args], stdin=subprocess.DEVNULL, timeout=TIMEOUT)


class Exports(unittest.TestCase):
    def cli(self, *args, status=0):
        p = subprocess.run([binary, *args], input=b"", capture_output=True, timeout=TIMEOUT,
                           env=dict(os.environ, NO_COLOR=""), start_new_session=os.name == "posix",
                           creationflags=subprocess.DETACHED_PROCESS if os.name == "nt" else 0)
        self.assertNotIn(b"\x1b", p.stdout + p.stderr)
        self.assertEqual(p.returncode, status, (args, p.stderr))
        if status:
            self.assertFalse(p.stdout)
            self.assertTrue(p.stderr.startswith(b"palette: "), p.stderr)
            return p.stderr.decode()
        self.assertFalse(p.stderr)
        return p.stdout.decode()

    def test_redirected_output_and_contrast(self):
        self.assertIn("--format", self.cli("-h"))
        self.assertEqual(json.loads(self.cli()), BASE)
        self.assertEqual(self.cli("--print"), self.cli("--format", "json"))
        self.assertEqual(self.cli("--format", "css"),
                         ":root {\n" + "".join(f"  --tidal-{k}: {v};\n" for k, v in BASE.items()) + "}\n")
        for fmt in ("zig", "c", "rust", "go", "python", "js", "ts"):
            with self.subTest(fmt=fmt):
                text = self.cli("--format", fmt, "--bg", "000", "--accent", "#444", "--high")
                self.assertIn("0xb2b2b2", text)
                self.assertNotIn("0x444444", text)
                self.assertEqual(text.count("0x"), 6)
                self.assertEqual(text.count("\n"), 1)

    def test_invalid_combinations_do_not_emit_partial_output(self):
        for args in (("--format", "bad"), ("--bg", "#abcd"), ("--fg", "fffffff"),
                     ("--accent", "0x1234"), ("--fg", "\x1b[31m"), ("--accent",),
                     ("--width", "76"), ("--snapshot", "--width", "0"),
                     ("--svg", "--height", "9000"), ("--print", "--tty"),
                     ("--svg", "--snapshot"), ("--images=invalid",)):
            with self.subTest(args=args):
                self.cli(*args, status=2)
        self.cli("--tty", status=1)
        for base in ("#4b4b4b", "888"):
            self.assertIn("contrast", self.cli("--high", "--bg", base, status=1))
            frame = self.cli("--high", "--bg", base, "--snapshot")
            self.assertIn("Adjust base", frame)
            self.assertNotIn("Enter  Export", frame)

    def test_portable_output_including_tiny_and_wide_views(self):
        for w, h in [(1, 1), (39, 10), (40, 11), (57, 16), (74, 19), (96, 24), (137, 40)]:
            args = ("--width", str(w), "--height", str(h))
            for mode in [(), ("--mono",)]:
                with self.subTest(w=w, h=h, mode=mode):
                    frame = self.cli("--snapshot", *args, *mode)
                    self.assertEqual([len(row) for row in frame.splitlines()], [w] * h)
                    svg = ElementTree.fromstring(self.cli("--svg", *args, *mode))
                    self.assertEqual(svg.get("viewBox"), f"0 0 {10*w} {20*h}")
                    if w < 40:
                        self.assertNotIn("Enter", frame)
                        continue
                    self.assertIn("Enter  Export", frame)
                    self.assertIn("#FF9364", frame)
                    if mode:
                        self.assertTrue(any("\u2800" <= c <= "\u28ff" for c in frame))
                        self.assertFalse(any("\u2800" <= c <= "\u28ff" for c in "".join(svg.itertext())))
                    if w >= 74:
                        for value in BASE.values():
                            self.assertIn(value.upper(), frame)


@unittest.skipUnless(sys.platform in ("linux", "darwin"), "requires POSIX PTY")
class Edit(TerminalTest):
    def launch(self, *args, h=24):
        from tty_session import attached
        self.resize(96, h)
        self.proc = subprocess.Popen(
            attached([binary, "--tty", *args], self.slave), cwd=self.cwd,
            pass_fds=(self.slave,), start_new_session=True, stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            env=dict(os.environ, TERM="xterm-256color", NO_COLOR="1"))
        self.addCleanup(self.proc.stdout.close)
        self.addCleanup(self.proc.stderr.close)
        self.addCleanup(self.reap)
        self.expect("Palette")

    def result(self, keys, expected=None):
        self.assertEqual(os.write(self.master, keys), len(keys))
        self.expect("\x1b[?1049l")
        out, err = self.proc.communicate(timeout=TIMEOUT)
        self.assertEqual((self.proc.returncode, err), (0, b""))
        self.assertEqual(out, theme() if expected is None else expected)
        self.assertNotIn(b"\x1b_G", self.output)

    def test_preview_moves_then_undo_returns_to_original(self):
        self.launch()
        self.command(b"\x1b[<0;22;12M\x1b[<32;5;11M\x1b[<0;96;1m", "Palette")
        self.result(b"u\r")

    def test_no_keyboard_mutation_after_blur(self):
        self.launch()
        self.command(b"\x1b[<0;45;10M\x1b[O\x1b[C\x1b[<0;45;1m", "Palette")
        self.result(b"\r")

    def test_rounding_on_the_slider_thumb(self):
        args = ("--accent", "e6e6e6")
        self.launch(*args, h=26)
        self.result(b"\x1b[<0;45;4M\x1b[<0;45;4m\r", theme(*args))

    def test_pasted_color_needs_visible_confirmation_before_export(self):
        self.launch()
        self.command(paste("#f0c"), "Edit Accent")
        self.command(b"\r\r", "Palette")
        self.result(b"\r", theme("--accent", "ff00cc"))

    def test_raw_paste_never_dispatches_a_shortcut(self):
        self.launch()
        self.command(paste("q\r"), "Edit Accent")
        self.command(b"\r", "Edit rejected")
        self.command(b"\x1b", "Palette")
        self.result(b"q", b"")

    def test_resize_blocks_export_till_controls_reappear(self):
        self.launch()
        self.resize(33, 9)
        self.expect("40 × 11")
        self.command(b"\x1b[C\r", "40 × 11")
        self.resize(57, 16)
        self.expect("Enter  Export")
        self.result(b"\x1b[<0;49;1M\x1b[<0;51;1m")

    def test_help_and_modified_release(self):
        self.launch()
        self.command(b"?", "Previous seed")
        self.command(b"\rx", "Edit Accent")
        self.command(b"\x1b[<0;37;11M\x1b[<16;37;11m", "Edit Accent")
        self.command(b"\x1b[<0;61;15M\x1b[<0;61;15m", "Palette")
        self.result(b"f\r", theme("--format", "css"))

    def test_high_contrast_requires_explicit_repair(self):
        self.launch("--high", "--bg", "888")
        self.expect("Adjust base")
        self.command(b"\r", "Adjust base")
        self.command(b"g", "Enter  Export")
        self.command(b"u", "Adjust base")
        self.result(b"q", b"")

    def test_images_retire_before_text_edit_and_reappear_on_return(self):
        self.color = True
        self.resize(96, 24)
        self.proc = subprocess.Popen(
            [binary, "--images=kitty"], cwd=self.cwd, stdin=self.slave, stdout=self.slave, stderr=subprocess.PIPE,
            env=dict(os.environ, TERM="xterm-kitty", COLORTERM="truecolor", NO_COLOR=""))
        self.addCleanup(self.proc.stderr.close)
        self.addCleanup(self.reap)
        self.expect("\x1b_Ga=T")
        self.expect("\x1b[?2026l")
        self.command(b"x", "\x1b_Ga=d")
        self.command(b"\x1b", "\x1b_Ga=T")
        self.finish()
        self.assertGreaterEqual(self.output.count(b"\x1b_Ga=d"), 2)
        self.assertEqual(self.proc.stderr.read(), b"")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--prefix", type=Path, default=ROOT / "zig-out")
    options, rest = parser.parse_known_args()
    binary = options.prefix.resolve() / "bin" / NAME
    unittest.main(argv=[sys.argv[0], *rest])
