"""Create an offline Rust, Go, C or Python app or library dependency from the local Tidal Kit SDK. Python 3.9+."""
import argparse
from contextlib import ExitStack, suppress
from hashlib import sha256
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
try:
    from doctor import (BINDING_FILES, SNAPSHOT_COMMANDS, TEMPLATES as SUPPORTED, app_command, archive_names, c_commands,
                        python_commands, require_file, starter_inputs)
    from native_artifacts import TARGETS as LIBRARIES
    from verify import STATIC_TARGETS, host
    from versions import python_binding_version, read_version, sdk_version
except ImportError as exc:
    raise SystemExit(f"Cannot load generator helper ({exc}). Restore the SDK tools directory.") from None

TEMPLATES = {
    "counter": "Press Enter or click to increment the counter. Esc quits.",
    "projects": "Type a filter, move with the arrows and press Enter to print a selection. Esc cancels.",
    "queue": "Filter with gallery and press Enter. Tab to Release and press Enter to change the simulated print job. Esc backs out.",
    "snippets": "Type meeting and press Enter to insert a snippet. Ctrl+U resets the filter. Edit the draft and press Ctrl+S to print it. Esc cancels.",
    "jobs": "Jump to the last of 100,000 jobs with End. Enter prints its ID. Esc cancels.",
    "compose": "Enter inserts a line. Ctrl+S submits the draft. Esc cancels.",
}


def first_change(lang, template, entry):
    """Give the reader a visible edit that works with the bundled screen tests."""
    changes = {
        "counter": ("カウント", "Attempts", "counter label"),
        "queue": ("Night bus maps", "Night rail map", "first print job"),
        "snippets": ("Project update", "Daily update", "first snippet"),
        "projects": ("Build pipeline", "Build website", "first project"),
        "jobs": ("Build API", "Build CLI", "first sample job"),
        "compose": ("Release notes", "Field notes", "first line of the sample draft"),
    }
    old, new, label = changes[template]
    note = ""
    if template == "counter":
        if lang == "c":
            old, new = "Count", "Score"
            note = " Change only the text inside quotes. Both labels use five bytes."
        else:
            note = " Both labels occupy eight columns, so the same narrow layouts still fit."
    files = f"[`{entry}`]({entry})"
    if template in ("counter", "queue", "jobs") or (template == "compose" and lang == "go"):
        if lang == "rust":
            files += " (including the tests in the same file)"
        else:
            test = "main_test.go" if lang == "go" else "test_" + entry
            files += f" and the matching screen checks in [`{test}`]({test})"
    return f"""## Make a first change

Change the {label} from `{old}` to `{new}` in {files}.{note}
Repeat the test and preview commands above. Look for `{new}` in the
`--snapshot` output."""


def library_guide(lang, target, version):
    archives = archive_names(target)
    core = archives[0]
    pixel_input = (f"The binding links [the pixel archive]({archives[1]}) alongside the core."
                   if len(archives) > 1 else "Windows keeps the pixel renderer in a separate object in the same archive.")
    if lang == "rust":
        usage = """Use Rust 1.74+, Cargo and a native linker. In your app's `Cargo.toml`,
add the following under `[dependencies]`.

```toml
tidal-kit = { path = "third_party/tidal" }
```

The dependency selects static linking automatically. Unset `TIDAL_LIB_DIR` to use the bundled archive. From the **app root**,
run `cargo test --offline` and `cargo build --offline`. Use `cargo doc --offline`
to read the API in `target/doc/tidal_kit/index.html`.

To check a package for offline redistribution, run `cargo package --offline --features pixels`
inside the generated library directory, outside another Cargo workspace. Cargo
builds the extracted crate with the bundled static libraries. It is specific to this
target. The crate is unpublished. For an application with a path dependency,
distribute its executable or include the library directory with its source.

## Check the result

In a new binary project, put this in `src/main.rs`. Run `cargo run --offline`
from the app root. It prints `海 v2` in an eight-column row without a terminal.

```rust
use tidal_kit::{Style, Tidal};

fn main() -> tidal_kit::Result<()> {
    let mut screen = Tidal::new(8, 1)?;
    screen.text(1, 0, "海 v2", Style::default())?;
    print!("{}", screen.snapshot()?);
    Ok(())
}
```"""
    else:
        module = read_version("bindings/go/go.mod", r"^module (\S+)$")
        usage = f"""Use Go 1.20+ with cgo enabled and a C compiler. Add these lines
to your app's `go.mod`.

```go
require {module} v{version}
replace {module} => ./third_party/tidal
```

The bundled library links statically by default. From the **app root**,
run `go test ./...` and `go build ./...`. Use `go doc {module}` to read the API.
If you use `go mod vendor`, run it again after adding the import or
updating the dependency. Commit the whole vendor tree including
`vendor/modules.txt`, or regenerate it after checkout.
Keep `link.go` with the matching archive.
Use a relative path without spaces after `=>`. Parent directories outside
the replacement path can contain spaces.

## Check the result

In a new module, put this in `main.go`. Run `go run .`
from the app root. It prints `海 v2` in an eight-column row without a terminal.

```go
package main

import (
    "fmt"

    "{module}"
)

func main() {{
    screen, err := tidal.New(8, 1)
    if err != nil {{
        panic(err)
    }}
    defer screen.Close()
    if _, err := screen.Text(1, 0, "海 v2", tidal.Style{{}}); err != nil {{
        panic(err)
    }}
    row, err := screen.Snapshot()
    if err != nil {{
        panic(err)
    }}
    fmt.Print(row)
}}
```"""
    if target == "windows-x64":
        prerequisite = "the MSVC x64 toolchain and Windows SDK" if lang == "rust" else "a MinGW-w64 x64 C compiler with cgo"
        usage = f"Windows preview. Install {prerequisite}. The shell examples assume Git Bash.\n\n" + usage
    elif target == "macos-arm64":
        usage = "The prebuilt SDK targets Apple Silicon on macOS 13 or later.\n\n" + usage
    return f"""# Tidal Kit {version} for {lang.title()} on {target}

Keep this directory together. The [archive]({core}) and
[header](tidal.h) are build inputs. Commit them with the binding and
redistribute the [license](LICENSE) and [notices](NOTICE) with your binary.
The example assumes this directory is `third_party/tidal` in your app.
If you have the separate archive, place it in the app root and unpack it
into a new directory. Skip this step for an existing `--library` directory.

```sh
mkdir -p third_party
mkdir third_party/tidal &&
    tar -xzf tidal-kit-{lang}-{version}-{target}.tar.gz --strip-components=1 -C third_party/tidal
```

{usage}

## Optional pixel graphics

{"Enable the `pixels` Cargo feature." if lang == "rust" else "Build with `go build -tags tidal_pixels`."}
{pixel_input} Keep the [pixel header](tidal_pixels.h) with the binding.
Only applications that use the pixel renderer need to redistribute the
[Inter font license](LICENSE-Inter.txt). You can draw raw RGB into ordinary
terminal cells without enabling the pixel renderer.

## Update

Unpack the matching {lang.title()} archive into a new directory
or generate one from the full SDK. Update the dependency path and version,
then rebuild and test. With the full SDK, run the following command.

```sh
python3 /path/to/tidal-kit/tools/new.py {lang} third_party/tidal-next --library --target {target}
```
""".encode()


def dependency_files(lang, prefix, target):
    files, _ = starter_inputs(lang, prefix, target)
    binding = ROOT / "bindings" / lang
    # Only write a destination after every input has been read successfully.
    files.update({name: require_file(binding / name).read_bytes() for name in BINDING_FILES[lang]})
    files["LICENSE-Inter.txt"] = require_file(ROOT / "src/fonts/LICENSE-Inter.txt").read_bytes()
    if lang == "rust":
        # Cargo.toml declares this example with required-features = ["pixels"].
        files["examples/pixels.rs"] = require_file(binding / "examples/pixels.rs").read_bytes()
    return files


def go_link(files, target):
    # Go caches cgo output without tracking external libraries. Include the
    # archive digest so the next generated dependency also changes Go inputs.
    root = "${SRCDIR}"
    digests = "\n".join(f"// {target} {name} SHA-256 {sha256(files[name]).hexdigest()}"
                       for name in archive_names(target))
    constraint = {
        "linux-x64": "linux && amd64", "linux-arm64": "linux && arm64",
        "macos-arm64": "darwin && arm64", "windows-x64": "windows && amd64",
    }[target]
    return f"""//go:build cgo && {constraint}

// Code generated by Tidal Kit. DO NOT EDIT.
{digests}

package tidal

/*
#cgo CFLAGS: -I{root}
#cgo LDFLAGS: -L{root} -ltidal_static
#cgo !windows,tidal_pixels LDFLAGS: -ltidal_pixels_static
#cgo windows LDFLAGS: -lntdll
*/
import "C"
""".encode()


def keep_inputs(names, *, optional_dirs=()):
    """Keep exactly these generated files even under a parent's Git ignore rules."""
    paths = set(names) | {".gitignore"}
    # Git skips ignored directories before it sees any rules inside them.
    parents = {p.as_posix() + "/" for name in paths for p in Path(name).parents if p != Path(".")}
    return "".join(f"!/{name}\n" for name in sorted(paths | parents) if name not in optional_dirs).encode()


def portable_library(lang, prefix, target):
    """C headers and archives or a Python package with adjacent shared libraries."""
    version = python_binding_version(ROOT) if lang == "python" else sdk_version()
    notices = {name: require_file(ROOT / name).read_bytes() for name in ("LICENSE", "NOTICE")}
    notices["LICENSE-Inter.txt"] = require_file(ROOT / "src/fonts/LICENSE-Inter.txt").read_bytes()
    if lang == "python":
        files, tag = starter_inputs(lang, prefix, target)
        files["tidal/__init__.py"] = (ROOT / "bindings/python/tidal.py").read_bytes()
        files["tidal/py.typed"] = b""
        files.update({f"tidal/{name}": data for name, data in notices.items()})
        # This directory can also be copied into an existing Python project.
        package = keep_inputs(name.removeprefix("tidal/") for name in files)
        files["tidal/.gitignore"] = package + b"__pycache__/\n"
        files[".gitignore"] = b"!/tidal/\n__pycache__/\n"
        description = f"""Copy the [tidal package](tidal/__init__.py) including its `.gitignore`
beside your program. Import it with `from tidal import App, TestScreen`.
Python 3.9+ can run it offline. The native libraries match `{tag}`.
Keep `py.typed` for type discovery in editors and static checks.
`PixelSurface` loads the separate drawing library on first use.
To update, replace the whole `tidal` folder with the one for your target."""
    else:
        dependency, _ = starter_inputs(lang, prefix, target)
        files = {("include/" if name.endswith(".h") else "lib/") + name: data
                 for name, data in dependency.items()}
        files.update(notices)
        archives = archive_names(target)
        files[".gitignore"] = keep_inputs([*files, "README.md"])
        description = f"""Add `include` to the compiler search path and link [the core archive](lib/{archives[0]}).
[tidal_app.h](include/tidal_app.h) supplies a callback loop over [tidal.h](include/tidal.h).
For raster drawing, also include [tidal_pixels.h](include/tidal_pixels.h)."""
        if target == "windows-x64":
            description += """
The same archive holds the pixel renderer in a separate object.
On Windows x64, link `kernel32.lib ntdll.lib` after `tidal_static.lib` in
MSVC. With MinGW-w64 GCC, put `-lntdll` after the archive."""
        else:
            description += f"""
Link [the pixel archive](lib/{archives[1]}) when using the raster API."""
        description += "\nKeep the headers and libraries together when replacing the SDK."
    files["README.md"] = f"""# Tidal Kit {version} for {target}

{description}

Keep the license and notices with redistributed copies.
""".encode()
    return files


def portable_starter(lang, template, target, prefix):
    dep = portable_library(lang, prefix, target)
    if lang == "python":
        commands = python_commands(target, template)
        entry = template + ".py"
        test = "test_" + entry
        files = dep
        library = "tidal/__init__.py"
        for name in (entry, test):
            files[name] = require_file(ROOT / "bindings/python" / name).read_bytes()
        files[".gitignore"] += keep_inputs([entry, test]) + b"/dist/\n"
        usage = f"""Use Python 3.9+. The [local package]({library}) includes native libraries
for {target}. Run the [screen test]({test}) without a terminal, print a
snapshot, then open the interactive app. Python uses the local `tidal` folder.
Keep it beside the program when moving this project."""
    else:
        commands = c_commands(target, template)
        entry = template + ".c"
        test = "test_" + entry
        files = {"sdk/" + name: data for name, data in dep.items()}
        for name in (entry, test):
            files[name] = require_file(ROOT / "examples" / name).read_bytes()
        outputs = "".join(f"/{name}\n/{name}.exe\n/{name}.obj\n" for name in (template, "test_" + template))
        files[".gitignore"] = keep_inputs([entry, test, "sdk/.gitignore"]) + outputs.encode() + b"/dist/\n"
        compiler = ("a Visual Studio x64 Developer Command Prompt with C11 and the Windows SDK"
                    if target == "windows-x64" else "a C11 compiler and the system linker")
        usage = f"""Use {compiler} with the [bundled SDK](sdk/README.md) for {target}.
Compile the [screen test]({test}) on its own. It includes [{entry}]({entry})
and runs its `tidal_program` on a `tidal_test_screen`. Feed bytes or send a
key, then call `tidal_test_step` to advance the clock and draw. A passing
test exits silently. Build the app separately and check the preview before
opening it in a terminal. Both executables link Tidal statically."""
    files["skills/tidal-kit/SKILL.md"] = require_file(ROOT / "skills/tidal-kit/SKILL.md").read_bytes()
    block = "bat" if target == "windows-x64" else "sh"
    steps = "\n".join(commands)
    files["README.md"] = f"""# {template.title()}

{usage}

```{block}
{steps}
```

{TEMPLATES[template]}

{first_change(lang, template, entry)}

See the [coding skill](skills/tidal-kit/SKILL.md) for API guidance.
Keep the license and notices with redistributed copies.
""".encode()
    return files, commands


def write_project(destination, files):
    """Use exclusive writes and roll back only files this invocation created."""
    with ExitStack() as rollback:
        destination.mkdir()
        rollback.callback(remove_created, destination, True)
        directories = {destination}
        for name, data in files.items():
            path = destination / name
            parent = destination
            for component in Path(name).parts[:-1]:
                parent /= component
                if parent not in directories:
                    parent.mkdir()
                    directories.add(parent)
                    rollback.callback(remove_created, parent, True)
            with path.open("xb") as output:
                rollback.callback(remove_created, path, False)
                output.write(data)
        rollback.pop_all()


def remove_created(path, directory):
    # Leave directories containing unrelated files intact on an interrupted write.
    with suppress(OSError):
        if directory:
            path.rmdir()
        else:
            path.unlink()


def library_files(lang, prefix, target):
    """Keep all build inputs in the module, including after go mod vendor."""
    if lang in ("c", "python"):
        return portable_library(lang, prefix, target)
    files = dependency_files(lang, prefix, target)
    if lang == "rust":
        files["tidal-target.txt"] = (target + "\n").encode("ascii")
    else:
        files["link.go"] = go_link(files, target)
    files["README.md"] = library_guide(lang, target, sdk_version())
    files[".gitignore"] = keep_inputs(files) + (b"/target/\n" if lang == "rust" else b"")
    return files


def starter_files(lang, template, target, prefix, *, portable=False):
    if template not in SUPPORTED[lang]:
        raise ValueError(f"Choose a {lang} template from {', '.join(SUPPORTED[lang])}.")
    if lang in ("c", "python"):
        return portable_starter(lang, template, target, prefix)
    version = sdk_version()
    binding = ROOT / "bindings" / lang
    if portable:
        from portable_deps import portable_files
        dependency = portable_files(lang)
    else:
        dependency = library_files(lang, prefix, target)
    files = {
        "sdk/LICENSE": (ROOT / "LICENSE").read_bytes(),
        "sdk/NOTICE": (ROOT / "NOTICE").read_bytes(),
        "skills/tidal-kit/SKILL.md": (ROOT / "skills/tidal-kit/SKILL.md").read_bytes(),
    }
    nested = [f"sdk/bindings/{lang}/.gitignore"]
    if lang == "rust":
        files["Cargo.toml"] = b"""[package]
name = "tidal-app"
version = "0.1.0"
edition = "2021"
rust-version = "1.74"
publish = false

[workspace]

[dependencies]
tidal-kit = { path = "sdk/bindings/rust", features = ["static"] }
"""
        entry = "src/main.rs"
        files[entry] = (binding / f"examples/{template}.rs").read_bytes()
        ignore = b"/target/\n"
        commands = ("cargo test --offline", SNAPSHOT_COMMANDS[lang], "cargo run --offline")
        requires = "Rust 1.74 or later with Cargo and a native linker"
        workspace = ("This app has its own `[workspace]` table. If a parent workspace includes this path "
                     "through a pattern such as `members = [\"tools/*\"]`, add the app's relative path to "
                     "the parent's `workspace.exclude` list. To join the parent, remove the app's "
                     "`[workspace]` line and make sure the parent includes the app in `workspace.members`.")
        usage = "Browse the API with `cargo doc --offline --open`."
    else:
        module = read_version("bindings/go/go.mod", r"^module (\S+)$")
        files["go.mod"] = f"""module example.com/tidalapp

go 1.20

require {module} v{version}

replace {module} => ./sdk/bindings/go
""".encode()
        entry = "main.go"
        for name in (entry, "main_test.go"):
            files[name] = (binding / "cmd" / template / name).read_bytes()
        # Keep vendor metadata and source together if Git tracks vendor/ at all.
        nested.extend(["vendor/modules.txt", f"vendor/{module}/.gitignore"])
        ignore = b"/tidalapp\n/tidalapp.exe\n"
        commands = tuple(app_command(lang, target, cmd)
                         for cmd in ("go test ./...", SNAPSHOT_COMMANDS[lang], "go run ."))
        requires = "Go 1.20 or later with cgo enabled and a C compiler"
        workspace = ("Each command sets `GOWORK=off` for that process so this app runs independently of a parent "
                     "`go.work`. To join the parent workspace, run `go work use .` here, "
                     "then use plain `go test ./...` and `go run .`. If another module replaces Tidal Kit "
                     "with a different directory, choose one shared SDK in the parent `go.work` with a "
                     "`replace` directive or keep using `GOWORK=off`.")
        usage = (f"Run `{app_command(lang, target, 'go mod vendor')}` from the app root "
                 "to vendor the binding, header and archive. "
                 "Repeat after upgrading or after checkout if Git ignores `vendor/`. "
                 f"Test the copy with `{app_command(lang, target, 'go test -mod=vendor ./...')}`.")
    if target == "windows-x64":
        requires += " (MSVC x64 and Windows SDK)" if lang == "rust" else " (MinGW-w64 x64)"
    platforms = "Linux x64/arm64, macOS arm64 and Windows x64" if portable else f"`{target}`"
    dependency["README.md"] = f"""# Tidal Kit {version} for {lang.title()}

This dependency powers the {template.title()} app.
Run `{commands[0]}` from the app root. {usage}

Keep the static libraries and headers for {platforms} with these sources.
The [pixel renderer](tidal_pixels.h) is optional. When you enable it,
retain the [Inter font license](LICENSE-Inter.txt).
""".encode()
    preview = ""
    if template == "jobs":
        command = app_command(lang, target, f"{SNAPSHOT_COMMANDS[lang]} --tsv < jobs.tsv")
        preview = ("\nTo preview your own UTF-8 rows (tab-separated ID, name and status, no header), "
                   f"run `{command}`.\n")
    setup = " If you set `TIDAL_LIB_DIR` for another SDK, unset it before building." if lang == "rust" else ""
    files["README.md"] = f"""# {template.title()}

Use {requires} on `{target}`. Start in this directory.{setup}
Run the tests and print a plain preview without opening a terminal.

```sh
{commands[0]}
{commands[1]}
```

Run `{commands[2]}` in a terminal to interact. {TEMPLATES[template]}
{preview}
{workspace}

{first_change(lang, template, entry)}

## Move the project

Keep `sdk/` with the sources.
It contains [Tidal Kit {version}](sdk/bindings/{lang}/README.md), static libraries for {platforms} and the
[license](sdk/LICENSE) and [notices](sdk/NOTICE). The generated project
selects the bundled static library automatically.
The built executable can run separately on a compatible host.
See the [coding skill](skills/tidal-kit/SKILL.md) for development guidance.
""".encode()
    files[".gitignore"] = keep_inputs([*files, *nested], optional_dirs=("vendor/",)) + ignore + b"/dist/\n"
    files.update({f"sdk/bindings/{lang}/{name}": data for name, data in dependency.items()})
    return files, commands


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("language", choices=("rust", "go", "c", "python"))
    parser.add_argument("directory", type=Path, help="new directory with an existing parent")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--template", choices=TEMPLATES, help="create an app (default counter)")
    mode.add_argument("--library", action="store_true", help="create a movable dependency for an existing app")
    parser.add_argument("--target", choices=STATIC_TARGETS, help="select native libraries, default to host")
    parser.add_argument("--prefix", type=Path, help="native build directory, e.g. zig-out")
    args = parser.parse_args()
    try:
        if args.directory.exists() or args.directory.is_symlink():
            raise ValueError(f"Destination already exists: {args.directory}")
        if not args.directory.parent.is_dir():
            raise ValueError(f"Missing parent directory: {args.directory.parent}")
        # Preparing another platform's sources doesn't require a supported
        # local host. Only a known host build may fall back to zig-out.
        try:
            native = host()[0]
        except ValueError:
            native = None
        target = args.target or native
        if target not in STATIC_TARGETS:
            raise ValueError("This host has no native SDK. Use --target for a supported distribution.")
        prefix = args.prefix.absolute() if args.prefix else ROOT / "dist" / target
        primary = LIBRARIES[target] if args.language == "python" else Path("lib") / archive_names(target)[0]
        if not args.prefix and target == native and not (prefix / primary).is_file():
            prefix = ROOT / "zig-out"
        if args.library:
            files = library_files(args.language, prefix, target)
        else:
            template = args.template or "counter"
            files, commands = starter_files(args.language, template, target, prefix)
        write_project(args.directory, files)
    except (ValueError, OSError) as error:
        parser.exit(1, f"Cannot create project. {error}\n")
    if args.library:
        print(f"Created {args.language} dependency for {target}. See {args.directory / 'README.md'} for setup.")
        return
    print(f"Created {template} for {target}. In {args.directory} run")
    for command in commands:
        print(f"  {command}")


if __name__ == "__main__":
    # A Windows pipe can default to a legacy code page even for a Unicode
    # directory. Reporting the path must not fail after creating the project.
    sys.stdout.reconfigure(encoding="utf-8", errors="backslashreplace")
    main()
