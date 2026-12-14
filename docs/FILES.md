# Browse a directory and return one file

[日本語](FILES.ja.md) · [Source](../examples/files.zig) · [Design system](DESIGN.md) · [Terminal I/O](TERMINAL.md)

Files lets you read a preview before choosing a path. Start with a directory. If you already have a list of candidates on stdin, use [Choose](CHOOSE.md).

From the root of this checkout, run the following with Zig 0.14.1. Files was added after the v2.0.0 release.

```sh
zig build files -- --filter design src
```

The filter opens ready to edit. Find `design.zig`, press Tab to read it, then Tab to return to the list. Enter chooses the file. On Linux and macOS, run in a foreground terminal. On Windows, use an attached console with VT output.

## Move around

| Where | Keys | Result |
| --- | --- | --- |
| List | ↑ ↓, Page Up, Page Down, Home, End | Move by row, page or to either end |
| List | Enter | Open a directory or choose a file |
| List | ← or Backspace | Go to the parent directory |
| List | / | Filter names in the current directory |
| Filter | ↑ ↓, Enter | Move through matches or open the current entry |
| List | . or Ctrl+R | Toggle dotfiles or reread the directory |
| List or preview | Tab | Switch focus. Below 80 columns the active pane fills the width |
| Preview | ↑ ↓, Page Up, Page Down, ← → | Scroll through lines and across long lines |
| List | ? | Show help |

Esc closes help, returns from the preview or clears the filter. At the list with no filter, Esc or q cancels. While editing, q, . and ? are text. Click a row to select it. The wheel moves the selection over the list and scrolls text over the preview.

## Pass the choice to another command

Run `zig build apps` once to install the examples under `zig-out/bin`. The UI uses the controlling terminal. Cancellation leaves stdout empty. In Bash on Linux or macOS, count bytes without passing a filename through shell parsing.

```bash
set -o pipefail
zig-out/bin/files --print0 src |
  while IFS= read -r -d '' path; do
    if [[ -f "$path" && ! -L "$path" ]]; then wc -c < "$path"; fi
  done
```

The loop runs only after a complete NUL-terminated path arrives. It skips links and special files. Use a trusted directory because a path can change between selection and use. Quoting preserves spaces, wildcards and embedded newlines. Avoid command substitution for this stream. It loses the NUL delimiter and can strip trailing newlines.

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
| `--print0` | Write the original absolute path and a NUL to redirected stdout. The default separator is a newline |
| `--snapshot WIDTH HEIGHT` | Print a plain frame without a terminal. Use 1–8192 per axis and at most 1,048,576 cells. Incompatible with `--print0` |
| `-h`, `--help` | Print usage |

Compare these two frames. The first shows source beside the filename. The second gives the list the full width. A snapshot can include file contents, so inspect it before sharing.

```sh
zig build files -- --snapshot 96 16 --filter design src
zig build files -- --snapshot 56 10 --density compact --filter design src
```

## What gets read

- Files takes up to 4,096 directory entries in filesystem order, including hidden entries, then sorts that sample by raw name with directories first. Filtering searches only the loaded names. A directory preview scans at most 128 entries.
- A regular file preview shows up to 64 KiB or 512 lines, whichever comes first. NUL or invalid UTF-8 in the sample gives a binary file notice. Tabs advance to four-column stops. Markdown, diffs and Zig get lightweight highlighting that keeps the original punctuation visible.
- Display labels replace unsafe bytes and controls. Distinct names can look alike. Line mode refuses paths with invalid UTF-8, controls or directional overrides. Use `--print0` for exact path bytes. It requires redirected stdout.

## Reuse the layout in a Zig app

Start with [`ui.workspace.split`](DESIGN.md) and keep selection in your model. Give the list and preview the same `ui.design.System`. Changing the theme then leaves the selected entry and scroll position intact. Use each pane's actual rectangle for pointer input.

The [directory reader](../examples/files_source.zig) owns raw names and display labels in a `Directory` arena. Filter the labels and keep indices into that snapshot. Copy any path you need before calling `deinit`. On refresh, find the selected name in the new snapshot before drawing. The [preview painter](../examples/files_preview.zig) takes lines and scroll offsets, so you can replace the filesystem reader with your own records. For a pipeline, enable `.controlling_tty = true` and write the chosen path only after `ui.run` returns. The [tests](../tests/files.py) separate plain frame checks from Linux terminal and redirected output checks.
