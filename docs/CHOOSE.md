# Choose files from a pipeline

[日本語](CHOOSE.ja.md) · [Terminal I/O](TERMINAL.md) · [Example](../examples/choose.zig)

The [Zig chooser](../examples/choose.zig) reads candidates from stdin, searches on the foreground terminal and writes the result to stdout after restoring the terminal. Use `--read0` and `--print0` together to preserve filenames that contain spaces, newlines, backslashes or invalid UTF-8. The [Go and Rust examples](TERMINAL.md) support the default UTF-8 line workflow.

The picker takes six lines in a Linux or macOS foreground terminal. In an attached Windows console it uses the full screen. See the [cmd.exe example](TERMINAL.md) for file redirection. Use a byte-preserving pipe when forwarding raw filenames.

With one selection, the empty filter shows **↑↓**, **Enter** and **Esc** as space allows. Type to use the entire line for your query. The shortcuts leave all five result rows available in a six-line prompt. In a Zig app, call `picker.drawPrompt(canvas, theme)` for this layout or `picker.draw(canvas, theme)` to supply your own hints.

## Find the last commit touching one file

From a Git worktree on Linux or macOS, build with Zig 0.14.1. Run the following in Bash.

```bash
zig build apps
git ls-files -z | zig-out/bin/choose --read0 --print0 |
  while IFS= read -r -d '' path; do
    git --literal-pathspecs log -1 --format='%h %cs' -- "$path"
  done
```

Type part of a filename, move with ↑ or ↓ and press Enter. Git prints the most recent commit hash and date for the selected file. Esc or Ctrl+C cancels without running the loop body. For a large repository, narrow the input with `git ls-files -z -- src/`.

The loop reads through the NUL separator and keeps the filename in one quoted argument. `--literal-pathspecs` makes Git treat wildcard characters literally. Avoid shell command substitution for raw output because it cannot retain NUL bytes and strips trailing newlines. Keep the downstream command safe for arbitrary filenames too.

For a readable preview, omit `--print0`. Search the source tree with `find src -type f -print0 | zig-out/bin/choose --read0`. Limiting the search to `src` keeps build caches and dependencies out of the 256 KiB input budget. The selected label prints on one line. Use `--help` to see the options without reading stdin.

## Collect files across several searches

Select a test and its source file even when their names differ. The prompt keeps its checks when the query changes. Two rows with the same label remain independent.

```sh
git ls-files -z -- src/ tests/ | zig-out/bin/choose --multi --read0 --print0 |
  python3 -c 'import sys
for path in sys.stdin.buffer.read().split(b"\0"):
    if path:
        print(repr(path))'
```

1. Type `src/picker.zig`. Press **Tab** to check the source file. With several matches, Tab also moves down. **Shift+Tab** toggles and moves up. **F2** toggles in place.
2. Press **Ctrl+U** to clear the query. Search for `choose.py`. The footer counts every check, including any hidden by the search.
3. Press **Ctrl+T** to check every match. A second press clears those matches. Checks outside the filter stay as they were.
4. Press **Enter** to write both paths in input order. If you have no checks, Enter takes the highlighted path. **Esc** in search cancels the whole selection.

### Review the output before writing it

In a build from this checkout, press **F3** after step 3 to see exactly what Enter will write, even when the current search has no matches. The list opens on the highlighted item if it is checked. Otherwise it starts at the first checked item. This extra step is optional.

- **F2** removes an item. It stays in place with an empty box so a second F2 can restore it. The position at the top counts the rows you opened. **Enter 2** at the bottom means two records will go to stdout.
- **↑↓**, **Home**, **End** and **PgUp/PgDn** move through the list. **←→** scrolls a long name on the current row. Only its escaped display label moves.
- **Enter** writes the remaining checks. When the last check is gone, Enter does nothing. Restore an item with F2 or return to search.
- **Esc** or **F3** returns to the same query, caret and list position with your changes intact. Press Esc again to cancel.

The Go and Rust examples and Python’s `pick_many()` support review with the matching native library. v2.0.0 predates it.

**Shift+Up/Down** extends a range. Reverse direction to shrink it and restore the previous checks. Embedded pickers also accept clicks and Shift+click. Inline prompts leave mouse tracking off. Space remains searchable text. `--multi` and `--filter` are mutually exclusive.

A **↔** in place of a label means no identifying character fits. Widen the terminal, move to another row or press Esc. You cannot choose or check that row. A range or Ctrl+T leaves the checks unchanged if any target is unreadable. Existing checks still count. For paths made of ASCII spaces, use `--read0 --print0` with NUL-separated input. The picker displays edge spaces as `\x20` and writes the original bytes.

## Search without opening a terminal

```sh
printf 'London\n東京\nLima\n' | zig-out/bin/choose --filter '京'
git ls-files -z | zig-out/bin/choose --read0 --filter '.zig'
```

`--filter QUERY` or `--filter=QUERY` emits all matching records in input order, including duplicates. An empty query matches every record. The interactive picker and filter search the **display label** using substring matching with Unicode simple case folding and no normalization. Use `--filter 'report\n'` to match a visible escape sequence. Filters are literal text and do not interpret backslashes as shell escapes or regular expressions. Add `--print0` and pipe into a NUL-aware consumer to keep the original bytes.

| Input | Default output | Output with `--print0` |
| --- | --- | --- |
| Default UTF-8 lines | Original line plus LF | Original line plus NUL |
| `--read0` byte records | Escaped display label plus LF | Original bytes plus NUL |

Line mode accepts LF or CRLF and rejects invalid UTF-8 and C0, DEL or C1 controls. Spaces and literal backslashes are preserved. NUL mode treats only NUL as a delimiter. Both modes allow a missing final delimiter and reject empty records.

In NUL mode, a newline appears as `\n`, a tab as `\t`, a carriage return as `\r` and a backslash as `\\`. For example, a filename containing a literal backslash followed by the letter n displays as `\\n`. Invalid bytes, controls, the first or last byte if it is a space, and Unicode scalars the renderer cannot show independently use lowercase byte escapes such as `\xff`. Ordinary text such as `東京` remains readable. Narrow picker rows can clip long labels. Selection always uses the original record index.

## Limits and exit status

- Supply a pipe or redirected file containing 1 byte to 256 KiB including separators. Use up to 4,096 nonempty records, each at most 4,096 bytes before escaping. The entire list is validated before selection or output.
- The interactive query and `--filter` accept up to 4,096 UTF-8 bytes. Search a substring if an escaped label exceeds that length. The chooser reserves up to 1 MiB for escaped text, two arrays of record slices and one array of indices. Input, query storage and the six-row terminal UI are separate.
- Interactive mode requires a foreground controlling terminal. Filter mode needs no terminal. `--print0` refuses terminal stdout in either mode. Diagnostics go to stderr without echoing untrusted records.

| Command | Exit 0 | Exit 1 | Exit 2 |
| --- | --- | --- | --- |
| Interactive | Selected records or cancelled with empty stdout | Input, terminal or output error | Invalid arguments |
| `--filter` | One or more matches | No match, empty stdout | Invalid arguments, input or output error |
| `--help` | Printed help | Output error | Invalid arguments |

## Use the record parser from Zig

[ui.records](../src/records.zig) borrows the input. Keep it immutable and alive until `list.deinit()`. Pass `list.labels` to `ui.Picker.initLinePrompt`. Use the original index from `.chosen` to access `list.values[index]`. The helper never opens a terminal or writes to a file.

For multiple selection, `ui.MultiPicker` adds two bits of scratch space per label. Use `ui.MultiPicker.Storage` for fixed lists. For a piped prompt, wrap the initialized line picker with `ui.MultiPicker.fromPicker` and supply `ui.MultiPicker.bytesFor(count)` bytes. Keep the storage in place. The filter, keyboard and mouse share one state. A form can use `UI.picker(.files)` for either model. Tab traverses controls there, so use F2 to toggle.

```zig
const std = @import("std");
const ui = @import("tidal");

test "select a filename with an embedded newline" {
    var list = try ui.records.parse(std.testing.allocator, "a\x00notes\n2026\x00", .nul);
    defer list.deinit();
    var indices: [2]usize = undefined;
    const hits = try list.matching("NOTES", &indices);
    try std.testing.expectEqual(1, hits.len);
    try std.testing.expectEqualStrings("notes\\n2026", list.labels[hits[0]]);
    try std.testing.expectEqualStrings("notes\n2026", list.values[hits[0]]);
}

test "pick two distinct files with the same label" {
    const labels = [_][]const u8{ "main.zig", "task.py", "main.zig" };
    var storage = ui.MultiPicker.Storage(labels.len, 64){};
    var files = try storage.init(&labels);
    _ = files.handle(.{ .key = .{ .code = .char, .cp = 'z' } });
    _ = files.handle(.{ .key = .{ .code = .char, .cp = 't', .mods = .{ .ctrl = true } } });
    try std.testing.expect(files.handle(.{ .key = .{ .code = .enter } }) == .confirmed);
    var indices: [labels.len]usize = undefined;
    try std.testing.expectEqualSlices(usize, &.{ 0, 2 }, try files.collect(&indices));
}
```

For one arbitrary byte string, `try ui.records.writeLabel(writer, bytes)` writes the escaped label without a delimiter. A buffer of four times the input length suffices.

## Embed a picker

All indices below refer to the original list and start at zero. Read the checked set after confirmation. The highlighted row is only a preview. Reset clears both query and checks.

| Host | Create | Read checks |
| --- | --- | --- |
| [Zig](../src/multi_picker.zig) | `try storage.init(&labels)` | `files.checked()` iterator or `try files.collect(&out)` |
| [Rust](../bindings/rust/README.md) | `MultiPicker::new(&labels)?` | `picker.checked()?` |
| [Go](../bindings/go/README.md) | `tidal.NewMultiPicker(labels)` | `picker.Checked()` |
| [Python](../bindings/python/README.md) | `MultiPicker(labels)` | `picker.checked` |
| [JavaScript and TypeScript](../bindings/js/README.md) | `ui.picker(labels, {multiple: true})` | `picker.checked` |
| [C](../include/tidal.h) | `tidal_picker_create_multi(bytes, len)` | `tidal_picker_checked(p, out, capacity)` |

### Let an embedded picker use F3

Embedded multi-pickers leave F3 to the app by default. Enable review if the picker owns that key. Route Esc to an open review before dismissing a parent dialog. Redraw after entering or leaving review. Until then the picker ignores clicks and Enter.

| Host | Enable review | Is it open? |
| --- | --- | --- |
| Zig | `picker.setReviewEnabled(true)` | `picker.reviewing()` |
| Rust | `picker.set_review_enabled(true)?` | `picker.reviewing()` |
| Go | `err := picker.SetReviewEnabled(true)` | `open, err := picker.Reviewing()` |
| Python | `picker.set_review_enabled(True)` | `picker.reviewing` |
| JavaScript and TypeScript | `picker.setReviewEnabled(true)` | `picker.reviewing` |
| C | `tidal_picker_set_review_enabled(p, 1)` | `tidal_picker_reviewing(p)` |

While open, the count includes removed rows. The selected index still addresses the original input. Changing a check from application code or disabling review restores search. On entry, the Zig controller reuses its match buffer. On return, it reruns the saved query against the same labels.

### Explain why Enter is unavailable

In this checkout, ask the picker before painting a confirmation hint. Read it again when handling a separate button. The query, selection and checks stay unchanged. The actual Enter event still goes to the picker. Your app decides which control has focus and whether the action is enabled.

| Host | Inspect plain Enter | Can accept |
| --- | --- | --- |
| Zig | `picker.confirmation()` | `state.canConfirm()` |
| Rust | `picker.confirmation()` | `picker.can_confirm()` |
| Go | `state, err := picker.Confirmation()` | `err == nil && state.CanConfirm()` |
| Python | `picker.confirmation` | `picker.can_confirm` |
| JavaScript and TypeScript | `picker.confirmation` | `picker.canConfirm` |
| C | `uint32_t state = tidal_picker_confirmation(p);` | `state == TIDAL_CONFIRM_CURRENT \|\| state == TIDAL_CONFIRM_CHECKED` |

Suppose two jobs have the same title. On one line, Down changes the source index. The text can be identical before and after the next paint. An immediate Enter waits for the new preview. A zero-byte terminal diff still counts as a repaint.

| Zig value | Meaning for the user |
| --- | --- |
| `current` | Accept the highlighted item. A multi-picker with no checks adds this item on Enter. |
| `checked` | Accept the checked set, including hidden items. The visible list can be empty. |
| `pending_paste` | Wait for the end of the paste. |
| `rejected` | The last edit failed. Edit, clear or navigate to choose again. |
| `too_small` | Give the picker more room. |
| `stale` | Redraw the results after a preview change or a click on an old row. |
| `no_matches` | Change the filter or supply items. |
| `unreadable` | Make room for a legible label or supply a visible name. |

The native and Wasm controllers remember the surface they last drew into. Changing its size or closing it retires the old rows, even if the size changes back. Redraw before accepting clicks, range edits or Enter. The query and checks survive. A pending or rejected paste still takes precedence. Keyboard-only clients can confirm before the first draw.

In a Zig app that owns its canvas, call `picker.invalidateView()` when that view disappears. This works on both `Picker` and `MultiPicker`.

Use a matching native library or Wasm from the checkout. v2.0.0 predates this function. See the [Zig 0.17.1 adapter](../bindings/zig17/README.md#search-projects-and-pipe-a-choice) for older SDKs and [the cross-language test](../tests/picker_parity.py) for the duplicate-label case.
