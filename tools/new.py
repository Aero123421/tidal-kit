"""Create an offline Rust or Go app or library dependency from the local Tidal Kit SDK. Python 3.9+."""
import argparse
from hashlib import sha256
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
try:
    from doctor import BINDING_FILES, archive_names, native_files, require_file
    from verify import STATIC_TARGETS, host
    from versions import read_version, sdk_version
except ImportError as exc:
    raise SystemExit(f"Cannot load generator helper ({exc}). Restore the SDK tools directory.") from None

TEMPLATES = {
    "counter": "Press Enter or click to increment the counter. Esc quits.",
    "projects": "Type a filter, move with the arrows and press Enter to print a selection. Esc cancels.",
    "jobs": "Jump to the last of 100,000 jobs with End. Enter prints its ID. Esc cancels.",
    "compose": "Enter inserts a line. Ctrl+S submits the draft. Esc cancels.",
}


def library_guide(lang, target, version):
    core, pixels = archive_names(target)
    if lang == "rust":
        usage = """Use Rust 1.74+, Cargo and a native linker. In your app's `Cargo.toml`,
add the following under `[dependencies]`.

```toml
tidal-kit = { path = "third_party/tidal" }
```

The dependency selects static linking automatically. Unset `TIDAL_LIB_DIR` to use the bundled archive. From the **app root**,
run `cargo test --offline` and `cargo build --offline`. Use `cargo doc --offline`
to read the API in `target/doc/tidal_kit/index.html`.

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
updating the dependency. Keep `link.go` with the matching archive.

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

This package also includes [the pixel archive]({pixels})
and its [header](tidal_pixels.h). {"Enable the `pixels` Cargo feature." if lang == "rust" else "Build with `go build -tags tidal_pixels`."}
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
    archive = prefix / "lib" / archive_names(target)[0]
    if not archive.is_file():
        raise ValueError(f"Missing {archive}. Use the full SDK or run "
                         "zig build native-static -Doptimize=ReleaseSafe at the SDK root.")
    files = native_files(prefix, target)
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
    core, pixels = archive_names(target)
    constraint = {
        "linux-x64": "linux && amd64", "linux-arm64": "linux && arm64",
        "macos-arm64": "darwin && arm64", "windows-x64": "windows && amd64",
    }[target]
    return f"""//go:build cgo && {constraint}

// Code generated by Tidal Kit. DO NOT EDIT.
// {target} {core} SHA-256 {sha256(files[core]).hexdigest()}
// {target} {pixels} SHA-256 {sha256(files[pixels]).hexdigest()}

package tidal

/*
#cgo CFLAGS: -I{root}
#cgo LDFLAGS: -L{root} -ltidal_static
#cgo tidal_pixels LDFLAGS: -ltidal_pixels_static
*/
import "C"
""".encode()


def library_files(lang, prefix, target):
    """Keep all build inputs in the module, including after go mod vendor."""
    files = dependency_files(lang, prefix, target)
    if lang == "rust":
        files["tidal-target.txt"] = (target + "\n").encode("ascii")
    else:
        files["link.go"] = go_link(files, target)
    files["README.md"] = library_guide(lang, target, sdk_version())
    keep = "".join(f"!/{name}\n" for name in archive_names(target))
    files[".gitignore"] = (keep + ("/target/\n" if lang == "rust" else "")).encode()
    return files


def starter_files(lang, template, target, prefix):
    version = sdk_version()
    binding = ROOT / "bindings" / lang
    dependency = library_files(lang, prefix, target)
    files = {
        "sdk/LICENSE": (ROOT / "LICENSE").read_bytes(),
        "sdk/NOTICE": (ROOT / "NOTICE").read_bytes(),
        "skills/tidal-kit/SKILL.md": (ROOT / "skills/tidal-kit/SKILL.md").read_bytes(),
    }
    files.update({f"sdk/bindings/{lang}/{name}": data for name, data in dependency.items()})
    if lang == "rust":
        files["Cargo.toml"] = b"""[package]
name = "tidal-app"
version = "0.1.0"
edition = "2021"
rust-version = "1.74"
publish = false

[dependencies]
tidal-kit = { path = "sdk/bindings/rust", features = ["static"] }
"""
        entry = "src/main.rs"
        files[entry] = (binding / f"examples/{template}.rs").read_bytes()
        files[".gitignore"] = b"/target/\n"
        commands = ("cargo test --offline", "cargo run --offline")
        snapshot = " -- --snapshot"
        requires = "Rust 1.74 or later with Cargo and a native linker"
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
        files[".gitignore"] = b"/tidalapp\n/tidalapp.exe\n"
        commands = ("go test ./...", "go run .")
        snapshot = " --snapshot"
        requires = "Go 1.20 or later with cgo enabled and a C compiler"
    if target == "windows-x64":
        requires += " (MSVC x64 and Windows SDK)" if lang == "rust" else " (MinGW-w64 x64)"
    usage = ("Browse the API with `cargo doc --offline --open`." if lang == "rust" else
             "Run `go mod vendor` from the app root to vendor the binding, header and archive. "
             "Repeat after upgrading. Test the copy with `go test -mod=vendor ./...`.")
    files[f"sdk/bindings/{lang}/README.md"] = f"""# Tidal Kit {version} for {lang.title()}

This dependency powers the [{template.title()} app](../../../README.md).
Run `{commands[0]}` from the app root. {usage}

Keep both archives and headers for `{target}` with these sources.
The [pixel renderer](tidal_pixels.h) is optional. When you enable it,
retain the [Inter font license](LICENSE-Inter.txt).
""".encode()
    preview = "" if template == "counter" else f"\nFor a plain-text preview run `{commands[1]}{snapshot}`.\n"
    if template == "jobs":
        preview += (f"To preview your own UTF-8 rows (tab-separated ID, name and status, no header), "
                    f"run `{commands[1]}{snapshot} --tsv < jobs.tsv`.\n")
    files["README.md"] = f"""# {template.title()}

Use {requires} on `{target}`. Start in this directory. If you set\n`TIDAL_LIB_DIR` for another SDK, unset it before building.

```sh
{commands[0]}
{commands[1]}
```

{TEMPLATES[template]}
{preview}
Edit [`{entry}`]({entry}) and its tests. Keep `sdk/` with the sources.
It contains Tidal Kit {version}, a static library for `{target}` and the
[license](sdk/LICENSE) and [notices](sdk/NOTICE). The generated project
selects the bundled static library automatically.
The built executable can run separately on a compatible host.
See the [coding skill](skills/tidal-kit/SKILL.md) for development guidance.
""".encode()
    return files, commands


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("language", choices=("rust", "go"))
    parser.add_argument("directory", type=Path, help="new directory with an existing parent")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--template", choices=TEMPLATES, help="create an app (default counter)")
    mode.add_argument("--library", action="store_true", help="create a movable dependency for an existing app")
    parser.add_argument("--target", choices=STATIC_TARGETS, help="include this target's archive, default to host")
    parser.add_argument("--prefix", type=Path, help="native build directory with include/ and lib/")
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
            raise ValueError("This host has no static SDK. Use --target for a supported distribution.")
        prefix = args.prefix or ROOT / "dist" / target
        if not args.prefix and target == native and not (prefix / "lib" / archive_names(target)[0]).is_file():
            prefix = ROOT / "zig-out"
        if args.library:
            files = library_files(args.language, prefix, target)
        else:
            template = args.template or "counter"
            files, commands = starter_files(args.language, template, target, prefix)
        args.directory.mkdir()
        for name, data in files.items():
            path = args.directory / name
            path.parent.mkdir(parents=True, exist_ok=True)
            with path.open("xb") as output:
                output.write(data)
    except (ValueError, OSError) as error:
        parser.exit(1, f"Cannot create project. {error}\n")
    if args.library:
        print(f"Created {args.language} dependency for {target}. See {args.directory / 'README.md'} for setup.")
        return
    print(f"Created {template} for {target}. In {args.directory} run")
    for command in commands:
        print(f"  {command}")


if __name__ == "__main__":
    main()
