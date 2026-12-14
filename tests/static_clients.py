"""Link separate and combined C clients against each shipped static archive."""
from importlib.util import find_spec
import os
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

sys.path.insert(0, str(Path(__file__).resolve().parent))
from link_clients import HEADERS, ROOT, TARGETS, TESTS, baseline
from doctor import archive_names
from verify import STATIC_TARGETS, host


def check(target, execute, zig):
    windows = target == "windows-x64"
    prefix = ROOT / "dist" / target
    with TemporaryDirectory(prefix="tidal static ") as folder:
        scratch = Path(folder)
        archives = []
        for name in HEADERS:
            data = (prefix / name).read_bytes()
            if data != (ROOT / name).read_bytes():
                raise ValueError(f"Stale header {prefix / name}")
            (scratch / Path(name).name).write_bytes(data)
        for lib in archive_names(target):
            archive = prefix / "lib" / lib
            (scratch / archive.name).write_bytes(archive.read_bytes())
            archives.append(archive.name)
            members = subprocess.check_output([*zig, "ar", "t", archive.name],
                                              cwd=scratch, text=True, timeout=60).splitlines()
            expected = (["compiler_rt.obj", "tidal_pixels.obj", "tidal_static.lib.obj"]
                        if windows else ["compiler_rt.o", archive.name + ".o"])
            if sorted(members) != expected:
                raise ValueError(f"Unexpected archive members in {archive}: {members!r}")

        baseline(scratch / "abi.c")
        # Separate links catch accidental dependencies between the two libraries.
        # The combined link exercises every exported function signature.
        for source, inputs in (("smoke.c", archives[:1]), ("pixel_smoke.c", archives[-1:]),
                               ("abi.c", archives)):
            if source != "abi.c":
                (scratch / source).write_bytes((TESTS / source).read_bytes())
            output = "smoke.exe" if windows else "smoke"
            subprocess.run([*zig, "cc", "-target", TARGETS[target][0], "-std=c11", "-O2",
                            "-Werror", "-DCHECK_PNG=1", "-DCHECK_PNG_STATUS=1", "-I.", "-I", TESTS,
                            source, *inputs, "-o", output], cwd=scratch, check=True, timeout=180)
            if execute:
                env = os.environ.copy()
                for key in ("LD_LIBRARY_PATH", "DYLD_LIBRARY_PATH", "LD_PRELOAD", "DYLD_INSERT_LIBRARIES"):
                    env.pop(key, None)
                subprocess.run([scratch / output], cwd=scratch, env=env,
                               stdin=subprocess.DEVNULL, check=True, timeout=30)
        print(f"PASS {target} static grid, pixels and ABI, execution={'native' if execute else 'not-run'}",
              flush=True)


if __name__ == "__main__":
    zig = [sys.executable, "-m", "ziglang"] if find_spec("ziglang") else ["zig"]
    native = host()[0]
    for target in STATIC_TARGETS:
        check(target, target == native, zig)
