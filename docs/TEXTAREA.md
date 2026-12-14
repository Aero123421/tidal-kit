# Edit a multiline draft

A message, commit description or note often needs a real newline. `TextArea` keeps a bounded UTF-8 document, selection, local clipboard and undo history in the Zig editor. It leaves submission and persistence to the app.

For Japanese input and caret positioning see [Compose with an IME](IME.md).

## Try it in a shell

Run these commands in the SDK root on Linux or macOS with a foreground terminal. If you have the full SDK ZIP, skip the first command and run `sh demo.sh compose` for the Zig example. The Rust and Go examples use the [static SDK](INSTALL-NATIVE.md).

```sh
zig build apps native-static -Doptimize=ReleaseSafe
zig-out/bin/compose
cargo run --manifest-path bindings/rust/Cargo.toml --offline --features static --example compose
(cd bindings/go && CGO_ENABLED=1 go run -tags tidal_static ./cmd/compose)
```

Type two lines, press Ctrl+Z to undo an edit and Ctrl+Y to redo it. Ctrl+S submits the exact bytes after leaving the screen. Esc or Ctrl+C cancels with empty stdout. No newline is added. Both cancellation and an empty submission produce zero bytes. If an application needs to distinguish them, return the submit flag or define a separate exit code.

If Compose rejects an edit or paste, Ctrl+S waits for you to resolve it. Make a successful edit or press F2 to keep the previous draft, then press Ctrl+S. F2 is useful when the draft already fills the 64 KiB limit. If your terminal intercepts F2, you can delete a character and retype it.

For a pipeline, try `zig-out/bin/compose | wc -c`. The editor stays on the [controlling terminal](TERMINAL.md). Use `--snapshot` on any example without a terminal to see a 60 × 12 sample draft. The [interaction tests](../tests/compose.py) use the three examples with separate stdout, including a reader that delays consumption until the terminal has been restored.

## Embed the editor

After cancelling a streamed paste, discard the remaining bytes through its end marker. Passing those events to the editor returns a rejection. A fresh begin followed by an immediate end is an empty paste and returns ignored. Both leave text, selection and revision unchanged.

| Host | Create a 64 KiB draft | Example |
| --- | --- | --- |
| Zig 0.14.1 | `try ui.TextArea.init(allocator, "", 65536)`, then defer `deinit()` | [Compose](../examples/compose.zig) · [Form controls](COMPONENTS.md) |
| Rust | `TextArea::new("", 65536)?`, dropped with the model | [Compose](../bindings/rust/examples/compose.rs) · [State and events](RUST-COMPONENTS.md#edit-multiline-text) |
| Go | `editor, err := ui.NewTextArea("", 65536)`, then defer `editor.Close()` after checking the error | [Compose](../bindings/go/cmd/compose/main.go) · [State and events](GO-COMPONENTS.md#edit-multiline-text) |
| Python | `with TextArea("", max_bytes=65536) as editor:` | [Python guide](../bindings/python/README.md) · [Examples and tests](../bindings/python/test_tidal.py) |
| JavaScript and TypeScript | `const editor = ui.textArea({ maxBytes: 65536 })` on a live screen | [Submit a note](../bindings/js/README.md#edit-a-multiline-note) · [Typed client](../tests/editor_parity/main.mts) |
| C | `tidal_textarea_create(NULL, 0, 65536)`, check for NULL, destroy once | [Native ABI](../include/tidal.h) · [Caller test](../tests/compat.c) |

Route shortcuts such as Submit before forwarding normal key events. Route all paste events to the same owner. A completed paste is one edit. A lost focus, an unfocused draw or an intervening key cancels partial input. When a control is removed mid-paste, cancel it explicitly in Zig or keep it unfocused for a draw. Typed forms handle this routing with `V.textArea(.body)`. In a form, Tab and Shift+Tab move focus. When used directly, Tab inserts a tab.

If the host already buffers an entire paste, submit the bytes in a single call. Zig uses `pasteBytes(bytes, truncated)`, Rust uses `paste(bytes, truncated)`, Go uses `Paste(data, truncated)` and C uses `tidal_textarea_paste`. Python and JavaScript receive a complete paste event. Set the truncation flag if the host lost any bytes. The editor rejects that paste, preserves the selection and ends the drag. Feed each paste once, through either the stream or the complete event.

JavaScript and TypeScript editors share their creating screen's Wasm memory. Call `editor.destroy()` to release an editor early. Destroying the screen closes any remaining editors. Read `editor.selectedText` for the selected substring. The selection offsets count UTF-8 bytes, so passing them to `String.slice` can return unrelated text.

Draw into the available area on every frame. Request a redraw for a move or edit. On rejection, keep the draft and the warning. Check for an unresolved rejection in the submit handler, since a paste and a shortcut can arrive before another draw. Clear the warning after a successful edit or explicit acknowledgment. Moving the cursor leaves the warning in place. Enter inserts a line break.

Mouse events use absolute terminal coordinates from the last draw. Forward a left drag through release, including events outside the view. Drag past an edge to scroll the selection. A stationary click places the cursor even if the active line scrolls horizontally between press and release. Shift+click extends the selection. Underlining marks the selection. Reverse video marks the caret, including when it follows the last selected character. A reversed, underlined cursor means the character under it is selected. A key, paste, wheel scroll, changed bounds or loss of focus ends the drag.

## Accept a draft

The preview and recovery copy can always use the current text. For Send, Save or Print, read the draft **in the action handler** using the guarded call below. Test for the blocked result explicitly. An empty document is a valid submission.

| Host | Read a complete draft | Blocked result | Keep the previous text |
| --- | --- | --- | --- |
| Zig 0.14.1 | `draft.submission()` | `null` | `draft.acknowledgeRejection()` |
| Rust | `draft.submission()?` | `None` | `draft.acknowledge_rejection()` |
| Go | `text, ok, err := draft.Submission()` | `!ok` after checking `err` | `draft.AcknowledgeRejection()` |
| Python | `draft.submission()` | `None` | `draft.acknowledge_rejection()` |
| JS and TypeScript | `draft.submission()` | `null` | `draft.acknowledgeRejection()` |
| C | `tidal_textarea_submission(draft, out, capacity)` | `UINT32_MAX` | `tidal_textarea_acknowledge_rejection(draft)` |

The Zig slice is borrowed until the next edit. Check errors in Go. In C, first query the byte length with `NULL, 0`. Check for `UINT32_MAX` before allocating. Keep the editor unchanged until the copy returns. A short buffer stays untouched, and a successful copy has no terminator.

- While a streamed paste is in progress, pressing Save or Keep leaves the paste alone. Python and JavaScript normally receive a single complete paste event.
- A rejected user edit or interrupted paste blocks submission. A successful edit, including undo or redo, loading a document with `set`, or an explicit Keep action restores it. Moving the cursor, resizing, an empty paste and marking a revision saved leave a rejection in place.
- Keep only acknowledges the warning. It preserves the selection, text, undo history and saved revision. The user can then choose whether to submit. Handle errors from programmatic `set` and `insert` directly. Pass user paste data through the paste API to record rejection.

Build the bindings and native library from the same checkout. The [Zig 0.17 adapter](../bindings/zig17/README.md) also supports older libraries and reports when guarded reads are unavailable.

## Grow a draft as you type

For a message box above a conversation, turn on wrapping once. During layout, measure at the **inner width** after borders and padding. Limit the height to the smaller of the space left and six rows. Draw into a rectangle of that height, anchored at the bottom. A longer draft scrolls inside the box. Measuring at another width leaves the last drawn mouse targets in place.

| Host | Enable word wrap on `d` | Measure up to six rows at width `w` | Restore horizontal scrolling |
| --- | --- | --- | --- |
| Zig | `try d.setWrap(.word)` | `d.heightForWidth(w, 6)` | `try d.setWrap(null)` |
| Rust | `d.set_wrap(Some(Wrap::Word))?` | `d.height_for_width(w, Some(6))?` | `d.set_wrap(None)?` |
| Go | `d.SetWrap(tidal.WrapWord)` | `d.HeightForWidth(w, 6)` | `d.SetWrap(tidal.WrapNone)` |
| Python | `d.wrap = "word"` | `d.height_for_width(w, 6)` | `d.wrap = None` |
| JS and TypeScript | `d.wrap = "word"` | `d.heightForWidth(w, 6)` | `d.wrap = null` |
| C | `tidal_textarea_set_wrap(d, TIDAL_WRAP_WORD)` | `tidal_textarea_height(d, w, 6)` | `tidal_textarea_set_wrap(d, TIDAL_WRAP_NONE)` |

Check errors in Go. In C the setter returns 1 on success and measurement returns `UINT32_MAX` on error. Use widths from 0 through 8,192. A width or limit of zero yields zero rows.

- **What wraps.** Word mode prefers a break after an ASCII space or tab. [Prose mode](DOCUMENT.md#choose-a-line-break) adds East Asian break opportunities and keeps common punctuation with its neighbors when possible. Glyph mode fits as many grapheme clusters as it can per row. All three keep indentation, trailing spaces and line endings. Tab stops restart at the left of each visual row. A cluster wider than the entire box appears as `…`. Selecting it still selects the original text.
- **Where the caret goes.** At width three, `abcdef` needs three editable rows. The third holds the insertion point after `f`. A full row just before a newline also needs that cell. The [read-only document](DOCUMENT.md) has no caret to accommodate.
- **What stays stable.** Wrapping leaves the saved revision, selection, paste and undo history intact. Redraw after changing the mode. Up, Down, Page Up and Page Down now use the visible rows. Home, End, the reported position and `moveTo` use the original lines. Selection offsets still count UTF-8 bytes.

Try `zig-out/bin/compose --wrap=word --snapshot`. Compare `--wrap=glyph` and `--wrap=prose`, then remove `--snapshot` and resize while typing. Rust and Go accept the same options. Submitting never adds a newline at a visual break.

## Jump to a search result or a diagnostic

Use the two byte offsets from [a search match](TEXT-SEARCH.md#select-the-match) or your parser. Apply them to the same document revision. For an error reported as a line and a display column, use the last column of the table. Rows and columns start at zero.

| Host | Select from `a` to `b` | Read selected text | Move to a cell |
| --- | --- | --- | --- |
| Zig | `try d.selectBytes(a, b)` | `d.selected()` | `d.moveTo(.{ .row = r, .column = c }, false)` |
| Rust | `d.select_bytes(a, b)?` | `d.selected_text()?` | `d.move_to(r, c, false)?` |
| Go | `d.SelectBytes(a, b)` | `d.SelectedText()` | `d.MoveTo(r, c, false)` |
| Python | `d.select_bytes(a, b)` | `d.selected_text` | `d.move_to(r, c)` |
| JavaScript and TypeScript | `d.selectBytes(a, b)` | `d.selectedText` | `d.moveTo(r, c)` |
| C | `tidal_textarea_select(d, a, b)` | `tidal_textarea_selected(d, out, capacity)` | `tidal_textarea_move_to(d, r, c, 0)` |

Pass `b < a` to put the cursor at the beginning of a selection. A nonempty selection expands to whole [Unicode 17 extended grapheme clusters](TEXT-WIDTH.md), including CRLF. With `a == b`, a caret inside a cluster moves to its left edge. An offset inside a UTF-8 code point or past the end fails without moving the previous selection. Check the result before replacing anything. Go returns an error and C returns zero for an invalid selection. In C, the selected-text call returns the required byte count, leaves a short buffer untouched and adds no terminator.

Cell movement clamps to the document. Inside a tab or a double-width glyph the cursor stops at its left edge. To extend a selection from its anchor, pass true as the final argument (`extend=True` in Python, `1` in C). A successful move or selection ends an active drag and cancels an unfinished paste. It leaves undo and redo history intact. Redraw to reveal the cursor. The [single-line field](COMPONENTS.md) also supports selecting and reading bytes in Zig, C, Rust, Go and Python.

## Search without copying the draft

Search starts after the selection and wraps once. A backward search starts before the selection and places the caret on the left side of a hit. Exact matching is the default. Enable [Unicode simple case folding](TEXT-SEARCH.md) to find `Kſ` with `ks`. Disable wrapping to stop at a boundary.

Queries can contain up to 512 UTF-8 bytes. A hit selects whole grapheme clusters, including CRLF. It ends a pending drag or paste. An empty query, a miss or an error leaves the previous selection in place. Replace only after a successful match.

| Host | Select the previous case-insensitive match |
| --- | --- |
| Zig | `try draft.find("ks", .{ .backward = true, .ignore_case = true })` |
| C | `tidal_textarea_find(draft, query, n, TIDAL_SEARCH_BACKWARD \| TIDAL_SEARCH_IGNORE_CASE) == 1` |
| Rust | `draft.find("ks", SearchOptions { backward: true, ignore_case: true, ..Default::default() })?` |
| Go | `draft.Find("ks", tidal.SearchOptions{Backward: true, IgnoreCase: true})` |
| Python | `draft.find("ks", backward=True, ignore_case=True)` |
| JS and TypeScript | `draft.find("ks", { backward: true, ignoreCase: true })` |

## Know when it is safe to close

A revision is a token for one version of one editor. Selecting text leaves it alone. Undo and redo restore earlier tokens, so undoing to the saved version clears the modified flag. A new edit on another branch gets its own token even if it produces the same bytes.

1. Read the revision and copy the text on the owning thread without processing another event in between. Go's `TextWithRevision()` returns the pair under a single lock. In Zig, copy the borrowed slice before sending work to a background writer.
2. Serialize writes to the same file. Only after a write succeeds, pass its captured revision to the editor. If the user typed during the write, the newer content stays marked as modified.
3. For a quit prompt, inspect the modified flag again after acknowledging the write. A successful `set` loads a clean document and invalidates older tokens. Discard results from a previous editor instance.

| Host | Version | Acknowledge a write | Unsaved edits |
| --- | --- | --- | --- |
| Zig | `draft.revision()` | `try draft.markSavedAt(rev)` | `draft.modified()` |
| C | `tidal_textarea_revision(draft)` | `tidal_textarea_mark_saved(draft, rev)` | `tidal_textarea_modified(draft)` |
| Rust | `draft.revision()?` | `draft.mark_saved(rev)?` | `draft.modified()?` |
| Go | `draft.Revision()` | `draft.MarkSaved(rev)` | `draft.Modified()` |
| Python | `draft.revision` | `draft.mark_saved(rev)` | `draft.modified` |
| JS and TypeScript | `draft.revision` (bigint) | `draft.markSaved(rev)` | `draft.modified` |

For C, a valid revision is nonzero. Check that `mark_saved` returned 1. `modified` returns 0 or 1 on success and `UINT32_MAX` on an invalid handle. For an example that also checks for external file changes see [the file editor](../examples/editor.zig).

## Test the editing contract

The following Zig test exercises paste and undo without opening the terminal. It imports the same `tidal` module as a [generated app](STARTERS.md).

```zig
const std = @import("std");
const ui = @import("tidal");

test "multiline paste and undo preserve the draft" {
    var draft = try ui.TextArea.init(std.testing.allocator, "海", 64);
    defer draft.deinit();

    _ = try draft.handle(.paste_begin);
    try std.testing.expect(draft.submissionState() == .pending_paste);
    try std.testing.expect(draft.submission() == null);
    for ("\nhello") |byte| _ = try draft.handle(.{ .paste_byte = byte });
    try std.testing.expect(try draft.handle(.paste_end) == .edited);
    try std.testing.expectEqualStrings("海\nhello", draft.submission().?);
    try std.testing.expectEqual(@as(usize, 1), draft.state().row);

    const writing = draft.revision();
    try std.testing.expect(try draft.pasteBytes("truncated", true) == .rejected);
    try std.testing.expect(draft.submission() == null);
    try std.testing.expectEqualStrings("海\nhello", draft.text());
    try std.testing.expect(draft.acknowledgeRejection());
    try std.testing.expectEqualStrings("海\nhello", draft.submission().?);
    try std.testing.expectEqual(writing, draft.revision());
    try draft.setWrap(.word);
    try std.testing.expectEqual(@as(usize, 3), draft.heightForWidth(3, 6));
    try std.testing.expectEqual(@as(usize, 2), draft.heightForWidth(6, 6));
    try std.testing.expectEqual(writing, draft.revision());
    try std.testing.expect(try draft.find("HELLO", .{ .ignore_case = true }));
    try draft.insert("updated");
    try draft.markSavedAt(writing);
    try std.testing.expect(draft.modified());
    const undo = ui.input.Event{ .key = .{ .code = .char, .cp = 'z', .mods = .{ .ctrl = true } } };
    _ = try draft.handle(undo);
    try std.testing.expect(!draft.modified());
    try std.testing.expectEqualStrings("海\nhello", draft.text());

    _ = try draft.handle(undo);
    try std.testing.expect(draft.modified());
    try std.testing.expectEqualStrings("海", draft.text());
    try std.testing.expectEqual(@as(usize, 2), draft.state().column);
}
```

To generate the full app, run `zig build new -- notes --template compose` from an SDK root. Run `zig build test` in `notes`. [Test screens](TEST-SCREEN.md) also drive Rust and Go app callbacks, time, input decoding and resize without an interactive terminal.

For long documents, the [typing benchmark](TYPING.md) measures input through the running Zig, Rust and Go examples on Linux. Run `zig build bench-data -Doptimize=ReleaseSafe` to measure warm redraws at the right edge of 32 lines of 25,000 characters each and at the end of one wrapped, syntax-colored 1 MiB JSON line. Both include the renderer's diff pass and verify that an unchanged frame emits zero bytes. Neither times the terminal. The editor keeps up to 64 horizontal positions. Wrapping uses sparse checkpoints every 192 rows or 2,048 bytes. The initial layout, a width change or a jump into unmeasured text can require a scan.

The [seven-language comparison](../tests/editor_parity.py) uses the same selection color in every client. It checks the draft, byte ranges, cursor, visible cells, ANSI output and empty repeat frames. Cases include rejecting a paste, replacing several lines, undo and redo, clicking in a five-column pane, extending a selection across CRLF, finding a previous match with a different byte length and undoing to a saved version after a delayed write.

## Storage and input rules

- Set the byte limit from 1 through 1,048,576. It applies separately to the document and the pending paste. History keeps at most 256 edits with payloads totaling at most twice the limit. Allow additional memory for line indices, the local clipboard, history metadata and allocator overhead.
- A new document or successful `set` starts with the cursor at the end and clears history. A nonempty `insert` replaces the selection. Zig `text()` borrows storage until the next edit. Rust and Go return copies.
- Cell coordinates start at zero. A tab advances to the next multiple of four columns. Selection ranges are half-open UTF-8 byte offsets. Pass an event through the editor to move over a whole grapheme cluster.
- When the terminal reports modifiers, Ctrl or Alt with Left or Right moves by word. Add Shift to select. Ctrl or Alt with Backspace or Delete removes text to the same boundary. Word separators include Unicode spaces, tabs, line breaks and ASCII punctuation except `_`. For example, Ctrl+Backspace at the end of `東京　大阪` removes only `大阪`. Other non-ASCII characters stay together, including punctuation. The editor does no language-specific word segmentation.
- Input accepts UTF-8 text, LF, CRLF and tabs. Paste translates isolated carriage returns to LF. The [zero-width non-joiner](TEXT-WIDTH.md#where-terminal-behavior-varies) in Persian `می‌خواهم` stays with the preceding letter. Malformed UTF-8, unsupported controls, an unattached U+200C or an oversized paste leave the text unchanged. Keep pasted bytes separate from key bindings. Terminal paste framing does not establish the identity of a sender.
- Ctrl+A selects all. Shift extends movement. Ctrl+Z undoes an edit. Ctrl+Y or an explicitly reported Ctrl+Shift+Z redoes it. Ctrl+X and Ctrl+V use a private clipboard. Ctrl+C normally quits an app. It copies locally only when a host explicitly routes it to the editor. See the lower-level [editor](../src/editor.zig) for file views, line numbers and syntax coloring.
