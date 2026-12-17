"""Link a local SDK into a user-selected command directory."""
import os
from pathlib import Path
import shlex
import shutil
import sys

from doctor import ROOT

WINDOWS = sys.platform == "win32"


def add_parser(commands):
    parser = commands.add_parser("install-cli", help="put this SDK's launcher in a user bin directory",
                                 description="Install a launcher pointing to this SDK. Keep the SDK in place. "
                                             "No downloads, PATH edits or overwrites.")
    default = r"%LOCALAPPDATA%\TidalKit\bin" if WINDOWS else "~/.local/bin"
    parser.add_argument("--bin-dir", type=Path, metavar="DIR",
                        help=f"launcher directory (default {default.replace('%', '%%')})")


def default_bin():
    if WINDOWS:
        local = os.environ.get("LOCALAPPDATA")
        return (Path(local) if local else Path.home() / "AppData/Local") / "TidalKit/bin"
    return Path.home() / ".local/bin"


def bootstrap(source):
    # A ZIP extractor can drop the execute bit on the SDK's launcher.
    return ("#!/usr/bin/env python3\n"
            "import os, runpy\n"
            "os.environ['TIDAL_SDK_LAUNCHER'] = 'tidal'\n"
            f"runpy.run_path({ascii(str(source))}, run_name='__main__')\n").encode("ascii")


def write(path, data, created):
    if not path.is_symlink() and path.is_file() and path.stat().st_size == len(data) and path.read_bytes() == data:
        return
    with path.open("xb") as stream:
        created.append(path)
        stream.write(data)


def install(directory):
    source = ROOT / "tidal"
    directory = (directory or default_bin()).expanduser().resolve()
    directory.mkdir(parents=True, exist_ok=True)
    command = directory / ("tidal.cmd" if WINDOWS else "tidal")
    created = []
    try:
        if WINDOWS:
            # Leave Unicode SDK paths out of cmd's code page. Use a sibling
            # Python file so no symlink privileges or admin rights are needed.
            write(directory / "tidal-launch.py", bootstrap(source), created)
            write(command, b'@echo off\r\nsetlocal DisableDelayedExpansion\r\npython -I -B "%~dp0tidal-launch.py" %*\r\n', created)
        elif os.access(source, os.X_OK):
            if not (command.is_symlink() and command.resolve() == source):
                command.symlink_to(source)
        else:
            write(command, bootstrap(source), created)
            if created:
                command.chmod(0o755)
    except BaseException as exc:
        for path in reversed(created):
            path.unlink()
        if isinstance(exc, FileExistsError):
            raise ValueError(f"Launcher path already in use: {exc.filename}. Choose another --bin-dir.") from exc
        raise
    message = f"Installed {command} for {source}\n"
    found = shutil.which("tidal")
    if not found or not command.samefile(found):
        if found:
            message += f"PATH currently selects {found}.\n"
        message += "Put the launcher first on PATH for this " + ("PowerShell" if WINDOWS else "shell") + " session:\n"
        if WINDOWS:
            message += "  $env:Path = '" + str(directory).replace("'", "''") + ";' + $env:Path\n"
        else:
            message += '  export PATH=' + shlex.quote(str(directory)) + ':"$PATH"\n'
    return message + "Check with tidal --version, then run tidal new my-app in your workspace.\n"
