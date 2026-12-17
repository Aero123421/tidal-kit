"""Run the installed launcher against a read-only SDK and a writable project."""
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
import doctor
from versions import sdk_version


def stage(sdk):
    target = doctor.native_host()[0]
    prefix = ROOT / "dist" / target
    if not (prefix / doctor.LIBRARIES[target]).is_file():
        prefix = ROOT / "zig-out"
    files, _ = doctor.starter_inputs("python", prefix, target)
    for name in ["tidal", "build.zig.zon", "LICENSE", "NOTICE", "src/fonts/LICENSE-Inter.txt",
                 "skills/tidal-kit/SKILL.md", "include/tidal.h", "include/tidal_pixels.h",
                 "bindings/python/tidal.py", "bindings/python/counter.py", "bindings/python/test_counter.py",
                 *(p.relative_to(ROOT) for p in (ROOT / "tools").glob("*.py"))]:
        (sdk / name).parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(ROOT / name, sdk / name)
    lib = sdk / "dist" / target / doctor.LIBRARIES[target].parent
    lib.mkdir(parents=True)
    for name, data in files.items():
        (lib / Path(name).name).write_bytes(data)


def exercise(base, sdk, executable):
    work = base / ("symlink" if executable else "wrapper")
    work.mkdir()
    bin_dir = work / "東京 bin"
    env = dict(os.environ, PATH=str(bin_dir) + os.pathsep + os.environ["PATH"])
    for key in ("PYTHONPATH", "LD_LIBRARY_PATH", "DYLD_LIBRARY_PATH", "TIDAL_LIB_DIR", "TIDAL_SDK_LAUNCHER"):
        env.pop(key, None)

    def invoke(cwd, *args, reject=False):
        p = subprocess.run(args, cwd=cwd, env=env, capture_output=True, stdin=subprocess.DEVNULL, timeout=30)
        if bool(p.returncode) != reject or b"Traceback" in p.stderr:
            raise AssertionError((args, p.returncode, p.stdout[-500:], p.stderr[-1000:]))
        return p.stdout

    python = [sys.executable, "-I", sdk / "tidal"]
    report = json.loads(invoke(work, *python, "doctor", "python", "--json"))
    assert all(str(sdk / "tidal") in cmd for cmd in report["checks"]["python"]["project_commands"])
    install = [*python, "install-cli", "--bin-dir", bin_dir]
    bin_dir.mkdir()
    command = bin_dir / ("tidal.cmd" if os.name == "nt" else "tidal")
    command.write_bytes(b"unrelated")
    invoke(work, *install, reject=True)
    assert command.read_bytes() == b"unrelated" and list(bin_dir.iterdir()) == [command]
    command.unlink()
    invoke(work, *install)
    invoke(work, *install)
    assert command.is_symlink() == executable
    cli = shutil.which("tidal", path=env["PATH"])
    assert cli and Path(cli).samefile(command)
    assert invoke(work, cli, "--version").strip() == f"Tidal Kit SDK {sdk_version()}".encode()
    report = json.loads(invoke(work, cli, "doctor", "python", "--json"))
    assert report["checks"]["python"]["project_commands"][0] == "tidal new python my-python-app"
    app = work / "日本語 app"
    if executable:
        import pty
        master, slave = pty.openpty()
        try:
            with subprocess.Popen([cli, "new", app.name], cwd=work, env=env, stdin=slave,
                                  stderr=slave, stdout=subprocess.PIPE) as wizard:
                os.write(master, b"python\n\n")
                hints, _ = wizard.communicate(timeout=20)
                assert wizard.returncode == 0
                prompts = os.read(master, 4096)
                assert b"Choose a language" in prompts and b"Choose a template" in prompts
        finally:
            os.close(master)
            os.close(slave)
    else:
        hints = invoke(work, cli, "new", app.name, "--language", "python")
    assert b"tidal dev" in hints and b"tidal package" in hints
    invoke(app, cli, "test")
    frame = invoke(app, cli, "inspect", "--size", "40", "8")
    assert frame == invoke(work, cli, "inspect", app, "--size", "40", "8")
    assert frame == invoke(app, cli, "run", "--", "--snapshot", "40", "8").replace(b"\r\n", b"\n")
    built = json.loads(invoke(app, cli, "build", "--json"))
    product = json.loads(invoke(app, cli, "package", "--json"))
    assert Path(built["path"]).parent == app / "dist"
    assert (Path(built["path"]) / "counter.py").is_file()
    with ZipFile(product["path"]) as archive:
        assert archive.testzip() is None
    if os.name != "nt":
        log = work / "preview.txt"
        with log.open("wb") as output, subprocess.Popen(
                [cli, "dev", "--size", "40", "8"], cwd=app, env=env,
                stdout=output, stderr=subprocess.PIPE, stdin=subprocess.DEVNULL) as process:
            try:
                deadline = time.monotonic() + 20
                while process.poll() is None and not log.stat().st_size and time.monotonic() < deadline:
                    time.sleep(.05)
                assert log.read_bytes() == frame
                process.send_signal(signal.SIGINT)
                assert process.wait(timeout=5) == 130
            finally:
                if process.poll() is None:
                    process.kill()
    print(f"PASS {work.name} from a read-only SDK", flush=True)


def main():
    with tempfile.TemporaryDirectory(prefix="tidal installation ") as folder:
        base = Path(folder).resolve()
        sdk = base / "SDK 日本語"
        stage(sdk)
        paths = [sdk, *sdk.rglob("*")]
        try:
            for path in paths:
                path.chmod(0o555 if path.is_dir() else 0o444)
            for executable in ([True, False] if os.name != "nt" else [False]):
                (sdk / "tidal").chmod(0o555 if executable else 0o444)
                exercise(base, sdk, executable)
                assert set(sdk.rglob("*")) == set(paths[1:])
        finally:
            for path in paths:
                path.chmod(0o700 if path.is_dir() else 0o600)


if __name__ == "__main__":
    main()
