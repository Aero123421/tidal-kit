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

For a pipeline, try `zig-out/bin/compose | wc -c`. The editor stays on the [controlling terminal](TERMINAL.md). Use `--snapshot` on any example without a terminal to see a 60 × 12 sample draft. The [interaction tests](../tests/compose.py) use the three examples with separate stdout, including a reader that delays consumption until the terminal has been restored.

## Embed the editor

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

JavaScript and TypeScript editors share their creating screen's Wasm memory. Call `editor.destroy()` to release an editor early. Destroying the screen closes any remaining editors. The selection offsets count UTF-8 bytes. To slice the value in JavaScript, use a `TextEncoder` and take the byte range before decoding it.

Draw into the available area on every frame. Request a redraw for a move or edit. On rejection, show a brief message and keep the draft. Enter inserts a line break.

Mouse events use absolute terminal coordinates from the last draw. Forward a left drag through release, including events outside the view. Drag past an edge to scroll the selection. A stationary click places the cursor even if the active line scrolls horizontally between press and release. Shift+click extends the selection. A reversed, underlined cursor means the character under it is selected. A key, paste, wheel scroll, changed bounds or loss of focus ends the drag.

## Test the editing contract

The following Zig test exercises paste and undo without opening the terminal. It imports the same `tidal` module as a [generated app](STARTERS.md).

```zig
const std = @import("std");
const ui = @import("tidal");

test "multiline paste and undo preserve the draft" {
    var draft = try ui.TextArea.init(std.testing.allocator, "海", 64);
    defer draft.deinit();

    _ = try draft.handle(.paste_begin);
    for ("\nhello") |byte| _ = try draft.handle(.{ .paste_byte = byte });
    try std.testing.expect(try draft.handle(.paste_end) == .edited);
    try std.testing.expectEqualStrings("海\nhello", draft.text());
    try std.testing.expectEqual(@as(usize, 1), draft.state().row);

    _ = try draft.handle(.{ .key = .{ .code = .char, .cp = 'z', .mods = .{ .ctrl = true } } });
    try std.testing.expectEqualStrings("海", draft.text());
    try std.testing.expectEqual(@as(usize, 2), draft.state().column);
}
```

To generate the full app, run `zig build new -- notes --template compose` from an SDK root. Run `zig build test` in `notes`. [Test screens](TEST-SCREEN.md) also drive Rust and Go app callbacks, time, input decoding and resize without an interactive terminal.

For long documents, the [typing benchmark](TYPING.md) measures input through the running Zig, Rust and Go examples on Linux.

The [seven-language comparison](../tests/editor_parity.py) uses the same selection color in every client. It checks the draft, byte ranges, cursor, visible cells, ANSI output and empty repeat frames after a rejected paste, a multiline replacement, undo, redo and a click in a five-column pane.

## Storage and input rules

- Set the byte limit from 1 through 1,048,576. It applies separately to the document and the pending paste. History keeps at most 256 edits with payloads totaling at most twice the limit. Allow additional memory for line indices, the local clipboard, history metadata and allocator overhead.
- A new document or successful `set` starts with the cursor at the end and clears history. A nonempty `insert` replaces the selection. Zig `text()` borrows storage until the next edit. Rust and Go return copies.
- Cell coordinates start at zero. A tab advances to the next multiple of four columns. Selection ranges are half-open UTF-8 byte offsets. Pass an event through the editor to move over a whole supported grapheme.
- When the terminal reports modifiers, Ctrl or Alt with Left or Right moves by word. Add Shift to select. Ctrl or Alt with Backspace or Delete removes text to the same boundary. Word separators include Unicode spaces, tabs, line breaks and ASCII punctuation except `_`. For example, Ctrl+Backspace at the end of `東京　大阪` removes only `大阪`. Other non-ASCII characters stay together, including punctuation. The editor does no language-specific word segmentation.
- Input accepts UTF-8 text, LF, CRLF and tabs. Paste translates isolated carriage returns to LF. Malformed UTF-8, [unsupported controls](TEXT-WIDTH.md#where-terminal-behavior-varies) such as U+200C, or an oversized paste leave the text unchanged. Keep pasted bytes separate from key bindings. Terminal paste framing does not establish the identity of a sender.
- Ctrl+A selects all. Shift extends movement. Ctrl+Z undoes an edit. Ctrl+Y or an explicitly reported Ctrl+Shift+Z redoes it. Ctrl+X and Ctrl+V use a private clipboard. Ctrl+C normally quits an app. It copies locally only when a host explicitly routes it to the editor. See the lower-level [editor](../src/editor.zig) for file views, line numbers and syntax coloring.
