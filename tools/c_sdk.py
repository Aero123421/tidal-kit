"""Stage a relocatable static Tidal Kit SDK for C and C++ in a new directory."""
import argparse
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
from doctor import archive_names
from new import keep_inputs, portable_library, write_project
from verify import host
from versions import sdk_version

PLATFORMS = {
    "linux-x64": ("Linux", "x86_64|amd64|x64"),
    "linux-arm64": ("Linux", "arm64|aarch64"),
    "macos-arm64": ("Darwin", "arm64|aarch64"),
    "windows-x64": ("Windows", "x86_64|amd64|x64"),
}


def metadata(target, version):
    system, arch = PLATFORMS[target]
    archives = archive_names(target)
    # On Windows both APIs occupy separate members of the same archive.
    config = Path(__file__).with_name("TidalKitConfig.cmake.in").read_text(encoding="utf-8")
    for key, value in {"SYSTEM": system, "ARCH": arch, "TARGET": target, "VERSION": version,
                       "CORE": archives[0], "PIXELS": archives[-1]}.items():
        config = config.replace(f"@{key}@", value)
    compatibility = f"""set(PACKAGE_VERSION "{version}")
if(PACKAGE_FIND_VERSION VERSION_EQUAL PACKAGE_VERSION)
  set(PACKAGE_VERSION_EXACT TRUE)
  set(PACKAGE_VERSION_COMPATIBLE TRUE)
elseif(PACKAGE_FIND_VERSION_MAJOR EQUAL {version.split('.')[0]} AND
       PACKAGE_FIND_VERSION VERSION_LESS PACKAGE_VERSION)
  set(PACKAGE_VERSION_COMPATIBLE TRUE)
else()
  set(PACKAGE_VERSION_COMPATIBLE FALSE)
endif()
"""
    files = {
        "lib/cmake/TidalKit/TidalKitConfig.cmake": config.encode(),
        "lib/cmake/TidalKit/TidalKitConfigVersion.cmake": compatibility.encode(),
    }
    for name, archive in (("tidal", archives[0]), ("tidal_pixels", archives[-1])):
        flags = "-ltidal_static -lkernel32 -lntdll" if system == "Windows" else "-l" + archive[3:-2]
        files[f"lib/pkgconfig/{name}.pc"] = f"""prefix=${{pcfiledir}}/../..
includedir=${{prefix}}/include
libdir=${{prefix}}/lib

Name: {name}
Description: Tidal Kit {name} static library for {target}
Version: {version}
Libs: -L${{libdir}} {flags}
Cflags: -I${{includedir}}
""".encode()
    return files


def sdk_files(prefix, target):
    if target not in PLATFORMS:
        raise ValueError(f"Unsupported Tidal Kit target {target}")
    files = portable_library("c", prefix, target)
    files.update(metadata(target, sdk_version()))
    files["README.md"] += b"\n" + (ROOT / "docs/C-INSTALL.md").read_bytes()
    files[".gitignore"] = keep_inputs(files)
    return files


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--target", choices=PLATFORMS, help="default: current host")
    parser.add_argument("--prefix", type=Path, help="input directory (default: dist/<target>)")
    parser.add_argument("--out", type=Path, required=True, help="new SDK directory")
    args = parser.parse_args()
    try:
        target = args.target or host()[0]
        files = sdk_files(args.prefix or ROOT / "dist" / target, target)
        args.out.parent.mkdir(parents=True, exist_ok=True)
        write_project(args.out, files)
    except (OSError, ValueError) as error:
        parser.error(str(error))
    print(f"Tidal Kit {target} SDK staged in {args.out}")


if __name__ == "__main__":
    main()
