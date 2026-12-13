"""Link separate and combined C clients against each shipped static archive."""
from importlib.util import find_spec
import os
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

sys.path.insert(0, str(Path(__file__).resolve().parent))
from link_clients import ROOT, TARGETS, TESTS, LIBRARIES, baseline
from verify import STATIC_TARGETS, host


def check(target, execute, zig):
    windows = target == "windows-x64"
    prefix = ROOT / "dist" / target
    with TemporaryDirectory(prefix="tidal static ") as folder:
        scratch = Path(folder)
        archives = []
        for lib in LIBRARIES:
            header = prefix / "include" / (lib + ".h")
            archive = prefix / "lib" / (lib + "_static.lib" if windows else "lib" + lib + "_static.a")
            if header.read_bytes() != (ROOT / "include" / header.name).read_bytes():
                raise ValueError(f"Stale header {header}")
            (scratch / header.name).write_bytes(header.read_bytes())
            (scratch / archive.name).write_bytes(archive.read_bytes())
            archives.append(archive.name)
            members = subprocess.check_output([*zig, "ar", "t", archive.name],
                                              cwd=scratch, text=True, timeout=60).splitlines()
            suffix = ".obj" if windows else ".o"
            if sorted(members) != ["compiler_rt" + suffix, archive.name + suffix]:
                raise ValueError(f"Unexpected archive members in {archive}: {members!r}")

        baseline(scratch / "abi.c")
        # Separate links catch accidental dependencies between the two libraries.
        # The combined link exercises every exported function signature.
        for source, inputs in (("smoke.c", archives[:1]), ("pixel_smoke.c", archives[1:]),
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
