# Comparing interactive screens with libvterm

This optional Linux check runs Projects and Compose in private pseudo-terminals.
It feeds their output to libvterm and compares the resulting rows with the
programs' plain text snapshots. Use Python 3.9+ and the libvterm shared
library. The check was tested with libvterm 0.3.3 on Linux x86-64.

Run from the source tree with the system library installed. Skip the build
step if you already have the executables in `zig-out/bin`.

```sh
zig build apps -j1
python3 tests/vterm.py
```

To test a Linux x86-64 SDK on Debian 13 without installing libvterm globally,
extract the runtime package into a temporary directory. Set `--prefix` to
the directory containing the SDK's `bin/`.

```sh
scratch=$(mktemp -d)
(cd "$scratch" && apt download libvterm0 && dpkg-deb -x libvterm0_*.deb .)
python3 tests/vterm.py --prefix dist/linux-x64 \
  --library "$scratch/usr/lib/x86_64-linux-gnu/libvterm.so.0"
```

A successful run on this source tree prints 28 PASS lines. Each case runs with `TERM=xterm-256color`
both with and without `NO_COLOR=1`.

- Projects checks thirteen sizes from 1×1 to 120×36, including both sides of
  the 60-column layout change. At 36×8 the test selects the second project,
  opens review, moves to Cancel and returns to the same row. At 84×20 it
  filters for an invoice, sends a rejected paste followed
  immediately by Tab and Enter, and checks that review stays closed. It then
  navigates to clear the warning, shrinks the window, cancels a review,
  confirms another and restores the window.
- Compose starts empty. The test pastes the two lines in the 60×12 snapshot
  (`Release notes` and `日本語のガイド`), checks undo and redo, resizes to
  34×7 and back, then verifies the exact UTF-8 bytes submitted to stdout.
  It also reads the [input cursor position](IME.md) from libvterm on the
  empty draft, across a wide character and after each resize and repaint.
- Every case checks the exit status, empty stderr and restored terminal settings.

For a full resize pass, install Git and run `python3 tests/vterm.py --resize`.
The test drives all 25 interactive applications in both color modes, adding
50 cases plus two burst checks. Each application stays open as the terminal changes size. It starts
at 40×10, visits 72×17, 71×17, 60×17, 59×17, 26×6, 16×4, 4×2, 1×1 and
96×24, then returns to 40×10. It checks compact labels at 16×4 and compares
the final screen with the original frame.

After each resize the test waits for the application to draw on its own.
It saves every row, clears only the emulator's display and sends a focus-in
event to request a full repaint. Both screens must match down to the trailing
spaces. Keeping the application open preserves the selected cell, scroll
position and draft. This catches stale text even when a later resize would
erase it. The review runs on a staged file in a temporary repository.
Stream reads a pipe that stays open.
Animations use reduced motion so time does not change the reference screen.
Meter is an output-only command, covered separately by the progress checks.

### Why queued output needs a separate check

A PTY read can contain output for more than one size. During a Changes
stress test, a single 3,730-byte read held a 105×10 split view (3,697 bytes,
including double-width Japanese characters) followed by a 1×1 view (33
bytes). Feeding both into a 1×1 libvterm 0.3.3 screen crashed the test
process in `vterm_input_write`. The same two frames replayed at their own
sizes passed 100 times.

The regression test deliberately leaves the wide view unread before
shrinking. It also sends 13 bursts of 18 resize requests per color mode.
After each burst, the test drains the PTY as raw bytes and requests an
independent full repaint. That repaint must already be present at the end
of the drained output. Only the verified frame for the final size enters
libvterm. A one-column screen rejects wide text before the native call.
The test compares the collapsed and restored views against reference
screens. It does not infer which intermediate sizes the OS coalesced.

The [Preferences](PREFERENCES.md) test opens the editor’s key guide at 24×6,
scrolls to the final shortcut and closes the guide. It opens a confirmation
with Ctrl+S, then its own guide with F1. At 23×5 the controls disappear.
Enter must have no effect. After resizing back to 24×6, the test compares
the guide, confirmation and editor with their earlier screens as it returns
through each layer.

The settings test also toggles the last checkbox and compares the 44×5 and
16×4 screens with both [layout guides](ARRANGE.md#keep-the-active-field-when-space-runs-out).
It shrinks the form to 4×2 and 24×1, then checks that the original fields
and the edit reappear together at 44×5.

Add `--stream` for two checks of a pipe reader with a separate controlling terminal. The test writes the UTF-8 bytes for a wave emoji across two writes, an embedded terminal title sequence and a final unterminated line. It compares the three visible rows, including the replacement characters. The [pipe test](../tests/streaming.py) separately checks that partial records are withheld and no title command reaches the terminal.

Use `python3 tests/vterm.py --live` with a matching Linux native library to exercise [live CLI progress](LIVE.md). It checks the cursor and the surrounding text when a joined emoji at the right edge could wrap. The test also starts a progress display at the bottom of the screen, inserts twelve permanent log records, shrinks the display, commits the result and checks that the next prompt starts on a fresh line. It then expands a new block and erases it, checking that earlier output stays in place.

The Python comparisons cover visible characters and spaces, including
trailing blank cells. The separate C check below reads colors and styles.
Neither test measures cursor appearance or font rendering.

To check text updates against a terminal with a different Unicode version,
build the shared library too. From the repository root, run
`zig build apps native` and `python3 tests/vterm.py --width`.
The two extra checks draw into a fresh screen, cover the glyph with ASCII,
then put it back using only the changed cells. They compare the glyph area,
the columns on both sides and an idle render in fullscreen and inline mode.
The cases include [spacing vowels, decomposed Hangul, flags and joined emoji](TEXT-WIDTH.md).

To run all 85 Python cases with the matching applications and library, use
the following commands. Older SDKs have a different set of applications.

```sh
zig build apps native -j2
python3 tests/vterm.py --prefix zig-out --resize --stream --live --width
```

## Check colors and text styles

The [C test](../tests/vterm_style.c) sends the renderer's output to libvterm
and compares the resulting screen with `tidal_cell_at`. It changes just
the foreground, background or attributes on different rows. The last row
alternates between a wide glyph and two narrow characters at the right edge.
An underlined row of spaces makes stale backgrounds visible.

The test cycles through RGB, 256 colors, monochrome and RGB again. For
indexed output it checks that the terminal receives the palette index
returned by `tidal_indexed_color`. It tests all 32 combinations of bold,
italic, underline, reverse and strikethrough. libvterm 0.3 has no dim field.
Each of the 256 frames across fullscreen and inline mode must leave the
terminal's drawing attributes at their defaults and emit no bytes on repeat.

On Linux x86-64 with the SDK, a C11 compiler and the libvterm development
package, run the following commands. The application library itself has
no libvterm dependency.

```sh
work=$(mktemp -d)
cc -std=c11 -Wall -Wextra -Werror -Idist/linux-x64/include tests/vterm_style.c \
  dist/linux-x64/lib/libtidal_static.a -lvterm -o "$work/style"
"$work/style"
```
