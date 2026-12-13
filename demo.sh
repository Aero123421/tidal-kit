#!/bin/sh
set -eu
root=$(CDPATH= cd "$(dirname "$0")" && pwd)
name=${1:-demo}
case "$name" in
  review) name=tidal-review ;;
  projects|commands|jobs|worker|changes|compose|stream|choose|logs|editor|gallery|demo|studio|hybrid|inspect|scroll-form) ;;
  *) echo 'Usage: sh demo.sh [projects|commands|jobs|worker|review|changes|compose|stream|choose|logs|editor|gallery|demo|studio|hybrid|inspect|scroll-form] [arguments]' >&2; exit 2;;
esac
if [ "$#" -gt 0 ]; then shift; fi
case "$(uname -s)/$(uname -m)" in
  Darwin/arm64) bin=dist/macos-arm64/bin ;;
  Linux/aarch64|Linux/arm64) bin=dist/linux-arm64/bin ;;
  Linux/x86_64) bin=dist/linux-x64/bin ;;
  *) bin=zig-out/bin ;;
esac
if [ -x "$root/$bin/$name" ]; then exec "$root/$bin/$name" "$@"; fi
if [ -x "$root/zig-out/bin/$name" ]; then exec "$root/zig-out/bin/$name" "$@"; fi
for candidate in "$root/$bin/$name" "$root/zig-out/bin/$name"; do
    if [ -f "$candidate" ]; then
        printf 'Cannot execute %s\n' "$candidate" >&2
        echo 'Extract the SDK with unzip to preserve executable permissions and check that the filesystem allows execution.' >&2
        exit 126
    fi
done
if [ "$name" = demo ] && command -v node >/dev/null; then exec node "$root/bindings/js/demo.js"; fi
echo 'No compatible binary. Run zig build apps using Zig 0.14.1.' >&2
exit 1
