"""Verify opt-in Rust session cleanup with a real POSIX PTY and a private Cargo app."""
import argparse
import fcntl
import json
import os
from pathlib import Path
import select
import signal
import subprocess
import sys
import tempfile
import termios
import time
import unittest

from integration import ROOT, TIMEOUT, TerminalTest, paste

prefix, static = ROOT / "zig-out", False

PROBE = r"""
use tidal_kit::{pick_standalone, run_standalone, run_standalone_with_waker,
                Action, App, Event, Key, Options, Result, Tidal, Waker};

struct Probe(&'static str);

impl App for Probe {
    fn quit_on_ctrl_c(&self) -> bool { false }
    fn event(&mut self, event: Event) -> Action {
        self.0 = match event {
            Event::Key { key: Key::Character('c'), mods } if mods.ctrl => "Copied",
            Event::PasteByte(3) => "Byte",
            Event::PasteByte(b'x') => "Stuck",
            Event::Key { key: Key::Escape, .. } => return Action::Quit,
            _ => return Action::Ignore,
        };
        Action::Redraw
    }
    fn wake(&mut self) -> Action {
        self.0 = "Awake";
        Action::Redraw
    }
    fn draw(&mut self, ui: &mut Tidal) -> Result<()> {
        ui.clear(0);
        ui.text(0, 0, self.0, Default::default())?;
        Ok(())
    }
}

fn main() -> Result<()> {
    let mode = std::env::args().nth(1).unwrap();
    let options = Options::default();
    let mut app = Probe("Ready");
    match mode.as_str() {
        "embedded" => tidal_kit::run(&mut app, options)?,
        "picker" => assert_eq!(pick_standalone(&["alpha", "beta"], options.terminal)?, None),
        "worker" => {
            let wake = Waker::new()?;
            wake.notify()?;
            run_standalone_with_waker(&mut app, options, &wake)?;
        }
        _ => run_standalone(&mut app, options)?,
    }
    println!("Restored");
    if mode == "inherited" {
        std::io::stdin().read_line(&mut String::new()).unwrap();
    }
    if mode == "handlers" {
        std::thread::sleep(std::time::Duration::from_secs(30));
    }
    Ok(())
}
"""


def has_pixels():
    suffix = "_static.a" if static else ".dylib" if sys.platform == "darwin" else ".so"
    return (prefix / "lib" / ("libtidal_pixels" + suffix)).is_file()


def setUpModule():
    global binary, env
    temp = tempfile.TemporaryDirectory(prefix="tidal rust standalone ")
    unittest.addModuleCleanup(temp.cleanup)
    work = Path(temp.name)
    binding = json.dumps(str(ROOT / "bindings/rust"), ensure_ascii=False)
    (work / "Cargo.toml").write_text(f"""[package]
name = "foreground"
version = "0.1.0"
edition = "2021"
[workspace]
[dependencies]
tidal-kit = {{ path = {binding} }}
""", encoding="utf-8")
    (work / "src/bin").mkdir(parents=True)
    # Compile the real CLI entry points alongside the signal probe.
    examples = ROOT / "bindings/rust/examples"
    commands = ["counter", "compose", "filter", "jobs", "pick", "projects", "worker", "session", "choose"]
    if has_pixels():
        commands.append("pixels")
    for name in commands:
        rust = examples / (name + ".rs")
        (work / "src/bin" / rust.name).write_bytes(rust.read_bytes())
    (work / "src/main.rs").write_text(PROBE, encoding="utf-8")
    lib = str(prefix / "lib")
    env = dict(os.environ, CARGO_TARGET_DIR=str(work / "target"), CARGO_INCREMENTAL="0",
               CARGO_PROFILE_DEV_DEBUG="0", TIDAL_LIB_DIR=lib, TERM="xterm-256color", NO_COLOR="1")
    features = ["--features", "tidal-kit/static"] if static else []
    if has_pixels():
        features.extend(["--features", "tidal-kit/pixels"])
    subprocess.run(["cargo", "build", "-j1", "--offline", *features],
                   cwd=work, env=env, check=True, timeout=180)
    if not static:
        env["DYLD_LIBRARY_PATH" if sys.platform == "darwin" else "LD_LIBRARY_PATH"] = lib
    binary = work / "target/debug/foreground"


class Standalone(TerminalTest):
    def launch(self, mode="app", ignore=False):
        def ignore_term():
            signal.signal(signal.SIGTERM, signal.SIG_IGN)

        self.proc = subprocess.Popen([binary, mode], cwd=self.cwd, env=env,
                                     preexec_fn=ignore_term if ignore else None,
                                     stdin=self.slave, stdout=self.slave, stderr=self.slave)
        self.addCleanup(self.reap)
        self.expect({"worker": "Awake", "picker": "alpha"}.get(mode, "Ready"))
        self.assertFalse(termios.tcgetattr(self.slave)[3] & (termios.ECHO | termios.ICANON))

    def restored(self):
        self.expect("\033[?1049l")
        self.expect("Restored")
        self.assertEqual(termios.tcgetattr(self.slave), self.before)

    def test_termination(self):
        for mode, sig in (("app", signal.SIGINT), ("worker", signal.SIGHUP), ("picker", signal.SIGTERM)):
            with self.subTest(mode=mode):
                self.launch(mode)
                self.proc.send_signal(sig)
                self.restored()
                self.assertEqual(self.proc.wait(timeout=TIMEOUT), 0)

    def test_handlers_restored(self):
        self.launch("handlers")
        self.proc.terminate()
        self.restored()
        # Once the session closes the original SIGTERM disposition must apply.
        self.proc.terminate()
        self.assertEqual(self.proc.wait(timeout=TIMEOUT), -signal.SIGTERM)

    def test_inherited_ignore_restored(self):
        self.launch("inherited", ignore=True)
        self.proc.terminate()  # Standalone handles even inherited SIG_IGN.
        self.restored()
        self.proc.terminate()  # The original ignore applies again.
        os.write(self.master, b"done\n")
        self.assertEqual(self.proc.wait(timeout=TIMEOUT), 0)

    def test_embedded_keeps_host_signal_policy(self):
        self.launch("embedded", ignore=True)
        self.proc.terminate()
        os.write(self.master, b"\x03")
        self.expect("Copied")
        os.write(self.master, b"\033")
        self.restored()
        self.assertEqual(self.proc.wait(timeout=TIMEOUT), 0)

    def test_interrupted_picker_paste(self):
        self.launch("picker")
        os.write(self.master, b"\033[200~partial")
        time.sleep(.65)
        os.write(self.master, b"\x03")
        self.restored()
        self.assertEqual(self.proc.wait(timeout=TIMEOUT), 0)

    def test_resize_key_and_interrupted_paste(self):
        self.launch()
        self.proc.send_signal(signal.SIGWINCH)
        self.expect("Ready")
        os.write(self.master, b"\x03")
        self.expect("Copied")
        os.write(self.master, paste("\x03"))
        self.expect("Byte")
        os.write(self.master, b"\033[200~x")
        self.expect("Stuck")
        time.sleep(.65)  # Ctrl+C is a recovery gesture after 500 ms of silence.
        os.write(self.master, b"\x03")
        self.restored()
        self.assertEqual(self.proc.wait(timeout=TIMEOUT), 0)


@unittest.skipUnless(sys.platform == "linux", "requires Linux controlling PTYs and pipe controls")
class ForegroundExamples(TerminalTest):
    def launch(self, name, ready, *args, source=None):
        def own_terminal():
            os.setsid()
            fcntl.ioctl(self.slave, termios.TIOCSCTTY, 0)

        self.proc = subprocess.Popen(
            [binary.parent / name, *args], cwd=self.cwd, env=env, preexec_fn=own_terminal,
            pass_fds=(self.slave,), stdin=self.slave if source is None else source,
            stdout=self.slave if source is None else subprocess.PIPE, stderr=subprocess.PIPE,
        )
        self.addCleanup(self.proc.stderr.close)
        if self.proc.stdout:
            self.addCleanup(self.proc.stdout.close)
        self.addCleanup(self.reap)
        self.expect(ready)
        self.assertFalse(termios.tcgetattr(self.slave)[3] & (termios.ECHO | termios.ICANON))

    def test_signal_cleanup(self):
        for name, ready, sig, args in (
            ("counter", "Enter / click", signal.SIGINT, []),
            ("compose", "Compose", signal.SIGHUP, []),
            ("filter", "Filter jobs", signal.SIGTERM, []),
            ("jobs", "Job queue", signal.SIGINT, []),
            ("pick", "開発", signal.SIGHUP, []),
            ("projects", "Projects", signal.SIGTERM, []),
            ("worker", "Ready", signal.SIGHUP, []),
            ("session", "bytes", signal.SIGINT, [Path(__file__).resolve()]),
            ("pixels", "Sample tides", signal.SIGTERM, ["--images=cells"]),
        ):
            with self.subTest(name=name):
                if name == "pixels" and not has_pixels():
                    self.skipTest("optional pixel SDK not installed")
                self.launch(name, ready, *args)
                self.proc.send_signal(sig)
                self.expect("\033[?1049l")
                self.assertEqual(self.proc.wait(timeout=TIMEOUT), 0)
                self.assertEqual(termios.tcgetattr(self.slave), self.before)
                self.assertEqual(self.proc.stderr.read(), b"")

    def test_unread_terminal_output(self):
        self.resize(1024, 256)
        self.launch("projects", "Projects")
        # No more PTY reads. Termios must recover even if VT cleanup cannot fit.
        self.proc.terminate()
        self.assertEqual(self.proc.wait(timeout=TIMEOUT), 0)
        self.assertEqual(termios.tcgetattr(self.slave), self.before)

    def test_choose_hangup_with_redirected_stdio(self):
        source = self.cwd / "labels"
        source.write_bytes(b"alpha\nbeta\n")
        with source.open("rb") as stream:
            self.launch("choose", "alpha", source=stream)
        self.proc.send_signal(signal.SIGHUP)
        self.expect("\033[?25h")
        self.assertEqual(self.proc.wait(timeout=TIMEOUT), 0)
        self.assertEqual(termios.tcgetattr(self.slave), self.before)
        self.assertEqual(self.proc.stdout.read(), b"")
        self.assertEqual(self.proc.stderr.read(), b"")

    def test_choose_restores_handlers_before_writing_results(self):
        source = self.cwd / "labels"
        source.write_bytes((b"sample" * 10 + b"\n") * 4000)
        with source.open("rb") as stream:
            self.launch("choose", "sample", "--multi", source=stream)
        fcntl.fcntl(self.proc.stdout, fcntl.F_SETPIPE_SZ, 4096)
        os.write(self.master, b"\x14\r")  # Ctrl+T selects all, Enter submits.
        self.expect("\033[?25h")
        self.assertTrue(select.select([self.proc.stdout], [], [], TIMEOUT)[0])
        self.assertEqual(termios.tcgetattr(self.slave), self.before)
        self.proc.terminate()
        self.assertEqual(self.proc.wait(timeout=TIMEOUT), -signal.SIGTERM)
        self.assertTrue(self.proc.stdout.read().startswith(b"sample"))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prefix", type=Path, default=prefix)
    parser.add_argument("--static", action="store_true")
    options, remaining = parser.parse_known_args()
    prefix, static = options.prefix.resolve(), options.static
    unittest.main(argv=[sys.argv[0], *remaining])
