"""Re-render the README pictures using local apps and two real Tidal revisions."""
import argparse
from pathlib import Path
import shutil
import subprocess
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[1]
TIP = "4d355ac2d361b98ec46b2aa08ba2c784106e0b9e"
BASE = "fd93e85a48cb7cba75fc02145d164e7b8ec1cbe7"


def capture(app, name, args, write):
    path = ROOT / "docs" / (name + ".svg")
    frame = subprocess.check_output([app, *args], timeout=30)
    if write:
        path.write_bytes(frame)
    elif not path.is_file() or frame != path.read_bytes():
        raise SystemExit(f"{path.name} changed. Inspect the app, then regenerate with --write.")
    print(f"{'Wrote' if write else 'Matched'} {path.name}")


def demo_frames(demo, write=False):
    capture(demo, "horizon", ["--svg"], write)
    capture(demo, "horizon-narrow", ["--svg", "60", "24"], write)
    for name in ("orbit", "type"):
        capture(demo, name, ["--scene", name, "--svg"], write)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bin", type=Path, default=ROOT / "zig-out/bin")
    parser.add_argument("--write", action="store_true", help="Update the tracked images")
    args = parser.parse_args()
    reviewer = Path(shutil.which("tidal-review", path=str(args.bin)) or args.bin / "tidal-review")
    demo = Path(shutil.which("demo", path=str(args.bin)) or args.bin / "demo")
    for commit in (TIP, BASE):
        if subprocess.run(["git", "-C", ROOT, "cat-file", "-e", commit + "^{commit}"],
                          stderr=subprocess.DEVNULL).returncode:
            raise SystemExit(f"Missing {commit}. Run in a full checkout of Tidal Kit.")
    # The name appears in the title bar. Leave the contributor's index,
    # working tree, refs and config alone, even when they have local edits.
    with TemporaryDirectory() as tmp:
        repo = Path(tmp) / "tidal-kit"
        subprocess.run(["git", "clone", "--quiet", "--local", "--no-hardlinks", "--no-checkout", ROOT, repo], check=True)
        subprocess.run(["git", "-C", repo, "checkout", "--quiet", "--detach", TIP], check=True)
        for suffix, mode, width, height in (
            ("", "--unified", 124, 24), ("-narrow", "--unified", 70, 20),
            ("-map", "--map", 120, 29), ("-map-narrow", "--map", 48, 15),
        ):
            capture(reviewer, "git-review" + suffix, [
                "--svg", "--repo", repo, "--base", BASE[:7], "--file", "src/diff.zig", mode,
                "--width", str(width), "--height", str(height),
            ], args.write)
    demo_frames(demo, args.write)


if __name__ == "__main__":
    main()
