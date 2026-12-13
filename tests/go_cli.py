"""Go CLI signal scope and shell I/O on private Linux PTYs.

Run python3 tests/go_cli.py -v after zig build native-static.
"""
import os
from pathlib import Path
import select
import signal
import subprocess
import sys
import tempfile
import time
import unittest

from integration import ROOT, TIMEOUT, TerminalTest

if sys.platform == "linux":
    import fcntl
    import termios


# Public API client. Never print diagnostics to the blocked terminal.
STALL = r"""package main

import (
	"context"
	"errors"
	"fmt"
	"os"
	"os/signal"
	"strings"
	"syscall"
	"time"

	ui "github.com/Aero123421/tidal-kit/bindings/go/v2"
)

type app struct{}

func (app) Event(ui.Event) ui.Action { return ui.Ignore }
func (app) Draw(s *ui.Surface) error {
	w, h := s.Size()
	line := strings.Repeat("x", w)
	for i := 0; i < h; i++ {
		if _, err := s.Text(0, i, line, ui.Style{}); err != nil {
			return err
		}
	}
	return nil
}

func main() {
	mode, action := os.Args[1], os.Args[2]
	opt := ui.Options{Terminal: ui.TerminalOptions{ControllingTTY: !ui.StandardTTY()}}
	var err error
	if mode == "run" && action != "deadline" {
		err = ui.RunCLI(app{}, opt)
	} else {
		var ctx context.Context
		var stop context.CancelFunc
		if action == "deadline" {
			ctx, stop = context.WithTimeout(context.Background(), 700*time.Millisecond)
		} else {
			ctx, stop = signal.NotifyContext(context.Background(), syscall.SIGTERM)
		}
		defer stop()
		if mode == "run" {
			err = ui.RunContext(ctx, app{}, opt)
		} else {
			rows := make([]string, 256)
			for i := range rows {
				rows[i] = strings.Repeat("x", 512)
			}
			var ok bool
			_, ok, err = ui.PickContext(ctx, rows, opt.Terminal)
			if ok {
				panic("cancelled prompt returned a selection")
			}
		}
	}
	if errors.Is(err, context.Canceled) != (action == "term") ||
		errors.Is(err, context.DeadlineExceeded) != (action == "deadline") ||
		(action == "key" && err != nil && !errors.Is(err, ui.ErrTerminalIO)) {
		panic(fmt.Sprintf("unexpected error for %s: %v", action, err))
	}
	if errors.Is(err, ui.ErrTerminalIO) {
		fmt.Fprint(os.Stderr, "io")
	}
}
"""


@unittest.skipUnless(sys.platform == "linux", "requires Linux PTY and pipe controls")
class GoCLI(TerminalTest):
    @classmethod
    def setUpClass(cls):
        tmp = tempfile.TemporaryDirectory(prefix="tidal go cli ")
        cls.addClassCleanup(tmp.cleanup)
        cls.bin = Path(tmp.name)
        commands = ("jobs", "projects", "pick", "worker", "choose")
        probe = cls.bin / "stall.go"
        probe.write_text(STALL, encoding="utf-8")
        for packages in ([f"./cmd/{name}" for name in commands], [str(probe)]):
            subprocess.run(["go", "build", "-tags", "tidal_static", "-o", str(cls.bin), *packages],
                           cwd=ROOT / "bindings/go", check=True, timeout=180,
                           env=dict(os.environ, CGO_ENABLED="1", GOWORK="off", GOPROXY="off"))

    def prompt(self, name, ready, *args, data=b"", attached=False):
        def own_terminal():
            os.setsid()
            fcntl.ioctl(self.slave, termios.TIOCSCTTY, 0)

        source = self.cwd / "input"
        source.write_bytes(data)
        with source.open("rb") as stream:
            self.proc = subprocess.Popen(
                [self.bin / name, *args], cwd=self.cwd,
                stdin=self.slave if attached else stream,
                stdout=self.slave if attached else subprocess.PIPE,
                stderr=subprocess.PIPE, pass_fds=(self.slave,), preexec_fn=own_terminal,
                env=dict(os.environ, TERM="xterm-256color", NO_COLOR="1"),
            )
        self.addCleanup(self.proc.stderr.close)
        if self.proc.stdout:
            self.addCleanup(self.proc.stdout.close)
        self.addCleanup(self.reap)
        if ready is None:
            # Wait for terminal backpressure without reading a single byte.
            end = time.monotonic() + TIMEOUT
            while select.select([], [self.slave], [], 0)[1]:
                self.assertIsNone(self.proc.poll())
                self.assertLess(time.monotonic(), end, "terminal did not fill")
                time.sleep(.005)
        else:
            self.expect(ready)
        self.assertFalse(termios.tcgetattr(self.slave)[3] & (termios.ICANON | termios.ECHO | termios.ISIG))

    def result(self, code=0, output=b""):
        self.expect("\033[?25h")
        self.assertEqual(self.proc.wait(timeout=TIMEOUT), code)
        self.assertEqual(termios.tcgetattr(self.slave), self.before)
        if self.proc.stdout:
            self.assertEqual(self.proc.stdout.read(), output)
        err = self.proc.stderr.read()
        if code:
            self.assertIn(b"context canceled", err)
        else:
            self.assertEqual(err, b"")

    def test_projects_attached_sigterm(self):
        self.prompt("projects", "Esc Quit", attached=True)
        self.proc.terminate()
        self.result(1)
        self.expect("\033[?1049l")

    def test_jobs_redirected_interrupt(self):
        self.prompt("jobs", "Enter Print", "--tsv", data=b"ci\tBuild\tready\n")
        self.proc.send_signal(signal.SIGINT)
        self.result(1)
        self.expect("\033[?1049l")

    def test_worker_sigterm(self):
        self.prompt("worker", "Enter hash")
        self.proc.terminate()
        self.result(1)

    def test_projects_selection(self):
        self.prompt("projects", "Esc Quit")
        os.write(self.master, b"\x1b[B\r")
        self.result(output="日本語ガイド\n".encode())

    def test_pick_selection(self):
        self.prompt("pick", "本番")
        os.write(self.master, b"\r")
        self.result(output="開発\n".encode())

    def test_projects_typed_ctrl_c(self):
        self.prompt("projects", "Esc Quit")
        os.write(self.master, b"\x03")
        self.result()

    def stalled(self, mode, action, attached):
        self.resize(512, 256)
        flags = fcntl.fcntl(self.slave, fcntl.F_GETFL)
        self.prompt("stall", None, mode, action, attached=attached)
        self.assertEqual(fcntl.fcntl(self.slave, fcntl.F_GETFL), flags)
        if action == "term":
            self.proc.terminate()
        elif action == "key":
            os.write(self.master, b"\x03")
        else:
            # Leave as little room as possible for the reset sequence. Open
            # separately so O_NONBLOCK doesn't affect the child's streams.
            fd = os.open(os.ttyname(self.slave), os.O_WRONLY | os.O_NONBLOCK | os.O_NOCTTY)
            try:
                for _ in range(32):
                    try:
                        os.write(fd, b"!" * 1024)
                    except BlockingIOError:
                        break
            finally:
                os.close(fd)
        # The frame cannot finish and the ordinary output timeout is longer.
        code = self.proc.wait(timeout=1.6)
        status = self.proc.stderr.read()
        self.assertEqual(code, 0, status)
        self.assertEqual(termios.tcgetattr(self.slave), self.before)
        self.assertEqual(fcntl.fcntl(self.slave, fcntl.F_GETFL), flags)
        # Input settings must be restored even if VT cleanup failed.
        output = bytearray()
        while select.select([self.master], [], [], 0)[0]:
            output.extend(os.read(self.master, 65536))
            self.assertLess(len(output), 1 << 20)
        if b"\x1b[?1049l" not in output:
            self.assertEqual(status, b"io")
        if self.proc.stdout:
            self.assertEqual(self.proc.stdout.read(), b"")

    def test_stalled_run_signal(self):
        self.stalled("run", "term", attached=True)

    def test_stalled_run_deadline(self):
        self.stalled("run", "deadline", attached=False)

    def test_stalled_run_ctrl_c(self):
        self.stalled("run", "key", attached=True)

    def test_stalled_pick_signal(self):
        self.stalled("pick", "term", attached=False)

    def test_stalled_pick_deadline(self):
        self.stalled("pick", "deadline", attached=True)

    def test_stalled_pick_ctrl_c(self):
        self.stalled("pick", "key", attached=False)

    def test_choose_blocked_stdout(self):
        # Stop reading after the first result. The prompt must already have
        # removed its signal subscription before writing to this small pipe.
        self.prompt("choose", "sample", "--multi", data=(b"sample" * 10 + b"\n") * 4000)
        fcntl.fcntl(self.proc.stdout, fcntl.F_SETPIPE_SZ, 4096)
        os.write(self.master, b"\x14\r")  # Ctrl+T checks all, Enter prints.
        self.expect("\033[?25h")
        self.assertTrue(select.select([self.proc.stdout], [], [], TIMEOUT)[0])
        self.assertEqual(termios.tcgetattr(self.slave), self.before)
        self.assertIsNone(self.proc.poll())
        self.proc.terminate()
        self.assertEqual(self.proc.wait(timeout=TIMEOUT), -signal.SIGTERM)
        self.assertTrue(self.proc.stdout.read().startswith(b"sample"))


if __name__ == "__main__":
    unittest.main()
