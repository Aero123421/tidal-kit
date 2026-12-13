"""Compile the embedding guide as two independent, offline Zig 0.14.1 apps."""
from importlib.util import find_spec
import os
from pathlib import Path
import re
import subprocess
import sys
import tarfile
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
from versions import sdk_version


def check_terminal(binary):
    import fcntl
    import select
    import struct
    import termios
    import time

    master, slave = os.openpty()
    try:
        fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 5, 32, 0, 0))
        before = termios.tcgetattr(slave)
        proc = subprocess.Popen([binary], cwd=binary.parent, stdin=slave, stdout=slave,
                                stderr=slave, env=dict(os.environ, TERM="xterm-256color"))
        try:
            # The diff can retain the initial R when Ready changes to Running.
            for marker, key in ((b"Ready", b"\r"), (b"unning", b"\x1b")):
                end = time.monotonic() + 5
                frame = bytearray()
                while marker not in frame:
                    left = end - time.monotonic()
                    if left <= 0 or not select.select([master], [], [], left)[0]:
                        raise RuntimeError(f"Missing {marker!r} in {frame[-200:]!r}")
                    frame.extend(os.read(master, 4096))
                os.write(master, key)
            if proc.wait(timeout=5) or termios.tcgetattr(slave) != before:
                raise RuntimeError("Status app failed to exit cleanly and restore the terminal")
        finally:
            if proc.poll() is None:
                proc.kill()
                proc.wait()
    finally:
        os.close(master)
        os.close(slave)


def main():
    archive = ROOT / f"dist/zig/tidal-{sdk_version()}.tar.gz"
    guide = (ROOT / "docs/EMBED.md").read_text(encoding="utf-8")
    entry, build, renderer, interactive = re.findall(r"^```zig\n(.*?)^```$", guide, re.M | re.S)
    zig = [sys.executable, "-m", "ziglang"] if find_spec("ziglang") else ["zig"]
    env = os.environ.copy()
    env.pop("ZIG_LOCAL_CACHE_DIR", None)

    with TemporaryDirectory(prefix="tidal embed ") as temp:
        work = Path(temp)
        for name, source in (("manual", renderer), ("interactive", interactive)):
            app = work / name
            app.mkdir()

            def run(*args):
                subprocess.run([*zig, *args], cwd=app, check=True, timeout=420,
                               stdin=subprocess.DEVNULL, env=env)

            run("init")
            packages = app / "cache/p"
            packages.mkdir(parents=True)
            if name == "manual":
                with tarfile.open(archive, "r:gz") as package:
                    package.extractall(app / "vendor", filter="data")
                zon = app / "build.zig.zon"
                marker = ".dependencies = .{"
                manifest = zon.read_text()
                if manifest.count(marker) != 1:
                    raise ValueError("Expected a Zig 0.14.1 project manifest")
                zon.write_text(manifest.replace(marker, marker + "\n" + entry))
            else:
                run("fetch", "--global-cache-dir", packages.parent, "--save=tidal", archive)

            (app / "build.zig").write_text(build)
            (app / "src/main.zig").write_text(source)
            run("build", "--system", packages, "test", "install")
            binary = app / ("zig-out/bin/status.exe" if os.name == "nt" else "zig-out/bin/status")
            if name == "manual":
                result = subprocess.run([binary], cwd=app, check=True, timeout=10,
                                        capture_output=True, stdin=subprocess.DEVNULL)
                if result.stdout != b"Ready" or result.stderr:
                    raise ValueError(f"Unexpected snapshot: {result!r}")
            elif sys.platform in ("linux", "darwin"):
                check_terminal(binary)
            print("PASS Zig embedding guide", name)


if __name__ == "__main__":
    main()
