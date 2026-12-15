"""Mark unstaged Git hunks, inspect the proposed patch, then explicitly stage it."""
import argparse
from contextlib import ExitStack
import os
from pathlib import Path
import re
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "bindings/python"))
from tidal import Action, App, DiffView, HintBarOptions, KeyEvent, MouseEvent, Shortcut, Shortcuts, Theme, Tidal

LIMIT = 8 << 20
HEADER = re.compile(rb"index [0-9a-f]+\.\.[0-9a-f]+ 100(?:644|755)")
RANGE = re.compile(rb"@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@")


class ReviewError(Exception):
    pass


def git(repo, *args, patch=None):
    cmd = ["git", "--no-optional-locks", "-c", "core.quotePath=true", "-C", repo, *args]
    env = dict(os.environ, LC_ALL="C", GIT_NO_LAZY_FETCH="1", GIT_TERMINAL_PROMPT="0")
    with subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          stderr=subprocess.DEVNULL, env=env) as child:
        if patch is None:
            child.stdin.close()
            output = child.stdout.read(LIMIT + 1)
            if len(output) > LIMIT:
                child.kill()
                raise ReviewError("Diff exceeds 8 MiB. Narrow the review with --path.")
        else:
            output, _ = child.communicate(patch)
        if child.wait():
            if patch is None:
                raise ReviewError("Cannot read Git changes. Check the worktree and Git version.")
            raise ReviewError("Git rejected the patch. Check the index and reopen the review.")
        return output


def location(repo):
    """Resolve the worktree and index before switching to the root for apply."""
    def path(*args):
        value = git(repo, "rev-parse", *args).removesuffix(b"\n")
        return os.path.realpath(os.path.join(repo, os.fsdecode(value)))

    return path("--show-toplevel"), path("--git-path", "index")


def snapshot(repo, paths):
    return git(repo, "--literal-pathspecs", "diff", "--no-ext-diff", "--no-textconv",
               "--no-color", "--no-renames", "--no-relative", "--full-index", "--unified=3",
               "--src-prefix=a/", "--dst-prefix=b/", "--ignore-submodules=none", "--", *paths)


class Changes:
    """Keep Git's bytes. A displayed path is never used as an argument or a key."""

    def __init__(self, raw):
        self.files = []
        self.skipped = self.count = 0
        for section in re.split(rb"(?m)(?=^diff --)", raw):
            if not section:
                continue
            head, *hunks = re.split(rb"(?m)(?=^@@ )", section)
            lines = head.split(b"\n")
            # Exactly one unchanged regular-file mode. Exclude conflicts, binary
            # data, creations, deletions, symlinks, submodules and mode changes.
            if (not hunks or len(lines) != 5 or not lines[0].startswith(b"diff --git ")
                    or not HEADER.fullmatch(lines[1])
                    or not lines[2].startswith(b"--- ") or not lines[3].startswith(b"+++ ")
                    or b"\0" in section or any(not RANGE.match(h) for h in hunks)):
                self.skipped += 1
                continue
            try:
                section.decode()
            except UnicodeDecodeError:
                self.skipped += 1
                continue
            # The full postimage hash would be wrong for a partial selection.
            prefix = b"\n".join([lines[0], *lines[2:]])
            self.files.append((prefix, self.count, hunks))
            self.count += len(hunks)

    def patch(self, marks=None):
        chunks = []
        for prefix, start, hunks in self.files:
            delta = 0
            first = True
            for index, hunk in enumerate(hunks, start):
                if marks is not None and index not in marks:
                    continue
                if first:
                    chunks.append(prefix)
                    first = False
                # Rebase the right-hand range on just the included edits.
                match = RANGE.match(hunk)
                old, removed, _, added = (int(n) for n in match.groups(b"1"))
                new = old + delta + int(removed == 0) - int(added == 0)
                chunks.extend([hunk[:match.start(3)], str(new).encode(), hunk[match.end(3):]])
                delta += added - removed
        return b"".join(chunks)


def quantity(n, name):
    return f"{n} {name}" + ("" if n == 1 else "s")


class Review:
    def __init__(self, changes, stack):
        self.preview = stack.enter_context(ExitStack())
        self.changes = changes
        self.marked = set()
        self.split = True
        self.original = self.view = self.open_view(stack, changes.patch(), changes.count)
        self.proposal = None
        self.confirmed = self.ready = self.ignored_stage = False
        self.pressed = None
        self.shortcuts = None

    def open_view(self, stack, patch, count):
        view = stack.enter_context(DiffView(patch, split=self.split))
        if view.info.hunks != count:
            raise ReviewError("Unexpected hunk count. Cannot stage this patch.")
        self.reveal_change = True
        return view

    def first_edit(self, header):
        """Start a hunk at its edit. Keep a one-line replacement together."""
        if header is None:
            return None
        i = header + 1
        row = self.view.row(i)
        while row and row.kind == "context":
            i += 1
            row = self.view.row(i)
        if row and row.kind == "removed":
            following = self.view.row(i + 1)
            if following and following.kind == "added":
                return i + 1
        return i if row and row.kind in ("removed", "added") else header

    def draw(self, ui):
        theme = Theme.DUSK
        ui.clear(theme.bg)
        w, h = ui.width, ui.height
        self.ready = w >= 36 and h >= 8
        if not self.ready:
            self.pressed = None
            ui.text(0, 0, "Grow to 36 × 8   q Quit")
            if self.ignored_stage and h > 1:
                ui.text(0, 1, "Y ignored. Review hidden.")
            return
        self.ignored_stage = False
        info = self.view.info
        marked = info.hunk in self.marked
        if self.proposal:
            title = "Stage in index?"
            status = quantity(info.hunks, "hunk")
            files = quantity(info.files, "file")
            detail = files
            if h == 8 and len(title + status + files) + 6 <= w:
                status = files + "  " + status
                detail = ""
            counts = f"   +{info.additions} -{info.deletions}"
            if len(title + status + counts) + 4 <= w:
                status += counts
            actions = [
                Shortcut("back", KeyEvent("escape"), "Back", priority=10),
                Shortcut("stage", KeyEvent("char", "Y"), "Stage", priority=10, pointer=False),
            ]
        else:
            title = "Unstaged"
            status = f"{len(self.marked)}/{info.hunks} marked"
            state = "Marked" if marked else "Not marked"
            detail = state
            if self.changes.skipped:
                detail += f"   {self.changes.skipped} skipped"
            if len(detail) + 19 < w:
                detail += "   Index unchanged"
            # A header and three lines of Git context would otherwise
            # hide the first change entirely at the minimum height.
            if h == 8:
                extra = f"  {self.changes.skipped} skipped" if self.changes.skipped else ""
                if marked:
                    extra += "  Marked"
                if len(title + extra + status) + 4 <= w:
                    title += extra
                    detail = ""
            actions = [Shortcut("mark", KeyEvent("char", " "), "Unmark" if marked else "Mark", priority=10)]
            if self.marked:
                actions.append(Shortcut("review", KeyEvent("enter"), "Review", priority=10))
        height = h - (3 if detail else 2)
        self.view.draw(ui, 0, 1, w, height, dusk=True)
        if self.reveal_change:
            # Resolve the page height and effective split before selecting.
            # Subsequent resizes preserve the user's chosen source line.
            self.reveal_change = False
            target = self.first_edit(info.selected)
            if target is not None and target != info.selected and self.view.select_row(target):
                self.view.draw(ui, 0, 1, w, height, dusk=True)
        ui.fill(0, 0, w, 1, bg=theme.selected)
        ui.text(1, 0, title, fg=theme.accent, bg=theme.selected)
        ui.text(w - len(status) - 1, 0, status, fg=theme.fg, bg=theme.selected)
        if w >= 72:
            # The draw above resolves the effective layout at this width.
            actions.append(Shortcut("split", KeyEvent("char", "s"), "Unified" if self.view.info.split else "Split"))
        hunk_slot = len(actions)
        if info.hunks > 1:
            actions.append(Shortcut(caption="n/p", label="Hunk", priority=5,
                                    compact="" if self.proposal and not detail else None))
        # Keep panning discoverable before Y, even when only one side is clipped.
        actions.extend([Shortcut(caption="↑↓", label="Move"),
                        Shortcut(caption="←→", label="Pan", priority=6 if self.proposal else 0),
                        Shortcut("quit", KeyEvent("char", "q"), "Quit", priority=9)])
        if self.shortcuts is None or self.shortcuts.entries != tuple(actions):
            self.pressed = None
            self.shortcuts = Shortcuts(actions)
        self.bottom = h - 1
        options = HintBarOptions(theme=theme, primary=0, trailing=len(actions) - 1)
        self.bar = self.shortcuts.draw(ui, 0, self.bottom, w, 1, options)
        if detail:
            if self.proposal:
                if info.hunks > 1 and not self.bar.slots[hunk_slot].bounds.width:
                    detail += " n/p Hunk"
                note = "Worktree unchanged"
                gap = w - 1 - len(detail) - len(note)
                if gap > 0:
                    detail += " " * min(gap, 3) + note
            ui.text(1, h - 2, detail, fg=theme.accent if self.proposal or marked else theme.muted, bg=theme.bg)

    def event(self, event):
        pressed, self.pressed = self.pressed, None
        if not self.ready:
            if isinstance(event, KeyEvent) and not event.ctrl and not event.alt and event.text == "q":
                return Action.QUIT
            if self.proposal and isinstance(event, KeyEvent) and event.text == "Y":
                self.ignored_stage = True
                return Action.REDRAW
            return
        if isinstance(event, MouseEvent):
            target = self.bar.hit(event.x, event.y - self.bottom)
            if event.kind == "press" and event.button == "left":
                self.pressed = target
                if target is None and self.view.select_at(event.x, event.y):
                    self.ready = False
                    return Action.REDRAW
            if event.kind != "release" or target is None or target != pressed:
                return
            action = self.shortcuts.action_at(target)
        elif isinstance(event, KeyEvent) and not event.ctrl and not event.alt:
            # Terminals can report uppercase Y with or without Shift. Preserve case.
            action = self.shortcuts.match_unhandled(KeyEvent(event.code, event.text))
            if event.code == "escape" and not self.proposal:
                return Action.QUIT
        else:
            return
        if action == "quit":
            return Action.QUIT
        if action == "back":
            self.preview.close()
            self.view = self.original
            self.view.set_split(self.split)
            self.proposal = None
        elif action == "mark":
            self.marked.symmetric_difference_update([self.view.info.hunk])
        elif action == "review":
            self.proposal = self.changes.patch(self.marked)
            self.view = self.open_view(self.preview, self.proposal, len(self.marked))
        elif action == "stage":
            self.confirmed = True
            return Action.QUIT
        elif action == "split":
            self.split = not self.split
            self.view.set_split(self.split)
        elif isinstance(event, KeyEvent) and self.view.handle(event):
            self.reveal_change = event.text in ("n", "p")
            self.ready = False
            return Action.REDRAW
        else:
            return
        self.ready = False  # Wait for the new screen before acting on another shortcut.
        return Action.REDRAW


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repo", default=".", help="trusted worktree or subdirectory")
    parser.add_argument("--path", action="append", default=[], help="literal path from --repo (repeatable)")
    parser.add_argument("--snapshot", nargs=2, type=int, metavar=("COLS", "ROWS"), help="plain preview only")
    args = parser.parse_args()
    if args.snapshot and not (1 <= args.snapshot[0] <= 1024 and 1 <= args.snapshot[1] <= 256):
        parser.error("Expected 1..1024 columns and 1..256 rows")
    root, index = location(args.repo)
    raw = snapshot(args.repo, args.path)
    changes = Changes(raw)
    if not changes.count:
        print(f"No eligible unstaged text hunks. Skipped {quantity(changes.skipped, 'file')}.")
        return
    with ExitStack() as stack:
        review = Review(changes, stack)
        if args.snapshot:
            with Tidal(*args.snapshot) as screen:
                review.draw(screen)
                print(screen.snapshot())
            return
        if not sys.stdin.isatty() or not sys.stdout.isatty():
            raise ReviewError("Use a terminal or --snapshot COLS ROWS.")
        with App(mouse=True, focused_input=True, handle_signals="cli") as app:
            app.run(review.draw, review.event)
        if app.termination_signal:
            return 128 + app.termination_signal
        if not review.confirmed:
            print("Cancelled. Nothing staged.")
            return
        info = review.view.info
        apply = ("-c", "apply.ignoreWhitespace=none", "apply", "--cached", "--whitespace=nowarn", "-p1")
        if location(root) != (root, index) or location(args.repo) != (root, index):
            raise ReviewError("Different worktree or index at the repository root. Nothing staged.")
        if snapshot(args.repo, args.path) != raw:
            raise ReviewError("Diff changed. Nothing staged. Reopen and select again.")
        git(root, *apply, patch=review.proposal)
        print(f"Staged {quantity(info.hunks, 'hunk')} in {quantity(info.files, 'file')}"
              f"  +{info.additions} -{info.deletions}")


if __name__ == "__main__":
    try:
        sys.exit(main())
    except ReviewError as error:
        sys.exit(str(error))
    except (OSError, ValueError, RuntimeError, MemoryError):
        sys.exit("Cannot open the review. Check Git, the native build, terminal and patch limits.")
