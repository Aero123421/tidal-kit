"""Rehearse every static SDK, including execution on the local platform.

For one build tree use link_clients.py --static --prefix DIR [--target TARGET].
"""
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
from link_clients import ROOT, check, host, zig_command
from verify import STATIC_TARGETS


if __name__ == "__main__":
    zig = zig_command()
    native = host()[0]
    for target in STATIC_TARGETS:
        check(target, ROOT / "dist" / target, target == native, zig, static=True)
