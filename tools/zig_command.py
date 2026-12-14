"""Select Zig for SDK checks in the same order as build_dist.sh."""
from importlib.util import find_spec
import os
import shutil
import sys


def zig_command(*, python=None, optional=False):
    executable = shutil.which("zig")
    if executable:
        # Many clients run from temporary directories. Honor relative PATH entries too.
        return [os.path.abspath(executable)]
    if find_spec("ziglang") is not None:
        if python is None:
            python = [sys.executable, "-I"] if sys.flags.isolated else [sys.executable]
        return [*python, "-m", "ziglang"]
    if optional:
        return None
    raise SystemExit("Put Zig 0.14.1 on PATH or install the ziglang==0.14.1 Python wheel.")
