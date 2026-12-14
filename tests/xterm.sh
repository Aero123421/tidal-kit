#!/usr/bin/env bash
# Optional Linux check. See docs/XTERM.md.
set -euo pipefail

usage() {
    echo "Usage: bash tests/xterm.sh [--prefix DIR] [--captures NEW_DIR]"
}
prefix=$(dirname "$0")/../zig-out
captures=
while (( $# )); do
    case "$1" in
        --prefix) prefix=${2:?missing prefix}; shift 2 ;;
        --captures) captures=${2:?missing capture directory}; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
done
tools=(xvfb-run Xvfb xauth mcookie xterm xdotool timeout)
if [[ -n $captures ]]; then tools+=(import compare); fi
for tool in "${tools[@]}"; do
    command -v "$tool" >/dev/null || { echo "Missing $tool. See docs/XTERM.md." >&2; exit 2; }
done
for app in projects changes compose editor; do
    [[ -x $prefix/bin/$app ]] || { echo "Missing $prefix/bin/$app. Run zig build apps or set --prefix." >&2; exit 2; }
done

BIN=$(realpath -- "$prefix/bin")
export BIN
if [[ -n $captures ]]; then
    mkdir -- "$captures"
    captures=$(realpath -- "$captures")
fi
work=$(mktemp -d "$(realpath -- "${TMPDIR:-/tmp}")/tidal-xterm.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
export HOME="$work" TMPDIR="$work" LC_ALL=C.UTF-8
unset DISPLAY WAYLAND_DISPLAY XAUTHORITY XENVIRONMENT NO_COLOR
cd "$work"

# Only the child of xvfb-run can issue X commands. No reuse of a desktop display.
timeout -k 3 60 xvfb-run -a -s '-screen 0 1800x1080x24' bash -s -- "$captures" <<'CHECK'
set -euo pipefail
captures=$1
start() {
    rows=28
    app=$1
    shift
    xterm -u8 -tn xterm-256color -title "$app" -geometry 110x28+0+0 -b 0 \
        -fa 'DejaVu Sans Mono' -fs 14 -bg '#10151f' -fg '#e4ebff' \
        -xrm 'XTerm*VT100.translations: #override <Key>F12: print()' \
        -xrm 'XTerm*printAttributes: 0' -xrm 'XTerm*printerCommand: cat >frame.tmp && mv frame.tmp frame' \
        -e "$@" &
    terminal=$!
    window=$(timeout 6 xdotool search --sync --onlyvisible --name "^$app$") ||
        { echo "Cannot open $app in xterm" >&2; exit 1; }
    xdotool windowfocus --sync "$window"
}

# Ask xterm for visible text after it has processed the application's writes.
expect() {
    local name=$1 pattern
    shift
    for attempt in {1..40}; do
        sleep .06
        rm -f frame
        xdotool key F12
        for poll in {1..20}; do
            [[ -f frame ]] && break
            sleep .01
        done
        [[ -f frame ]] && [[ $(wc -l <frame) -eq $rows ]] || continue
        for pattern in "$@"; do
            grep -Fq -- "$pattern" frame || continue 2
        done
        if [[ -n $captures && -n $name ]]; then
            import -window "$window" "$captures/$name.png"
        fi
        return 0
    done
    echo "FAIL $name, expected $rows rows containing $*" >&2
    if [[ -f frame ]]; then cat frame >&2; fi
    exit 1
}

resize() {
    rows=$2
    xdotool windowsize --usehints "$window" "$1" "$2"
}
finish() {
    xdotool key "$1"
    wait "$terminal"
}

for mode in color mono; do
    if [[ $mode == mono ]]; then export NO_COLOR=1; fi
    start projects "$BIN/projects"
    expect projects-$mode '6 of 6 projects' 'Release notes' 'Activity'
    resize 48 20
    xdotool type rank
    expect filtered-$mode '1 of 6 projects' 'Search ranking' 'Research  25%' 'Enter  Esc'
    xdotool key Return
    expect review-$mode 'Update project' 'Cancel'
    xdotool key Return
    expect complete-$mode 'Complete  100%' 'Reopen'
    resize 24 10
    expect tiny-$mode 'Resize to'
    resize 98 24
    expect restored-$mode '1 of 6 projects' 'Activity' 'Complete  100%'
    # The filter still has focus. Uppercase Q belongs to the query.
    xdotool key shift+q
    expect '' 'rankQ' 'Ctrl+Q Quit'
    finish ctrl+q
    echo "PASS Projects ($mode)"

    start changes "$BIN/changes" --sample --split
    expect changes-$mode 'prompt.zig' 'Split' 'Old' 'New'
    cp frame wide
    resize 60 17
    expect changes-narrow-$mode 'prompt.zig' 'Unified (narrow)' 'q quit'
    cp frame narrow

    # Like dragging a window edge, change the size many times without waiting
    # for the app. Only compare the settled display at the end of each burst.
    for i in {1..16}; do
        batch=()
        for hop in {1..17}; do
            w=$((1 + (i * 23 + hop * 31) % 129))
            h=$((1 + (i * 11 + hop * 7) % 32))
            batch+=(windowsize --usehints "$window" "$w" "$h")
        done
        if (( i % 2 )); then
            w=60 rows=17 reference=narrow label='Unified (narrow)'
        else
            w=110 rows=28 reference=wide label=Split
        fi
        xdotool "${batch[@]}" windowsize --usehints "$window" "$w" "$rows"
        expect '' 'prompt.zig' "$label"
        cmp frame "$reference"
    done
    expect changes-restored-$mode 'prompt.zig' 'Split'
    if [[ -n $captures ]]; then
        compare -metric AE "$captures/changes-$mode.png" "$captures/changes-restored-$mode.png" null: 2>delta ||
            { echo "Changes ($mode) differs by $(cat delta) pixels" >&2; exit 1; }
    fi
    finish q
    echo "PASS Changes ($mode)"
done
unset NO_COLOR

start compose sh -c 'exec "$BIN/compose" >submitted'
expect compose 'Ctrl+S Submit' 'Esc Cancel'
xdotool type 'Draft'
xdotool key Return
xdotool type 'Release notes'
resize 36 15
expect compose-narrow 'Draft' 'Release notes' 'Ctrl+S Submit  Enter Newline  Esc'
finish ctrl+s
printf 'Draft\nRelease notes' | cmp - submitted
echo 'PASS Compose'

printf 'Hello from Xterm\nLine two\n' >trial.txt
start editor "$BIN/editor" trial.txt
expect editor 'Hello from Xterm' 'Line two' 'TIDAL EDITOR'
xdotool key End
xdotool type ' test'
resize 43 18
expect editor-narrow 'Hello from Xterm test' '^S Save' '^Q Quit'
xdotool key ctrl+s
finish ctrl+q
printf 'Hello from Xterm test\nLine two\n' | cmp - trial.txt
echo 'PASS Editor'
CHECK
