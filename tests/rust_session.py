"""Exercise a Rust host loop against the installed SDK on a real POSIX PTY."""
import argparse
import fcntl
import json
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import termios
import unittest

from integration import ROOT, TIMEOUT, TerminalTest

prefix, static = ROOT / "zig-out", False

PROBE = r"""
use std::{panic, thread, time::{Duration, Instant}};
use tidal_kit::{pick_with_waker, Error, Event, Key, MouseOptions, MousePixelMode, MousePixels,
    Options, Result, Session, SessionOptions, SessionStep::{self, Done, Draw, Idle, Wake},
    StopHandle, Style, Tidal, Waker};

fn host() -> Result<()> {
    let signal = Waker::new()?;
    let mut s = SessionOptions { waker: Some(signal.clone()), ..Default::default() }.open()?;
    assert!(matches!(s.frame(), Err(Error::InvalidDraw)));
    assert_eq!(s.poll(Duration::MAX), Err(Error::InvalidInterval));
    assert_eq!(s.poll(Duration::ZERO)?, Draw);
    let mut frame = s.frame()?;
    let started = frame.ui().frame_info().unwrap().seconds;
    assert!(frame.ui().request_frame(60)?);
    frame.present()?;
    assert_eq!(s.poll(Duration::from_secs(1))?, Draw);
    let mut frame = s.frame()?;
    assert!(frame.ui().frame_info().unwrap().seconds >= started + 0.010);
    frame.present()?;

    let now = Instant::now();
    for _ in 0..128 {
        assert_eq!(s.poll(Duration::ZERO)?, Idle);
    }
    assert!(now.elapsed() < Duration::from_secs(2));
    let now = Instant::now();
    assert_eq!(s.poll(Duration::from_millis(40))?, Idle);
    assert!(now.elapsed() >= Duration::from_millis(30));

    signal.notify()?;
    signal.notify()?;
    assert_eq!(s.poll(Duration::ZERO)?, Wake);
    s.request_redraw();
    s.request_redraw();
    assert_eq!(s.wait()?, Draw);
    let mut frame = s.frame()?;
    frame.ui().text(0, 0, "Ready", Style::default())?;
    frame.present()?;
    let SessionStep::Event { event: Event::Key { key: Key::Up, .. }, pixels: None } = s.wait()? else {
        panic!("expected up");
    };
    s.request_redraw();
    assert_eq!(s.poll(Duration::from_secs(1))?, Draw);
    let mut frame = s.frame()?;
    frame.ui().text(0, 0, "Up", Style::default())?;
    frame.present()?;
    assert_eq!(s.wait()?, Done);
    s.close()?;
    assert_eq!(s.poll(Duration::ZERO)?, Done);
    Ok(())
}

fn pointer() -> Result<()> {
    let mut s = SessionOptions {
        options: Options { mouse: true, ..Default::default() },
        mouse_options: MouseOptions { hover: true, pixels: MousePixelMode::ZeroBased },
        ..Default::default()
    }.open()?;
    loop {
        match s.wait()? {
            Draw => s.frame()?.present()?,
            SessionStep::Event { event: Event::Mouse { x: 2, y: 1, .. }, pixels } => {
                assert_eq!(pixels, Some(MousePixels { x: 17, y: 24, cell_width: 8, cell_height: 16 }));
                return s.close();
            }
            other => panic!("unexpected {other:?}"),
        }
    }
}

fn stop_idle(mode: &str) -> Result<()> {
    fn shared<T: Send + Sync + Clone>() {}
    shared::<StopHandle>();
    let mut s = SessionOptions {
        waker: if mode == "idle" { None } else { Some(Waker::new()?) },
        ..Default::default()
    }.open()?;
    let stop = s.stop_handle();
    let other = s.stop_handle();
    assert_eq!(s.wait()?, Draw);
    s.frame()?.present()?;
    let unwind = mode == "worker-panic";
    let worker = thread::spawn(move || {
        thread::sleep(Duration::from_millis(40));
        if unwind {
            struct StopOnExit(StopHandle);
            impl Drop for StopOnExit {
                fn drop(&mut self) { self.0.request_stop(); }
            }
            let _guard = StopOnExit(stop);
            panic!("worker failed");
        }
        assert!(stop.request_stop());
        assert!(!stop.request_stop());
    });
    let start = Instant::now();
    assert_eq!(s.wait()?, Done);
    assert!(start.elapsed() < Duration::from_secs(2));
    assert_eq!(worker.join().is_err(), unwind);
    assert!(!other.request_stop());
    assert!(!s.stop_handle().request_stop());
    Ok(())
}

fn race_close() -> Result<()> {
    for i in 0..16 {
        let mut s = Session::open(Options::default())?;
        let stop = s.stop_handle();
        let worker = stop.clone();
        let ready = std::sync::Barrier::new(2);
        thread::scope(|scope| -> Result<()> {
            scope.spawn(|| {
                ready.wait();
                worker.request_stop();
            });
            ready.wait();
            if i % 2 == 0 { s.close()?; } else { drop(s); }
            Ok(())
        })?;
        let mut next = Session::open(Options::default())?;
        assert!(!stop.request_stop());
        assert_eq!(next.wait()?, Draw);
        next.close()?;
    }
    Ok(())
}

fn blocked() -> Result<()> {
    let mut s = Session::open(Options::default())?;
    let stop = s.stop_handle();
    let other = stop.clone();
    assert_eq!(s.wait()?, Draw);
    let mut frame = s.frame()?;
    let ui = frame.ui();
    ui.fill(ui.area(), 'X', Style::default());
    ui.text(0, 0, "Blocked", Style::default())?;
    let worker = thread::spawn(move || {
        while !std::path::Path::new("cancel").exists() {
            thread::sleep(Duration::from_millis(5));
        }
        assert!(stop.request_stop());
    });
    frame.present()?;
    assert!(!other.request_stop(), "frame completed before worker cancellation");
    // A full PTY can prevent VT cleanup even though termios was restored.
    assert!(matches!(s.wait(), Ok(Done) | Err(Error::TerminalIo)));
    worker.join().unwrap();
    assert_eq!(s.poll(Duration::ZERO)?, Done);
    Ok(())
}

fn rollback(s: &mut Session, mode: &str) -> std::result::Result<(), Box<dyn std::error::Error>> {
    assert_eq!(s.wait()?, Draw);
    if mode == "skip" {
        assert_eq!(s.poll(Duration::ZERO), Err(Error::InvalidDraw));
        return Ok(());
    }
    let mut frame = s.frame()?;
    let ui = frame.ui();
    ui.text(0, 0, "Unpresented", Style::default())?;
    match mode {
        "error" => { std::fs::metadata("missing-file")?; }
        "panic" => panic!("abandon"),
        "drop" => drop(frame),
        "forget" => {
            std::mem::forget(frame);
            assert_eq!(s.wait(), Err(Error::InvalidDraw));
        }
        "replace" => {
            let other = Tidal::new(ui.width(), ui.height())?;
            let mut stale = std::mem::replace(ui, other);
            assert_eq!(frame.present(), Err(Error::InvalidDraw));
            let mut next = Session::open(Options::default())?;
            assert_eq!(next.wait()?, Draw);
            let mut fresh = next.frame()?;
            assert!(fresh.ui().frame_info().is_some());
            assert_eq!(stale.frame_info(), None);
            assert_eq!(stale.request_frame(60), Err(Error::InvalidFrameRequest));
            fresh.present()?;
        }
        _ => panic!("unexpected mode"),
    }
    Ok(())
}

fn main() -> Result<()> {
    let mode = std::env::args().nth(1).unwrap();
    match mode.as_str() {
        "host" => host()?,
        "pointer" => pointer()?,
        "idle" | "idle-waker" | "worker-panic" => stop_idle(&mode)?,
        "race-close" => race_close()?,
        "blocked" => return blocked(), // stdout is still full
        "pick" => {
            let cancel = Waker::new()?;
            cancel.notify()?;
            assert_eq!(pick_with_waker(&["one"], Default::default(), &cancel)?, None);
        }
        mode => {
            let mut s = Session::open(Options::default())?;
            let stop = s.stop_handle();
            let result = panic::catch_unwind(panic::AssertUnwindSafe(|| rollback(&mut s, mode)));
            match mode {
                "error" => assert!(result.unwrap().unwrap_err().is::<std::io::Error>()),
                "panic" => assert!(result.is_err()),
                _ => result.unwrap().unwrap(),
            }
            assert_eq!(s.poll(Duration::ZERO)?, Done);
            assert!(!stop.request_stop());
        }
    }
    println!("Restored");
    Ok(())
}
"""


def setUpModule():
    global binary, env
    temp = tempfile.TemporaryDirectory(prefix="tidal rust session ")
    unittest.addModuleCleanup(temp.cleanup)
    work = Path(temp.name)
    binding = json.dumps(str(ROOT / "bindings/rust"), ensure_ascii=False)
    (work / "Cargo.toml").write_text(f"""[package]
name = "hostloop"
version = "0.1.0"
edition = "2021"
[workspace]
[dependencies]
tidal-kit = {{ path = {binding} }}
""", encoding="utf-8")
    (work / "src/bin").mkdir(parents=True)
    (work / "src/bin/monitor.rs").write_bytes((ROOT / "bindings/rust/examples/session.rs").read_bytes())
    (work / "src/main.rs").write_text(PROBE, encoding="utf-8")
    lib = str(prefix / "lib")
    env = dict(os.environ, CARGO_TARGET_DIR=str(work / "target"), CARGO_INCREMENTAL="0",
               CARGO_PROFILE_DEV_DEBUG="0", TIDAL_LIB_DIR=lib, TERM="xterm-256color", NO_COLOR="1",
               TIDAL_REDUCED_MOTION="0", REDUCE_MOTION="0")
    features = ["--features", "tidal-kit/static"] if static else []
    subprocess.run(["cargo", "build", "-j1", "--offline", *features],
                   cwd=work, env=env, check=True, timeout=180)
    if not static:
        env["DYLD_LIBRARY_PATH" if sys.platform == "darwin" else "LD_LIBRARY_PATH"] = lib
    binary = work / "target/debug"


class HostLoop(TerminalTest):
    def launch(self, mode, program="hostloop"):
        self.proc = subprocess.Popen([binary / program, mode], cwd=self.cwd, env=env,
                                     stdin=self.slave, stdout=self.slave, stderr=self.slave)
        self.addCleanup(self.reap)

    def restored(self):
        self.expect("\033[?1049l")
        self.expect("Restored")
        self.assertEqual(self.proc.wait(timeout=TIMEOUT), 0)
        self.assertEqual(termios.tcgetattr(self.slave), self.before)
        self.assertNotIn(b"Unpresented", self.output)

    def test_host_timer_and_file_error(self):
        path = self.cwd / "log file"
        path.touch()
        self.launch(path, "monitor")
        self.expect("0 bytes")
        path.write_bytes(b"x" * 47)
        self.expect("47")
        path.rename(self.cwd / "rotated")
        self.expect("\033[?1049l")
        self.expect("Error:")
        self.assertNotEqual(self.proc.wait(timeout=TIMEOUT), 0)
        self.assertEqual(termios.tcgetattr(self.slave), self.before)

    def test_poll_motion_wake_and_shutdown(self):
        self.launch("host")
        self.expect("Ready")
        os.write(self.master, b"\033[A")
        self.expect("Up")
        os.write(self.master, b"\003")
        self.restored()

    def test_pixel_input(self):
        fcntl.ioctl(self.slave, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 80, 640, 384))
        self.launch("pointer")
        self.expect("\033[?1016$p")
        os.write(self.master, b"\033[?1016;2$y")
        self.expect("\033[?1016h\033[?1016$p")
        os.write(self.master, b"\033[?1016;1$y\033[<35;17;24M")
        self.expect("\033[?1016l")
        self.restored()

    def test_cancel_picker(self):
        self.launch("pick")
        self.restored()

    def test_worker_shutdown(self):
        for mode in ("idle", "idle-waker", "worker-panic", "race-close"):
            with self.subTest(mode=mode):
                self.launch(mode)
                self.restored()

    @unittest.skipUnless(sys.platform == "linux", "Linux PTY buffer size")
    def test_worker_cancels_saturated_output(self):
        self.resize(1024, 256)
        self.launch("blocked")
        self.expect("Blocked")
        # Stop draining. Give the renderer time to fill the PTY before
        # telling the worker to cancel through a separate channel.
        with self.assertRaises(subprocess.TimeoutExpired):
            self.proc.wait(timeout=0.08)
        (self.cwd / "cancel").touch()
        self.assertEqual(self.proc.wait(timeout=TIMEOUT), 0)
        self.assertEqual(termios.tcgetattr(self.slave), self.before)

    def test_rollback(self):
        for mode in ("error", "panic", "drop", "skip", "forget", "replace"):
            with self.subTest(mode=mode):
                self.launch(mode)
                self.restored()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prefix", type=Path, default=prefix)
    parser.add_argument("--static", action="store_true")
    options, remaining = parser.parse_known_args()
    prefix, static = options.prefix.resolve(), options.static
    unittest.main(argv=[sys.argv[0], *remaining])
