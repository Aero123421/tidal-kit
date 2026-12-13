"""Build the standalone Tidal Kit developer skill. No network or installation."""
import argparse
from pathlib import Path
from tempfile import TemporaryDirectory
from zipfile import ZIP_DEFLATED, ZipFile, ZipInfo

ROOT = Path(__file__).resolve().parents[1]
NAME = "tidal-kit"


def build(output):
    path = ROOT / "skills" / NAME / "SKILL.md"
    content = path.read_text(encoding="utf-8")
    header, sep, body = content.removeprefix("---\n").partition("\n---\n")
    if not content.startswith("---\n") or not sep or not body.strip():
        raise ValueError("Expected SKILL.md with YAML front matter")
    fields = dict(line.split(": ", 1) for line in header.splitlines())
    if (fields.get("name") != NAME or fields.get("license") != "MIT"
            or not 0 < len(fields.get("description", "")) <= 1024):
        raise ValueError("Unexpected skill metadata")
    output.mkdir(parents=True, exist_ok=True)
    target = output / (NAME + ".zip")
    with TemporaryDirectory(dir=output) as folder:
        staged = Path(folder) / target.name
        with ZipFile(staged, "w") as archive:
            for file in (path, ROOT / "LICENSE", ROOT / "NOTICE"):
                info = ZipInfo(f"{NAME}/{file.name}", (2026, 1, 1, 0, 0, 0))
                info.create_system = 3
                info.external_attr = 0o100644 << 16
                archive.writestr(info, file.read_bytes(), compress_type=ZIP_DEFLATED, compresslevel=9)
        staged.replace(target)
    return target


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, default=ROOT / "dist" / "skills")
    print(build(parser.parse_args().out))
