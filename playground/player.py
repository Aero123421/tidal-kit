"""Bundle the offline players for Zig apps with their own Wasm modules."""
from base64 import b64encode
from hashlib import sha256
from html import escape
from pathlib import Path
import json
import sys

here = Path(__file__).resolve().parent
root = here.parent
encode = lambda b: b64encode(b).decode("ascii")


def render(app):
    template = (here / f"{app}.html").read_text(encoding="utf-8")
    code = "\n".join((here / name).read_text(encoding="utf-8") for name in ("language.js", f"{app}.js"))
    version = json.loads((root / "bindings/js/package.json").read_bytes())["version"]
    notice = "\n\n".join((root / path).read_text(encoding="utf-8") for path in
                         ("LICENSE", "NOTICE", "src/fonts/LICENSE-Inter.txt"))
    data = (root / f"zig-out/lib/{app}.wasm").read_bytes()
    if not data.startswith(b"\0asm") or code.count("WASM_BYTES") != 1 or "</script" in code.lower():
        raise ValueError(f"Invalid {app} input")
    code = code.replace("WASM_BYTES", encode(data))
    return (template.replace("SCRIPT_DIGEST", encode(sha256(code.encode()).digest()))
            .replace("KIT_VERSION", escape(version)).replace("ATTRIBUTIONS", escape(notice))
            .replace("/* MODULE */", code)).encode()


def build(app):
    page = root / f"Tidal{app.title()}.html"
    output = render(app)
    if "--verify" in sys.argv:
        if page.read_bytes() != output:
            sys.exit(f"Outdated {page.name}. Run python3 playground/{app}.py.")
    else:
        page.write_bytes(output)
