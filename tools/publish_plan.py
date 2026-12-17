"""Read-only preflight for the release workflow. Never upload or modify a registry."""
import argparse
from base64 import b64encode
from hashlib import sha512
import json
from pathlib import Path
import re
import sys
from urllib.error import HTTPError
from urllib.request import Request, urlopen

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
from release_manifest import digest_file, verify_manifest
from versions import sdk_version

NPM = ("tidal-kit", "create-tidal-kit", "tidal-kit-react", "tidal-kit-solid")
TARGETS = {"linux-x64", "linux-arm64", "windows-x64", "macos-arm64"}


def candidate(directory, revision, pin=None):
    """Require a complete catalog for this source, including audited Linux wheels."""
    version = sdk_version()
    catalog = verify_manifest(directory, sha256=pin)
    if (not re.fullmatch("[a-f0-9]{40}", revision) or
            (catalog["version"], catalog["revision"]) != (version, revision)):
        raise ValueError("Release version or source revision does not match checkout")
    expected = {f"TidalKit-{version}.zip", f"tidal-{version}.tar.gz", "tidal-kit.zip", "install-tidal.py"}
    expected.update(f"{name}-{version}.tgz" for name in NPM)
    expected.update(f"tidal-kit-{kind}-{version}.tar.gz" for kind in ("site", "channels"))
    for binding in ("c", "rust", "go"):
        for target in TARGETS | ({"portable"} if binding != "c" else set()):
            expected.add(f"tidal-kit-{binding}-{version}-{target}.tar.gz")
    wheels = [item for item in catalog["artifacts"] if item["format"] == "whl"]
    if len(wheels) != 4 or {item["platform"] for item in wheels} != TARGETS:
        raise ValueError("Incomplete wheel matrix")
    for item in wheels:
        name = item["name"]
        if not name.startswith(f"tidal_kit-{version}-py3-none-") or (
                item["platform"].startswith("linux-") and "manylinux" not in name):
            raise ValueError(f"Unexpected wheel {name}")
        expected.add(name)
    actual = {item["name"] for item in catalog["artifacts"]}
    if actual != expected:
        raise ValueError(f"Unexpected release inventory: {sorted(actual ^ expected)}")
    return catalog


def lookup(url):
    try:
        with urlopen(Request(url, headers={"User-Agent": "Tidal-Kit-release (github.com/Aero123421/tidal-kit)"}),
                     timeout=30) as response:
            return json.load(response)
    except HTTPError as exc:
        if exc.code == 404:
            return None
        raise


def check_match(name, expected, actual):
    if not expected or actual != expected:
        raise ValueError(f"Published bytes differ for {name}. Stop and investigate, never overwrite.")


def pending(channel, directory, catalog, fetch=lookup):
    """List only absent files. Fail closed on partial, mismatched or malformed records."""
    version = catalog["version"]
    missing = []
    if channel == "npm":
        for name in NPM:
            filename = f"{name}-{version}.tgz"
            record = fetch(f"https://registry.npmjs.org/{name}/{version}")
            if record is None:
                missing.append(filename)
            else:
                integrity = b64encode(sha512((directory / filename).read_bytes()).digest()).decode()
                check_match(filename, "sha512-" + integrity, record["dist"]["integrity"])
    elif channel == "pypi":
        record = fetch(f"https://pypi.org/pypi/tidal-kit/{version}/json")
        urls = record["urls"] if record is not None else []
        published = {item["filename"]: item["digests"]["sha256"] for item in urls if not item["yanked"]}
        for item in catalog["artifacts"]:
            if item["format"] == "whl":
                name = item["name"]
                if name in published:
                    check_match(name, item["sha256"], published.pop(name))
                else:
                    missing.append(name)
        if published or len(urls) + len(missing) != 4:
            raise ValueError("Unexpected or yanked distribution on PyPI")
    return missing


def notes(directory):
    version = sdk_version()
    changes = (ROOT / "CHANGELOG.md").read_text(encoding="utf-8").split(f"## {version}\n", 1)[1].split("\n## ", 1)[0]
    url = f"https://github.com/Aero123421/tidal-kit/releases/download/v{version}"
    source = f"https://github.com/Aero123421/tidal-kit/blob/v{version}"
    # GitHub renders release notes outside the repository tree.
    changes = re.sub(r"\]\((?![a-z]+:|#)([^)]+)\)", lambda m: f"]({source}/{m[1]})", changes)
    changes = changes.replace("](#200)", f"]({source}/CHANGELOG.md#200)")
    return f"""[Full SDK]({url}/TidalKit-{version}.zip) · [English]({source}/README.md) · [日本語]({source}/README.ja.md) · [Install by language]({source}/docs/INSTALL.md)

Extract the SDK and run `python3 tidal new my-app` inside `tidal-kit` (Windows `python tidal new my-app`). Use Python 3.9+ and your language's toolchain.

SHA-256 of [SHA256SUMS]({url}/SHA256SUMS) is `{digest_file(directory / 'SHA256SUMS')}`.
[Verify these files]({source}/docs/RELEASE-INTEGRITY.md) before use.

{changes.strip()}"""


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("verify", "npm", "pypi", "notes"))
    parser.add_argument("directory", type=Path)
    parser.add_argument("--revision", required=True)
    parser.add_argument("--sha256")
    args = parser.parse_args()
    try:
        catalog = candidate(args.directory, args.revision, args.sha256)
        if args.action == "verify":
            print(digest_file(args.directory / "SHA256SUMS"))
        elif args.action == "notes":
            print(notes(args.directory))
        else:
            for name in pending(args.action, args.directory, catalog):
                print(name)
    except (ValueError, KeyError, OSError) as exc:
        parser.exit(1, f"Publication blocked: {exc}\n")


if __name__ == "__main__":
    main()
