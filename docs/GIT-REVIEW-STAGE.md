# Stage selected Git hunks

[日本語](GIT-REVIEW-STAGE.ja.md) · [Read-only Git reviewer](GIT-REVIEW.md)

Use the [Python example](../examples/git_review_stage.py) to stage part of a tracked file while leaving other edits on disk. It compares working files to the current index, so existing staged work is the starting point.

From this checkout, use Zig 0.14.1, 64-bit Python 3.9+ and Git (tested with 2.56.1 on Linux). Choose a trusted worktree with unstaged changes. Git still reads local configuration and may run clean filters. Start with a plain preview.

```sh
zig build native -Doptimize=ReleaseSafe
python3 -I examples/git_review_stage.py --repo /path/to/project --snapshot 80 16
python3 -I examples/git_review_stage.py --repo /path/to/project
```

<picture>
  <source media="(max-width: 700px)" srcset="stage-narrow.png">
  <img src="stage.png" alt="The second marked edit changes 次回のご予約日時 to 次回の予約. Both files are still waiting for confirmation.">
</picture>

In this example, the old heading ends in **日時**. At [36 columns](stage-narrow.png) those characters are just out of sight. Press **→** to [read the ending](stage-pan.png) before you decide. Use **n/p** to switch hunks and **Esc** to change the selection.

1. Use **n** and **p** to visit hunks. Move with **↑↓**, pan with **←→** or click a line. At 72 columns or more, **s** switches between split and unified views. The minimum size is 36 × 8.
2. Press **Space** to mark the current hunk, including both sides of a replacement. Press again to remove the mark. Continue across files. No index writes occur here.
3. Press **Enter** to inspect just the marked hunks. Check the paths and totals. The new line numbers account for omitted edits. **Esc** returns with your marks intact. **q** cancels the entire review from either screen.
4. Only in the second preview, type uppercase **Y** to stage the displayed patch. The session closes and reports the result. Run `git diff --cached` in the project to inspect the whole index, including previously staged edits. Use `git diff` to see what remains.

Pass `--path 'src/a [1].py'` to limit the review to a literal file or directory relative to `--repo`. Repeat for more paths. The viewer keeps Git's quoted labels separate from the patch bytes. The entire diff must fit in 8 MiB. The [viewer limits](DIFF.md#resource-limits) also apply.

Only UTF-8 text modifications to ordinary tracked files with unchanged modes are eligible. The skipped count includes binary, mode, type, creation, deletion and conflict sections. Git omits untracked files. The app never discards working edits, commits, or unstages other hunks.

After confirmation the app compares a fresh diff, including full object IDs, with the original. If the comparison changed, reopen and select again. One `git apply --cached` applies the selection under Git's index lock. The comparison and apply are separate commands. Avoid concurrent edits or index changes while staging.

Run `python3 -I tests/git_review_stage.py` on Linux or macOS to exercise the [terminal tests](../tests/git_review_stage.py) in disposable repositories.
