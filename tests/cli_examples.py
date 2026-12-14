"""Shared downstream builds and controlling-terminal checks for the CLI examples."""
import os
from pathlib import Path
import select
import shutil
import subprocess
import sys
import tempfile
import termios
import unittest

from choose import ATTACH
from integration import ROOT, TIMEOUT, TerminalTest


def build(name, prefix, static):
    tmp = tempfile.TemporaryDirectory(prefix=f"{name} sdk ")
    unittest.addModuleCleanup(tmp.cleanup)
    sdk = Path(tmp.name)
    native = sdk / "zig-out/lib"
    native.mkdir(parents=True)
    lib = "libtidal_static.a" if static else (
        "libtidal.dylib" if sys.platform == "darwin" else "libtidal.so")
    shutil.copyfile(prefix / "lib" / lib, native / lib)
    (sdk / "include").mkdir()
    shutil.copyfile(prefix / "include/tidal.h", sdk / "include/tidal.h")
    shutil.copy2(prefix / f"bin/{name}", sdk / f"zig-{name}")
    for pattern in ("bindings/go/*.go", "bindings/go/go.mod", f"bindings/go/cmd/{name}/*.go",
                    "bindings/rust/Cargo.toml", "bindings/rust/build.rs", "bindings/rust/src/*.rs",
                    f"bindings/rust/examples/{name}.rs"):
        for source in ROOT.glob(pattern):
            target = sdk / source.relative_to(ROOT)
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(source, target)

    env = dict(os.environ, CGO_ENABLED="1", GOENV="off", GOWORK="off", GOPROXY="off",
               GOTOOLCHAIN="local", CARGO_TARGET_DIR=str(sdk / "target"),
               TERM="xterm-256color", NO_COLOR="1")
    for key in ("CGO_LDFLAGS", "CGO_CFLAGS", "CGO_CPPFLAGS", "LIBRARY_PATH", "TIDAL_LIB_DIR",
                "CPATH", "C_INCLUDE_PATH", "RUSTFLAGS"):
        env.pop(key, None)
    features = ["--features", "static"] if static else []
    tags = ["-tags", "tidal_static"] if static else []
    subprocess.run(["cargo", "build", "--offline", "--example", name, *features],
                   cwd=sdk / "bindings/rust", env=env, check=True, timeout=180)
    subprocess.run(["go", "build", "-buildvcs=false", *tags, "-o", sdk / f"go-{name}", f"./cmd/{name}"],
                   cwd=sdk / "bindings/go", env=env, check=True, timeout=180)
    for key in ("LD_LIBRARY_PATH", "DYLD_LIBRARY_PATH"):
        env.pop(key, None)
    if not static:
        env["DYLD_LIBRARY_PATH" if sys.platform == "darwin" else "LD_LIBRARY_PATH"] = str(native)
    return env, {"zig": sdk / f"zig-{name}", "rust": sdk / f"target/debug/examples/{name}",
                 "go": sdk / f"go-{name}"}


class Pipeline(TerminalTest):
    def start_client(self, exe, env, heading, width, height, *, args=(), data=None, stdout=subprocess.PIPE):
        self.resize(width, height)
        self.color = False
        cmd = [sys.executable, "-c", ATTACH, str(self.slave), exe, *args]
        self.proc = subprocess.Popen(cmd, env=env, cwd=self.cwd, start_new_session=True,
                                     pass_fds=(self.slave,), stdin=subprocess.DEVNULL if data is None else subprocess.PIPE,
                                     stdout=stdout, stderr=subprocess.PIPE)
        if self.proc.stdout is not None:
            self.addCleanup(self.proc.stdout.close)
        self.addCleanup(self.proc.stderr.close)
        self.addCleanup(self.reap)
        if data is not None:
            with self.proc.stdin as pipe:
                pipe.write(data)
            self.proc.stdin = None
        self.expect(heading)
        flags = termios.tcgetattr(self.slave)[3]
        self.assertFalse(flags & (termios.ECHO | termios.ICANON | termios.ISIG))

    def finish_client(self, key, expected=""):
        self.assertFalse(select.select([self.proc.stdout], [], [], 0)[0])
        self.assertEqual(os.write(self.master, key), len(key))
        self.assertTrue(select.select([self.proc.stdout], [], [], TIMEOUT)[0])
        self.assertEqual(termios.tcgetattr(self.slave), self.before)
        out, err = self.proc.communicate(timeout=TIMEOUT)
        self.assertEqual(err, b"")
        self.assertEqual(out, expected.encode())
        self.finish(b"")  # Verify paired terminal modes after draining stdout.
