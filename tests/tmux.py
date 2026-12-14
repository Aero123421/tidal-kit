"""Optional Linux tmux integration checks. See docs/TMUX.md."""
import argparse
from contextlib import contextmanager
import os
from pathlib import Path
import re
import shlex
import subprocess
import tempfile
import time


@contextmanager
def pane(script):
    # Separate HOME, socket and server for each case. Never target a user's session.
    with tempfile.TemporaryDirectory(prefix="tidal-") as home:
        env = {k: os.environ[k] for k in ("PATH", "LD_LIBRARY_PATH") if k in os.environ}
        env.update(HOME=home, SHELL="/bin/sh", LC_ALL="C.UTF-8", NO_COLOR="1")
        cmd = ["tmux", "-u", "-f", "/dev/null", "-S", home + "/socket"]

        def run(*args, check=True):
            return subprocess.run([*cmd, *args], cwd=home, env=env, check=check,
                                  capture_output=True, encoding="utf-8", timeout=5).stdout

        def expect(*labels, exact=None):
            deadline = time.monotonic() + 4
            while True:
                text = run("capture-pane", "-p")
                if all(label in text for label in labels) and (exact is None or exact == text):
                    return text
                if time.monotonic() > deadline:
                    raise AssertionError(f"expected {labels or exact!r}, saw\n{text}")
                time.sleep(.025)

        wrapper = f"""set -e
before=$(stty -g)
{script}
test "$(stty -g)" = "$before"
echo TTY_RESTORED
sleep 30
"""
        try:
            run("new-session", "-d", "-x", "86", "-y", "22", "/bin/sh", "-c", wrapper)
            yield run, expect
            expect("TTY_RESTORED")
            flags = run("display-message", "-p", "#{alternate_on} #{cursor_flag} #{mouse_any_flag}")
            if flags.strip() != "0 1 0":
                raise AssertionError(f"unexpected alternate screen, cursor or mouse mode: {flags}")
        finally:
            run("kill-server", check=False)


def monochrome(run):
    # Allow bold and reverse video. Check tmux's rendition of the pane.
    styled = run("capture-pane", "-pe")
    for attrs in re.findall(r"\x1b\[([\d;:]*)m", styled):
        if any(30 <= int(n) <= 37 or 40 <= int(n) <= 47 or int(n) in (38, 48)
               or 90 <= int(n) <= 107 for n in re.findall(r"\d+", attrs)):
            raise AssertionError(f"unexpected color under NO_COLOR: {attrs}")


def resize_burst(run, expect, start):
    # A size poll alone can miss both changes and leave just five rows.
    run("resize-window", "-x", "10", "-y", "5", ";",
        "resize-window", "-x", "86", "-y", "22")
    expect(exact=start)


def projects(path):
    with pane(shlex.quote(str(path.resolve()))) as (run, expect):
        start = expect("6 of 6 projects", "Release notes", "Type to filter")
        monochrome(run)
        resize_burst(run, expect, start)
        run("send-keys", "-l", "日本")
        expect("1 of 6 projects", "日本語ガイド", "Editing  60%")
        run("send-keys", "Enter")
        expect("Update project")
        run("resize-window", "-x", "24", "-y", "7")
        expect("Resize to")
        run("resize-window", "-x", "30", "-y", "14")
        expect("Update project", "日本語ガイド", "Cancel")
        for width, height in [(66, 16), (42, 18), (80, 22), (24, 7)] * 3:
            run("resize-window", "-x", str(width), "-y", str(height))
        run("resize-window", "-x", "92", "-y", "24")
        expect("Update project", "Hana Ito", "Cancel")
        run("send-keys", "Enter")
        expect("Complete  100%", "Reopen", "Activity")
        # Closing the dialog returns focus to the editable filter.
        run("send-keys", "-l", "Q")
        expect("日本Q", "No matches", "Ctrl+Q Quit")
        run("send-keys", "C-q")
    print("PASS projects", path)


def choose(path):
    for key, result in (("Enter", " 東京 "), ("Escape", "")):
        with pane(f"""value=$(printf 'alpha\\n 東京 \\nomega' | {shlex.quote(str(path.resolve()))})
test "$value" = "{result}" """) as (run, expect):
            expect("alpha", "東京", "omega")
            monochrome(run)
            if run("display-message", "-p", "#{alternate_on}").strip() != "0":
                raise AssertionError("inline picker switched to the alternate screen")
            run("send-keys", "-l", "京")
            expect("京", ">  東京")
            run("send-keys", key)
            if "東京" in expect("TTY_RESTORED"):
                raise AssertionError("inline picker was not erased")
    print("PASS choose", path)


def stream(path):
    pipeline = f"printf 'ERROR start\\nERROR 東京\\nend' | {shlex.quote(str(path.resolve()))}"
    with pane(f"""summary=$({pipeline})
test "$summary" = "lines=3 errors=2 clipped=0 repaired=0"
{pipeline}""") as (run, expect):
        start = expect("DONE", "3 lines", "2 errors", "ERROR 東京", "end", "Q quit")
        resize_burst(run, expect, start)
        monochrome(run)
        run("send-keys", "q")
    print("PASS stream", path)


def review(path):
    # tmux reconstructs the screen from incremental updates. Don't send
    # focus events here: a forced redraw can conceal a missed worker wakeup.
    with tempfile.TemporaryDirectory(prefix="tidal git ") as home:
        env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
        env.update(HOME=home, XDG_CONFIG_HOME=home, GIT_CONFIG_NOSYSTEM="1")
        repo = Path(home) / "worktree"
        repo.mkdir()
        first, second = repo / "first.txt", repo / "海辺 [x].zig"
        gap = "context\n" * 24
        first.write_text("old top\n" + gap + "old bottom\n", encoding="utf-8")
        second.write_text("old second\n", encoding="utf-8")
        for args in (["init", "-q", "--template="], ["add", "--", "."]):
            subprocess.run(["git", *args], cwd=repo, env=env, timeout=10, check=True)
        index = (repo / ".git/index").read_bytes()
        first.write_text("new top\n" + gap + "needle\n", encoding="utf-8")
        second.write_text("new second\n", encoding="utf-8")
        argv = [str(path.resolve()), "--repo", str(repo), "--unstaged"]
        with pane(shlex.join(argv)) as (run, expect):
            for w, h in [(86, 22), (26, 6), (48, 12), (71, 18), (72, 18),
                         (99, 20), (100, 20), (136, 14), (120, 20)]:
                frame = subprocess.check_output([*argv, "--snapshot", "--width", str(w),
                                                 "--height", str(h)], env=env, timeout=10)
                run("resize-window", "-x", str(w), "-y", str(h))
                # capture-pane strips trailing spaces and ends each row with LF.
                expect(exact="".join(row.rstrip(" ") + "\n" for row in frame.decode().split("\n")))
            run("send-keys", "m")
            for w, h in [(120, 20), (48, 15), (26, 6), (80, 18), (120, 20)]:
                frame = subprocess.check_output([*argv, "--map", "--snapshot", "--width", str(w),
                                                 "--height", str(h)], env=env, timeout=10)
                run("resize-window", "-x", str(w), "-y", str(h))
                expect(exact="".join(row.rstrip(" ") + "\n" for row in frame.decode().split("\n")))
            monochrome(run)
            run("send-keys", "G", "Enter")
            expect("new second")
            run("send-keys", "m", "g", "Enter")
            expect("new top")
            run("send-keys", "-l", "/needle")
            run("send-keys", "Enter")
            expect("Hunk 2/2", "Match")
            run("send-keys", "-l", "]/query")
            run("send-keys", "Enter")
            expect("new second", "No match in this file")
            run("send-keys", "-l", "[")
            expect("Hunk 2/2")
            run("send-keys", "Space")
            expect("1/2 viewed", "new second")
            second.write_text("refreshed second\n", encoding="utf-8")
            run("send-keys", "r")
            expect("0/2 viewed", "refreshed second")
            run("send-keys", "-l", "f海辺")
            expect("Find file", second.name)
            run("send-keys", "Enter")
            expect("refreshed second")
            run("send-keys", "q")
        if index != (repo / ".git/index").read_bytes():
            raise AssertionError("review modified the Git index")
    print("PASS review and file map snapshots, incremental search and reload", path)


def native_projects(path):
    with pane(shlex.quote(str(path.resolve()))) as (run, expect):
        expect("Build pipeline", "日本語ガイド")
        run("send-keys", "-l", "日本")
        expect("Check the installation steps in Japanese.")
        monochrome(run)
        run("send-keys", "Enter")
        expect("日本語ガイド", "TTY_RESTORED")
    print("PASS native projects", path)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bin", type=Path, default=Path("zig-out/bin"))
    parser.add_argument("--native-projects", type=Path, action="append", default=[])
    parser.add_argument("--native-choose", type=Path, action="append", default=[])
    args = parser.parse_args()
    projects(args.bin / "projects")
    stream(args.bin / "stream")
    review(args.bin / "tidal-review")
    for binary in [args.bin / "choose", *args.native_choose]:
        choose(binary)
    for binary in args.native_projects:
        native_projects(binary)
