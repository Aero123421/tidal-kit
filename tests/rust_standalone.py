"""Verify opt-in Rust session cleanup with a real POSIX PTY and a private Cargo app."""
import argparse
import json
import os
from pathlib import Path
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
        "picker" => assert_eq!(pick_standalone(&["alpha", "beta"], options.terminal)?, None),
        "worker" => {
            let wake = Waker::new()?;
            wake.notify()?;
            run_standalone_with_waker(&mut app, options, &wake)?;
        }
        _ => run_standalone(&mut app, options)?,
    }
    println!("Restored");
    if mode == "handlers" {
        std::thread::sleep(std::time::Duration::from_secs(30));
    }
    Ok(())
}
"""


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
    (work / "src").mkdir()
    (work / "src/main.rs").write_text(PROBE, encoding="utf-8")
    lib = str(prefix / "lib")
    env = dict(os.environ, CARGO_TARGET_DIR=str(work / "target"), CARGO_INCREMENTAL="0",
               CARGO_PROFILE_DEV_DEBUG="0", TIDAL_LIB_DIR=lib, TERM="xterm-256color", NO_COLOR="1")
    features = ["--features", "tidal-kit/static"] if static else []
    subprocess.run(["cargo", "build", "-j1", "--offline", *features],
                   cwd=work, env=env, check=True, timeout=180)
    if not static:
        env["DYLD_LIBRARY_PATH" if sys.platform == "darwin" else "LD_LIBRARY_PATH"] = lib
    binary = work / "target/debug/foreground"


class Standalone(TerminalTest):
    def launch(self, mode="app"):
        self.proc = subprocess.Popen([binary, mode], cwd=self.cwd, env=env,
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


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prefix", type=Path, default=prefix)
    parser.add_argument("--static", action="store_true")
    options, remaining = parser.parse_known_args()
    prefix, static = options.prefix.resolve(), options.static
    unittest.main(argv=[sys.argv[0], *remaining])
