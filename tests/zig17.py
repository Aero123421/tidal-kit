"""Offline Zig 0.17.1 checks on Linux x64. Set ZIG17 to the compiler.
Cross-link available ARM64 and Windows x64 SDKs. Set WINE64 to run
the Windows snapshots under Wine. ZIG17_WINDOWS_SDK overrides dist/windows-x64.
Set QEMU_AARCH64 to run the Linux ARM64 examples too (QEMU_LD_PREFIX can select the guest sysroot).
"""
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys
import termios
import unittest

from integration import ROOT, TIMEOUT, TerminalTest, paste


# Claim a private foreground terminal while leaving both stdio streams redirected.
ATTACH = """
import os, sys, fcntl, termios
fd = int(sys.argv[1])
fcntl.ioctl(fd, termios.TIOCSCTTY, 0)
os.close(fd)
os.execv(sys.argv[2], sys.argv[2:])
"""


class Zig17(TerminalTest):
    def adapter(self):
        zig = shutil.which(os.environ.get("ZIG17", "zig"))
        self.assertIsNotNone(zig, "Set ZIG17 to Zig 0.17.1")
        zig = Path(zig).resolve()
        env = dict(os.environ, TERM="xterm-256color")
        for name in ("ZIG_LOCAL_CACHE_DIR", "ZIG_LIB_DIR", "LD_LIBRARY_PATH",
                     "LIBRARY_PATH", "CPATH", "C_INCLUDE_PATH", "TIDAL_LIB_DIR"):
            env.pop(name, None)

        def build(folder, *args):
            subprocess.run([zig, "build", "-j1", "--system", packages, *args], cwd=folder,
                           env=env, check=True, timeout=600)

        self.assertEqual(subprocess.check_output([zig, "version"], env=env).strip(), b"0.17.1")
        packages = self.cwd / "empty"
        packages.mkdir()
        binding = self.cwd / "bindings/zig17"
        binding.mkdir(parents=True)
        for name in ("build.zig", "build.zig.zon", "main.zig", "projects.zig", "compose.zig",
                     "jobs.zig", "tidal.zig", "README.md", "LICENSE", "NOTICE"):
            shutil.copyfile(ROOT / "bindings/zig17" / name, binding / name)

        return zig, env, packages, binding, build

    def test_windows_sdk(self):
        source = Path(os.environ.get("ZIG17_WINDOWS_SDK", ROOT / "dist/windows-x64"))
        if "ZIG17_WINDOWS_SDK" not in os.environ and not (source / "lib/tidal_static.lib").is_file():
            self.skipTest("Windows x64 static SDK absent")
        _, env, _, binding, build = self.adapter()
        for name in ("include/tidal.h", "lib/tidal_static.lib"):
            path = self.cwd / "dist/windows-x64" / name
            path.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(source / name, path)
        build(binding, "-Dtarget=x86_64-windows", "-Doptimize=ReleaseSmall")
        binaries = binding / "zig-out/bin"
        for name in ("counter", "projects", "compose", "jobs"):
            data = (binaries / (name + ".exe")).read_bytes()
            self.assertEqual(data[:2], b"MZ")
            pe = int.from_bytes(data[60:64], "little")
            self.assertEqual(data[pe:pe + 6], b"PE\0\0\x64\x86")
            self.assertNotIn(b"tidal.dll", data.lower())

        if env.get("WINE64"):
            wine = shutil.which(env["WINE64"])
            self.assertIsNotNone(wine, "WINE64 must name an executable")

            def rejected(message, *args):
                result = subprocess.run([wine, *args], cwd=binaries, env=env, stdin=subprocess.DEVNULL,
                                        capture_output=True, timeout=60)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(result.stdout, b"")
                self.assertIn(message, result.stderr)

            def snapshot(name, *args):
                output = subprocess.check_output([wine, name + ".exe", *args, "--snapshot"], cwd=binaries,
                                                 env=env, stdin=subprocess.DEVNULL, timeout=60)
                self.assertNotIn(b"\x1b", output)
                return output.decode("utf-8")

            self.assertEqual(snapshot("counter"), "Count 0      \n+ add  q quit")
            self.assertIn("日本語ガイド", snapshot("projects"))
            self.assertIn("日本語のガイド", snapshot("compose"))
            rejected(b"Windows requires full-screen mode", "projects.exe", "--inline")
            if b"tidal_workspace_split(" in (source / "include/tidal.h").read_bytes():
                jobs = snapshot("jobs", "--workspace")
                self.assertIn("Preview", jobs)
                self.assertIn("東京テ\u3099モ-1.txt", jobs)
            else:
                rejected(b"needs a newer Tidal SDK", "jobs.exe", "--workspace", "--snapshot")

    def test_detached_sdk(self):
        zig, env, packages, binding, build = self.adapter()

        def stage(platform):
            sdk = self.cwd / "dist" / platform
            for name in ("include/tidal.h", "lib/libtidal_static.a"):
                (sdk / name).parent.mkdir(parents=True)
                shutil.copyfile(ROOT / "dist" / platform / name, sdk / name)
            return sdk

        sdk = stage("linux-x64")
        build(binding, "test", "install")
        preview = subprocess.check_output(
            [zig, "build", "-j1", "--system", packages, "run", "--", "--snapshot"],
            cwd=binding, env=env, stdin=subprocess.DEVNULL, timeout=60)
        self.assertEqual(preview, b"Count 0      \n+ add  q quit")
        snapshot = self.exercise_apps(binding / "zig-out/bin", env)
        unsupported = subprocess.run(
            [zig, "build", "--system", packages, "-Dtarget=aarch64-windows"],
            cwd=binding, env=env, capture_output=True, timeout=60)
        self.assertNotEqual(unsupported.returncode, 0)
        self.assertIn(b"unsupported Tidal SDK target aarch64-windows", unsupported.stderr)

        # Compile the guide as a separate local dependency with no dist/ fallback.
        app = self.cwd / "consumer"
        app.mkdir()
        subprocess.run([zig, "init", "--minimal"], cwd=app, env=env, check=True, timeout=30)
        guide = (binding / "README.md").read_text(encoding="utf-8")

        def snippets(heading):
            section = guide.split(f"\n## {heading}\n", 1)
            self.assertEqual(len(section), 2, f"Missing adapter guide section: {heading}")
            return re.findall(r"^```zig\n(.*?)^```$", section[1].split("\n## ", 1)[0], re.M | re.S)

        dep, script, main = snippets("Add the module to an app")
        zon = app / "build.zig.zon"
        zon.write_text(zon.read_text().replace(".{", ".{\n" + dep, 1))
        (app / "build.zig").write_text(script)
        (app / "vendor").mkdir()
        shutil.copytree(binding, app / "vendor/tidal",
                        ignore=shutil.ignore_patterns(".zig-cache", "zig-out"))
        sdk.rename(app / "vendor/sdk")

        def example(source, *, stderr=b""):
            (app / "main.zig").write_text(source, encoding="utf-8")
            build(app, "-Doptimize=ReleaseSmall")
            result = subprocess.run([app / "zig-out/bin/hello"], cwd=self.cwd, env=env,
                                    check=True, timeout=TIMEOUT, capture_output=True,
                                    stdin=subprocess.DEVNULL, start_new_session=True)
            self.assertEqual((result.stdout, result.stderr), (b"", stderr))

        example(main)
        progress, = snippets("Write progress to stderr")
        example(progress, stderr=b"Saved a.txt\nCopy 2/2\n")
        export, = snippets("Export a frame as SVG")
        example("""
const std = @import("std");
const t = @import("tidal");
pub fn main() !void {
    const allocator = std.heap.page_allocator;
    const canvas = try t.Canvas.init(6, 1);
    defer canvas.deinit();
    _ = try canvas.text(0, 0, "海 OK", .{});
""" + export + """
    try std.testing.expect(std.mem.indexOf(u8, svg, "海") != null);
    try std.testing.expect(std.mem.indexOf(u8, svg, "0 0 60 20") != null);
}
""")

        # A source checkout may stage just one SDK. A full SDK includes both.
        for platform, target in (("linux-arm64", "aarch64-linux-gnu"),
                                 ("macos-arm64", "aarch64-macos")):
            with self.subTest(platform=platform):
                if not (ROOT / "dist" / platform / "lib/libtidal_static.a").is_file():
                    self.skipTest(f"{platform} static SDK absent")
                stage(platform)
                prefix = self.cwd / platform
                build(binding, f"-Dtarget={target}", "-Doptimize=ReleaseSmall", "--prefix", prefix)
                binaries = prefix / "bin"
                for name in ("counter", "projects", "compose", "jobs"):
                    with (binaries / name).open("rb") as exe:
                        header = exe.read(20)
                    if platform == "linux-arm64":
                        self.assertEqual(header[:6], b"\x7fELF\x02\x01")
                        self.assertEqual(int.from_bytes(header[18:20], "little"), 183)  # EM_AARCH64
                    else:
                        self.assertEqual(header[:8], bytes.fromhex("cf fa ed fe 0c 00 00 01"))
                        self.assertEqual(int.from_bytes(header[12:16], "little"), 2)  # MH_EXECUTE
                if platform == "linux-arm64" and env.get("QEMU_AARCH64"):
                    qemu = shutil.which(env["QEMU_AARCH64"])
                    self.assertIsNotNone(qemu, "QEMU_AARCH64 must name an executable")
                    self.assertEqual(self.exercise_apps(binaries, env, (qemu,)), snapshot)

    def exercise_apps(self, binaries, env, runner=()):
        for args in [("--help",), ("-h",), ("--typo",), ("--snapshot", "extra"), ("-h", "--snapshot")]:
            result = subprocess.run([*runner, binaries / "counter", *args], cwd=self.cwd, env=env,
                                    stdin=subprocess.DEVNULL, capture_output=True, timeout=TIMEOUT)
            if args in [("--help",), ("-h",)]:
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn(b"--snapshot", result.stdout)
                self.assertEqual(result.stderr, b"")
            else:
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(result.stdout, b"")
                self.assertIn(b"usage: counter", result.stderr)

        def counter():
            self.output.clear()
            self.cursor = 0
            self.resize(40, 8)
            self.proc = subprocess.Popen([*runner, binaries / "counter"], cwd=self.cwd,
                                         env=dict(env, NO_COLOR="1"),
                                         stdin=self.slave, stdout=self.slave, stderr=self.slave)
            self.addCleanup(self.reap)
            self.expect("Count 0")

        counter()
        self.command(paste("q+") + b"+", "Count 1")
        self.resize(24, 4)
        self.expect("Count 1")
        os.write(self.master, b"q")
        self.expect("\033[?1049l")
        self.assertEqual(self.proc.wait(timeout=TIMEOUT), 0)
        self.assertEqual(termios.tcgetattr(self.slave), self.before)
        self.assertNotIn(b"38;", self.output)
        self.assertNotIn(b"48;", self.output)

        # Exercise the normal stdio path as well as redirected clients below.
        counter()
        self.proc.send_signal(signal.SIGWINCH)
        self.expect("Count 0")
        self.proc.terminate()
        self.expect("\033[?25h")
        self.expect("\033[?1049l")
        self.assertEqual(self.proc.wait(timeout=TIMEOUT), 0)
        self.assertEqual(termios.tcgetattr(self.slave), self.before)

        def capture(name):
            text = subprocess.check_output([*runner, binaries / name, "--snapshot"],
                                           cwd=self.cwd, env=env, stdin=subprocess.DEVNULL,
                                           start_new_session=True, timeout=TIMEOUT).decode("utf-8")
            self.assertEqual(len(text.split("\n")), 8)
            self.assertNotIn("\x1b", text)
            return text

        projects = capture("projects")
        self.assertIn("> Build pipeline", projects)
        self.assertIn("日本語ガイド", projects)
        compose = capture("compose")
        self.assertIn("Ln 2 of 2   Col 15", compose)
        self.assertIn("Release notes", compose)
        self.assertIn("日本語のガイド", compose)

        def attach(name, *args, **hints):
            self.resize(60, 12)
            self.output.clear()
            self.cursor = 0
            cmd = [sys.executable, "-c", ATTACH, str(self.slave), *runner, binaries / name, *args]
            self.proc = subprocess.Popen(cmd, cwd=self.cwd, env=dict(env, **hints),
                                         start_new_session=True, pass_fds=(self.slave,),
                                         stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                         stderr=subprocess.PIPE)
            self.addCleanup(self.reap)

        def finish(keys, expected, inline=False):
            if keys is not None:
                self.assertEqual(os.write(self.master, keys), len(keys))
            if not inline:
                self.expect("\033[?1049l")
            out, err = self.proc.communicate(timeout=TIMEOUT)
            self.assertEqual(self.proc.returncode, 0, err)
            self.assertEqual(out, expected)
            self.assertEqual(err, b"")
            self.assertEqual(termios.tcgetattr(self.slave), self.before)

        for name, marker, sig, term, hint, color in (
            ("compose", "Ctrl+S save", signal.SIGHUP, "xterm-256color", "", b"38;5;"),
            ("projects", "Projects (4)", signal.SIGTERM, "dumb", "truecolor", None),
            ("jobs", "Jobs   1 / 100000", signal.SIGINT, "xterm-256color", "24bit", b"38;2;"),
        ):
            with self.subTest(name=name, sig=sig):
                attach(name, TERM=term, COLORTERM=hint, WT_SESSION="", NO_COLOR="")
                self.expect(marker)
                self.proc.send_signal(sig)
                finish(None, b"")
                if color:
                    self.assertIn(color, self.output)
                else:
                    self.assertNotIn(b"38;", self.output)
                    self.assertNotIn(b"48;", self.output)

        for inline in (False, True):
            attach("projects", *(["--inline"] if inline else []))
            self.expect("Projects (4)")
            self.command(paste("日本"), "Projects (1)")
            self.assertEqual(b"\033[?1049h" in self.output, not inline)
            finish(b"\033" if inline else b"\r", b"" if inline else "日本語ガイド\n".encode(), inline)

        attach("compose")
        self.expect("Ctrl+S save")
        self.command(paste("Notes\n海"), "Ln 2 of 2   Col 3")
        self.expect("\033[3;3H")  # IME anchor below the header, after the wide glyph.
        self.command(b"\x1a", "Ln 1 of 1   Col 1")
        self.command(b"\x19", "Ln 2 of 2   Col 3")
        self.command(paste("bad\x13") + b"\x13", "Rejected")
        self.command("!\r次".encode(), "Ln 3 of 3   Col 3")
        self.resize(28, 6)
        self.expect("Compose")
        finish(b"\x13", "Notes\n海!\n次".encode())

        attach("compose")
        self.expect("Ctrl+S save")
        self.command(paste("東京　大阪"), "大阪")
        self.command(b"\033[1;6D" + paste("京都"), "京都")  # Ctrl+Shift+Left
        finish(b"\x13", "東京　京都".encode())

        for cancel in (b"\033", b"\x03"):
            attach("compose")
            self.expect("Ctrl+S save")
            self.command(paste("discard") + b"!", "discard!")
            finish(cancel, b"")

        attach("jobs")
        self.expect("Jobs   1 / 100000")
        self.command(b"\033[F", "100000 / 100000")
        finish(b"\r", b"#100000\n")
        return projects, compose


if __name__ == "__main__":
    unittest.main()
