"""Generate local CLI channel files from the final Tidal Kit SDK ZIP. Never publish."""
import argparse
import hashlib
from pathlib import Path, PurePosixPath
import re
import stat
import sys
import tarfile
from tempfile import TemporaryDirectory
from zipfile import BadZipFile, ZipFile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
from release_manifest import digest_file
from versions import sdk_version

REPO = "https://github.com/Aero123421/tidal-kit"
PACKAGE = "Aero123421.TidalKit"
EXE = "dist/windows-x64/bin/tidal.exe"


def verify(sdk, version):
    if sdk.name != f"TidalKit-{version}.zip" or sdk.is_symlink():
        raise ValueError(f"Expected a regular TidalKit-{version}.zip")
    digest = digest_file(sdk)
    sidecar = sdk.with_suffix(".zip.sha256")
    if sidecar.exists() and sidecar.read_text().split() != [digest, sdk.name]:
        raise ValueError("SDK checksum sidecar mismatch")
    with ZipFile(sdk) as archive:
        paths = set()
        for entry in archive.infolist():
            name = entry.filename
            path = PurePosixPath(name)
            if (not name.startswith("tidal-kit/") or path.as_posix() != name
                    or ".." in path.parts or "\\" in name or ":" in name
                    or name.casefold() in paths or stat.S_ISLNK(entry.external_attr >> 16)):
                raise ValueError(f"Invalid SDK entry {name}")
            paths.add(name.casefold())
        checks = {}
        for line in archive.read("tidal-kit/SHA256SUMS").decode().splitlines():
            sha, name = line.split("  ", 1)
            if name in checks or not re.fullmatch("[0-9a-f]{64}", sha):
                raise ValueError(f"Invalid SDK checksum {name}")
            checks[name] = sha
        if set(archive.namelist()) != {"tidal-kit/" + name for name in (*checks, "SHA256SUMS")}:
            raise ValueError("SDK file list differs from SHA256SUMS")
        for name, sha in checks.items():
            if hashlib.sha256(archive.read("tidal-kit/" + name)).hexdigest() != sha:
                raise ValueError(f"SDK checksum mismatch for {name}")
        for name in ("build.zig.zon", "tidal", "tools/cli_install.py", "tools/projects.py",
                     "tools/cli_channels_windows.zig"):
            if archive.read("tidal-kit/" + name) != (ROOT / name).read_bytes():
                raise ValueError(f"SDK differs from checkout at {name}")
        exe = archive.read("tidal-kit/" + EXE)
        start = int.from_bytes(exe[60:64], "little")
        if not exe.startswith(b"MZ") or exe[start:start + 6] != b"PE\0\0d\x86":
            raise ValueError("Missing Windows x64 launcher")
    return digest


def channel_files(sdk):
    version = sdk_version()
    sha = verify(sdk, version)
    url = f"{REPO}/releases/download/v{version}/{sdk.name}"
    formula = f'''class TidalKit < Formula
  desc "Build and test terminal applications with Tidal Kit"
  homepage "{REPO}"
  url "{url}"
  version "{version}"
  sha256 "{sha}"
  license "MIT"

  # Retain the SDK's relocatable Mach-O install names and checksums.
  preserve_rpath
  depends_on "python@3.13"

  def install
    (libexec/"sdk").install buildpath.children
    (bin/"tidal").write <<~SH
      #!/bin/sh
      export TIDAL_SDK_LAUNCHER=tidal
      exec "#{{Formula["python@3.13"].opt_bin}}/python3.13" -I -B "#{{libexec}}/sdk/tidal" "$@"
    SH
  end

  test do
    system Formula["python@3.13"].opt_bin/"python3.13", "-I", "-B", libexec/"sdk/tools/verify.py", "--files-only"
    assert_equal "Tidal Kit SDK #{{version}}", shell_output("#{{bin}}/tidal --version").strip
  end
end
'''
    folder = f"manifests/a/Aero123421/TidalKit/{version}/{PACKAGE}"
    common = f"PackageIdentifier: {PACKAGE}\nPackageVersion: {version}\n"

    def manifest(kind, body):
        schema = f"https://aka.ms/winget-manifest.{kind}.1.9.0.schema.json"
        return (f"# yaml-language-server: $schema={schema}\n\n" + common + body +
                f"ManifestType: {kind}\nManifestVersion: 1.9.0\n").encode()

    install = Path(__file__).with_name("cli_channels_linux.py.in").read_text(encoding="utf-8")
    install = install.replace("@SHA@", sha).replace("@URL@", url).replace("@VERSION@", version)
    return {
        "install-tidal.py": install.encode(),
        "Formula/tidal-kit.rb": formula.encode(),
        folder + ".yaml": manifest("version", "DefaultLocale: en-US\n"),
        folder + ".locale.en-US.yaml": manifest("defaultLocale", f"""PackageLocale: en-US
Publisher: Aero123421
PublisherUrl: https://github.com/Aero123421
PublisherSupportUrl: {REPO}/issues
PackageName: Tidal Kit
PackageUrl: {REPO}
License: MIT
LicenseUrl: {REPO}/blob/v{version}/LICENSE
ShortDescription: Build and test terminal applications with Tidal Kit.
Moniker: tidal-kit
"""),
        folder + ".installer.yaml": manifest("installer", f"""InstallerType: zip
NestedInstallerType: portable
NestedInstallerFiles:
- RelativeFilePath: tidal-kit/{EXE}
  PortableCommandAlias: tidal
Commands:
- tidal
Dependencies:
  PackageDependencies:
  - PackageIdentifier: Python.Python.3.13
Installers:
- Architecture: x64
  InstallerUrl: {url}
  InstallerSha256: {sha.upper()}
"""),
    }


def compare_release(sdk, files):
    """Require the generated channel files to match the pinned release exactly."""
    base = f"tidal-kit-channels-{sdk_version()}"
    if (sdk.parent / "install-tidal.py").read_bytes() != files["install-tidal.py"]:
        raise ValueError("Standalone installer differs from the SDK pin")
    expected = {base + "/" + name: data for name, data in files.items()}
    with tarfile.open(sdk.parent / (base + ".tar.gz"), "r:gz") as archive:
        for member in archive:
            data = expected.pop(member.name, None)
            if (data is None or not member.isfile() or member.size != len(data)
                    or archive.extractfile(member).read() != data):
                raise ValueError(f"Unexpected channel file: {member.name}")
    if expected:
        raise ValueError(f"Missing channel file: {min(expected)}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sdk", type=Path, required=True)
    parser.add_argument("--out", type=Path, required=True, help="new directory for generated files")
    parser.add_argument("--compare-release", action="store_true",
                        help="check the installer and channels tarball next to the SDK before writing")
    args = parser.parse_args()
    try:
        if args.out.exists() or args.out.is_symlink():
            raise ValueError(f"Choose a new directory: {args.out}")
        files = channel_files(args.sdk)
        if args.compare_release:
            compare_release(args.sdk, files)
        args.out.parent.mkdir(parents=True, exist_ok=True)
        with TemporaryDirectory(dir=args.out.parent) as tmp:
            stage = Path(tmp) / "channels"
            for name, data in files.items():
                path = stage / name
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_bytes(data)
            stage.rename(args.out)
    except (OSError, ValueError, BadZipFile, tarfile.TarError, KeyError) as error:
        parser.error(str(error))
    print(f"Generated {len(files)} CLI channel files in {args.out}")


if __name__ == "__main__":
    main()
