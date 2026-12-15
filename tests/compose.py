"""Exercise the Zig, Rust and Go Compose examples with a redirected pipeline."""
import argparse
import fcntl
import os
from pathlib import Path
import select
import subprocess
import sys
import time
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
from cli_examples import Pipeline, build
from integration import ROOT, TIMEOUT, paste
from native_apps import TARGET, cell_width

prefix = ROOT / "dist" / (TARGET or "linux-x64")
static = False


def setUpModule():
    global env, clients
    env, clients = build("compose", prefix, static)


class Cases:
    def headless(self, *args):
        return subprocess.run([clients[self.name], *args], cwd=self.cwd, env=env,
                              stdin=subprocess.DEVNULL, start_new_session=True,
                              capture_output=True, timeout=TIMEOUT)

    def snapshot(self, *args):
        result = self.headless(*args)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stderr, b"")
        self.assertNotIn(b"\033", result.stdout)
        rows = result.stdout.decode().split("\n")
        self.assertEqual(len(rows), 12)
        for row in rows:
            self.assertEqual(sum(map(cell_width, row)), 60, row)
        self.assertIn("Compose", rows[0])
        self.assertIn("Release notes", rows[1])
        self.assertIn("日本語のガイド", rows[2])
        self.assertEqual(rows[-1].strip(), "Ctrl+S Submit   Enter New line   Esc Cancel")
        return rows

    def test_snapshot(self):
        rows = self.snapshot("--snapshot")
        self.assertFalse(any(row[1:-1].strip() for row in rows[3:10]))

    def test_wrapped_snapshot(self):
        for flag, end, start in (("--wrap=word", "the", "terminal."), ("--wrap=glyph", "the term", "inal."),
                                 ("--wrap=prose", "the", "terminal.")):
            with self.subTest(flag=flag):
                rows = self.snapshot("--snapshot", flag)
                self.assertEqual(rows, self.snapshot(flag, "--snapshot"))
                self.assertTrue(rows[4][1:-1].rstrip().endswith(end), rows[4])
                self.assertTrue(rows[5][1:-1].startswith(start), rows[5])
                self.assertIn("入力中の文章", rows[7])
                self.assertIn("改行が追加されません。", rows[8])

    def test_options_without_terminal(self):
        command = clients[self.name].name.encode() if self.name == "zig" else b"compose"
        for flag in ("--help", "-h"):
            help_text = self.headless(flag)
            self.assertEqual(help_text.returncode, 0)
            self.assertEqual(help_text.stderr, b"")
            self.assertIn(b"usage: " + command, help_text.stdout)
            for option in (b"--wrap=word", b"--wrap=glyph", b"--wrap=prose", b"--snapshot", b"F2", b"64 KiB"):
                self.assertIn(option, help_text.stdout)
        for args in (("--wrap",), ("--wrap=none",), ("--snapshot", "--snapshot"),
                     ("--wrap=word", "--wrap=word"), ("--wrap=glyph", "--wrap=word"),
                     ("--snapshot", "--other"), ("--help", "--other")):
            with self.subTest(args=args):
                result = self.headless(*args)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(result.stdout, b"")
                self.assertIn(b"usage: " + command, result.stderr)

    def start_editor(self, *args):
        self.start_client(clients[self.name], env, "Compose", 60, 12, args=args)

    def close_editor(self, expected="", key=b"\x13"):
        self.finish_client(key, expected)

    def test_redirected_stdin_only(self):
        self.start_client(clients[self.name], env, "Compose", 60, 12, stdout=self.slave)
        self.command(b"draft", "draft")
        self.finish(b"\x13")
        self.expect("draft")  # Submission follows terminal restoration.

    def test_closed_output_pipe(self):
        self.start_editor()
        self.command(b"draft", "draft")
        self.proc.stdout.close()
        # A short draft without a newline can remain buffered until exit.
        self.assertEqual(os.write(self.master, b"\x13"), 1)
        self.expect("\033[?1049l")
        self.assertNotEqual(self.proc.wait(timeout=TIMEOUT), 0)

    def test_input_anchor(self):
        self.start_editor()
        # XIM follows the physical cursor, including after a repaint.
        self.expect("\x1b[0m\x1b[2;2H")
        self.command(b"XYZ\x1b[D", "\x1b[0m\x1b[2;4H")
        self.command("日本語".encode(), "\x1b[0m\x1b[2;10H")
        self.resize(36, 8)
        self.expect("\x1b[0m\x1b[2;10H")
        self.close_editor("XY日本語Z")

    def expect_hints(self, *parts):
        # A real PTY has SGR changes between each key and its description.
        for part in parts:
            self.expect(part)

    def test_footer_resize(self):
        self.start_editor()
        self.expect_hints("Ctrl+S", "Submit", "Enter", "New line", "Esc", "Cancel")
        self.resize(36, 8)
        self.expect_hints("Ctrl+S", "Submit", "Enter", "Newline", "Esc")
        self.command(paste("bad\x13"), "Rejected  Edit or")
        self.expect_hints("F2", "Keep", "Esc")
        self.resize(18, 6)
        self.expect_hints("!", "F2", "Keep")
        self.command(b"!", "Ctrl+S")
        self.expect_hints("Submit", "Esc")
        self.resize(28, 7)
        self.expect_hints("Ctrl+S", "Submit", "Esc", "Cancel")
        self.close_editor("!")

    def test_receiving_paste_during_resize(self):
        self.start_editor()
        chunk = b"draft\x1b[200~first"
        self.assertEqual(os.write(self.master, chunk), len(chunk))
        self.expect("draft")
        self.resize(37, 4)
        self.expect("Pasting")
        self.command(b"\nlast\x1b[201~", "last")
        self.expect_hints("Ctrl+S", "Submit")
        self.close_editor("draftfirst\nlast")

    def test_multiline_resize(self):
        self.start_editor()
        self.command("東京\r".encode() + paste("the coast\r\n波と風"), "波と風")
        self.resize(34, 7)
        self.expect("Compose")
        self.expect("波と風")
        self.expect("╰" + "─" * 32 + "╯")
        self.resize(80, 15)
        self.expect("Compose")
        self.expect("東京")
        self.expect("╰" + "─" * 78 + "╯")
        self.close_editor("東京\nthe coast\r\n波と風")

    def test_word_wrap_click_after_resize(self):
        self.start_editor("--wrap=word")
        self.command(paste("東京 hello wide text\r\n\tDraft  "), "Draft")
        self.resize(14, 8)  # The panel leaves twelve editable columns.
        self.expect("wide text")
        # The second visual row starts before 'w'. Click its first cell.
        self.command(b"\033[<0;2;3M\033[<0;2;3m!\033[F", "!wide text")
        self.resize(60, 12)
        self.expect("東京 hello !wide text")
        self.close_editor("東京 hello !wide text\r\n\tDraft  ")

    def test_glyph_wrap_navigation_after_resize(self):
        self.start_editor("--wrap=glyph")
        self.command(paste("東京 hello wide text"), "wide text")
        self.resize(14, 8)
        self.expect("東京 hello w")
        # Home goes to the logical start. Down moves to the next visual row.
        self.command(b"\033[H\033[B!\033[F", "!ide text")
        self.resize(60, 12)
        self.expect("東京 hello w!ide text")
        self.close_editor("東京 hello w!ide text")

    def test_compact_draft_and_recovery(self):
        self.start_editor()
        self.command(b"draft", "draft")
        self.resize(24, 3)
        self.expect("draft")
        self.resize(24, 1)
        self.expect("draft")
        self.command(paste("bad\x13") + b"\x13", "Rejected")
        self.expect_hints("F2", "Keep", "Esc")
        self.command(b"\033OQ", "draft")
        self.close_editor("draft")

    def test_select_undo_redo(self):
        self.start_editor()
        self.command(paste("before\n東京"), "東京")
        self.command(b"\x01" + paste("after\n京都"), "京都")
        self.command(b"\x1a", "東京")
        self.command(b"\x19", "京都")
        self.close_editor("after\n京都")

    def test_select_word_after_unicode_space(self):
        self.start_editor()
        selection = b"\033[1;6D"  # Ctrl+Shift+Left
        self.command(paste("東京　大阪"), "大阪")
        self.command(selection + paste("京都"), "京都")
        self.command(b"\r" + paste("São\u00a0Paulo"), "Paulo")
        self.command(selection + paste("Tomé"), "Tomé")
        self.close_editor("東京　京都\nSão\u00a0Tomé")

    def test_mouse(self):
        self.start_editor()
        self.command(paste("ab東京cd"), "ab東京cd")
        self.command(b"\033[<0;4;2M\033[<0;4;2m!", "!")
        # Drag over two double-width characters, then replace the selection.
        self.command(b"\033[<0;5;2M\033[<32;7;2M\033[<0;9;2m" + paste("海"), "海")
        self.close_editor("ab!海cd")

    def test_mouse_release_after_focus_loss(self):
        self.start_editor()
        self.command(b"abcdef", "abcdef")
        # The release belongs to a press from before the terminal lost focus.
        # End moves the reverse-video caret off the text before matching ANSI.
        self.command(b"\033[<0;3;2M\033[O\033[I\033[<0;6;2m!\033[F", "a!bcdef")
        self.close_editor("a!bcdef")

    def test_pasted_shortcuts_reject_entire_paste(self):
        self.start_editor()
        self.command(b"keep", "keep")
        # A following Ctrl+S in the same read cannot submit the old value.
        self.command(paste("bad\x13\x1b\x03") + b"\x13", "Edit or")
        self.expect_hints("F2", "Keep draft", "Esc", "Cancel")
        self.command(b"\033[D\033[C\x13", "Edit or")
        self.expect_hints("F2", "Keep draft")
        self.command(b"!", "keep!")
        self.close_editor("keep!")

    def test_full_document(self):
        self.start_editor()
        # Backpressure makes a submit-before-restore bug observable on Linux.
        if hasattr(fcntl, "F_SETPIPE_SZ"):
            fcntl.fcntl(self.proc.stdout, fcntl.F_SETPIPE_SZ, 4096)
        text = ("x" * 31 + "\n") * 2048
        packet = memoryview(paste(text))
        while packet:
            self.assertTrue(select.select([], [self.master], [], TIMEOUT)[1])
            packet = packet[os.write(self.master, packet[:512]):]
        self.expect("xxxxxxxx")
        self.command(b"!\x13", "Edit or")
        self.expect_hints("F2", "Keep draft")
        self.command(b"\033OQ", "Ctrl+S")  # F2 keeps all 64 KiB without submitting
        self.expect("Submit")
        self.close_editor(text)

    def test_escape(self):
        self.start_editor()
        self.command(b"discard", "discard")
        self.close_editor(key=b"\033")

    def test_ctrl_c(self):
        self.start_editor()
        self.command(b"discard", "discard")
        self.close_editor(key=b"\x03")

    def test_ctrl_c_interrupts_stalled_paste(self):
        self.start_editor()
        # Ctrl+C inside a complete paste remains data. Reject the paste
        # without executing either shortcut or losing the original draft.
        self.command(b"draft" + paste("\x03\x13"), "Edit or")
        self.expect_hints("F2", "Keep draft")
        packet = b"!\033[I\033[200~unfinished"
        self.assertEqual(os.write(self.master, packet), len(packet))
        self.expect("draft!")
        time.sleep(.65)  # Only an isolated Ctrl+C after 500 ms interrupts.
        self.close_editor(key=b"\x03")


class Zig(Cases, Pipeline):
    name = "zig"


class Rust(Cases, Pipeline):
    name = "rust"


class Go(Cases, Pipeline):
    name = "go"


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prefix", type=Path, default=prefix)
    parser.add_argument("--static", action="store_true", help="link Rust and Go against the SDK archive")
    options, remaining = parser.parse_known_args()
    prefix = options.prefix.resolve()
    static = options.static
    unittest.main(argv=[sys.argv[0], *remaining])
