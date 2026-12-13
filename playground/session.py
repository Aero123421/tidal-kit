"""Pack a local-file demo from the same modules and sample as the Node starter."""
from base64 import b64encode
from hashlib import sha256
from html import escape
import json
from pathlib import Path
import re

here = Path(__file__).resolve().parent
root = here.parent
js = root / "bindings/js"


def text(path):
    return path.read_text(encoding="utf-8")


def data(path):
    return b64encode(path.read_bytes()).decode("ascii")


def build():
    page = text(here / "session.html")
    modules = [text(js / "batch.js"), text(js / "input.js"),
               re.sub(r'^export ', '', text(js / "data-grid.js"), flags=re.M),
               re.sub(r'^export ', '', text(js / "text-area.js"), flags=re.M),
               re.sub(r'^export ', '', text(js / "picker.js"), flags=re.M),
               re.sub(r'^import .*(?:batch|input|data-grid|text-area|picker)\.js.*$', '', text(js / "index.js"), flags=re.M)]
    for filename, name in [
        ("line-editor", "LineEditor"), ("transcript", "Transcript"), ("markdown", "formatLine"),
        ("session-wrap", "wrap"), ("session", "SessionView"), ("session-sample", "sampleEntries"),
    ]:
        content = re.sub(r"^import .*|^export \{ Transcript \};", "", text(js / (filename + ".js")), flags=re.M)
        content = re.sub("^export ", "", content, flags=re.M)
        modules.append("const " + name + " = (() => {\n" + content + "\nreturn " + name + ";\n})();")
    modules.append(text(here / "language.js"))
    modules.append(text(here / "session.js").replace("WASM_BYTES", data(js / "tidal.wasm")))
    module = "\n".join(modules)
    if "</script" in module.lower():
        raise ValueError("Unexpected script end tag")
    for name in ("desktop", "mobile"):
        page = page.replace(name.upper() + "_PNG", data(root / "examples/review" / (name + ".png")))
    version = json.loads(text(js / "package.json"))["version"]
    digest = b64encode(sha256(module.encode()).digest()).decode("ascii")
    page = (page.replace("SCRIPT_DIGEST", digest).replace("KIT_VERSION", escape(version))
            .replace("KIT_LICENSE", escape(text(root / "LICENSE") + "\n" + text(root / "NOTICE")))
            .replace("/* MODULE */", module))
    (root / "TidalSession.html").write_bytes(page.encode("utf-8"))


if __name__ == "__main__":
    build()
