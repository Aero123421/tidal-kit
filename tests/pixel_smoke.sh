#!/bin/sh
# sh tests/pixel_smoke.sh [--native-only]
# Prefers zig build pixels artifacts, falling back to the release bundle.
set -eu
cd "$(dirname "$0")/.."
case "$#/${1:-}" in
  0/|1/--native-only) ;;
  *) echo "Usage: sh tests/pixel_smoke.sh [--native-only]" >&2; exit 2 ;;
esac
case "$(uname -s)/$(uname -m)" in
  Darwin/arm64) target=macos-arm64 ;;
  Linux/aarch64|Linux/arm64) target=linux-arm64 ;;
  Linux/x86_64) target=linux-x64 ;;
  *) target=other ;;
esac
lib=${TIDAL_PIXEL_LIB_DIR:-"$PWD/zig-out/lib"}
if [ -z "${TIDAL_PIXEL_LIB_DIR:-}" ] && [ ! -f "$lib/libtidal_pixels.so" ] && [ ! -f "$lib/libtidal_pixels.dylib" ]; then
    lib="$PWD/dist/$target/lib"
fi
if [ ! -f "$lib/libtidal_pixels.so" ] && [ ! -f "$lib/libtidal_pixels.dylib" ]; then
    echo "Missing Tidal Pixels library. Run zig build pixels -Doptimize=ReleaseSafe" >&2
    exit 1
fi
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
"${CC:-cc}" -std=c11 -Wall -Wextra -Werror -Iinclude tests/pixel_smoke.c \
    -L"$lib" -ltidal_pixels -o "$tmp/pixel_smoke"

if [ "${1:-}" = --native-only ]; then
    LD_LIBRARY_PATH="$lib" DYLD_LIBRARY_PATH="$lib" "$tmp/pixel_smoke"
    exit
fi

wasm=${TIDAL_PIXEL_WASM:-"$lib/pixel.wasm"}
if [ -z "${TIDAL_PIXEL_WASM:-}" ] && [ ! -f "$wasm" ]; then
    wasm=bindings/js/pixel.wasm
fi
node --input-type=module - "$wasm" "$tmp/scene.rgb" <<'JS'
import { readFile, writeFile } from "node:fs/promises";
import { PixelSurface } from "./bindings/js/pixels.js";

const module = await WebAssembly.compile(await readFile(process.argv[2]));
const p = await PixelSurface.create(320, 180, module);
const layer = await PixelSurface.create(11, 3, module);
try {
  p.clear(0x131629)
    .gradient(0, 0, 320, 180, { top: 0x131725, bottom: 0x283655 })
    .glow(95, 54, 95, { color: 0x6c49f2, opacity: 225 / 255 })
    .circle(180, 85, 56, { color: 0x49f2aa, opacity: 176 / 255 })
    .shadow(32, 38, 256, 116, { radius: 18, blur: 16, opacity: 110 / 255 })
    .glass(32, 32, 256, 116, { radius: 18, blur: 12, tint: 0x13172d, opacity: 140 / 255 })
    .border(32, 32, 256, 116, { radius: 18, opacity: 100 / 255 })
    .clip(42, 48, 215, 110, c => c.line(56, 125, 275, 125, { color: 0xff1234 }))
    .rect(240, 46, 20, 20, { radius: 8, color: 0x56b992 });
  p.text(56, 54, "Tidal Kit", { size: 32, bold: true, color: 0xf8fffa });
  p.pixel(3, 4, 0x313149);
  const input = Uint8Array.from({ length: 100 }, (_, i) => i);
  p.mask(input, 10, 10, 0, 0, { color: 0x00ffbb });
  layer.writeRGB(input.slice(0, 99));
  p.composite(layer, 8, 7, 11, 3);
  await writeFile(process.argv[3], p.rgb(), { flag: "wx" });
} finally {
  layer.destroy();
  p.destroy();
}
JS
LD_LIBRARY_PATH="$lib" DYLD_LIBRARY_PATH="$lib" "$tmp/pixel_smoke" "$tmp/scene.rgb"
