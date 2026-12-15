"""Run Linux AArch64 tests under QEMU user-mode on a Linux host."""
import argparse
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import tempfile
import termios
import unittest

import changes
import projects
import showcase
from integration import ROOT, ReleaseTests, TerminalTest
from link_clients import baseline
from verify import check_applications

TARGET = "aarch64-linux-gnu"
TESTS = ROOT / "tests"


def packaged_tests(runner, work, apps):
    # Reuse the native suites, which accept a single executable path.
    def launcher(name, directory=work):
        path = directory / name
        command = shlex.join(map(str, [*runner, apps / name]))
        path.write_text(f'#!/bin/sh\nexec {command} "$@"\n')
        path.chmod(0o700)
        return path

    print(f"Testing packaged apps in {apps}", flush=True)
    check_applications(apps, work, runner)
    showcase.demo_frames(launcher("demo"))
    projects.check(launcher("projects"))
    changes.check(launcher("changes"))
    jobs = launcher("jobs")
    valid = "ci.84\tTest 東京\t待機\r\n".encode()
    result = subprocess.run([jobs, "--tsv", "--snapshot"], input=valid, capture_output=True,
                            cwd=work, timeout=10, check=True)
    if result.stderr or "Test 東京".encode() not in result.stdout or "待機".encode() not in result.stdout:
        raise AssertionError("jobs --tsv --snapshot")
    result = subprocess.run([jobs, "--tsv"], input=valid + b"bad id\tprivate\tdone",
                            capture_output=True, cwd=work, timeout=10)
    if (result.returncode != 1 or result.stdout or
            result.stderr != b"jobs: TSV row 2: expected ID of 1-64 ASCII letters, digits or #._:/-\n"):
        raise AssertionError("jobs --tsv validation")
    print("PASS packaged Jobs TSV and diagnostics", flush=True)

    def summary(name, data, expected, *paths):
        result = subprocess.run([*runner, apps / name, "--once", *paths], cwd=work,
                                input=data, capture_output=True, check=True, timeout=10)
        if result.stderr or result.stdout != expected:
            raise AssertionError((name, result.stdout, result.stderr))

    log = work / "job.log"
    log.write_bytes(b"WARNING\r\n\x1b[31merror private text\r\n")
    summary("logs", b"", b"file=1 lines=2 error_lines=1 warn_lines=1 first_error=2\n"
            b"file=2 failure=FileNotFound\n", log, work / "absent")
    summary("stream", b"\x1b[0mERROR error\r\n" + b"a" * 512 + b"error\n\xff",
            b"lines=3 errors=1 clipped=1 repaired=1\n")
    summary("sheet", b"id,code\n1,a\n", b"rows=1 columns=2 header=1\n", "-")
    sample = subprocess.run([*runner, apps / "timings", "--summary"], cwd=work,
                            capture_output=True, check=True, timeout=10)
    recorded = json.loads(sample.stdout)
    if sample.stderr or (recorded["count"], recorded["peak"], recorded["over"]) != (434, 1, 7):
        raise AssertionError(("timings", sample.stdout, sample.stderr))
    css = subprocess.run([*runner, apps / "easing", "--curve", "ease-in", "--duration", "200", "--css"],
                         cwd=work, capture_output=True, check=True, timeout=10)
    if css.stderr or css.stdout != b"200ms cubic-bezier(0.42, 0, 1, 1)\n":
        raise AssertionError(("easing", css.stdout, css.stderr))
    palette = subprocess.run([*runner, apps / "palette", "--high", "--print", "--bg", "000", "--accent", "444"],
                             cwd=work, capture_output=True, check=True, timeout=10)
    colors = json.loads(palette.stdout)
    if palette.stderr or colors["accent"] != "#b2b2b2" or colors["bg"] != "#000000" or len(colors) != 6:
        raise AssertionError(("palette", palette.stdout, palette.stderr))
    print("PASS packaged logs, stream, sheet, timings, easing and palette exports", flush=True)

    # The terminal tests open a private PTY per case. Keep separate launchers
    # even for tests that invoke a binary directly, such as redirected logs.
    for name in ("gallery", "editor", "hybrid", "logs", "preferences", "scroll-form"):
        launcher(name)

    class Emulated(ReleaseTests):
        bin_dir = work
        launcher = None  # Bypass demo.sh, which selects the host architecture.

    suite = unittest.defaultTestLoader.loadTestsFromTestCase(Emulated)
    if not unittest.TextTestRunner(verbosity=2).run(suite).wasSuccessful():
        raise SystemExit(1)
    # Exercise the interactive programs too. Snapshots alone miss input
    # bursts, asynchronous thumbnail loads and mode changes after a resize.
    prefix = work / "interactive"
    (prefix / "bin").mkdir(parents=True)
    for test, program in (("contact_sheet", "contact-sheet"), ("inspect_cli", "inspect"),
                          ("commands", "commands")):
        binary = launcher(program, prefix / "bin")
        args = [binary] if test == "commands" else ["--prefix", prefix]
        subprocess.run([sys.executable, "-I", TESTS / f"{test}.py", *args, "-v"],
                       cwd=work, check=True, timeout=180)
    if shutil.which("git"):
        subprocess.run([sys.executable, "-I", TESTS / "git_review.py", launcher("tidal-review")],
                       cwd=work, check=True, timeout=180)
    else:
        print("SKIP tidal-review repository tests (Git is unavailable)", flush=True)


def terminal_tests(runner, work, choose):
    class Terminal(TerminalTest):
        def test_hello(self):
            self.proc = subprocess.Popen(
                [*runner, work / "hello"], cwd=self.cwd, stdin=self.slave,
                stdout=self.slave, stderr=self.slave, env=dict(os.environ, NO_COLOR="1"))
            self.addCleanup(self.reap)
            self.expect("\033[?1049h")
            self.expect("こんにちは、世界！")
            os.write(self.master, b"\033")
            self.expect("\033[?1049l")
            self.assertEqual(self.proc.wait(timeout=5), 0)
            self.assertEqual(termios.tcgetattr(self.slave), self.before)

        def test_choose(self):
            # Attach a controlling tty separately from the input and output pipes.
            attach = """
import fcntl, os, sys, termios
fd = int(sys.argv[1])
fcntl.ioctl(fd, termios.TIOCSCTTY, 0)
os.close(fd)
os.execvp(sys.argv[2], sys.argv[2:])
"""
            with subprocess.Popen(
                [sys.executable, "-c", attach, str(self.slave), *runner, choose],
                cwd=self.cwd, start_new_session=True, pass_fds=(self.slave,),
                stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                env=dict(os.environ, NO_COLOR="1"),
            ) as self.proc:
                try:
                    self.proc.stdin.write("alpha\n 東京 \ncharlie\n".encode())
                    self.proc.stdin.close()
                    self.proc.stdin = None
                    self.expect("東京")
                    os.write(self.master, "京\r".encode())
                    self.expect("\033[?25h")
                    out, err = self.proc.communicate(timeout=5)
                    self.assertEqual((self.proc.returncode, out, err), (0, " 東京 \n".encode(), b""))
                    self.assertEqual(termios.tcgetattr(self.slave), self.before)
                finally:
                    self.reap()

    if not unittest.TextTestRunner(verbosity=2).run(
            unittest.defaultTestLoader.loadTestsFromTestCase(Terminal)).wasSuccessful():
        raise SystemExit(1)


def go_tests(work, sdk, runner, static_runner):
    # Recreate the cgo include and link paths without host libraries in zig-out.
    module = work / "bindings/go"
    module.mkdir(parents=True)
    src = ROOT / "bindings/go"
    for path in [src / "go.mod", *src.glob("*.go")]:
        shutil.copyfile(path, module / path.name)
    shutil.copytree(src / "cmd/jobs", module / "cmd/jobs")
    (work / "include").symlink_to(sdk / "include")
    (work / "zig-out").symlink_to(sdk)
    (work / "dist").mkdir()
    (work / "dist/linux-arm64").symlink_to(sdk)
    env = dict(os.environ, GOOS="linux", GOARCH="arm64", CGO_ENABLED="1",
               CC=f"zig cc -target {TARGET}", GOWORK="off", GOPROXY="off",
               GOTOOLCHAIN="local")
    modes = [("shared", [])]
    if (sdk / "lib/libtidal_static.a").is_file():
        modes.append(("static", ["-tags", "tidal_static"]))
    for mode, tags in modes:
        # Hide Tidal shared libraries when exercising the archive.
        qemu = runner if mode == "shared" else static_runner
        for name, package in (("binding", "."), ("jobs", "./cmd/jobs")):
            binary = work / f"go-test-{name}-{mode}"
            subprocess.run(["go", "test", "-p", "1", "-c", *tags, "-o", binary, package], cwd=module,
                           env=env, check=True, timeout=600)
            subprocess.run([*qemu, binary, "-test.v"], cwd=module, check=True, timeout=120)
            print(f"PASS Go {name} ({mode}) under QEMU", flush=True)


def check(work, sdk, sysroot, go, require_apps):
    def zig(*args):
        subprocess.run(["zig", *args], cwd=ROOT, check=True, timeout=600)

    if sdk is None:
        sdk = work / "sdk"
        zig("build", "-j1", "-Dtarget=" + TARGET, "-Doptimize=ReleaseSafe",
            "native", "pixels", "--prefix", sdk)
    for name in ("tidal.h", "tidal_app.h", "tidal_pixels.h"):
        if (sdk / "include" / name).read_bytes() != (ROOT / "include" / name).read_bytes():
            raise ValueError(f"stale SDK header: {name}")
    base = ["qemu-aarch64", "-L", sysroot]
    runner = [*base, "-E", f"LD_LIBRARY_PATH={sdk / 'lib'}"]
    static_runner = [*base, "-U", "LD_LIBRARY_PATH"]
    apps = sdk / "bin"
    packaged = require_apps or apps.is_dir()
    if packaged:
        packaged_tests(runner, work, apps)
    count = baseline(work / "abi.c")
    for name, src, libs in [
        ("abi", work / "abi.c", ["-ltidal", "-ltidal_pixels"]),
        ("grid", TESTS / "smoke.c", ["-ltidal"]),
        ("pixels", TESTS / "pixel_smoke.c", ["-ltidal_pixels"]),
    ]:
        zig("cc", "-target", TARGET, "-std=c11", "-Werror", "-O2", "-I", sdk / "include",
            "-DCHECK_PNG=1", "-DCHECK_PNG_STATUS=1", "-I", TESTS, src,
            "-L", sdk / "lib", *libs, "-o", work / name)
        subprocess.run([*runner, work / name], cwd=work, check=True, timeout=30)
    print(f"PASS {count} ABI references, grid and pixel clients under QEMU", flush=True)
    archive = sdk / "lib/libtidal_static.a"
    if archive.is_file():
        zig("cc", "-target", TARGET, "-std=c11", "-Werror", "-O2", "-I", sdk / "include",
            TESTS / "smoke.c", archive, "-o", work / "static-grid")
        subprocess.run([*static_runner, work / "static-grid"], cwd=work, check=True, timeout=30)
        print("PASS static C client under QEMU", flush=True)
    zig("test", "-j1", "-target", TARGET, "--test-no-exec", "src/root.zig",
        f"-femit-bin={work / 'core'}")
    subprocess.run([*runner, work / "core"], cwd=work, check=True, timeout=180)
    examples = ("hello",) if packaged else ("hello", "choose")
    for name in examples:
        zig("build-exe", "-j1", "-target", TARGET, "--dep", "tidal",
            f"-Mroot=examples/{name}.zig", "-Mtidal=src/root.zig", f"-femit-bin={work / name}")
    terminal_tests(runner, work, (apps if packaged else work) / "choose")
    if go:
        go_tests(work, sdk, runner, static_runner)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sysroot", type=Path, default=Path("/usr/aarch64-linux-gnu"))
    parser.add_argument("--prefix", type=Path, help="use an existing Linux ARM64 SDK")
    parser.add_argument("--apps", action="store_true", help="require packaged apps under --prefix/bin")
    parser.add_argument("--go", action="store_true", help="also run the cgo binding tests")
    args = parser.parse_args()
    if args.apps and not args.prefix:
        parser.error("--apps requires --prefix")
    with tempfile.TemporaryDirectory(prefix="tidal-arm64-") as tmp:
        prefix = args.prefix.resolve() if args.prefix else None
        check(Path(tmp), prefix, args.sysroot.resolve(), args.go, args.apps)
