"""Verify local Markdown destinations in a checkout or an extracted full SDK.

Covers this project's inline links, ATX headings and fenced examples. Avoid
network calls and never import a third-party Markdown parser into release checks.
"""
import os
import re
from pathlib import Path
from urllib.parse import unquote, urlsplit

ROOT = Path(__file__).resolve().parents[1]
TREES = ("docs", "bindings", "starter", "skills", "playground", ".github", "examples", "bench")
SKIP = {"node_modules", "target", ".verify", "zig-out", ".zig-cache"}
LINK = re.compile(r"\]\(([^()\s]+)\)")
IMAGE = re.compile(r'<(?:img|source)\b[^>]*?\bsrc(?:set)?="([^"\s,]+)"')
HEADING = re.compile(r"^#{1,6}\s+(.+?)\s*$")


def lines(path):
    fence = ""
    for number, text in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        line = text.lstrip()
        if fence:
            if line.strip() == fence:
                fence = ""
        elif line.startswith(("```", "~~~")):
            fence = line[:3]
        else:
            yield number, line


def anchors(path):
    result = set()
    for _, line in lines(path):
        match = HEADING.match(line)
        if match:
            text = re.sub(r"\[([^]]+)\]\([^)]*\)", r"\1", match.group(1))
            result.add(re.sub(r"[^\w -]", "", text.lower()).replace(" ", "-"))
    return result


def check():
    sources = set(ROOT.glob("*.md"))
    for tree in TREES:
        for directory, dirs, files in os.walk(ROOT / tree):
            dirs[:] = [name for name in dirs if name not in SKIP]
            sources.update(Path(directory) / name for name in files if name.endswith(".md"))

    targets = {path: anchors(path) for path in sources}
    errors = []
    count = 0
    for source in sorted(sources):
        for line, text in lines(source):
            for href in LINK.findall(text) + IMAGE.findall(text):
                url = urlsplit(href)
                if url.scheme or url.netloc:
                    continue
                path = (source.parent / unquote(url.path)).resolve() if url.path else source
                location = f"{source.relative_to(ROOT)}:{line}: {href}"
                if not path.is_relative_to(ROOT) or not path.exists():
                    errors.append(f"Missing local target in {location}")
                elif url.fragment and path.suffix == ".md":
                    if unquote(url.fragment) not in targets.get(path, set()):
                        errors.append(f"Missing heading in {location}")
                count += 1
    if errors:
        raise SystemExit("\n".join(errors))
    print(f"PASS {count} local links in {len(sources)} Markdown files")


if __name__ == "__main__":
    check()
