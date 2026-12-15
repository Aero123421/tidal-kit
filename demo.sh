#!/bin/sh
set -eu
root=$(CDPATH= cd "$(dirname "$0")" && pwd)
name=${1:-demo}
apps='projects commands jobs worker review changes compose stream choose logs files editor gallery demo studio hybrid inspect preferences scroll-form sheet timings plot easing palette contact-sheet meter'
case "$name" in
  help|-h|--help)
    printf 'Usage: sh demo.sh [app] [arguments]\nApps: %s\n\n' "$apps"
    printf '%s\n' '  sh demo.sh gallery              Explore five interactive views' \
                  '  sh demo.sh files                Browse the current directory' \
                  '  sh demo.sh inspect              Compare two maps' \
                  '  sh demo.sh plot                 Explore a spectrum' \
                  '  sh demo.sh projects --svg       Export the project list to stdout' \
                  '  sh demo.sh <app> --help         Show options without starting an app'
    exit 0 ;;
esac
found=false
for app in $apps; do
  if [ "$name" = "$app" ]; then found=true; break; fi
done
if [ "$found" = false ]; then
  printf 'Usage: sh demo.sh [app] [arguments]\nApps: %s\n' "$apps" >&2
  exit 2
fi
if [ "$name" = review ]; then name=tidal-review; fi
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
