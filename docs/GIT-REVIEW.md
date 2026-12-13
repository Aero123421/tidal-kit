# Review a Git change with Tidal

Start at the root of a trusted Tidal Kit checkout with Zig 0.14.1 and Git on your path. With at least two commits in your clone, you can review the latest commit even if your working tree is clean.

```sh
zig build review -- --base HEAD~1
```

![Tidal Kit reviewing its own split-pane fix, with nine changed files on the left and the selected Zig hunk on the right.](git-review.svg)

This is the [change to Tidal's hunk headings](https://github.com/Aero123421/tidal-kit/commit/fd93e85a48cb7cba75fc02145d164e7b8ec1cbe7). The image comes from the application's `--svg` output at 136 × 12 cells with `--unified --file src/diff.zig`.

Press **f**, type part of a path, then press **Enter**. Use **n** to jump to the next hunk. Press **/**, enter a search term and press **Enter**. A hit on a long line scrolls into view. The marker follows the matching side of a replacement when the window shrinks. Press **Space** to mark the file as viewed and open the next unread one. Press **q** to leave.

## Install only the reviewer

```sh
zig build install-review -Doptimize=ReleaseSafe --prefix "$HOME/.local"
"$HOME/.local/bin/tidal-review" --repo /path/to/project
```

The executable needs Git at runtime. It works from a subdirectory and uses paths relative to the repository root. The full SDK also includes `bin/tidal-review` in each target directory under `dist/`. From the extracted SDK, use `sh demo.sh review --repo /path/to/project` on Linux or macOS, or `.\demo.ps1 review --repo C:\path\to\project` in PowerShell. These commands use the packaged executable and need no Zig installation. For a patch from a pipe, use [Changes](DIFF.md).

## Choose a comparison

| Start with | Key | What the files represent |
| --- | --- | --- |
| `tidal-review` | **a** | Net tracked changes between HEAD and the working tree. Staged and unstaged edits can cancel each other. |
| `tidal-review --staged` | **i** | What is in the index relative to HEAD. |
| `tidal-review --unstaged` | **u** | Changes on disk relative to the index. |
| `tidal-review --base main` | **b** | Committed changes from the merge base of the supplied local revision and HEAD to HEAD. The key returns to the base supplied at launch. |

The first two comparisons start from the empty tree before the first commit. The reviewer excludes untracked files. Renames appear as deletion and addition so each path can be loaded separately. Uncommitted changes inside submodules are excluded. The unstaged view uses the index's "ours" side for conflicts. A binary or mode-only change shows its Git metadata.

## Navigate

| Key | Effect |
| --- | --- |
| **Tab** | Move between the file list and the patch. Below 100 columns, the list takes the whole pane. |
| **f** or **Ctrl+P** | Filter paths with [Unicode search](TEXT-SEARCH.md). Use the arrows and Enter to open a result. |
| **[** / **]** | Open the previous or next file. An unchanged patch remembers its selected row. |
| **j** / **k**, arrows, **PgUp** / **PgDn**, **g** / **G** | Move by row, page or to either end of the focused pane. Click a file or scroll either pane with the mouse. |
| **n** / **p** | Next or previous hunk in the patch. |
| **/** then **Enter**, **.** / **,** | Find text in this file, then visit the next or previous matching line. Search wraps and skips metadata. |
| **s**, **z** | Switch split and unified layouts, or give the patch the full width. Split needs 72 columns of patch space. |
| **←** / **→**, **0** | Pan long lines and reset the offset. |
| **Space** | Toggle a review mark. Marking advances to the next unviewed file. Marks only live in this comparison. |
| **r** | Reload the listing after external edits, clear marks and keep the current path if it still exists. |
| **?**, **Esc**, **q** | Show keys, dismiss a prompt or match, or quit. |

The list is a snapshot. Switching comparisons also reloads it. Patches are read when opened. If the bytes change between visits, the reviewer drops that file's mark and saved row. Review marks never change the Git index.

## Use it in a pipeline

```sh
tidal-review --staged --list
tidal-review --base main --list -z
tidal-review --staged --file src/main.zig --snapshot --width 80 --height 18
tidal-review --base main --file src/main.zig --svg > review.svg
```

Redirecting standard output selects `--list` by default. It prints one path per line, escaping tabs, line breaks, backslashes, control characters and invalid bytes. Use `--list -z` for the original path bytes terminated by NUL. Pass the original repository-relative path to `--file`. The snapshots include visible source text and default to 120 × 24 cells. Inspect them before sharing.

## How it works

The [entry point](../examples/review.zig) creates a [model](../examples/review/model.zig). The [Git adapter](../examples/review/git.zig) passes argument arrays directly to Git, with external diffs, text conversion, optional index refresh and rename detection disabled. Git still reads local configuration and attributes, including configured clean filters. Use repositories you trust.

The [store](../examples/review/store.zig) holds a file list and one indexed patch. After startup a worker reads Git data off the UI thread. Rapid navigation keeps only the latest queued request. The host waits for a running Git command on shutdown. A listing or individual patch is limited to 8 MiB of Git output. The list supports 50,000 files. Per-file limits are 100,000 indexed rows and 10,000 hunks. An unreadable patch can be skipped without closing the reviewer.

The [layout](../examples/review/render.zig) hands a clipped canvas to the framework's [diff view](DIFF.md#jump-to-a-row-or-search-source-text). The [integration tests](../tests/git_review.py) build disposable local repositories, resize a real pseudo-terminal and check the working files and index afterward.

```sh
zig build test test-apps install-review
python3 -I tests/git_review.py zig-out/bin/tidal-review
```

The Python terminal tests run on Linux and macOS. The Zig application tests also exercise narrow layouts, invalid input and exact paths.
