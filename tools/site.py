"""Build the static website from a checkout, including the local Zig renderer."""
import argparse
from base64 import b64encode
from hashlib import sha256
import json
from pathlib import Path
from shutil import copyfile, copytree

ROOT = Path(__file__).resolve().parents[1]
SITE_MODULES = ("examples.js", "workbench.js", "inspect.js", "review.js", "signal.js")


def data_url(kind, content):
    return "data:" + kind + ";base64," + b64encode(content).decode("ascii")


def standalone(out, runtime):
    """One offline page. Reuse the unmodified Wasm and every example in the hosted site."""
    page = (out / "index.html").read_text(encoding="utf-8")
    imports = {}
    modules = {name: out / name for name in SITE_MODULES}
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
    inspect = b64encode((out / "inspect.wasm").read_bytes()).decode("ascii")
    wasm = b64encode((runtime / "tidal.wasm").read_bytes()).decode("ascii")
    mapping = json.dumps({"imports": imports}, separators=(",", ":"))
    page = page.replace('./mark.svg', data_url("image/svg+xml", (out / "mark.svg").read_bytes()))
    for name in ("style.css", "workbench.css"):
        sheet = (out / name).read_text(encoding="utf-8")
        page = page.replace(f'<link rel="stylesheet" href="./{name}" />', f'<style>{sheet}</style>')
    page = page.replace('<script type="module" src="./main.js"></script>',
                        f'<script type="importmap">{mapping}</script>\n'
                        f'<script id="inspectCore" type="application/wasm">{inspect}</script>\n'
                        f'<script id="embeddedCore" type="application/wasm">{wasm}</script>\n'
                        f'<script type="module">{main}</script>')
    page = page.replace('class="brand" href="./"', 'class="brand" href="#play"')
    page = page.replace('href="./playground.html" download', 'hidden href="#play"')
    for name in ("LICENSE", "NOTICE"):
        uri = data_url("text/plain", (runtime / name).read_bytes())
        page = page.replace(f'href="./runtime/{name}" download', f'href="{uri}" download="{name}.txt"')
    (out / "playground.html").write_bytes(page.encode())


def build(out, guide=None):
    out.mkdir(parents=True, exist_ok=True)
    if any(out.iterdir()):
        raise ValueError("Choose an empty website directory")
    for name in ("index.html", "style.css", "main.js", "mark.svg",
                 "workbench.css", "inspect.wasm", *SITE_MODULES):
        copyfile(ROOT / "site" / name, out / name)
    runtime = out / "runtime"
    runtime.mkdir()
    for name in ("index.js", "abi.js", "input.js", "batch.js", "picker.js",
                 "data-grid.js", "text-area.js", "diff-view.js", "tidal.wasm",
                 "LICENSE", "NOTICE", "LICENSE-Inter.txt"):
        copyfile(ROOT / "bindings/js" / name, runtime / name)
    standalone(out, runtime)
    if guide is not None:
        if not (guide / 'index.html').is_file():
            raise ValueError('Missing guide/index.html')
        copytree(guide, out / 'guide')
        index = out / 'index.html'
        page = index.read_text(encoding='utf-8')
        page = page.replace('<html lang="en">', '<html lang="en" data-manual>')
        for name in ("main.js", "style.css", "workbench.css"):
            digest = sha256((out / name).read_bytes()).hexdigest()[:12]
            page = page.replace(f'"./{name}"', f'"./{name}?v={digest}"')
        index.write_bytes(page.encode())


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--guide", type=Path, help="directory produced by tools/guide/build.py --web")
    args = parser.parse_args()
    build(args.out, args.guide)
