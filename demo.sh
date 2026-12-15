#!/bin/sh
set -eu
root=$(CDPATH= cd "$(dirname "$0")" && pwd)
local_build=false
if [ "${1:-}" = --local ]; then local_build=true; shift; fi
name=${1:-demo}
apps='projects commands jobs worker review changes compose stream choose logs files editor gallery demo studio hybrid inspect preferences scroll-form sheet timings plot easing palette contact-sheet meter'
case "$name" in
  help|-h|--help)
    printf 'Usage: sh demo.sh [--local] [app] [arguments]\nApps: %s\n\n' "$apps"
    printf '%s\n' '  sh demo.sh gallery              Explore five interactive views' \
                  '  sh demo.sh files                Browse the current directory' \
                  '  sh demo.sh inspect              Compare two maps' \
                  '  sh demo.sh plot                 Explore a spectrum' \
                  '  sh demo.sh projects --svg       Export the project list to stdout' \
                  '  sh demo.sh <app> --help         Show options without starting an app' \
                  '  sh demo.sh --local choose       Use only zig-out/bin, ignoring dist'
    exit 0 ;;
esac
found=false
for app in $apps; do
  if [ "$name" = "$app" ]; then found=true; break; fi
done
if [ "$found" = false ]; then
  printf 'Usage: sh demo.sh [--local] [app] [arguments]\nApps: %s\n' "$apps" >&2
  exit 2
fi
step=$name
if [ "$name" = review ]; then name=tidal-review; fi
if [ "$#" -gt 0 ]; then shift; fi
case "$(uname -s)/$(uname -m)" in
  Darwin/arm64) bin=dist/macos-arm64/bin ;;
  Linux/aarch64|Linux/arm64) bin=dist/linux-arm64/bin ;;
  Linux/x86_64) bin=dist/linux-x64/bin ;;
  *) bin=zig-out/bin ;;
esac
# The default prefers the matching SDK. An explicit local run must
# never switch to an older SDK or a different client.
dirs=zig-out/bin
if [ "$local_build" = false ] && [ "$bin" != "$dirs" ]; then dirs="$bin $dirs"; fi
blocked=
for dir in $dirs; do
    candidate="$root/$dir/$name"
    if [ ! -f "$candidate" ]; then continue; fi
    if [ -x "$candidate" ]; then exec "$candidate" "$@"; fi
    if [ -z "$blocked" ]; then blocked=$candidate; fi
done
if [ -n "$blocked" ]; then
    printf 'Cannot execute %s\n' "$blocked" >&2
    if [ "$blocked" = "$root/zig-out/bin/$name" ]; then
        echo 'Check executable permissions and whether this filesystem allows execution.' >&2
    else
        echo 'Extract the SDK with unzip to preserve executable permissions and check that the filesystem allows execution.' >&2
    fi
    exit 126
fi
if [ "$local_build" = false ] && [ "$name" = demo ] && command -v node >/dev/null; then
    exec node "$root/bindings/js/demo.js"
fi
printf 'Cannot find %s. From the project root, run zig build apps -Dapp=%s with Zig 0.14.1.\n' "$root/zig-out/bin/$name" "$step" >&2
exit 1
