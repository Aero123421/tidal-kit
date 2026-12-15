#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
python3 tests/session.py sh demo.sh
python3 tests/session.py node bindings/js/demo.js
python3 bindings/python/test_tidal.py
(cd bindings/python && python3 -m unittest test_counter test_snippets test_visual_examples)
python3 -I tests/coverage_atlas.py
case "$(uname -s)/$(uname -m)" in
 Darwin/arm64) target=macos-arm64 ;;
  Linux/aarch64|Linux/arm64) target=linux-arm64 ;;
 Linux/x86_64) target=linux-x64 ;;
 *) target=other ;;
esac
lib=dist/$target/lib
if [ -f zig-out/lib/libtidal.so ] || [ -f zig-out/lib/libtidal.dylib ]; then lib=zig-out/lib; fi
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
for client in smoke native_focus native_hint_guide native_test_screen split; do
    cc -std=c11 -Wall -Wextra -Werror -Iinclude "tests/$client.c" -L"$lib" -ltidal -o "$scratch/$client"
    LD_LIBRARY_PATH="$lib" DYLD_LIBRARY_PATH="$lib" "$scratch/$client"
done
(cd bindings/js; node --test)
node --test tests/*.test.mjs
python3 -I tests/quiet_hours.py
python3 -I tests/manual_pty.py
python3 tests/parity.py
