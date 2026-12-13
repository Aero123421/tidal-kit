"""Link the C grid smoke test with each shipped POSIX archive and run it on a matching host."""
from importlib.util import find_spec
import os
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

from link_clients import ROOT, TARGETS, TESTS
from verify import POSIX_TARGETS, host


def check(target, execute, zig):
    prefix = ROOT / "dist" / target
    header = prefix / "include/tidal.h"
    archive = prefix / "lib/libtidal_static.a"
    data = header.read_bytes()
    if data != (ROOT / "include/tidal.h").read_bytes():
        raise ValueError(f"Stale header {header}")

    # Stage only the public grid header and archive. An explicit .a argument
    # prevents the linker from choosing a shared library from dist or zig-out.
    with TemporaryDirectory(prefix="tidal static ") as folder:
        scratch = Path(folder)
        (scratch / header.name).write_bytes(data)
        (scratch / archive.name).write_bytes(archive.read_bytes())
        (scratch / "smoke.c").write_bytes((TESTS / "smoke.c").read_bytes())
        # Compare full names, including any leaked build/cache directories.
        members = subprocess.check_output([*zig, "ar", "t", archive.name],
                                          cwd=scratch, text=True, timeout=60).splitlines()
        if sorted(members) != ["compiler_rt.o", "libtidal_static.a.o"]:
            raise ValueError(f"Unexpected archive members in {archive}: {members!r}")

        subprocess.run([*zig, "cc", "-target", TARGETS[target][0], "-std=c11",
                        "-O2", "-Werror", "-I.", "smoke.c", archive.name, "-o", "smoke"],
                       cwd=scratch, check=True, timeout=180)
        if execute:
            env = os.environ.copy()
            for key in ("LD_LIBRARY_PATH", "DYLD_LIBRARY_PATH", "LD_PRELOAD", "DYLD_INSERT_LIBRARIES"):
                env.pop(key, None)
            subprocess.run([scratch / "smoke"], cwd=scratch, env=env,
                           stdin=subprocess.DEVNULL, check=True, timeout=30)
        print(f"PASS {target} static C client, execution={'native' if execute else 'not-run'}",
              flush=True)


if __name__ == "__main__":
    zig = [sys.executable, "-m", "ziglang"] if find_spec("ziglang") else ["zig"]
    native = host()[0]
    for target in POSIX_TARGETS:
        check(target, target == native, zig)
