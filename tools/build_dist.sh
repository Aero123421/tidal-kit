#!/bin/sh
# All commands are local. No signing or publishing.
set -eu
cd "$(dirname "$0")/.."
if command -v zig >/dev/null; then
    run_zig() { zig "$@"; }
else
    run_zig() { python3 -m ziglang "$@"; }
fi
test "$(run_zig version)" = 0.14.1 || { echo "Use Zig 0.14.1" >&2; exit 1; }
for pair in x86_64-linux-gnu:linux-x64 aarch64-linux-gnu:linux-arm64 aarch64-macos:macos-arm64 x86_64-windows:windows-x64; do
    run_zig build apps native pixels native-static -Doptimize=ReleaseSafe "-Dtarget=${pair%:*}" --prefix "dist/${pair#*:}" -j3 --summary all
    case "$pair" in
        *windows*)
            python3 tools/normalize_archive.py dist/windows-x64/lib/tidal_static.lib ;;
        *linux*)
            for library in tidal tidal_pixels; do
                python3 tools/normalize_archive.py "dist/${pair#*:}/lib/lib${library}_static.a"
            done ;;
    esac
done
run_zig build-exe tools/cli_channels_windows.zig -target x86_64-windows -O ReleaseSmall -femit-bin=dist/windows-x64/bin/tidal.exe
run_zig build wasm pixels studio-web demo-web -Doptimize=ReleaseSafe
cp zig-out/lib/tidal.wasm zig-out/lib/pixel.wasm bindings/js/
python3 playground/build.py
python3 playground/studio.py
python3 playground/demo.py
python3 playground/session.py
python3 tools/zig_package.py
python3 tools/skill_package.py
