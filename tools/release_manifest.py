"""Build and verify a flat Tidal Kit release. Python 3.9+, standard library only."""
import argparse
import hashlib
import json
from pathlib import Path
import re

INDEX = "release.json"
SBOM = "sbom.cdx.json"
SUMS = "SHA256SUMS"
CATALOG = {INDEX, SBOM, SUMS}
MAX_INDEX = 1024 * 1024
FORMATS = (".tar.gz", ".tgz", ".zip", ".whl")
WHEEL_TARGETS = {
    "linux_x86_64": "linux-x64",
    "linux_aarch64": "linux-arm64",
    "manylinux2014_x86_64.manylinux_2_17_x86_64": "linux-x64",
    "manylinux2014_aarch64.manylinux_2_17_aarch64": "linux-arm64",
    "win_amd64": "windows-x64",
}


def _label(value, field):
    if not isinstance(value, str) or not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9._+-]*", value):
        raise ValueError(f"invalid {field}: {value!r}")
    return value


def _files(directory):
    if directory.is_symlink() or not directory.is_dir():
        raise ValueError(f"expected a real directory: {directory}")
    names = set()
    folded = set()
    for path in directory.iterdir():
        name = _label(path.name, "filename")
        if path.is_symlink() or not path.is_file():
            raise ValueError(f"expected a regular file: {name}")
        if name.lower() in folded:
            raise ValueError(f"case collision: {name}")
        names.add(name)
        folded.add(name.lower())
    return names


def digest_file(path):
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _check(path, expected):
    if path.stat().st_size != len(expected) or path.read_bytes() != expected:
        raise ValueError(f"content mismatch: {path.name}")


def _platform(name, suffix):
    if suffix == ".whl":
        tag = name[:-len(suffix)].split("-")[-1]
        if re.fullmatch(r"macosx_\d+_0_arm64", tag):
            return "macos-arm64"
        return WHEEL_TARGETS.get(tag)
    match = re.search(r"-(linux-x64|linux-arm64|macos-arm64|windows-x64)$", name[:-len(suffix)])
    return match.group(1) if match else None


def _sbom(index):
    # These project-level declarations mirror LICENSE and NOTICE. Individual
    # distributions vary (e.g. only the optional renderer uses font subsets).
    materials = [
        ("library", "Zig standard library", {"id": "MIT"}),
        ("data", "Adapted Unicode ranges", {"name": "Unicode License v3"}),
        ("file", "Inter outline subset", {"id": "OFL-1.1"}),
        ("file", "Noto Sans Mono 2.006 Regular and Bold outline subsets", {"id": "OFL-1.1"}),
    ]
    components = [
        {"type": kind, "name": name, "licenses": [{"license": terms}]}
        for kind, name, terms in materials
    ]
    for artifact in index["artifacts"]:
        components.append({
            "type": "file", "name": artifact["name"],
            "hashes": [{"alg": "SHA-256", "content": artifact["sha256"]}],
        })
    return {
        "bomFormat": "CycloneDX", "specVersion": "1.5", "version": 1,
        "metadata": {
            "component": {
                "type": "library", "name": "Tidal Kit", "version": index["version"],
                "licenses": [{"license": {"id": "MIT"}}],
                "description": "Release files and project NOTICE materials, including optional pixel fonts. "
                               "See LICENSE and NOTICE in the SDK for terms and attribution.",
            },
            "properties": [{"name": "tidal:revision", "value": index["revision"]}],
        },
        "components": components,
    }


def _json(value):
    return (json.dumps(value, indent=2, sort_keys=True) + "\n").encode()


def _catalog(directory, names, version, revision):
    """Rebuild everything from disk. Never use paths supplied by the index."""
    artifacts = []
    index = {"schema": 1, "version": _label(version, "version"),
             "revision": _label(revision, "revision"), "artifacts": artifacts}
    digests = {}
    for name in sorted(names):
        if name.endswith(".sha256"):
            continue
        suffix = next((s for s in FORMATS if name.endswith(s)), None)
        if name == "install-tidal.py":
            suffix = ".py"
        if not suffix:
            raise ValueError(f"unexpected file: {name}")
        path = directory / name
        size = path.stat().st_size
        if not size:
            raise ValueError(f"empty artifact: {name}")
        digest = digest_file(path)
        sidecar = name + ".sha256"
        if sidecar not in names:
            raise ValueError(f"missing {sidecar}")
        expected = f"{digest}  {name}\n".encode()
        _check(directory / sidecar, expected)
        digests[name] = digest
        digests[sidecar] = hashlib.sha256(expected).hexdigest()
        artifacts.append({"name": name, "size": size, "sha256": digest,
                          "format": suffix[1:], "platform": _platform(name, suffix)})
    if not artifacts:
        raise ValueError("no release artifacts")
    if names - digests.keys():
        raise ValueError(f"orphan checksums: {sorted(names - digests.keys())}")
    files = {INDEX: _json(index), SBOM: _json(_sbom(index))}
    if len(files[INDEX]) > MAX_INDEX:
        raise ValueError("release index too large")
    for name, data in files.items():
        digests[name] = hashlib.sha256(data).hexdigest()
    files[SUMS] = "".join(f"{digests[name]}  {name}\n" for name in sorted(digests)).encode()
    return index, files


def write_manifest(directory: Path, version: str, revision: str):
    """Add a fresh catalog to a staging directory of archives and sidecars."""
    names = _files(directory)
    if names & CATALOG:
        raise ValueError("release catalog already exists")
    index, files = _catalog(directory, names, version, revision)
    for name, data in files.items():
        with (directory / name).open("xb") as stream:
            stream.write(data)
    return index


def verify_manifest(directory: Path, *, sha256=None):
    """Check canonical catalog and payloads, optionally pinning SHA256SUMS."""
    names = _files(directory)
    if CATALOG - names:
        raise ValueError(f"missing release metadata: {sorted(CATALOG - names)}")
    path = directory / INDEX
    if path.stat().st_size > MAX_INDEX:
        raise ValueError("release index too large")
    try:
        header = json.loads(path.read_bytes())
    except RecursionError as exc:
        raise ValueError("excessive release index nesting") from exc
    if not isinstance(header, dict):
        raise ValueError("invalid release index")
    index, files = _catalog(directory, names - CATALOG, header.get("version"), header.get("revision"))
    for name, data in files.items():
        _check(directory / name, data)
    if sha256 is not None and hashlib.sha256(files[SUMS]).hexdigest() != sha256:
        raise ValueError("SHA256SUMS does not match the trusted digest")
    return index


def verify_download(path: Path, *, sha256=None):
    """Verify a complete release or one artifact, without extracting or running it."""
    if path.is_dir():
        index = verify_manifest(path, sha256=sha256)
        label = f"Tidal Kit {index['version']} ({index['revision']}), {len(index['artifacts'])} artifacts"
    else:
        if path.is_symlink() or not path.is_file() or not path.stat().st_size:
            raise ValueError(f"Expected a nonempty regular file or a release directory: {path}")
        if any(ord(c) < 32 or ord(c) == 127 for c in path.name):
            raise ValueError("Unsupported control character in filename.")
        actual = digest_file(path)
        if sha256 is None:
            sidecar = path.with_name(path.name + ".sha256")
            if sidecar.is_symlink() or not sidecar.is_file():
                raise ValueError(f"Supply --sha256 or download {sidecar.name} beside the file.")
            _check(sidecar, f"{actual}  {path.name}\n".encode())
        elif actual != sha256:
            raise ValueError(f"SHA-256 does not match the trusted digest for {path.name}")
        label = path.name
    mode = "digest pinned" if sha256 else "consistency only, no trusted digest"
    return f"{label} OK ({mode})"


def add_options(parser):
    parser.add_argument("path", type=Path, help="single artifact or complete release directory")
    parser.add_argument("--sha256", help="trusted SHA-256 of the artifact, or of SHA256SUMS for a directory")


def main():
    parser = argparse.ArgumentParser(description="Verify a download offline, without extracting it.")
    add_options(parser)
    args = parser.parse_args()
    try:
        print(verify_download(args.path, sha256=args.sha256))
    except (ValueError, OSError) as exc:
        parser.exit(1, f"verification failed: {exc}\n")


if __name__ == "__main__":
    main()
