"""Exercise documented downloads and setup from the actual extracted SDK."""
from hashlib import sha256
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys
from tempfile import TemporaryDirectory
import time

ROOT = Path(__file__).resolve().parents[1]
CLI = [sys.executable, "-I", "-X", "utf8", ROOT / "tidal"]


def run(work, args, *, empty=False):
    env = dict(os.environ, npm_config_offline="true", GOWORK="off")
    for key in ("TIDAL_LIB_DIR", "LD_LIBRARY_PATH", "DYLD_LIBRARY_PATH", "PYTHONPATH", "NODE_PATH"):
        env.pop(key, None)
    if empty:
        env["PATH"] = str(work / "empty")
    result = subprocess.run(args, cwd=work, env=env, capture_output=True, stdin=subprocess.DEVNULL, timeout=180)
    if result.returncode:
        raise AssertionError((args, result.stderr[-1200:]))
    return result.stdout


def tree(directory):
    return {p.relative_to(directory): sha256(p.read_bytes()).digest() for p in directory.rglob("*") if p.is_file()}


def check_zig(work):
    # The official generator is the reference. Materializing the same starter
    # with Python alone must not need a preexisting Zig cache or compiler.
    catalog = json.loads(run(work, [*CLI, "list", "--json"]))
    for template in catalog["zig"]["templates"]:
        dest = work / f"offline {template}"
        start = time.monotonic()
        run(work, [*CLI, "new", "zig", dest, "--template", template], empty=True)
        elapsed = time.monotonic() - start
        original = work / f"reference {template}"
        run(ROOT, ["zig", "build", "new", "-j2", "--", original, "--template", template])
        expected = tree(original)
        assert tree(dest) == expected
        print(f"PASS zig/{template} without compiler, {len(expected)} files identical, {elapsed:.3f}s", flush=True)


def check_commands(work):
    def examples(name):
        doc = (ROOT / "docs" / name).read_text(encoding="utf-8")
        return re.findall(r"^```sh\n(.*?)^```", doc, re.M | re.S)
    blocks = examples("DISTRIBUTION.md")
    assert len(blocks) == 2 and blocks == examples("DISTRIBUTION.ja.md")
    previews = []
    for block in blocks:
        for line in block.splitlines():
            cmd = shlex.split(line)
            assert cmd[0] in ("./tidal", "node")
            output = run(work, [*CLI, *cmd[1:]] if cmd[0] == "./tidal" else cmd)
            if cmd[1] == "inspect" or "--preview" in cmd:
                previews.append(output.decode().replace("\r\n", "\n").rstrip("\n"))
            if "--json" in cmd:
                package = json.loads(output)
                assert Path(package["path"]) == work / "builds/1.1/reader-node.zip"
    assert len(previews) == 2 and previews[0] and previews[0] == previews[1]
    print("PASS English and Japanese packaging walkthroughs", flush=True)
    doctor = json.loads(run(work, [*CLI, "doctor", "js", "--json"]))["checks"]["js"]
    assert doctor["status"] == "ready"
    for line in doctor["project_commands"]:
        cmd = shlex.split(line)
        start = cmd.index("tidal") + 1 if cmd[0] == "python" else 1
        run(work, [*CLI, *cmd[start:]])
    assert (work / "my-js-app/dist/my-js-app-node.zip").is_file()
    print("PASS doctor suggested commands", flush=True)


if __name__ == "__main__":
    with TemporaryDirectory(prefix="tidal SDK ") as temp:
        base = Path(temp).resolve()
        check_commands(base)
        check_zig(base)
