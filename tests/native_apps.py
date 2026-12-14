"""Build independent Rust and Go applications from a minimal POSIX SDK."""
import argparse
import os
from pathlib import Path
import platform
import re
import select
import shutil
import subprocess
import sys
import tempfile
import termios
import unicodedata
import unittest

from integration import ROOT, TIMEOUT, TerminalTest, paste
from tty_session import attached

TARGET = {
    ("Linux", "x86_64"): "linux-x64",
    ("Linux", "aarch64"): "linux-arm64",
    ("Darwin", "arm64"): "macos-arm64",
}.get((platform.system(), platform.machine()))
prefix = None
static = False

# Force a draw error after a periodic update, then reopen the terminal.
# An attempted nested session must leave the first owner untouched.
RUST = """
use tidal_kit::{run, Action, App, Error, Event, Options, Result, Tidal};
struct Probe(u32);
impl App for Probe {
    fn tick(&mut self) -> Action {
        self.0 += 1;
        Action::Redraw
    }
    fn event(&mut self, _: Event) -> Action { Action::Ignore }
    fn draw(&mut self, _: &mut Tidal) -> Result<()> {
        assert_eq!(run(&mut Probe(0), Options::default()), Err(Error::TerminalUnavailable));
        if self.0 == 2 { return Err(Error::Render); }
        Ok(())
    }
}
fn main() {
    for _ in 0..2 {
        let opts = Options { tick_interval: std::time::Duration::from_millis(10), ..Options::default() };
        assert_eq!(run(&mut Probe(0), opts), Err(Error::Render));
    }
}
"""
GO = """
package main
import ("time"; ui "github.com/Aero123421/tidal-kit/bindings/go/v2")
type probe int
func (p *probe) Tick() ui.Action { (*p)++; return ui.Redraw }
func (p *probe) Event(ui.Event) ui.Action { return ui.Ignore }
func (p *probe) Draw(*ui.Surface) error {
    if ui.Run(new(probe), ui.Options{}) != ui.ErrTerminalUnavailable { panic("nested app") }
    if *p == 2 { return ui.ErrRender }
    return nil
}
func main() {
    for i := 0; i < 2; i++ {
        if ui.Run(new(probe), ui.Options{TickInterval: 10*time.Millisecond}) != ui.ErrRender {
            panic("draw error")
        }
    }
}
"""


def setUpModule():
    global work, env
    tmp = tempfile.TemporaryDirectory(prefix="tidal native clients ")
    unittest.addModuleCleanup(tmp.cleanup)
    work = Path(tmp.name)
    sdk = work / "sdk"
    if prefix is None and TARGET is None:
        raise RuntimeError("Use --prefix for a local SDK build on this platform")
    layout = Path("zig-out") if prefix else Path("dist") / TARGET
    lib = "libtidal_static.a" if static else (
        "libtidal.dylib" if sys.platform == "darwin" else "libtidal.so")
    native = sdk / layout / "lib"
    native.mkdir(parents=True)
    shutil.copyfile((prefix or ROOT / layout) / "lib" / lib, native / lib)
    (sdk / "include").mkdir()
    shutil.copyfile((prefix or ROOT) / "include/tidal.h", sdk / "include/tidal.h")
    for pattern in ("bindings/go/*.go", "bindings/go/go.mod",
                    "bindings/rust/Cargo.toml", "bindings/rust/build.rs", "bindings/rust/src/*.rs"):
        for source in ROOT.glob(pattern):
            target = sdk / source.relative_to(ROOT)
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(source, target)
    env = dict(os.environ, CGO_ENABLED="1", GOTOOLCHAIN="local", GOPROXY="off", GOWORK="off",
               NO_COLOR="1", TERM="xterm-256color", GOENV="off", GOSUMDB="off",
               CARGO_TARGET_DIR=str(work / "target"))
    for key in ("CGO_LDFLAGS", "CGO_CFLAGS", "CGO_CPPFLAGS", "LIBRARY_PATH", "TIDAL_LIB_DIR",
                "CPATH", "C_INCLUDE_PATH", "RUSTFLAGS"):
        env.pop(key, None)

    app = work / "client"
    bins = app / "src/bin"
    bins.mkdir(parents=True)
    (app / "Cargo.toml").write_text('''[package]
name = "client"
version = "0.1.0"
edition = "2021"

[dependencies]
tidal-kit = { path = "../sdk/bindings/rust" }
''')
    (app / "go.mod").write_text("""module example.invalid/app

go 1.20

require github.com/Aero123421/tidal-kit/bindings/go/v2 v2.0.0
replace github.com/Aero123421/tidal-kit/bindings/go/v2 => ../sdk/bindings/go
""")
    examples = ("counter", "pick", "projects")
    for name in examples:
        shutil.copyfile(ROOT / f"bindings/rust/examples/{name}.rs", bins / f"{name}.rs")
        shutil.copyfile(ROOT / f"bindings/go/cmd/{name}/main.go", app / f"{name}.go")
    (bins / "probe.rs").write_text(RUST)
    (app / "probe.go").write_text(GO)
    features = ["--features", "tidal-kit/static"] if static else []
    tags = ["-tags", "tidal_static"] if static else []
    subprocess.run(["cargo", "build", "--bins", "--offline", *features], cwd=app,
                   env=env, check=True, timeout=180)
    for name in (*examples, "probe"):
        subprocess.run(["go", "build", "-buildvcs=false", *tags, "-o", work / name, name + ".go"],
                       cwd=app, env=env, check=True, timeout=180)
    for key in ("LD_LIBRARY_PATH", "DYLD_LIBRARY_PATH"):
        env.pop(key, None)
    if static:
        shutil.rmtree(sdk)
    else:
        env["DYLD_LIBRARY_PATH" if sys.platform == "darwin" else "LD_LIBRARY_PATH"] = str(native)


class Snapshot(unittest.TestCase):
    def test_projects(self):
        frames = []
        for exe in (work / "target/debug/projects", work / "projects"):
            with self.subTest(exe=exe):
                result = subprocess.run([exe, "--snapshot"], cwd=work, env=env,
                                        stdin=subprocess.DEVNULL, capture_output=True,
                                        start_new_session=True, check=True, timeout=TIMEOUT)
                self.assertEqual(result.stderr, b"")
                self.assertNotIn(b"\033", result.stdout)
                rows = result.stdout.decode().split("\n")
                self.assertEqual(len(rows), 12)
                for row in rows:
                    self.assertEqual(sum(cell_width(c) for c in row), 80, row)
                self.assertRegex(rows[0], r"Projects.*Details")
                self.assertRegex(rows[1], r"Filter.*Build pipeline")
                self.assertIn("> Build pipeline", rows[2])
                self.assertIn("日本語ガイド", rows[3])
                self.assertIn("Run the test suite before packaging.", rows[3])
                self.assertIn("Release notes", rows[4])
                self.assertIn("Keyboard navigation", rows[5])
                self.assertRegex(rows[5], r"build\.yml · 7 days\s+\+73\s+−22")
                self.assertIn("▀", rows[8])  # a top-aligned negative bar in plain text
                self.assertRegex(rows[9], r"Mon\s+Tue\s+Wed\s+Thu\s+Fri\s+Sat\s+Sun")
                self.assertIn("Type to filter   ↑↓ Select   Enter Print   Esc Quit", rows[-1])
                frames.append(result.stdout)
        if len(frames) == 2:
            self.assertEqual(*frames)


def cell_width(char):
    # This example uses ASCII, box drawing characters, arrows and Japanese.
    return 2 if unicodedata.east_asian_width(char) in ("W", "F") else 1


class Cases:
    def start_client(self, name):
        self.color = False
        self.proc = subprocess.Popen([self.program(name)], cwd=self.cwd, env=env,
                                     stdin=self.slave, stdout=self.slave, stderr=self.slave)
        self.addCleanup(self.reap)

    def finish_with_output(self, keys, expected=b""):
        self.finish(keys)
        # The child has exited, but its last write can be a separate PTY read.
        while select.select([self.master], [], [], 0)[0]:
            self.output.extend(os.read(self.master, 65536))
        self.assertEqual(self.output[self.cursor:], expected)

    def project_screen(self, marker, cols, rows):
        # Replay absolute cursor moves and cell runs, including incremental diffs.
        # Searching raw PTY bytes would miss stale cells left by a shorter label.
        start = self.cursor
        self.expect(marker)
        self.expect("\033[0m")
        cells = getattr(self, "cells", [])
        self.cells = [row[:cols] + [" "] * max(0, cols - len(row)) for row in cells[:rows]]
        self.cells.extend([" "] * cols for _ in range(rows - len(self.cells)))
        x = y = -1
        data = self.output[start:self.cursor].decode()
        for token in re.findall(r"\033\[\??[0-9;]*[Hhlm]|[^\033]+", data):
            if token.startswith("\033"):
                if token.endswith("H"):
                    y, x = (int(n) - 1 for n in token[2:-1].split(";"))
                continue
            for char in token:
                width = cell_width(char)
                self.assertTrue(0 <= y < rows and 0 <= x <= cols - width, (y, x, char))
                self.cells[y][x] = char
                if width == 2:
                    self.cells[y][x + 1] = ""
                x += width
        return "\n".join("".join(row) for row in self.cells)

    def test_projects_filter_resize_and_choose(self):
        self.resize(80, 12)
        self.start_client("projects")
        initial = self.project_screen("Esc Quit", 80, 12)
        self.assertIn("> Build pipeline", initial)
        self.assertIn("Run the test suite before packaging.", initial)
        # The chart first fits a stacked panel at 30 columns. Reserve
        # whitespace on both sides of the additions count at each breakpoint.
        for cols in (30, 31, 32):
            self.resize(cols, 24)
            stacked = self.project_screen("Esc Quit", cols, 24)
            self.assertRegex(stacked, r"build\.yml · 7 days +\+73 +−22 ")
            self.assertIn("Mon Tue Wed Thu Fri Sat Sun", " ".join(stacked.split()))
        self.resize(80, 12)
        self.assertEqual(self.project_screen("Esc Quit", 80, 12), initial)
        flags = termios.tcgetattr(self.slave)[3]
        self.assertFalse(flags & (termios.ECHO | termios.ICANON | termios.ISIG))

        os.write(self.master, paste("日本"))
        wide = self.project_screen("Japanese.", 80, 12)
        self.resize(52, 18)
        narrow = self.project_screen("Esc Quit", 52, 18)
        self.assertRegex(wide.splitlines()[0], r"Projects.*Details")
        self.assertNotIn("Details", narrow.splitlines()[0])
        self.assertLess(narrow.index("> 日本語ガイド"), narrow.index("Details"))
        for frame in (wide, narrow):
            self.assertIn("│日本 ", frame)
            self.assertIn("> 日本語ガイド", frame)
            self.assertEqual(frame.count("日本語ガイド"), 2)
            self.assertIn("Check the installation steps in Japanese.", frame)
            for old in ("Build pipeline", "Release notes", "Keyboard navigation", "packaging."):
                self.assertNotIn(old, frame)

        os.write(self.master, b"x")
        empty = self.project_screen("selection", 52, 18)
        self.assertIn("No matches", empty)
        self.assertIn("No selection", empty)
        self.assertNotIn("日本語ガイド", empty)
        self.assertNotIn("Japanese.", empty)
        self.assertNotIn("installation", empty)
        self.assertEqual(empty.splitlines()[10], "│" + " " * 50 + "│")
        os.write(self.master, b"\x7f")
        self.assertEqual(self.project_screen("Japanese.", 52, 18), narrow)
        self.resize(80, 12)
        self.assertEqual(self.project_screen("Esc Quit", 80, 12), wide)
        self.finish_with_output(b"\r", "日本語ガイド\r\n".encode())

    def test_projects_escape(self):
        self.start_client("projects")
        self.expect("Esc Quit")
        self.finish_with_output(b"\033")

    def test_projects_ctrl_c(self):
        self.start_client("projects")
        self.expect("Esc Quit")
        self.finish_with_output(b"\x03")

    def test_input_resize_and_escape(self):
        self.start_client("counter")
        self.expect("カウント   0")
        self.command(paste("日本語\r\x03"), "カウント   0")
        os.write(self.master, b"\r")
        self.expect("\033[0m1")  # The state change alone must trigger a diff.
        self.command(b"\033[<0;2;2M", "カウント   2")
        self.resize(26, 3)
        self.expect("カウント   2")
        self.finish(b"\033")

    def test_ctrl_c(self):
        self.start_client("counter")
        self.expect("Enter / click")
        self.finish(b"\x03")

    def test_pick(self):
        self.start_client("pick")
        self.expect("開発")
        self.command(paste("検"), "> 検証")
        self.finish_with_output(b"\r", "検証\r\n".encode())

    def test_cancel_pick(self):
        self.start_client("pick")
        self.expect("開発")
        self.finish_with_output(b"\033")

    def test_pick_discards_inactive_input_before_confirmation(self):
        self.start_client("pick")
        self.expect("開発")
        self.command(b"\033[O" + paste("検") + b"\r", "開発")
        self.finish_with_output(b"\r", "開発\r\n".encode())

    def test_tick_error_and_reopen(self):
        self.start_client("probe")
        for _ in range(2):
            self.expect("\033[?1049h")
            self.expect("\033[?1049l")
        self.assertEqual(self.proc.wait(timeout=TIMEOUT), 0)
        self.assertEqual(termios.tcgetattr(self.slave), self.before)

    def capture_selection(self, name, marker, keys, result, *, redirect_stdin=False):
        self.color = False
        self.proc = subprocess.Popen(
            attached([self.program(name)], self.slave), cwd=self.cwd, env=env, start_new_session=True,
            pass_fds=(self.slave,), stdin=subprocess.DEVNULL if redirect_stdin else self.slave,
            stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        )
        self.addCleanup(self.proc.stderr.close)
        self.addCleanup(self.proc.stdout.close)
        self.addCleanup(self.reap)
        self.expect(marker)
        self.assertEqual(self.finish_attached(keys), result.encode())

    def test_capture_project(self):
        self.capture_selection("projects", "Projects", paste("日本") + b"\r", "日本語ガイド\n")

    def test_capture_pick(self):
        self.capture_selection("pick", "開発", b"\033[B\r", "検証\n", redirect_stdin=True)

    def test_cancel_captured_pick(self):
        self.capture_selection("pick", "開発", b"\033", "")

    def test_capture_without_terminal(self):
        for name in ("projects", "pick"):
            with self.subTest(name=name):
                p = subprocess.run([self.program(name)], env=env, start_new_session=True,
                                   stdin=subprocess.DEVNULL, capture_output=True, timeout=TIMEOUT)
                self.assertNotEqual(p.returncode, 0)
                self.assertEqual(p.stdout, b"")
                self.assertIn(b"terminal", p.stderr.lower())

    def test_redirected_output(self):
        p = subprocess.run([self.program("counter")], stdin=self.slave,
                           env=env, capture_output=True, timeout=TIMEOUT)
        self.assertNotEqual(p.returncode, 0)
        self.assertEqual(p.stdout, b"")
        self.assertEqual(termios.tcgetattr(self.slave), self.before)


class Rust(Cases, TerminalTest):
    def program(self, name):
        return work / "target/debug" / name


class Go(Cases, TerminalTest):
    def program(self, name):
        return work / name


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prefix", type=Path, help="use a local installation, e.g. zig-out")
    parser.add_argument("--static", action="store_true", help="link the static SDK archive")
    options, remaining = parser.parse_known_args()
    prefix = options.prefix.resolve() if options.prefix else None
    static = options.static
    unittest.main(argv=[sys.argv[0], *remaining])
