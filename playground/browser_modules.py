"""Inline the small set of ES modules shared by the offline gallery and session."""
from pathlib import Path
import re


JS = Path(__file__).resolve().parent.parent / "bindings/js"


def source(name):
    return (JS / f"{name}.js").read_text(encoding="utf-8")


def inline_module(name, export):
    body = re.sub(r"^import .*|^export \{ Transcript \};", "", source(name), flags=re.M)
    body = re.sub("^export ", "", body, flags=re.M)
    return f"const {export} = (() => {{\n{body}\nreturn {export};\n}})();"


def screen_modules():
    core, count = re.subn(r'^import .*(?:batch|input|data-grid|text-area|picker)\.js.*$', '',
                          source("index"), flags=re.M)
    if count != 5:
        raise ValueError("Expected the five screen dependencies in index.js")
    modules = [source("batch"), source("input")]
    for name in ("data-grid", "text-area", "picker"):
        modules.append(re.sub(r'^export ', '', source(name), flags=re.M))
    return [*modules, core, inline_module("canvas", "CanvasRenderer")]
