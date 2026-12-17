"""Exercise release channel generation offline, with a local SDK ZIP."""
import argparse
import hashlib
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
from cli_channels import EXE, PACKAGE, REPO, channel_files
from release_manifest import digest_file
from versions import sdk_version
from zig_package import write_archive


def run(*args, cwd, reject=None):
    proc = subprocess.run(args, cwd=cwd, text=True, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, timeout=120)
    if reject:
        assert proc.returncode != 0 and reject in proc.stdout, proc.stdout
    else:
        assert proc.returncode == 0, proc.stdout
    return proc.stdout


def check(sdk, work, schemas):
    version = sdk_version()
    digest = digest_file(sdk)
    url = f"{REPO}/releases/download/v{version}/{sdk.name}"
    out = work / "CLI channels"
    cmd = [sys.executable, "-I", ROOT / "tools/cli_channels.py"]
    run(*cmd, "--sdk", sdk, "--out", out, cwd=work)
    run(*cmd, "--sdk", sdk, "--out", out, cwd=work, reject="new directory")
    files = channel_files(sdk)
    assert {p.relative_to(out).as_posix(): p.read_bytes() for p in out.rglob("*") if p.is_file()} == files
    # Exercise release comparison without touching the input directory.
    local = work / "verification"
    local.mkdir()
    local_sdk = local / sdk.name
    try:
        local_sdk.hardlink_to(sdk)
    except (AttributeError, OSError):  # Python 3.9 or different filesystems
        shutil.copyfile(sdk, local_sdk)
    archive = f"tidal-kit-channels-{version}"
    write_archive(local / (archive + ".tar.gz"), archive, files)
    compare = [*cmd, "--sdk", local_sdk, "--compare-release"]
    (local / "install-tidal.py").write_bytes(files["install-tidal.py"])
    run(*compare, "--out", work / "matching", cwd=work)
    (local / "install-tidal.py").write_bytes(b"changed")
    run(*compare, "--out", work / "mismatch", cwd=work, reject="differs from the SDK pin")
    manifest = out / "manifests/a/Aero123421/TidalKit" / version
    installer = (manifest / f"{PACKAGE}.installer.yaml").read_text()
    assert f"InstallerUrl: {url}" in installer and f"InstallerSha256: {digest.upper()}" in installer
    assert f"RelativeFilePath: tidal-kit/{EXE}" in installer and "PortableCommandAlias: tidal" in installer
    assert "Scope:" not in installer  # WinGet rejects scope on portable packages.
    assert len(list(manifest.glob("*.yaml"))) == 3
    if schemas:
        import json
        import jsonschema
        import yaml
        for file in manifest.glob("*.yaml"):
            data = yaml.safe_load(file.read_text())
            schema = json.loads((schemas / (data["ManifestType"] + ".json")).read_text())
            jsonschema.validate(data, schema)

    formula = out / "Formula/tidal-kit.rb"
    assert f'url "{url}"' in formula.read_text() and f'sha256 "{digest}"' in formula.read_text()
    assert "  preserve_rpath" in formula.read_text()
    if shutil.which("ruby"):
        run("ruby", "-c", formula, cwd=work)
    script = out / "install-tidal.py"
    assert url in script.read_text() and digest in script.read_text()
    corrupt = work / sdk.name
    with ZipFile(corrupt, "w") as bundle:
        bundle.writestr("tidal-kit/tidal", b"changed")
        bundle.writestr("tidal-kit/SHA256SUMS", hashlib.sha256(b"original").hexdigest() + "  tidal\n")
    run(*cmd, "--sdk", corrupt, "--out", work / "bad", cwd=work, reject="checksum mismatch")
    assert not (work / "bad").exists()
    if sys.platform == "linux":
        prefix = work / "user install"
        install = [sys.executable, "-I", script, "--prefix", prefix, "--sdk"]
        command = prefix / "bin/tidal"
        root = prefix / "lib/tidal-kit" / version
        run(*install, corrupt, cwd=work, reject="SHA-256 mismatch")
        assert not root.exists() and not command.exists()
        run(*install, sdk, cwd=work)
        assert command.resolve() == root / "tidal"
        assert run(command, "--version", cwd=work).strip() == f"Tidal Kit SDK {version}"
        run(command, "new", "--help", cwd=work)
        run(*install, sdk, cwd=work, reject="Already exists")
        assert command.is_symlink()
    if sys.platform == "win32":
        with ZipFile(sdk) as archive:
            archive.extractall(work)
        launcher = work / "tidal-kit" / EXE
        assert run(launcher, "--version", cwd=work).strip() == f"Tidal Kit SDK {version}"
        run(launcher, "new", "--help", cwd=work)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sdk", type=Path, required=True)
    parser.add_argument("--schema-dir", type=Path)
    args = parser.parse_args()
    with TemporaryDirectory(prefix="Tidal Kit ") as tmp:
        check(args.sdk.resolve(), Path(tmp), args.schema_dir)
    print("PASS local CLI channel generation and host checks")
