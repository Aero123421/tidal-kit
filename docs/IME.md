# Japanese input in Compose

With xterm and Fcitx 5, the input method displays the pending reading
(preedit) and conversion candidates. [Compose](TEXTAREA.md) receives the
committed UTF-8 text. This distinction matters for Esc and Enter. During
composition they can cancel or accept a conversion. Once the input method
releases those keys, Esc cancels the draft and Enter inserts a newline.

![xterm shows the reading, conversion, and committed Japanese text on a fresh line and between Y and Z](ime.png)

Each row shows the reading, conversion and final text, from left to right.
The bottom row starts with the caret on `Z` in `XYZ`.

## Repeat the check by hand

Use a UTF-8 xterm on a trusted X11 desktop where Fcitx 5 and Anthy already
work. The tested input group used a US keyboard and Anthy with romaji input,
toggled by Ctrl+Space. Start with the US keyboard active. From the SDK root,
run the block below. For a source build, substitute `zig-out/bin/compose`
after running `zig build apps`.

```sh
(
  set -eu
  result=$(mktemp)
  trap 'rm -f "$result"' EXIT
  before=$(stty -g)
  dist/linux-x64/bin/compose >"$result"
  after=$(stty -g)
  od -An -tx1 "$result"
  test "$before" = "$after"
  printf 'X日本語\nok' | cmp - "$result"
  echo 'PASS: terminal settings and submitted bytes match'
)
```

1. Type uppercase `X`. Switch to Anthy, type `aiu` and press Esc while the
   reading is still pending. Compose should stay open with just `X`.
2. Type `nihongo`. Look for `にほんご` near the cursor. Press Space to convert
   it to `日本語`, selecting that candidate if necessary. Press Enter to commit.
   The first line should read `X日本語` with the cursor immediately after it.
3. Switch back to the US keyboard. Press Enter, type `ok` and press Ctrl+S.

Expect exit status 0, unchanged terminal settings and these 13 bytes.
The only newline is the `0a` between the two lines.

```text
58 e6 97 a5 e6 9c ac e8 aa 9e 0a 6f 6b
```

## Tested configuration

The Linux x64 Zig example passed on Debian 13 with `LC_ALL=ja_JP.UTF-8`,
`XMODIFIERS=@im=fcitx` and `xterm -u8 -xrm 'XTerm*inputMethod: fcitx'`.
The test used a private home directory, authenticated Xvfb display and
separate D-Bus session. xdotool sent individual keys through X11. Screenshots
showed the pending reading, conversion and committed text. A separate run
with `XTerm*preeditType: Root` submitted exactly `日本語`.

Debian package versions were xterm `398-1`, xvfb `2:21.1.16-1.3+deb13u4`,
xdotool `1:3.20160805.1-5.1`, fcitx5 `5.1.12-2`, fcitx5-anthy `5.1.6-1`,
libanthy1t64 `1:0.4-3+b1` and anthy-common `1:0.4-3`. The locally extracted
Anthy library used a relocated dictionary configuration. It reported a
profile directory warning, so the check makes no claim about learned
preferences. Coverage is limited to this XIM setup. Other terminals,
Wayland and other input methods remain unverified by this check.

The [standard xterm test](XTERM.md) runs separately and skips IME conversion.

## Check where the IME opens

In full-screen Compose with xterm’s default preedit style, the reading and
conversion popup appeared directly below the caret in both checks.

- Start with an empty draft and switch to Anthy before typing anything.
  Convert `nihongo` and commit. The popup aligns with the first editable
  cell and the submitted text is `日本語`.
- In a fresh draft, type `XYZ` with the US keyboard and press Left once.
  Switch to Anthy and repeat the conversion. The popup aligns with the
  caret on `Z` and the submitted text is `XY日本語Z`.

An inline session returns to the first row of its block after each frame.
It can honor a cursor position on that row only. The host terminal and
input method ultimately decide where composition UI appears. In the
[Choose prompt](TERMINAL.md), switching to Anthy after `X` and after `XY`
moved the popup by exactly one cell. The popup briefly covered part of
the list below the filter. Committing `日本語` after `XY` and selecting
`XY日本語Z` returned that line plus LF and preserved the preceding output.

## Anchor a custom input

The **caret** is the visible insertion point painted by the editor. The **text cursor** is a request to place the terminal’s hidden cursor at that cell after rendering. An input method may use the position to place its popup. Setting an anchor alone paints no caret and does not start composition.

Native `Field` and `TextArea` controls and JavaScript’s `LineEditor` request the position when drawn with focus. Pass the correct focus state on every draw. For custom inputs, use this sequence.

1. Clear or repaint the input area. Compute the caret position **after** horizontal scrolling and clipping. Count displayed cells from zero. A native `Field` cursor counts UTF-8 bytes and a `LineEditor` cursor counts JavaScript UTF-16 code units. Neither is a terminal column. At the end of `A海`, the byte offset is 4, the JavaScript offset is 2 and the column is 3.
2. Mark the glyph at the caret, for example with reverse video. Use both columns of a wide glyph and anchor at the first. At the end of a line reserve one blank cell. Scroll to keep that cell visible.
3. Request the position on the focused screen before the frame is presented. The last valid request wins. Clear it when focus leaves or a dialog covers the input. Clearing the whole grid also drops the request. Recompute after a resize.

| Binding | Request | Clear | Inspect |
| --- | --- | --- | --- |
| Zig canvas | `c.setTextCursor(x, y)` | `c.clearTextCursor()` | `screen.textCursor()` in tests |
| Rust | `ui.set_text_cursor(Some((x, y)))?` | `ui.set_text_cursor(None)?` | `ui.text_cursor()` |
| Go | `ui.SetTextCursor(x, y)` | `ui.ClearTextCursor()` | `x, y, ok, err := ui.TextCursor()` |
| Python | `ui.set_text_cursor(x, y)` | `ui.clear_text_cursor()` | `ui.text_cursor` |
| JavaScript | `ui.setTextCursor(x, y)` | `ui.clearTextCursor()` | `ui.textCursor` |
| [C](../include/tidal.h) | `tidal_set_text_cursor(ctx, x, y, 1)` | `tidal_set_text_cursor(ctx, 0, 0, 0)` | `tidal_text_cursor(ctx, out)` |

The full surface uses absolute coordinates. A Zig canvas view or JavaScript region takes local coordinates and clears only a position inside it. The JavaScript region getter also returns local coordinates. In C, provide `uint32_t out[2]` and read the two little-endian words only on success. In Go check errors from both setter calls.

The [headless examples](TEST-SCREEN.md) check the position the renderer **requested**. They cannot locate the actual candidate window, emulate a conversion, or detect keys consumed by the IME. To verify a different host, repeat the manual checks at the start and in the middle of a line and compare the submitted bytes. The xterm observations above cover the Zig applications only.

## Other scripts and paste

In a second Linux x64 run with xterm, X11 and Fcitx 5, converting `日本語` in Projects filtered the list to `日本語ガイド`. Enter opened its review screen. Esc during conversion in Compose cancelled preedit and left the editor open. Submitting the draft returned the exact text `X日本語`, a newline and `ok`.

Shift+Insert from the X11 primary selection preserved a 124-byte draft with Japanese, Korean, flags and joined emoji. In Choose, `КИЇВ` matched `Київ`. A decomposed Korean syllable and a joined kiss emoji also matched their original labels. All of these checks restored the terminal settings.

There are two limits worth testing in your own setup.

- The xterm and font combination displayed only the first jamo of `한` and the first person in `👩🏻‍❤️‍💋‍👨🏾`. The following text aligned and the submitted bytes were intact. [Cell width](TEXT-WIDTH.md) and font shaping are independent.
- A 700 ms pause in the middle of a UTF-8 character exceeded the 500 ms incomplete input timeout and produced replacement characters. The same bytes arrived intact inside bracketed paste. Prefer bracketed paste for input arriving in chunks over a slow connection.

These checks cover one X11 setup. Korean input method composition and Wayland still need separate runs.
