"""Build the native C11 queue and exercise both snapshots and real PTYs."""
import argparse
import fcntl
import os
from pathlib import Path
import shlex
import signal
import struct
import subprocess
import sys
import tempfile
import termios
import time
import unicodedata
import unittest

from integration import ROOT, TIMEOUT, TerminalTest, paste
from tty_session import attached

prefix, static = None, False

# A caller can inspect typed fields and still pass the original words to a
# widget. Use byte fixtures so the test also works on big-endian hosts.
PROBE = r"""
#include <tidal_app.h>
#include <assert.h>
#include <stdio.h>
#include <string.h>

static void check_events(void) {
    const unsigned char raw[24] = {
        TIDAL_MOUSE,0,0,0, TIDAL_MOUSE_LEFT,0,0,0, TIDAL_MOUSE_MOVE,0,0,0,
        TIDAL_SHIFT,0,0,0, 1,2,0,0, 3,4,0,0
    };
    uint32_t words[6];
    memcpy(words, raw, sizeof words);
    tidal_event e = tidal_decode_event(words);
    assert(e.kind == TIDAL_MOUSE && e.mouse.button == TIDAL_MOUSE_LEFT);
    assert(e.mouse.kind == TIDAL_MOUSE_MOVE && e.mods == TIDAL_SHIFT);
    assert(e.mouse.x == 513 && e.mouse.y == 1027 && !memcmp(e.words, raw, sizeof raw));
    assert(!e.mouse.cell_w && !e.mouse.cell_h && !e.mouse.pixel_x && !e.mouse.pixel_y);
    assert(tidal_mouse_center_x(&e) == 513.5 && tidal_mouse_center_y(&e) == 1027.5);
    e = tidal_mouse_event(TIDAL_MOUSE_LEFT, TIDAL_MOUSE_MOVE, 513, 1027, TIDAL_SHIFT);
    assert(!memcmp(e.words, raw, sizeof raw) && e.mouse.x == 513 && e.mouse.y == 1027);
    assert(!e.mouse.cell_w && !e.mouse.cell_h);
    e = tidal_key_event(TIDAL_KEY_CHAR, 0x1f4cc, TIDAL_CTRL | TIDAL_ALT);
    assert(e.key.cp == 0x1f4cc && e.kind == TIDAL_KEY && e.key.code == TIDAL_KEY_CHAR);
    assert(tidal_read_word(e.words + 2) == 0x1f4cc && tidal_read_word(e.words + 3) == 3);
    e = tidal_event_from_fields(TIDAL_PASTE_BYTE, 0, 0xef, 0, 0, 0);
    assert(e.kind == TIDAL_PASTE_BYTE && e.byte == 0xef);
    e = tidal_event_from_fields(TIDAL_FOCUS, 0, 1, 0, 0, 0);
    assert(e.kind == TIDAL_FOCUS && e.focused == 1);

    void *p = tidal_alloc(tidal_parser_size());
    assert(p && tidal_parser_reset(p));
    const unsigned char packet[] = "\033[200~\000\377\033[201~\033[Ia";
    unsigned n = 0;
    for (size_t i = 0; i < sizeof packet - 1; ++i) {
        if (!tidal_parser_step(p, packet[i], words)) continue;
        e = tidal_decode_event(words);
        switch (n++) {
        case 0: assert(e.kind == TIDAL_PASTE_BEGIN); break;
        case 1: assert(e.kind == TIDAL_PASTE_BYTE && e.byte == 0); break;
        case 2: assert(e.kind == TIDAL_PASTE_BYTE && e.byte == 255); break;
        case 3: assert(e.kind == TIDAL_PASTE_END); break;
        case 4: assert(e.kind == TIDAL_FOCUS && e.focused); break;
        case 5: assert(e.kind == TIDAL_KEY && e.key.code == TIDAL_KEY_CHAR && e.key.cp == 'a'); break;
        }
        assert(!tidal_parser_step(p, TIDAL_DRAIN, words));
    }
    assert(n == 6);
    tidal_free(p, tidal_parser_size());
}

static int draw(void *model, tidal_ctx *ctx, tidal_rect size) {
    assert(ctx && size.w && size.h);
    return model != NULL;
}
static enum tidal_action update(void *model, enum tidal_step step, const tidal_event *e) {
    unsigned *seen = model;
    assert(!e && seen);
    if (step == TIDAL_WAKE) *seen |= 1;
    if (step == TIDAL_TICK) *seen |= 2;
    return step == TIDAL_IDLE ? TIDAL_FAIL : TIDAL_IGNORE;
}
int main(void) {
    check_events();
    tidal_program app = {.draw = draw, .update = update};
    assert(strstr(tidal_run(&app, NULL), "Draw"));
    app.poll_ms = 5;
    app.tick_ms = 1000;
    app.waker = tidal_waker_create();
    assert(app.waker && tidal_waker_notify(app.waker));
    unsigned seen = 0;
    assert(strstr(tidal_run(&app, &seen), "Update") && seen == 3);
    tidal_waker_destroy(app.waker);
    puts("reopened and closed");
    return 0;
}
"""


# A copied byte and a shortcut can have the same numeric value. Only a bare
# Ctrl+C may stop the default loop. Opt-in hosts must receive one key instead.
INTERRUPT = r"""
#include <tidal_app.h>
#include <assert.h>
#include <stdio.h>

static int draw(void *model, tidal_ctx *ctx, tidal_rect screen) {
    const char *msg = *(int *)model ? "own" : "default";
    return tidal_text(ctx, 0, 0, screen.w, msg, *(int *)model ? 3 : 7, 0xffffff, 0, 0) != 0;
}
static enum tidal_action update(void *model, enum tidal_step step, const tidal_event *e) {
    int *state = model;
    if (step != TIDAL_EVENT) return TIDAL_IGNORE;
    if (e->kind == TIDAL_PASTE_BYTE) {
        assert(e->byte == 3 && state[1]++ == 0);
    } else if (e->kind == TIDAL_KEY) {
        assert(state[0] && state[1] == 1);
        if (e->key.cp == 'q') return TIDAL_QUIT;
        assert(e->mods == TIDAL_CTRL && e->key.code == TIDAL_KEY_CHAR && e->key.cp == 'c');
        ++state[2];
    }
    return TIDAL_IGNORE;
}
int main(void) {
    for (int i = 0; i <= 1; ++i) {
        int state[3] = { i, 0, 0 };
        tidal_program app = {.draw = draw, .update = update, .flags = i ? TIDAL_HANDLE_CTRL_C : 0};
        assert(tidal_run(&app, state) == NULL);
        assert(state[1] == 1 && state[2] == i);
    }
    puts("handled one shortcut");
    return 0;
}
"""


STANDALONE = r"""
#ifdef __APPLE__
#define _DARWIN_C_SOURCE 1 /* SIGWINCH */
#else
#define _POSIX_C_SOURCE 200809L
#endif
#include <tidal_app.h>
#include <assert.h>
#include <signal.h>
#include <stdlib.h>

static volatile sig_atomic_t previous;
static void handler(int sig) { previous = sig; }
static const int signals[] = {SIGINT, SIGTERM, SIGHUP, SIGWINCH};

static void check_handlers(void) {
    for (unsigned i = 0; i < sizeof signals / sizeof *signals; ++i) {
        struct sigaction old;
        assert(!sigaction(signals[i], NULL, &old));
        assert(old.sa_handler == handler && sigismember(&old.sa_mask, SIGUSR1) == 1);
    }
}
static int draw(void *model, tidal_ctx *ctx, tidal_rect screen) {
    const uint8_t rgb[] = {80, 180, 240};
    if (getenv("TEST_INTERRUPT")) check_handlers();
    tidal_text(ctx, 0, 0, screen.w, *(int *)model ? "COPIED" : "active", 6, 0xffffff, 0, 0);
    return tidal_draw_rgb(ctx, 0, 2, 2, 2, rgb, sizeof rgb, 1, 1, TIDAL_IMAGE_STRETCH, 0, 0);
}
static enum tidal_action update(void *model, enum tidal_step step, const tidal_event *e) {
    if (step == TIDAL_EVENT && e->kind == TIDAL_KEY) {
        if (e->key.cp == 'q') return TIDAL_QUIT;
        if (e->key.cp == 'c' && e->mods == TIDAL_CTRL) {
            *(int *)model = 1;
            return TIDAL_REDRAW;
        }
    }
    return TIDAL_IGNORE;
}
int main(void) {
    struct sigaction action = {0};
    sigemptyset(&action.sa_mask);
    action.sa_handler = SIG_DFL;
    assert(!sigaction(SIGTSTP, &action, NULL) && !sigaction(SIGCONT, &action, NULL));
    sigaddset(&action.sa_mask, SIGUSR1);
    action.sa_handler = handler;
    for (unsigned i = 0; i < sizeof signals / sizeof *signals; ++i)
        assert(!sigaction(signals[i], &action, NULL));
    assert(!tidal_app_open_ex(1, 0, TIDAL_STANDALONE, 5));
    assert(!tidal_app_open_ex(0, 0, TIDAL_STANDALONE | 0x80000000u, 0));
    assert(tidal_pick_ex((const uint8_t *)"a", 2, 0, TIDAL_HANDLE_CTRL_C, 0) == UINT32_MAX);
    check_handlers();
    int copied = 0;
    tidal_program app = {.draw = draw, .update = update,
        .flags = TIDAL_STANDALONE | TIDAL_HANDLE_CTRL_C, .images = TIDAL_IMAGES_KITTY};
    if (getenv("TEST_INTERRUPT")) {
        app.flags = TIDAL_INTERRUPT_PASTE | TIDAL_HANDLE_CTRL_C;
        app.mouse = 1;
    }
    if (getenv("TEST_SIXEL")) {
        app.sixel_cell_width = 9;
        app.sixel_cell_height = 17;
        assert(tidal_run(&app, &copied));
        app.images = TIDAL_IMAGES_SIXEL;
        app.sixel_cell_width = 0;
        assert(tidal_run(&app, &copied));
        app.sixel_cell_width = 257;
        assert(tidal_run(&app, &copied));
        app.sixel_cell_width = 9;
    }
    assert(!tidal_run(&app, &copied));
    check_handlers();
    assert(!previous && !raise(SIGTERM) && previous == SIGTERM);
    return 0;
}
"""


# Run the same callback on a cell terminal and on a simulated pixel terminal.
POINTER = r"""
#include <tidal_app.h>
#include <assert.h>
#include <stdio.h>

static int draw(void *model, tidal_ctx *ctx, tidal_rect screen) {
    return model && ctx && screen.w && screen.h;
}
static enum tidal_action update(void *model, enum tidal_step step, const tidal_event *e) {
    if (step != TIDAL_EVENT || e->kind != TIDAL_MOUSE) return TIDAL_IGNORE;
    assert(e->mouse.kind == TIDAL_MOUSE_MOVE && e->mouse.button == TIDAL_MOUSE_NONE);
    assert(e->mouse.x == 2 && e->mouse.y == 1);
    assert(tidal_read_word(e->words + 4) == 2 && tidal_read_word(e->words + 5) == 1);
    *(tidal_event *)model = *e;
    return TIDAL_QUIT;
}
int main(void) {
    tidal_event event = {0};
    tidal_program app = {
        .draw = draw, .update = update, .mouse = 1, .images = TIDAL_IMAGES_KITTY,
        .flags = TIDAL_MOUSE_HOVER | TIDAL_MOUSE_PIXELS_ZERO,
    };
    const char *error = tidal_run(&app, &event);
    if (error) { puts(error); return 1; }
    assert(event.kind == TIDAL_MOUSE);
    printf("pointer %u %u %u %u %.5f %.5f\n",
           event.mouse.pixel_x, event.mouse.pixel_y, event.mouse.cell_w, event.mouse.cell_h,
           tidal_mouse_center_x(&event), tidal_mouse_center_y(&event));
    return 0;
}
"""


def setUpModule():
    global work, env
    tmp = tempfile.TemporaryDirectory(prefix="tidal C client ")
    unittest.addModuleCleanup(tmp.cleanup)
    work = Path(tmp.name)
    include = (prefix or ROOT) / "include"
    lib = (prefix or ROOT / "zig-out") / "lib"
    env = dict(os.environ, TERM="xterm-256color", NO_COLOR="1")
    for key in ("LD_LIBRARY_PATH", "DYLD_LIBRARY_PATH"):
        env.pop(key, None)
    links = [lib / "libtidal_static.a"] if static else ["-L", lib, "-ltidal"]
    if not static:
        env["DYLD_LIBRARY_PATH" if sys.platform == "darwin" else "LD_LIBRARY_PATH"] = str(lib)
    # The test clients use assert for both API calls and postconditions.
    flags = ["-I", include, "-UNDEBUG", "-Wall", "-Wextra", "-Werror", "-pedantic"]
    probe = work / "probe.c"
    probe.write_text(PROBE)
    pointer = work / "pointer.c"
    pointer.write_text(POINTER)
    interrupt = work / "interrupt.c"
    interrupt.write_text(INTERRUPT)
    standalone = work / "standalone.c"
    standalone.write_text(STANDALONE)
    counter = work / "counter.c"
    starter = work / "starter.c"
    starter.write_bytes((ROOT / "examples/counter.c").read_bytes())
    guide = (ROOT / "docs/C.md").read_text(encoding="utf-8")
    snippets = [block.split("```", 1)[0] for block in guide.split("```c\n")[1:]]
    # Match the example by its entry point, regardless of section order.
    (guide_counter,) = [src for src in snippets if "tidal_run(&app, &count)" in src]
    (guide_hover,) = [src for src in snippets if "over_handle(" in src]
    counter.write_text(guide_counter)
    override = work / "override.c"
    override.write_text(guide_counter.replace("tidal_clear(ctx,", "if (!tidal_set_mode(ctx, 0)) return 0;\n    tidal_clear(ctx,"))
    for source in (ROOT / "examples/queue.c", ROOT / "tests/c_motion.c",
                   ROOT / "tests/native_test_screen.c", probe, pointer, counter, starter,
                   interrupt, override, standalone):
        subprocess.run([*shlex.split(os.environ.get("CC", "cc")), "-std=c11", *flags,
                        source, *links, "-o", work / source.stem], check=True)
    hover = "#include <tidal_app.h>\n" + guide_hover + "\nint main() { tidal_event e{}; return over_handle(&e); }"
    cpp = work / "hover.cpp"
    cpp.write_text(hover, encoding="utf-8")
    subprocess.run([*shlex.split(os.environ.get("CXX", "c++")), "-std=c++11", *flags,
                    "-c", cpp, "-o", work / "hover.o"], check=True)
    screen = work / "test_screen.cpp"
    screen.write_bytes((ROOT / "tests/native_test_screen.c").read_bytes())
    subprocess.run([*shlex.split(os.environ.get("CXX", "c++")), "-std=c++11", *flags,
                    screen, *links, "-o", work / "cpp_screen"], check=True)


class TestScreen(unittest.TestCase):
    def test_program_without_a_terminal(self):
        for name in ("native_test_screen", "cpp_screen"):
            with self.subTest(client=name):
                result = subprocess.run([work / name], cwd=work, env=env,
                                        start_new_session=True, stdin=subprocess.DEVNULL,
                                        capture_output=True, timeout=TIMEOUT)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(result.stdout, b"PASS native test screen\n")
                self.assertFalse(result.stderr)


class Queue(TerminalTest):
    def launch(self, name="queue", *, no_color="1", group=False, **overrides):
        self.color = False
        self.proc = subprocess.Popen([work / name], cwd=self.cwd, env=dict(env, NO_COLOR=no_color, **overrides),
                                     stdin=self.slave, stdout=self.slave, stderr=self.slave,
                                     preexec_fn=os.setpgrp if group else None)
        self.addCleanup(self.reap)

    def test_motion(self):
        for tidal, general, reduced in [("0", "off", False), ("YES", "", True), ("", "on", True)]:
            with self.subTest(TIDAL_REDUCED_MOTION=tidal, REDUCE_MOTION=general):
                self.launch("c_motion", TIDAL_REDUCED_MOTION=tidal, REDUCE_MOTION=general)
                self.expect("READY")
                os.write(self.master, b"\033[O")
                self.expect("ASLEEP")
                os.write(self.master, b"\033[I")
                self.expect("still" if reduced else "MOVED")
                self.finish()

    def test_standalone_signals(self):
        for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
            with self.subTest(sig=sig):
                self.launch("standalone")
                self.expect("active")
                self.proc.send_signal(sig)
                self.expect("\033[?1049l")
                self.assertEqual(self.proc.wait(timeout=TIMEOUT), 0)
                self.assertEqual(termios.tcgetattr(self.slave), self.before)
        self.assertEqual(self.output.count(b"\033[?1049h"), 3)

    def test_standalone_winch_and_ctrl_c_key(self):
        self.launch("standalone")
        self.expect("active")
        self.resize(20, 5)
        self.resize(120, 36)
        self.proc.send_signal(signal.SIGWINCH)
        self.expect("active")
        os.write(self.master, b"\x03")
        self.expect("COPIED")
        os.write(self.master, b"q")
        self.expect("\033[?1049l")
        self.assertEqual(self.proc.wait(timeout=TIMEOUT), 0)
        self.assertEqual(termios.tcgetattr(self.slave), self.before)

    def test_standalone_sixel(self):
        self.launch("standalone", no_color="", TEST_SIXEL="1")
        self.expect("active")
        self.expect('\033[3;1H\033P7;1;0q"1;1;18;34')
        self.expect("\033[?2026l")
        os.write(self.master, b"\x03")
        self.expect("COPIED")
        os.write(self.master, b"q")
        self.expect("\033[?1049l")
        self.assertEqual(self.proc.wait(timeout=TIMEOUT), 0)
        self.assertEqual(termios.tcgetattr(self.slave), self.before)
        self.assertEqual(self.output.count(b"\033[?1049h"), 1)
        self.assertEqual(self.output.count(b"\033P"), 1)
        self.assertNotIn(b"\033_G", self.output)

    def test_standalone_interrupts_unfinished_paste(self):
        self.launch()
        self.expect("Esc clear/quit")
        os.write(self.master, b"\033[200~draft")
        time.sleep(.65)  # A lone Ctrl+C after 500 ms is a recovery gesture.
        self.finish(b"\x03")

    def test_interrupt_paste_with_host_signal_handlers(self):
        self.launch("standalone", TEST_INTERRUPT="1")
        self.expect("active")
        # A complete paste with byte 3 is data. The next Ctrl+C is a
        # regular shortcut. The C fixture checks signal ownership on both draws.
        os.write(self.master, paste("\x03") + b"\x03")
        self.expect("COPIED")
        os.write(self.master, b"\033[200~draft")
        time.sleep(.65)
        self.finish(b"\x03")

    def test_standalone_blocked_writer(self):
        self.resize(1024, 256)
        self.launch("standalone", no_color="")
        self.expect("active")
        # Leave almost the entire frame unread, including any image repair.
        self.proc.send_signal(signal.SIGTERM)
        self.assertEqual(self.proc.wait(timeout=TIMEOUT), 0)
        self.assertEqual(termios.tcgetattr(self.slave), self.before)

    def test_standalone_job_control(self):
        # A separate, non-orphaned group makes SIGTSTP stop just this child.
        self.launch("standalone", no_color="", group=True)
        for cancel in (False, True):
            self.expect("active")
            self.expect("\033_Ga=T")
            self.expect("\033[?2026l")
            self.proc.send_signal(signal.SIGTSTP)
            self.expect("\033[?1049l")
            deadline = time.monotonic() + TIMEOUT
            while time.monotonic() < deadline:
                pid, status = os.waitpid(self.proc.pid, os.WUNTRACED | os.WNOHANG)
                if pid:
                    self.assertTrue(os.WIFSTOPPED(status))
                    self.assertEqual(os.WSTOPSIG(status), signal.SIGTSTP)
                    break
                time.sleep(.01)
            else:
                self.fail("Job did not stop")
            self.assertEqual(termios.tcgetattr(self.slave), self.before)
            if cancel:
                self.proc.send_signal(signal.SIGTERM)
            self.proc.send_signal(signal.SIGCONT)
        self.assertEqual(self.proc.wait(timeout=TIMEOUT), 0)
        self.assertEqual(termios.tcgetattr(self.slave), self.before)

    def test_app_owned_interrupt(self):
        self.launch("interrupt")
        self.expect("default")
        self.command(paste("\x03") + b"\x03", "own")
        self.command(paste("\x03") + b"\x03q", "handled one shortcut")
        self.assertEqual(self.proc.wait(timeout=TIMEOUT), 0)
        self.assertEqual(termios.tcgetattr(self.slave), self.before)

    def test_hover_falls_back_to_cells(self):
        self.launch("pointer")
        self.expect("\033[?1003h")
        os.write(self.master, b"\033[<35;3;2M")
        self.expect("\033[?1003l")
        self.expect("pointer 0 0 0 0 2.50000 1.50000")
        self.assertEqual(self.proc.wait(timeout=TIMEOUT), 0)
        self.assertEqual(termios.tcgetattr(self.slave), self.before)

    def test_hover_pixel_centers(self):
        # 80 x 24 cells, each exactly 8 x 16 pixels. Confirm SGR pixel mode
        # before sending zero-based coordinates for a point in cell (2, 1).
        fcntl.ioctl(self.slave, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 80, 640, 384))
        self.launch("pointer")
        self.expect("\033[?1003h")
        self.expect("\033[?1016$p")
        os.write(self.master, b"\033[?1016;2$y")
        self.expect("\033[?1016h\033[?1016$p")
        os.write(self.master, b"\033[?1016;1$y\033[<35;17;24M")
        self.expect("\033[?1016l")
        self.expect("\033[?1003l")
        self.expect("pointer 17 24 8 16 2.18750 1.53125")
        self.assertEqual(self.proc.wait(timeout=TIMEOUT), 0)
        self.assertEqual(termios.tcgetattr(self.slave), self.before)

    def test_snapshot(self):
        for w, h in [(72, 14), (64, 12), (63, 12), (32, 12), (31, 12), (1, 1)]:
            args = [] if (w, h) == (72, 14) else [str(w), str(h)]
            out = subprocess.run([work / "queue", "--snapshot", *args], env=env,
                                 stdin=subprocess.DEVNULL, capture_output=True, check=True, timeout=TIMEOUT)
            self.assertFalse(out.stderr)
            self.assertNotIn(b"\033", out.stdout)
            rows = out.stdout.decode().split("\n")
            self.assertEqual(len(rows), h)
            for row in rows:
                self.assertEqual(sum(2 if unicodedata.east_asian_width(c) in "WF" else 1 for c in row), w)
            if w >= 32:
                self.assertIn("Esc clear/quit", rows[-1])
                self.assertEqual("Ticket" in rows[1], w >= 64)
                self.assertIn("> Night bus maps", rows[3])
        for args in [[], ["--bad"], ["--snapshot", "0", "4"], ["--snapshot", "12x", "12"]]:
            out = subprocess.run([work / "queue", *args], env=env, stdin=subprocess.DEVNULL,
                                 capture_output=True, timeout=TIMEOUT)
            self.assertNotEqual(out.returncode, 0)
            self.assertTrue(out.stderr and not out.stdout)

    def test_queue(self):
        self.resize(72, 14)
        self.launch()
        self.expect("Esc clear/quit")
        self.command(paste("東京"), "36 sheets")
        self.command(b"\r", "Release job?")
        self.resize(26, 7)
        self.expect("Resize to 32")
        self.resize(32, 12)
        self.expect("Release job?")
        self.command(b"\r", "Esc clear/quit")  # Cancel is first.
        self.command(b"\r", "Release job?")
        self.command(b"\t\r", "Ready for print")
        self.command(b"\r", "Hold job?")
        self.finish(b"\x03")

    def test_click_and_exit(self):
        self.resize(72, 14)
        self.launch()
        self.expect("Esc clear/quit")
        self.command(b"\033[<0;5;5M\033[<0;5;5m", "96 sheets")
        self.command(b"\r", "Release job?")
        self.command(b"\033[<0;46;8M\033[<0;46;8m", "Ready for print")
        self.finish(b"\033")

    def test_hidden_input_cannot_release_a_print_job(self):
        self.resize(72, 14)
        self.launch()
        self.expect("Esc clear/quit")
        self.command(b"\r", "Release job?")
        self.command(b"\033[O\t\r\033[<0;46;8M\033[I\033[<0;46;8m", "Release job?")
        self.command(b"\r", "Esc clear/quit")
        self.assertNotIn(b"Ready for print", self.output)
        self.command(b"\r", "Release job?")
        self.command(b"\t\r", "Ready for print")
        self.finish(b"\033")

    def test_drag_off_apply_cancels_only_the_press(self):
        self.resize(72, 14)
        self.launch()
        self.expect("Esc clear/quit")
        self.command(b"\r", "Release job?")
        self.command(b"\033[<0;46;8M", "Drag away to cancel")
        self.command(b"\033[<32;28;8M", "Tab move")
        self.command(b"\033[<0;28;8m\033", "Esc clear/quit")
        self.assertNotIn(b"Ready for print", self.output)
        self.finish(b"\033")

    def test_returning_to_old_geometry_does_not_rearm(self):
        self.resize(72, 14)
        self.launch()
        self.expect("Esc clear/quit")
        self.command(b"\r", "Release job?")
        self.command(b"\033[<0;46;8M", "Drag away to cancel")
        self.resize(22, 6)
        self.expect("Resize to 32")
        self.resize(72, 14)
        self.expect("Release job?")
        self.command(b"\033[<0;46;8m\033", "Esc clear/quit")
        self.assertNotIn(b"Ready for print", self.output)
        self.finish(b"\033")

    def test_starter_compact(self):
        self.resize(12, 2)
        self.launch("starter")
        self.expect("Enter +1 Esc")
        self.resize(4, 2)
        self.expect("Esc")
        self.resize(1, 1)
        self.expect("m0")
        self.command(b"\r", "m1")
        self.finish(b"\033")

    def test_starter_sigterm(self):
        # The session leader forwards SIGTERM and checks termios before it
        # exits, while the controlling PTY is still available on Darwin.
        self.proc = subprocess.Popen(attached([work / "starter"]), cwd=self.cwd, env=env,
                                     stdin=self.slave, stdout=self.slave, stderr=self.slave,
                                     start_new_session=True)
        self.addCleanup(self.reap)
        self.expect("Count   0")
        self.proc.terminate()
        self.expect("\033[?25h")
        self.expect("\033[?1049l")
        self.assertEqual(self.proc.wait(timeout=TIMEOUT), 0)

    def test_guide_counter(self):
        self.launch("counter")
        self.expect("Count 0")
        self.command(b"\r", "Count 1")
        os.write(self.master, b"\033")
        self.expect("\033[?1049l")
        self.assertEqual(self.proc.wait(timeout=TIMEOUT), 0)
        self.assertEqual(termios.tcgetattr(self.slave), self.before)
        self.assertNotIn(b"38;", self.output)
        self.assertNotIn(b"48;", self.output)

    def test_empty_no_color_retains_rgb(self):
        self.launch("counter", no_color="", COLORTERM="truecolor")
        self.expect("Count 0")
        self.assertIn(b"38;2;", self.output)
        self.assertIn(b"48;2;", self.output)
        self.command(b"\033", "\033[?1049l")
        self.assertEqual(self.proc.wait(timeout=TIMEOUT), 0)

    def test_indexed_terminal(self):
        self.launch("counter", no_color="", TERM="xterm-256color", COLORTERM="", WT_SESSION="")
        self.expect("Count 0")
        self.command(b"\033", "\033[?1049l")
        self.assertEqual(self.proc.wait(timeout=TIMEOUT), 0)
        self.assertEqual(termios.tcgetattr(self.slave), self.before)
        for code in (b"38;", b"48;"):
            self.assertIn(code + b"5;", self.output)
            self.assertNotIn(code + b"2;", self.output)

    def test_dumb_ignores_truecolor_hint(self):
        self.launch("counter", no_color="", TERM="DUMB", COLORTERM="truecolor")
        self.expect("Count 0")
        self.command(b"\033", "\033[?1049l")
        self.assertEqual(self.proc.wait(timeout=TIMEOUT), 0)
        self.assertEqual(termios.tcgetattr(self.slave), self.before)
        self.assertNotIn(b"38;", self.output)
        self.assertNotIn(b"48;", self.output)

    def test_callback_can_override_no_color(self):
        self.launch("override")
        self.expect("Count 0")
        self.command(b"\r", "Count 1")
        self.assertIn(b"38;2;", self.output)
        self.command(b"\033", "\033[?1049l")
        self.assertEqual(self.proc.wait(timeout=TIMEOUT), 0)

    def test_callback_errors_restore_and_reopen(self):
        self.launch("probe")
        self.expect("reopened and closed")
        self.assertEqual(self.proc.wait(timeout=TIMEOUT), 0)
        self.assertEqual(termios.tcgetattr(self.slave), self.before)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prefix", type=Path, help="installed native SDK, e.g. zig-out")
    parser.add_argument("--static", action="store_true", help="use libtidal_static.a")
    options, remaining = parser.parse_known_args()
    prefix, static = options.prefix.resolve() if options.prefix else None, options.static
    unittest.main(argv=[sys.argv[0], *remaining])
