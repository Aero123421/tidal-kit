# Review a Git change with Tidal

The [2.0.0 SDK](https://github.com/Aero123421/tidal-kit/releases/tag/v2.0.0) includes the Git reviewer. With Git installed, you can [run the packaged executable](#install-only-the-reviewer) without Zig. The comparison commands work in both versions. The **t** shortcut for switching sides requires this checkout.

**Build this checkout for the layout shown here.** The file list has more room and shows distinguishing folders for repeated names. Split mode adapts to the space left for code, and you can click individual shortcuts.

Start at the root of a trusted Tidal Kit checkout with Zig 0.14.1 and Git on your path. With at least two commits in your clone, you can review the latest commit even if your working tree is clean.

```sh
zig build review -- --base HEAD~1 --map
```

![A file map for Tidal Kit with additions above the axis and deletions below it.](git-review-map.svg)

The [file map](../examples/review/map.zig) opens from Git's file statistics, so you can browse a large comparison before loading any patch. Use **←** or **→** to move and **Enter** to zoom into a group or open a file. A mouse click focuses a bar or a row. Click the selection again to open it. **Esc** backs out one level. **m** closes the map.

- The top chart and table follow Git's path order. Labels under the axis mark directories. The amber diamond marks the selection. A muted bar indicates that every file it represents is marked viewed.
- Additions and deletions use the same [scale](CHARTS.md). Press **s** to switch between logarithmic and linear. The numbers beside each path are exact totals. Binary files have no line counts. A binary-only group is labeled `binary`.
- Adjacent paths share a bar when they outnumber the available columns, up to 160 columns. On the [48-column screen](git-review-map-narrow.svg) the same 57 files fit in 15 groups. The selection follows a file through resizing and zooming.

## Trace a change through a patch

![Tidal Kit with src/diff.zig selected in the file list and a hunk chart above its unified patch.](git-review.svg)

The images compare [fd93e85 and 4d355ac](https://github.com/Aero123421/tidal-kit/compare/fd93e85...4d355ac). The diamond on the map marks `src/diff.zig`. That patch adds two functions called `find`. To compare what each function returns, open the [same comparison](#reproduce-the-screenshots) and try these steps.

1. Press **f**, type `src/diff.zig`, select the path and press **Enter**. The **f Filter** shortcut in this checkout searches filenames and directories. In the checkout, the list keeps a distinguishing parent when space allows, so two paths ending in `items/index.ts` can appear as `alpha/…/index.ts` and `beta/…/index.ts`. Type the parent name to narrow the results.
2. Press **/**, type `pub fn find` and press **Enter**. This search reads the open patch. The first hit from the top is on `Patch` and returns `?Match`. Press **.** to see the method on `View`, which returns `bool`. Use **,** to go back. A hit on a long line scrolls into view.
3. Press **n** to jump to the next hunk. The heading shows the hunk position and path. In color, the bar pairs above the code summarize hunks when space permits. Click one to jump to the start of its group. In split mode, click either side of a replacement to select that source row. In this checkout, you can also move to a paired line and press **t**. The `>` marker switches sides without resetting horizontal scroll. **t New** and **t Old** in the footer name the side you can move to next.
4. Press **Space** to mark the file as viewed and open the next unread one. Press **q** to leave. Review marks stay in memory.

## Review in a narrow terminal

Below 100 columns the [patch](git-review-narrow.svg) gets the full width. Press **Tab** to see the list. Press **Tab** again without moving to return to the same hunk, or use the arrows and **Enter** to open another file. In this checkout, `3/57` beside Files means the third file is selected. The separate viewed count tracks progress.

The checkout keeps at least 32 cells of code on each side of a split, after line numbers, signs and markers. With two-digit line numbers this takes 79 columns of patch space. Narrow the window and the patch switches to unified. Widen it and the split returns with the same source row selected, including the matching side of a replacement. Press **s** in the patch or start with `--unified` to stay in a single column. Press **s** again to restore automatic sizing. **z** hides or restores the sidebar.

In this checkout, press and release on the same [footer shortcut](../examples/review/legend.zig) to run it. Click **Tab Files** to browse the list and **Enter Open** to return to the patch. Use **f Filter** for a path and **/ Find** for patch text. When space is tight, **t New** or **t Old** takes the place of **m Map** on paired lines. The **m** key still opens the map. Paired keys such as **n/p Hunk** are keyboard reminders. Press **?** for the full list and **Esc** to close it.

At 100 × 20 cells or larger in color, **v** toggles the [harbor](../examples/review/harbor.zig). The boat moves with the number of files viewed. The scene uses no timer. At 120 × 24 this checkout starts with 21 file rows. Turning on the harbor leaves 14. Look for **v** in help. With `NO_COLOR=1` the checkout omits the hunk chart. Read the hunk position and the signed counts beside the path when space permits. Added and removed lines retain their `+` and `-` signs.

**In the 2.0.0 SDK**, the harbor starts visible in a roomy color sidebar. Press **v** to reclaim those rows. The split threshold is 72 columns of patch space, and footer hints are keyboard reminders.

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
| `tidal-review --base HEAD~1` | **l** | Changes in the latest commit relative to its first parent. Also works from a clean worktree. |
| `tidal-review --base main` | **b** | Committed changes from the merge base of the supplied local revision and HEAD to HEAD. The key returns to the base supplied at launch. |

The first two comparisons start from the empty tree before the first commit. The reviewer excludes untracked files. Renames appear as deletion and addition so each path can be loaded separately. Uncommitted changes inside submodules are excluded. The unstaged view uses the index's "ours" side for conflicts. A binary or mode-only change shows its Git metadata.

## Navigate

| Key | Effect |
| --- | --- |
| **m** | Open or close the file map. When open, **j** / **k**, arrow keys, **PgUp** / **PgDn** and **g** / **G** move through groups. |
| **v** | Toggle the harbor illustration. |
| **Tab** | Move between the file list and the patch. Below 100 columns, the list takes the whole pane. |
| **f** or **Ctrl+P** | Filter paths with [Unicode search](TEXT-SEARCH.md). Use the arrows and Enter to open a result. |
| **[** / **]** | Open the previous or next file. An unchanged patch remembers its selected row. |
| **j** / **k**, arrows, **PgUp** / **PgDn**, **g** / **G** | Move by row, page or to either end of the focused pane. Click a file or scroll either pane with the mouse. |
| **n** / **p** | Next or previous hunk in the patch. |
| **/** then **Enter**, **.** / **,** | Find text in this file, then visit the next or previous matching line. Search wraps and skips metadata. |
| **t** | Switch between the old and new lines of a split replacement. Up and Down keep the chosen side on paired lines. Available in this checkout. |
| **s**, **z** | In the patch, **s** toggles automatic split and **z** toggles the sidebar. In the map, **s** changes the chart scale. |
| **←** / **→**, **0** | Pan long lines and reset the offset. |
| **Space** | Toggle a review mark. Marking advances to the next unviewed file. Marks only live in this comparison. |
| **r** | Reload the listing after external edits, clear marks and keep the current path if it still exists. |
| **?**, **Esc**, **q** | Show keys, dismiss a prompt or match, or quit. |

The list is a snapshot. Switching comparisons also reloads it. Patches are read when opened. If the bytes change between visits, the reviewer drops that file's mark and saved row. Review marks never change the Git index.

## Stage selected hunks

To move individual hunks into the Git index, run the separate [Python staging example](GIT-REVIEW-STAGE.md) ([日本語](GIT-REVIEW-STAGE.ja.md)). It opens a second preview of just the marked changes and waits for explicit confirmation. The reviewer above stays read-only.

## Use it in a pipeline

```sh
tidal-review --staged --list
tidal-review --base main --list -z > paths.bin
tidal-review --staged --file src/main.zig --snapshot --width 80 --height 18
tidal-review --base main --file src/main.zig --svg > review.svg
tidal-review --base main --map --svg > file-map.svg
```

Redirecting standard output selects `--list` by default. It prints one path per line, escaping tabs, line breaks, backslashes, control characters and invalid bytes. Use `--list -z` for the original path bytes terminated by NUL. It requires a file or pipe. You can [select one of these paths](CHOOSE.md) without losing embedded line breaks. Pass the original repository-relative path to `--file`. The snapshots include visible source text and default to 120 × 24 cells. Inspect them before sharing.

## Reproduce the screenshots

With a full clone of Tidal Kit, run `zig build apps -Doptimize=ReleaseSafe` and `python3 -I tests/showcase.py`. The [check](../tests/showcase.py) makes a temporary local clone named `tidal-kit` at `4d355ac`. It compares exports at desktop and narrow sizes against the tracked SVGs. Add `--write` to update them after changing the design.

To inspect the two large frames manually, set `REPO` to the path of a checkout at `4d355ac` and run the current reviewer from the repository root. To try the search above, run `zig-out/bin/tidal-review --repo "$REPO" --base fd93e85 --file src/diff.zig` in your terminal. The following commands export the images.

```sh
zig-out/bin/tidal-review --repo "$REPO" --base fd93e85 --file src/diff.zig --map --width 120 --height 29 --svg > map.svg
zig-out/bin/tidal-review --repo "$REPO" --base fd93e85 --file src/diff.zig --unified --width 124 --height 24 --svg > patch.svg
```

## How it works

The [entry point](../examples/review.zig) creates a [model](../examples/review/model.zig). The [Git adapter](../examples/review/git.zig) passes argument arrays directly to Git, with external diffs, text conversion, optional index refresh and rename detection disabled. Git still reads local configuration and attributes, including configured clean filters. Use repositories you trust.

The [store](../examples/review/store.zig) holds a file list and one indexed patch. After startup a worker reads Git data off the UI thread. Rapid navigation keeps only the latest queued request. The host waits for a running Git command on shutdown. A listing or individual patch is limited to 8 MiB of Git output. The list supports 50,000 files. Per-file limits are 100,000 indexed rows and 10,000 hunks. An unreadable patch can be skipped without closing the reviewer.

The [layout](../examples/review/render.zig) hands a clipped canvas to the framework's [diff view](DIFF.md#jump-to-a-row-or-search-source-text). The [integration tests](../tests/git_review.py) build disposable local repositories, resize a real pseudo-terminal and check the working files and index afterward.

```sh
zig build test test-apps install-review
python3 -I tests/git_review.py zig-out/bin/tidal-review
```

The Python terminal tests run on Linux and macOS. The Zig application tests also exercise narrow layouts, invalid input and exact paths.
