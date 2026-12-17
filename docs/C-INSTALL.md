## Use Tidal Kit from C or C++

With a full SDK built from the current source, use `./tidal vendor c /path/to/project` and set `CMAKE_PREFIX_PATH` to that project's `third_party/tidal` directory. Standalone archives are named `tidal-kit-c-<version>-<target>.tar.gz`. These packages are prepared locally with the [release tooling](RELEASE-INTEGRITY.md).

Extract the C SDK for your target and keep its directory intact. Use a C11 or C++ compiler. No Zig, Python or Tidal shared library is needed to build or run the application. The supported targets are Linux x64 and arm64, macOS 13+ arm64 and Windows x64.

Save this as `main.c` to check the linked ABI without opening a terminal.

```c
#include <tidal.h>

int main(void) {
    return tidal_version() != TIDAL_ABI_VERSION;
}
```

### CMake

Save this as `CMakeLists.txt` next to `main.c`.

```cmake
cmake_minimum_required(VERSION 3.15)
project(check_tidal LANGUAGES C)
find_package(TidalKit CONFIG REQUIRED)
add_executable(check_tidal main.c)
target_link_libraries(check_tidal PRIVATE TidalKit::tidal)
```

```sh
cmake -S . -B build -DCMAKE_PREFIX_PATH="/path/to/Tidal SDK"
cmake --build build --config Release
```

Run `./build/check_tidal` on a single-configuration Unix build or `build\Release\check_tidal.exe` with Visual Studio. For C++, use `LANGUAGES CXX` and `main.cpp`. To draw pixels, include `<tidal_pixels.h>` and add `TidalKit::pixels` to the link line. For a new SDK location, configure a fresh build directory or set `TidalKit_DIR` to the new `lib/cmake/TidalKit` directory.

### pkg-config

On Linux or macOS, set the search path for the current shell. Use `tidal` for the terminal and `tidal_pixels` for the raster API. For a prefix without spaces, run the following commands.

```sh
export PKG_CONFIG_PATH="/path/to/sdk/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
cc -std=c11 main.c -o check_tidal $(pkg-config --cflags --libs tidal)
./check_tidal
```

If the prefix contains spaces, use CMake or let your build tool parse the escaped compiler flags. For example, with Python 3 you can use `shlex.split` from the standard library.

```sh
export PKG_CONFIG_PATH="/path/to/Tidal SDK/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
python3 -c 'import shlex, subprocess
flags = subprocess.check_output(["pkg-config", "--cflags", "--libs", "tidal"], text=True)
subprocess.run(["cc", "-std=c11", "main.c", "-o", "check_tidal", *shlex.split(flags)], check=True)'
./check_tidal
```

On Windows, the pkg-config flags target MinGW-w64. Use CMake for MSVC.

### Stage a prefix from the full SDK or checkout

Skip this step if you already extracted the C SDK. From the full SDK root, run `python3 tools/c_sdk.py --out "Tidal SDK"` to stage the host files. Pass `--target linux-arm64` to select a different distribution. The default input is `dist/<target>`.

From a checkout, build the static libraries with Zig 0.14.1 first.

```sh
zig build native-static -Doptimize=ReleaseSafe
python3 tools/c_sdk.py --prefix zig-out --out "Tidal SDK"
```

Use a new output directory for each installation. The staging command checks the headers and archives before writing files.
