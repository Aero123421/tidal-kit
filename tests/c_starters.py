"""Build and run the C starters using the commands printed for the current host."""
import argparse
import os
from pathlib import Path
import shlex
import subprocess
import sys
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tests"))
from platform_console import windows_session


def check(prefix):
    with TemporaryDirectory(prefix="Tidal C ") as folder:
        for template, expected in (("counter", "Count   0"), ("queue", "Tokyo / 東京")):
            project = Path(folder) / template
            generate = [sys.executable, "-I", ROOT / "tools/new.py", "c", project, "--template", template]
            if prefix:
                generate.extend(("--prefix", prefix))
            result = subprocess.run(generate, stdout=subprocess.PIPE, check=True, timeout=30,
                                    env=dict(os.environ, PYTHONUTF8="1"), encoding="utf-8")
            commands = result.stdout.splitlines()[1:]
            guide = (project / "README.md").read_text(encoding="utf-8")
            if len(commands) != 5 or any(line.strip() not in guide for line in commands):
                raise ValueError(f"Unexpected instructions for {template}: {result.stdout}")
            # Compile the test, run it, compile the application and get a
            # preview. The final command would start an interactive session.
            for line in commands[:-1]:
                print(line.strip(), flush=True)
                args = shlex.split(line, posix=os.name != "nt")
                # CreateProcess resolves an executable before switching cwd.
                if args[0].startswith(("./", ".\\")):
                    args[0] = project / args[0]
                step = subprocess.run(args, cwd=project, check=True, stdin=subprocess.DEVNULL,
                                      stdout=subprocess.PIPE if "--snapshot" in args else None, timeout=60)
            if expected not in step.stdout.decode("utf-8") or b"\x1b" in step.stdout:
                raise ValueError(f"Unexpected preview for {template}: {step.stdout[:128]!r}")
            if template == "queue" and os.name == "nt":
                windows_session(project / "queue.exe", queue_preview=True)
            print(f"PASS {template} C starter, input tests and UTF-8 preview", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prefix", type=Path, help="native install prefix, e.g. zig-out")
    check(parser.parse_args().prefix)
