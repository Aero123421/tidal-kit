"""Generate starter files once per SDK with the canonical Zig generator."""
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

from doctor import ROOT, TEMPLATES
from versions import sdk_version
from zig_command import zig_command
from zig_package import source_files

FOLDER = Path("dist/starters/zig")
FILES = (".gitignore", "README.md", "build.zig", "build.zig.zon", "main.zig")


def generate():
    """Refuse to package divergent generator and dependency source sets."""
    result = {}
    with TemporaryDirectory(prefix="tidal starters ") as temp:
        program = Path(temp) / ("new.exe" if sys.platform == "win32" else "new")
        subprocess.run([*zig_command(), "build-exe", "tools/new.zig", "-femit-bin=" + str(program)],
                       cwd=ROOT, check=True)
        sources = source_files(sdk_version())
        for template in TEMPLATES["zig"]:
            app = Path(temp) / template
            run = subprocess.run([program, app, "--template", template], cwd=ROOT, stderr=subprocess.PIPE)
            if run.returncode:
                raise ValueError(run.stderr.decode("utf-8", errors="replace"))
            dependency = app / "vendor/tidal"
            actual = {p.relative_to(dependency).as_posix(): p.read_bytes()
                      for p in dependency.rglob("*") if p.is_file()}
            if actual != sources:
                raise ValueError(f"Zig dependency differs from the {template} starter")
            if {p.name for p in app.iterdir()} != {"vendor", *FILES}:
                raise ValueError(f"Unexpected top-level files in {template}")
            for name in FILES:
                result[FOLDER / template / name] = (app / name).read_bytes()
    return result


def materialize(dest, template):
    """Copy only the requested starter and a single local SDK dependency."""
    from new import write_project
    files = {}
    for name in FILES:
        source = ROOT / FOLDER / template / name
        if source.is_symlink() or not source.is_file():
            raise ValueError(f"Missing Zig starter file {source}. Restore the SDK.")
        files[name] = source.read_bytes()
    files.update({"vendor/tidal/" + name: data for name, data in source_files(sdk_version()).items()})
    write_project(dest, files)
