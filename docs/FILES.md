# Browse directories and choose files

[日本語](FILES.ja.md) · [Source](../examples/files.zig) · [Design system](DESIGN.md) · [Terminal I/O](TERMINAL.md)

Use Files to preview a file and send its absolute path to another command. If the candidates already come from stdin, use [Choose](CHOOSE.md).

**Files was added after v2.0.0.** Run it from the root of this checkout with Zig 0.14.1. Use a foreground terminal on Linux or macOS, or an attached console with VT output on Windows.

```sh
zig build files -- --filter design src
```

To check where the `harbor` preset is declared, select `design.zig` in the filtered list. Press **Tab** to read the `Preset` enum, then **F2** to check the exact path. Press **Enter** to choose it or **Esc** to return to the preview.

## Move around

| Where | Keys | Result |
| --- | --- | --- |
| List | ↑ ↓, Page Up, Page Down, Home, End | Move by row, page or to either end |
| List | ← or Backspace | Go to the parent directory |
| List | . | Show or hide dotfiles |
| List | / | Edit a filter for this directory. Use ↑ ↓ to move through matches |
| List, filter or preview | Tab | Switch between list and preview. Below 80 columns only the active pane is visible |
| Preview | ↑ ↓, Page Up, Page Down, Home, End, ← → | Scroll by line or page, jump to either end or pan across a long line |
| List, filter or preview | F2 | Inspect the quoted absolute path without losing the filter |
| Path | ← →, Home, End | Scroll the path or jump to its start or end. F2 or Esc returns |
| Any of these views | Enter | Open a directory or send the selected path to stdout |
| Any of these views | Ctrl+R | Reload the directory, keeping the selected name if present |
| List, filter or preview | F1 | Show the keys for the active view. In the list or preview, ? works too |
| Help | ↑ ↓, Page Up, Page Down, Home, End, wheel | Read the full labels. The counter shows actions, including those that wrap |
| Help | Esc or F1 | Go back to the same filter cursor, selection or preview line |

**Esc** closes the current view or clears the filter. Esc or **q** in the unfiltered list cancels. While editing, q, . and ? are text. If a paste is rejected, edit or clear the filter before choosing.

Click a row to select it or click the preview to focus it. The wheel moves the selection over the list and scrolls text over the preview. To run a single footer action, press and release on the same hint.

**If two names look alike**, press F2 even when the hint is hidden. The view starts near the filename. A newline appears as `\n`, a literal backslash as `\\` and a leading or trailing space as `\x20`. The filter matches these displayed names. If the name is clipped and fewer than four cells are available, Enter waits. Widen the window or press F2, then End, to bring the filename into view.

## Select files across directories

Run `zig build apps` from this checkout. In Bash, collect a source file and a test from different folders. The loop prints each absolute path with shell quoting so you can check the output, including newlines.

```bash
set -o pipefail
zig-out/bin/files --multi --print0 . |
  while IFS= read -r -d '' path; do printf '%q\n' "$path"; done
```

1. Open a folder with **Enter**. On a file, **Space** or a click on the checkbox toggles its mark. While typing a filter, **Enter** marks a file and **Space** inserts a space. Clear the filter with **Esc**. Marks survive navigation, filtering and reloads.
2. Press **F3** or click **Review** to see paths in marking order. Select a row with **↑↓** or a click. The quoted path below the list scrolls with **←→**, **Home** and **End**. The review needs at least 30 × 5 cells.
3. **Space** removes the highlighted mark after its row has appeared. If an unavailable file blocks sending, removing a different mark keeps the warning on the original file. **Esc** goes back to browsing. **q** cancels the review and exits with empty stdout. **Enter** checks all marked entries, closes the terminal UI and writes one record per path. The default is one safe UTF-8 line per path. Use `--print0` with redirected output for the original bytes.

If a path disappeared, became inaccessible or changed type, **Unavailable** identifies the first problem. Nothing is sent. Remove that mark or restore the entry and press **Enter** to retry. A [selection](../examples/files_marks.zig) holds up to 256 paths and 1 MiB of raw path bytes. Removing and marking a path again moves it to the end.

## Pass the choice to another command

Run `zig build apps` once to install the examples under `zig-out/bin`. The UI uses the controlling terminal. Cancellation leaves stdout empty. In Bash on Linux or macOS, count bytes without passing a filename through shell parsing.

```bash
set -o pipefail
zig-out/bin/files --print0 src |
  while IFS= read -r -d '' path; do
    if [[ -f "$path" && ! -L "$path" ]]; then wc -c < "$path"; fi
  done
```

The loop waits for a complete NUL-terminated path and skips links and special files. Files checks that the entry still exists and has the same type when you choose it. Another file can take its place, and the path can change before the command runs. Use a trusted directory.

Quoting preserves spaces, wildcards and embedded newlines. Avoid command substitution for this stream. It loses the NUL delimiter and can strip trailing newlines.

On Windows, use **cmd.exe** with a new destination outside the directory being browsed. Redirection opens the destination even if you cancel.

```bat
zig-out\bin\files.exe --print0 src > choice.bin
```

## Options and snapshots

Use `files [options] [--] [DIRECTORY]`. The directory defaults to the current one. Put options first and use `--` before a name starting with a dash.

| Option | Effect |
| --- | --- |
| `--hidden` | Include names starting with a dot |
| `--filter QUERY` | Start editing a single line of UTF-8, up to 256 bytes. Control characters and directional overrides are rejected |
| `--theme NAME` | Choose `harbor` (default), `paper`, or a high-contrast preset, `dark` or `light` |
| `--density NAME` | Set horizontal spacing to `compact`, `regular` (default) or `spacious` |
| `--multi` | Mark several paths and review them with F3 before sending |
| `--print0` | Write the original absolute path and a NUL to redirected stdout. The default separator is a newline |
| `--inspect-layout WIDTH HEIGHT` | Open a [frozen layout](LAYOUT-INSPECTION.md) at the requested size. Esc returns to Files. F12 captures again. The same size limits as for snapshots apply |
| `--snapshot WIDTH HEIGHT` | Print a plain frame without a terminal. Use 1–8192 per axis and at most 1,048,576 cells. Incompatible with `--print0` |
| `-h`, `--help` | Print usage |

Compare these two frames. The first shows source beside the filename. The second gives the list the full width. A snapshot can include file contents, so inspect it before sharing.

```sh
zig build files -- --snapshot 96 16 --filter design src
zig build files -- --snapshot 56 10 --density compact --filter design src
```

To find out why a label is short, try `zig build files -- --inspect-layout 38 14 --filter target reports`. The first filename needs 31 cells. Its column has 27. Use **Tab** for all the recorded properties and **Esc** to go back. In the viewer, clicking a filename or an action inspects its cells. It cannot select a file. Only the live Files view can write a path.

## What gets read

- The list reads up to 4,096 entries in filesystem order, including hidden entries. It sorts directories first, then by raw name within each group. When the list says **Partial**, the filter covers only the loaded sample. A missing match may still exist on disk.
- Directory previews scan at most 128 entries, including hidden ones. Reaching that limit marks the preview **Partial** even if every entry was hidden. Files previews regular files and directories only. It does not follow a selected symbolic link for preview.
- Text previews stop at 64 KiB or 512 lines. A NUL or invalid UTF-8 in the sample gives a binary file notice. Tabs advance to four-column stops. Markdown, diffs and Zig keep their punctuation with light highlighting.
- The default newline output refuses invalid UTF-8, control characters and directional overrides. Use `--print0` with redirected stdout for the original path bytes. The quotes and escapes shown by F2 are for display only.

## Reuse the layout in a Zig app

Start with [`ui.workspace.split`](DESIGN.md) and keep selection in your model. Give the list and preview the same `ui.design.System`. Changing the theme then leaves the selected entry and scroll position intact. Use each pane's actual rectangle for pointer input.

The [directory reader](../examples/files_source.zig) owns raw names and display labels in a `Directory` arena. Filter the labels and keep indices into that snapshot. Copy any path you need before calling `deinit`. On refresh, find the selected name in the new snapshot before drawing. The [preview painter](../examples/files_preview.zig) takes lines and scroll offsets, so you can replace the filesystem reader with your own records. For a pipeline, enable `.controlling_tty = true` and write the chosen path only after `ui.run` returns. The [tests](../tests/files.py) separate plain frame checks from Linux terminal and redirected output checks.
