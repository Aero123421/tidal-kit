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
    dependencies = ("batch", "input", "abi", "data-grid", "text-area", "picker")
    # The private ABI helpers have a multiline list of named imports.
    imports = re.compile(r'^import\s+\{[^}]*\}\s+from "\./([\w-]+)\.js";$', re.M)
    core = source("index")
    if sorted(imports.findall(core)) != sorted(dependencies):
        raise ValueError("Unexpected screen dependencies in index.js")
    core = imports.sub("", core)
    modules = [source("batch"), source("input")]
    for name in dependencies[2:]:
        modules.append(re.sub(r'^export ', '', source(name), flags=re.M))
    return [*modules, core, inline_module("canvas", "CanvasRenderer")]
