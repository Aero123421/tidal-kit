"""Stage a publishable Cargo crate or a versioned Go module without publishing."""
import argparse
import os
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
from new import write_project
from portable_deps import portable_files
from versions import read_version, sdk_version

MODULE = "github.com/Aero123421/tidal-kit/bindings/go/v2"


def registry_files(lang, dist=ROOT / "dist"):
    files = portable_files(lang, dist)
    version = sdk_version()
    if lang == "rust":
        if read_version("bindings/rust/Cargo.toml", r'^version = "([^"]+)"') != version:
            raise ValueError("Cargo version differs from the SDK")
        # Only the generated source has all four libraries. Keep the checkout
        # unpublishable to prevent accidentally shipping a bare FFI binding.
        block = b"\npublish = false\n"
        if files["Cargo.toml"].count(block) != 1:
            raise ValueError("Expected the source crate's publish guard")
        files["Cargo.toml"] = files["Cargo.toml"].replace(block, b"\n")
        setup = f"""Use Rust 1.74+ with a native linker (MSVC on Windows).

```sh
cargo add tidal-kit@{version}
```

Import `tidal_kit`. Add the dependency feature `pixels` for pixel drawing."""
    else:
        if read_version("bindings/go/go.mod", r"^module (\S+)$") != MODULE:
            raise ValueError("Unexpected Go module path")
        setup = f"""Use Go 1.20+ with cgo and a C compiler (MinGW-w64 on Windows).

```sh
go get {MODULE}@v{version}
```

Import `"{MODULE}"` as `tidal`. Use
`go build -tags tidal_pixels ./...` for pixel drawing. If you vendor
dependencies, run `go mod vendor` after adding the import or upgrading."""
    files["README.md"] = f"""# Tidal Kit {version}

Build interactive terminal applications with a bundled static runtime.

{setup}

The package includes Linux x64 and arm64, macOS 13+ arm64 and Windows x64
libraries. Builds select the target automatically. Consumers need no Zig,
SDK paths or Tidal shared libraries.

[Examples and API guide](https://github.com/Aero123421/tidal-kit/blob/v{version}/bindings/{lang}/README.md)

Keep LICENSE and NOTICE with distributed applications. Include
LICENSE-Inter.txt when redistributing the embedded font.
""".encode()
    return files


def go_tree(revision, files):
    """Replace only bindings/go in a detached tree. Never move a Git ref."""
    with TemporaryDirectory() as temp:
        env = dict(os.environ, GIT_INDEX_FILE=str(Path(temp) / "index"))

        def git(*args, data=None):
            return subprocess.check_output(["git", *args], cwd=ROOT, env=env, input=data).strip()

        commit = git("rev-parse", "--verify", "--end-of-options", revision + "^{commit}")
        if commit != git("rev-parse", "HEAD"):
            raise ValueError("Check out the requested release commit first")
        git("read-tree", commit)
        git("rm", "--cached", "-qr", "--", "bindings/go")
        entries = []
        for name, data in sorted(files.items()):
            oid = git("hash-object", "-w", "--stdin", data=data)
            entries.append(b"100644 " + oid + b"\tbindings/go/" + name.encode() + b"\0")
        git("update-index", "-z", "--index-info", data=b"".join(entries))
        return git("write-tree").decode("ascii")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("language", choices=("rust", "go"))
    parser.add_argument("directory", type=Path, help="new staging directory")
    parser.add_argument("--dist", type=Path, default=ROOT / "dist")
    parser.add_argument("--go-tree", metavar="REV",
                        help="write a Git tree based on the checked-out revision and print its ID")
    args = parser.parse_args()
    if args.go_tree is not None and args.language != "go":
        parser.error("--go-tree requires go")
    try:
        files = registry_files(args.language, args.dist)
        write_project(args.directory, files)
        if args.go_tree is not None:
            print(go_tree(args.go_tree, files))
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"Cannot stage native registry package. {error}\n")


if __name__ == "__main__":
    main()
