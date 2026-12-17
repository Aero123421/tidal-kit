"""Build the static website from a checkout, including the local Zig renderer."""
import argparse
from base64 import b64encode
import json
from pathlib import Path
from shutil import copyfile

ROOT = Path(__file__).resolve().parents[1]


def data_url(kind, content):
    return "data:" + kind + ";base64," + b64encode(content).decode("ascii")


def standalone(out, runtime):
    """One offline page. Reuse the unmodified Wasm and every example in the hosted site."""
    page = (out / "index.html").read_text(encoding="utf-8")
    imports = {}
    modules = {"examples.js": out / "examples.js"}
    for path in sorted(runtime.glob("*.js")):
        modules[path.name] = path
    # Relative specifiers have no base when a module is a data URL. Give
    # static imports a common name so the browser loads each module once.
    def resolve(source):
        for name in modules:
            source = source.replace(f'from "./{name}"', f'from "kit/{name}"')
        return source

    for name, module in modules.items():
        code = resolve(module.read_text(encoding="utf-8"))
        imports["kit/" + name] = data_url("text/javascript", code.encode())
    main = resolve((out / "main.js").read_text(encoding="utf-8"))
    main = main.replace('import("./runtime/index.js")', 'import("kit/index.js")')
    sheet = (out / "style.css").read_text(encoding="utf-8")
    wasm = b64encode((runtime / "tidal.wasm").read_bytes()).decode("ascii")
    mapping = json.dumps({"imports": imports}, separators=(",", ":"))
    page = page.replace('./mark.svg', data_url("image/svg+xml", (out / "mark.svg").read_bytes()))
    page = page.replace('<link rel="stylesheet" href="./style.css" />', f'<style>{sheet}</style>')
    page = page.replace('<script type="module" src="./main.js"></script>',
                        f'<script type="importmap">{mapping}</script>\n'
                        f'<script id="embeddedCore" type="application/wasm">{wasm}</script>\n'
                        f'<script type="module">{main}</script>')
    page = page.replace('class="brand" href="./"', 'class="brand" href="#play"')
    page = page.replace('href="./playground.html" download', 'hidden href="#play"')
    for name in ("LICENSE", "NOTICE"):
        uri = data_url("text/plain", (runtime / name).read_bytes())
        page = page.replace(f'href="./runtime/{name}" download', f'href="{uri}" download="{name}.txt"')
    (out / "playground.html").write_bytes(page.encode())


def build(out):
    out.mkdir(parents=True, exist_ok=True)
    if any(out.iterdir()):
        raise ValueError("Choose an empty website directory")
    for name in ("index.html", "style.css", "main.js", "examples.js", "mark.svg"):
        copyfile(ROOT / "site" / name, out / name)
    runtime = out / "runtime"
    runtime.mkdir()
    for name in ("index.js", "abi.js", "input.js", "batch.js", "picker.js",
                 "data-grid.js", "text-area.js", "diff-view.js", "tidal.wasm",
                 "LICENSE", "NOTICE", "LICENSE-Inter.txt"):
        copyfile(ROOT / "bindings/js" / name, runtime / name)
    standalone(out, runtime)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, required=True)
    build(parser.parse_args().out)
