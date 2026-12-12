#!/bin/sh
set -eu
root=$(CDPATH= cd "$(dirname "$0")" && pwd)
name=${1:-demo}
case "$name" in
  demo|studio|hybrid|gallery|monitor|momus|editor) ;;
  *) echo 'Usage: sh demo.sh [demo|studio|hybrid|gallery|monitor|momus|editor] [arguments]' >&2; exit 2;;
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
if [ "$name" = demo ] && command -v node >/dev/null; then exec node "$root/bindings/js/demo.js"; fi
echo 'No compatible binary. Run zig build apps using Zig 0.14.1.' >&2
exit 1
