# Choose a filename from a pipeline

The [Zig chooser](../examples/choose.zig) reads candidates from stdin, searches on the foreground terminal and writes the result to stdout after restoring the terminal. Use `--read0` and `--print0` together to preserve filenames that contain spaces, newlines, backslashes or invalid UTF-8. The [Go and Rust examples](TERMINAL.md) support the default UTF-8 line workflow.

The picker takes six lines in a Linux or macOS foreground terminal. In an attached Windows console it uses the full screen. See the [cmd.exe example](TERMINAL.md) for file redirection. Use a byte-preserving pipe when forwarding raw filenames.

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

For a readable preview, omit `--print0`. For example, search the working directory with `find . -type f -print0 | zig-out/bin/choose --read0`. The selected label prints on one line. Use `--help` to see the options without reading stdin.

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
| Interactive | Selected one record or cancelled with empty stdout | Input, terminal or output error | Invalid arguments |
| `--filter` | One or more matches | No match, empty stdout | Invalid arguments, input or output error |
| `--help` | Printed help | Output error | Invalid arguments |

## Use the record parser from Zig

[ui.records](../src/records.zig) borrows the input. Keep it immutable and alive until `list.deinit()`. Pass `list.labels` to `ui.Picker.initLinePrompt`. Use the original index from `.chosen` to access `list.values[index]`. The helper never opens a terminal or writes to a file.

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
```

For one arbitrary byte string, `try ui.records.writeLabel(writer, bytes)` writes the escaped label without a delimiter. A buffer of four times the input length suffices.
