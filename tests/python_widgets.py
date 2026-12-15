"""Drive the snippets example as a standalone cell-only client."""
import argparse
import os
from pathlib import Path
import select
import shutil
import subprocess
import sys
import tempfile
import unittest

if __name__ == "__main__":
    sys.path.insert(0, str(Path(__file__).resolve().parent))  # python -I
from integration import ROOT, TIMEOUT, TerminalTest, paste

PREFIX = ROOT / "zig-out"


def setUpModule():
    global client, env
    if sys.platform not in ("linux", "darwin"):
        raise unittest.SkipTest("Requires a POSIX PTY")
    tmp = tempfile.TemporaryDirectory(prefix="tidal python controls ")
    unittest.addModuleCleanup(tmp.cleanup)
    sdk = Path(tmp.name)
    client = sdk / "snippets.py"
    lib = "libtidal.dylib" if sys.platform == "darwin" else "libtidal.so"
    shutil.copyfile(PREFIX / "lib" / lib, sdk / lib)
    for name in ("tidal.py", "snippets.py"):
        shutil.copyfile(ROOT / "bindings/python" / name, sdk / name)
    env = dict(os.environ, TERM="xterm-256color", NO_COLOR="1", PYTHONUTF8="1")


class Snapshots(unittest.TestCase):
    def test_pipe_and_explicit_snapshot_agree(self):
        frames = []
        for flags in ([], ["--snapshot"], ["--theme", "dusk"], ["--theme", "dark"], ["--theme", "light"]):
            result = subprocess.run([sys.executable, client, *flags, "--filter", "日本"],
                                    input=b"unused", capture_output=True, timeout=TIMEOUT,
                                    env=env, start_new_session=True, check=True)
            self.assertEqual(result.stderr, b"")
            self.assertNotIn(b"\033", result.stdout)
            self.assertIn("> 日本語 / Follow-up".encode(), result.stdout)
            self.assertNotIn(b"Meeting notes", result.stdout)
            frames.append(result.stdout)
        for frame in frames[1:]:
            self.assertEqual(frame, frames[0])

    def test_interactive_requires_an_attached_terminal(self):
        for flags, status, error in ((["-i"], 1, b"exclusive TTY"),
                                     (["-i", "--snapshot"], 2, b"--snapshot")):
            result = subprocess.run([sys.executable, client, *flags], input=b"unread",
                                    capture_output=True, timeout=TIMEOUT, env=env,
                                    start_new_session=True)
            self.assertEqual(result.returncode, status)
            self.assertEqual(result.stdout, b"")
            self.assertIn(error, result.stderr)
            self.assertNotIn(b"Traceback", result.stderr)


class Pipeline(TerminalTest):
    def test_terminal_snapshot_is_utf8_with_a_legacy_stdout_encoding(self):
        self.proc = subprocess.Popen([sys.executable, client, "--snapshot", "--filter", "日本"],
                                     stdin=subprocess.DEVNULL, stdout=self.slave, stderr=self.slave,
                                     env=dict(env, PYTHONIOENCODING="ascii"))
        self.addCleanup(self.reap)
        self.expect("> 日本語 / Follow-up")
        self.assertEqual(self.proc.wait(timeout=TIMEOUT), 0)
        self.assertNotIn(b"\033", self.output)

    def test_redirected_draft_is_utf8_without_terminal_output(self):
        from tty_session import attached

        command = [sys.executable, client, "-i", "--filter", "日本"]
        with subprocess.Popen(attached(command, self.slave), start_new_session=True,
                              pass_fds=(self.slave,), stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                              stderr=subprocess.PIPE, env=dict(env, PYTHONIOENCODING="cp437")) as proc:
            self.proc = proc
            try:
                self.expect("Enter insert")
                self.command(b"\r", "本日はありがとうございました。")
                # Darwin waits for the terminal output queue to drain before
                # letting the session leader exit. Read the final reset first.
                self.color = False
                output = self.finish_attached(b"\x13")
                self.assertEqual(output, "本日はありがとうございました。\n次のステップ：\n".encode())
            finally:
                self.reap()

class FilterWorkflow(TerminalTest):
    def test_invalid_paste_blocks_stale_submission(self):
        script = """
from tidal import Action, App, Field, FieldResult, FilterIndex, VirtualList

labels = ["Notes", "Kſ / 東京", "KST / Seoul"]
index = FilterIndex(labels)
hits = index.filter("")
rows = VirtualList(len(hits))

def draw(ui):
    ui.clear()
    query.draw(ui, placeholder="Search")
    rows.draw(ui, lambda i: labels[hits[i]], y=1, focused=False)
    if query.state.rejected:
        ui.text(0, 4, "Edit rejected")

def update(event):
    global hits
    result = query.handle(event)
    if result is FieldResult.EDITED:
        hits = index.filter(query.text)
        rows.set_length(len(hits))
    elif result is FieldResult.SUBMITTED and rows.selected is not None:
        assert hits[rows.selected] == 2 and query.text == "kst"
        return Action.QUIT
    elif result is FieldResult.IGNORED and not rows.handle(event):
        return
    return Action.REDRAW

with Field() as query, App(mouse=True) as app:
    app.run(draw, update)
"""
        self.color = False
        self.proc = subprocess.Popen([sys.executable, "-c", script], cwd=client.parent, env=env,
                                     stdin=self.slave, stdout=self.slave, stderr=self.slave)
        self.addCleanup(self.reap)
        self.expect("Search")
        self.command(paste("ks"), "> Kſ / 東京")
        self.command(paste("bad\nedit") + b"\r", "Edit rejected")
        self.command(b"t", "> KST / Seoul")
        self.finish(b"\r")


class FocusTiming(TerminalTest):
    def test_live_and_headless_callbacks_agree(self):
        # A long interval isolates the two immediate ticks. Wait for each
        # repaint before sending the next event to keep bursts identical.
        script = r"""
from tidal import App, FocusEvent, TestScreen
trace = []
def draw(ui):
    trace.append("draw")
    label = "PAUSED" if trace[-2] == FocusEvent(False) else "frame " + str(trace.count("tick"))
    ui.text(0, 0, label)
def tick():
    trace.append("tick")
with TestScreen(120, 36, draw, trace.append, on_tick=tick, mode="mono") as screen:
    screen.render()
    screen.feed(b"\x1b[O")
    screen.render()
    screen.feed(b"\x1b[I")
    second = screen.render()
    screen.feed(b"\x1b[I")
    assert second and screen.render() == second
    screen.feed(b"\x03")
expected = trace.copy()
trace.clear()
with App(mouse=True, tick_ms=60000) as app:
    app.run(draw, trace.append, on_tick=tick)
assert trace == expected, (trace, expected)
"""
        self.color = False
        self.proc = subprocess.Popen([sys.executable, "-c", script], cwd=client.parent, env=env,
                                     stdin=self.slave, stdout=self.slave, stderr=self.slave)
        self.addCleanup(self.reap)
        self.expect("frame 1")
        os.write(self.master, b"\033[O")
        self.expect("PAUSED")
        self.command(b"", "frame 2")
        self.command(b"", "frame 2")
        self.finish(b"\x03")


class LightTheme(TerminalTest):
    def test_filter_dialog_and_resize_warning(self):
        self.resize(48, 6)
        self.color = True
        self.proc = subprocess.Popen([sys.executable, client, "--theme", "light"], cwd=self.cwd,
                                     env=dict(env, NO_COLOR="", COLORTERM="truecolor"),
                                     stdin=self.slave, stdout=self.slave, stderr=self.slave)
        self.addCleanup(self.reap)
        self.expect("38;2;48;24;74mFilter")
        self.expect("Enter insert")
        self.command(b"\r", "Completed:")
        self.command(b"\t\r", "38;2;8;20;32;48;2;255;255;255mClear the entire draft?")
        self.expect("1;7;38;2;0;23;86;48;2;255;255;255m > Keep editing")
        self.expect("Esc return")
        self.resize(16, 3)
        self.expect("38;2;8;20;32;48;2;255;255;255mResize to 48 x 6")
        self.finish(b"\x03")
        self.assertNotIn(b"48;2;11;14;24m", self.output)


class Composer(TerminalTest):
    def setUp(self):
        super().setUp()
        self.color = False
        self.proc = subprocess.Popen([sys.executable, client], cwd=self.cwd, env=env,
                                     stdin=self.slave, stdout=self.slave, stderr=self.slave)
        self.addCleanup(self.reap)
        self.expect("Enter insert")

    def result(self, key):
        self.finish(key)
        while select.select([self.master], [], [], 0)[0]:
            self.output.extend(os.read(self.master, 65536))
        return bytes(self.output[self.cursor:]).replace(b"\r\n", b"\n")

    def test_filter_insert_resize_and_print(self):
        self.command("日本\r".encode(), "本日はありがとうございました。")
        self.resize(30, 5)
        self.expect("Resize to 48 x 6")
        self.resize(100, 20)
        self.expect("次のステップ：")
        self.command(paste("テスト\r\n海"), "テスト")
        self.assertEqual(self.result(b"\x13"),
                         "本日はありがとうございました。\n次のステップ：テスト\r\n海\n".encode())

    def test_modal_traps_input_and_restores_button(self):
        self.command(b"\r", "Completed:")
        self.command(b"\t\r", "> Keep editing")
        # Clicking the picker, pasting or invoking Print cannot leave this scope.
        self.command(b"\033[<0;3;4M\033[<0;3;4m" + paste("discard") + b"\x13",
                     "> Keep editing")
        self.command(b"\033[Z", "> Discard")
        self.command(b"\t\r", "> Clear")
        self.assertEqual(self.result(b"\x13"), b"Completed:\nNext steps:\nBlockers:\n\n")

    def test_mouse_confirmation_and_drag_cancel(self):
        self.command(b"\r", "Completed:")
        # At 120x36 the last two buttons start at columns 103 and 112.
        self.command(b"\033[<0;103;36M", "* Clear")
        self.command(b"\033[<32;112;36M", "> Clear")
        self.command(b"\033[<0;112;36m", "Completed:")
        self.command(b"\033[<0;103;36M\033[<0;103;36m", "> Keep editing")
        self.command(b"\033[<0;62;19M", "* Discard")
        self.command(b"\033[<0;44;19m", "> Discard")
        self.command(b"\033[Z ", "Completed:")
        self.command(b"\033[<0;112;36M", "* Print")
        self.assertEqual(self.result(b"\033[<0;112;36m"), b"Completed:\nNext steps:\nBlockers:\n\n")

    def test_no_matches_can_return_to_the_filter(self):
        self.resize(48, 6)
        self.expect("Enter insert  Tab  Esc cancel")
        self.command(b"meetingx\r", "Ctrl+U Reset  Tab  Esc cancel")
        self.command(b"\x15", "Enter insert  Tab  Esc cancel")
        self.command(b"meeting\r", "Decisions:")
        self.assertEqual(self.result(b"\x13"), b"Decisions:\nOwners:\nNext meeting:\n\n")

    def test_rejected_filter_does_not_offer_the_previous_match(self):
        # A rejected multiline paste leaves a visible row behind.
        self.command(b"meeting", "Meeting notes")
        self.command(paste("x\r") + b"\r", "Ctrl+U Reset filter")
        self.command(b"\x15", "Enter insert")
        self.assertEqual(self.result(b"\x13"), b"\n")

    def test_clear_is_explicit(self):
        self.command(b"\r", "Completed:")
        self.command(b"\t\r", "> Keep editing")
        self.command(b"\t\r", "> Clear")
        self.assertEqual(self.result(b"\x13"), b"\n")

    def test_dismiss_while_too_small_restores_clear(self):
        self.resize(48, 6)
        self.expect("Enter insert  Tab  Esc cancel")
        self.command(b"\t\t\r", "> Keep editing")
        self.expect("Tab select   Enter confirm   Esc return")
        self.resize(16, 3)
        self.expect("Resize to 48 x 6")
        self.expect("Esc return")
        os.write(self.master, b"\x1b")
        self.expect("cancel")
        self.resize(48, 6)
        self.expect("Enter clear  Tab  Esc cancel")
        self.expect("> Clear")
        self.assertEqual(self.result(b"\x1b"), b"")

    def test_mouse_and_cancel(self):
        self.command(b"\033[<0;3;4M\033[<0;3;4m\r", "Decisions:")
        self.command(paste("q\x13"), "Edit rejected")
        self.assertEqual(self.result(b"\x1b"), b"")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument("--prefix", type=Path, default=PREFIX)
    args, remaining = parser.parse_known_args()
    PREFIX = args.prefix
    unittest.main(argv=[sys.argv[0], *remaining])
