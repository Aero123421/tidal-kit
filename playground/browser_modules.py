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
    controls = ("data-grid", "diff-view", "text-area", "picker")
    # Parse only the named imports used by the screen. Unexpected new
    # dependencies need an explicit decision about what runs offline.
    imports = re.compile(r'^import\s+\{([^}]+)\}\s+from "\./([\w-]+)\.js";$', re.M)
    core = source("index")
    requests = imports.findall(core)
    names = {name: symbols.strip() for symbols, name in requests}
    expected = {"batch", "input", "abi", *controls}
    if set(names) != expected or len(requests) != len(expected):
        raise ValueError(f"Unexpected screen dependencies in index.js: {sorted(names)}")
    modules = [source("batch"), source("input"), re.sub(r'^export ', '', source("abi"), flags=re.M)]
    for name in controls:
        # Each control keeps its own tokens, decoder and private helpers.
        # Only the names imported by index.js cross that scope.
        if any(dep != "abi" for _, dep in imports.findall(source(name))):
            raise ValueError(f"Unexpected dependency in {name}.js")
        modules.append(inline_module(name, "{ " + names[name] + " }"))
    return [*modules, imports.sub("", core), inline_module("canvas", "CanvasRenderer")]
