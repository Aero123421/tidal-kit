"""Check the standalone C SDK with CMake, CTest and (on Unix) pkg-config."""
import argparse
import os
from pathlib import Path
import shlex
import subprocess
import sys
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tools"))
from c_sdk import PLATFORMS, metadata, sdk_files
from verify import host
from versions import sdk_version

CORE = """#include <tidal.h>
int main(void) { return tidal_version() != TIDAL_ABI_VERSION; }
"""
BOTH = """#include <tidal.h>
#include <tidal_pixels.h>
int main() {
    tidal_pixels_ctx *ctx = tidal_pixels_create(4, 2);
    if (!ctx) return 1;
    int failed = tidal_pixels_width(ctx) != 4 || tidal_pixels_version() != TIDAL_PIXELS_ABI_VERSION
        || tidal_version() != TIDAL_ABI_VERSION;
    tidal_pixels_destroy(ctx);
    return failed;
}
"""


def run(args, *, cwd, reject=None, env=None):
    result = subprocess.run(args, cwd=cwd, env=env, stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT, timeout=90, text=True, errors="replace")
    passed = result.returncode == 0
    if reject:
        passed = not passed and reject in result.stdout
    if not passed:
        raise AssertionError(f"{args} returned {result.returncode}, expected {reject or 'success'}\n{result.stdout}")
    return result.stdout.strip()


def check_metadata(folder, version):
    # Inspect foreign target properties without invoking a cross-compiler.
    for target, (system, _) in PLATFORMS.items():
        root = folder / target
        windows = target == "windows-x64"
        core = "tidal_static.lib" if windows else "libtidal_static.a"
        pixels = core if windows else "libtidal_pixels_static.a"
        files = metadata(target, version)
        for name, data in files.items():
            path = root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)
        for name in ("include/tidal.h", "include/tidal_app.h", "include/tidal_pixels.h", "lib/" + core, "lib/" + pixels):
            path = root / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.touch()
        flags = b"-ltidal_static -lkernel32 -lntdll" if windows else b"-ltidal_pixels_static"
        assert flags in files["lib/pkgconfig/tidal_pixels.pc"]
        (root / "CMakeLists.txt").write_text(f"""cmake_minimum_required(VERSION 3.15)
project(properties NONE)
set(CMAKE_SYSTEM_NAME {system})
set(CMAKE_SYSTEM_PROCESSOR "${{cpu}}")
set(CMAKE_VS_PLATFORM_NAME "")
set(CMAKE_OSX_ARCHITECTURES "")
set(WIN32 {"TRUE" if windows else "FALSE"})
find_package(TidalKit CONFIG REQUIRED COMPONENTS ${{part}})
get_target_property(core TidalKit::tidal IMPORTED_LOCATION)
get_target_property(pixels TidalKit::pixels IMPORTED_LOCATION)
get_target_property(libs TidalKit::tidal INTERFACE_LINK_LIBRARIES)
if(NOT core STREQUAL "${{CMAKE_CURRENT_SOURCE_DIR}}/lib/{core}" OR
   NOT pixels STREQUAL "${{CMAKE_CURRENT_SOURCE_DIR}}/lib/{pixels}" OR
   (WIN32 AND NOT libs STREQUAL "kernel32;ntdll") OR (NOT WIN32 AND libs))
  message(FATAL_ERROR "Unexpected targets under ${{CMAKE_CURRENT_SOURCE_DIR}}: core=${{core}}, pixels=${{pixels}}, libs=${{libs}}")
endif()
""", encoding="utf-8")
        cpu = "AMD64" if target.endswith("x64") else "arm64"
        args = ["cmake", "-S", ".", "-B", "build", f"-DTidalKit_DIR={root / 'lib/cmake/TidalKit'}"]
        run([*args, "-Dcpu=unsupported"], cwd=root, reject="cannot target")
        run([*args, f"-Dcpu={cpu}", "-Dpart=missing"], cwd=root, reject="Unknown component")
        run([*args, f"-Dcpu={cpu}", "-Dpart=pixels"], cwd=root)


def check(prefix, folder):
    target = host()[0]
    version = sdk_version()
    check_metadata(folder, version)
    original = folder / "original"
    moved = folder / "relocated SDK"
    stage = [sys.executable, "-I", ROOT / "tools/c_sdk.py", "--prefix", prefix, "--out"]
    run([*stage, original], cwd=folder)
    original.rename(moved)
    run([*stage, moved], cwd=folder, reject="error:")
    actual = {p.relative_to(moved).as_posix(): p.read_bytes() for p in moved.rglob("*") if p.is_file()}
    assert actual == sdk_files(prefix, target)
    assert not any(name.endswith((".dll", ".so", ".wasm", ".dylib", ".o")) for name in actual)
    wrong = "linux-arm64" if target == "linux-x64" else "linux-x64"
    run([*stage, original, "--target", wrong], cwd=folder, reject="error:")
    assert not original.exists()

    (folder / "main.c").write_text(CORE, encoding="utf-8")
    (folder / "both.cpp").write_text(BOTH, encoding="utf-8")
    (folder / "CMakeLists.txt").write_text(f"""cmake_minimum_required(VERSION 3.15)
project(client LANGUAGES C CXX)
enable_testing()
find_package(TidalKit CONFIG REQUIRED)
find_package(TidalKit {version} EXACT CONFIG REQUIRED COMPONENTS tidal pixels)
add_executable(core main.c)
target_link_libraries(core PRIVATE TidalKit::tidal)
add_executable(both both.cpp)
target_link_libraries(both PRIVATE TidalKit::tidal TidalKit::pixels)
add_test(NAME core COMMAND core)
add_test(NAME both COMMAND both)
""", encoding="utf-8")
    configure = ["cmake", "-S", ".", "-B", "build", f"-DCMAKE_PREFIX_PATH={moved}"]
    run(configure, cwd=folder)
    run(["cmake", "--build", "build", "--config", "Release"], cwd=folder)
    run(["ctest", "-C", "Release", "--output-on-failure"], cwd=folder / "build")

    if os.name != "nt":
        env = dict(os.environ, PKG_CONFIG_PATH="", PKG_CONFIG_LIBDIR=str(moved / "lib/pkgconfig"))
        for source, compiler, modules in (("main.c", "cc", ["tidal"]), ("both.cpp", "c++", ["tidal", "tidal_pixels"])):
            flags = run(["pkg-config", "--cflags", "--libs", *modules], cwd=folder, env=env)
            run([compiler, source, "-o", "client", *shlex.split(flags)], cwd=folder)
            run(["./client"], cwd=folder)

    header = moved / "include/tidal.h"
    header.write_bytes(b"stale")
    run([*stage, original, "--prefix", moved], cwd=folder, reject="differs from")
    assert not original.exists()
    header.unlink()
    run(configure, cwd=folder, reject="Incomplete SDK")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prefix", type=Path)
    args = parser.parse_args()
    with TemporaryDirectory(prefix="Tidal C SDK ") as tmp:
        # CMake expands the working directory to a physical path. Pass the
        # same spelling via TidalKit_DIR for Darwin /var and Windows 8.3 TEMP.
        check(args.prefix.resolve() if args.prefix else ROOT / "dist" / host()[0], Path(tmp).resolve())
    print("PASS relocatable C and C++ SDK")
