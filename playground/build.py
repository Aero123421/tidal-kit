"""Bundle the renderer, Wasm and attribution in one offline HTML file."""
from base64 import b64encode
from hashlib import sha256
from html import escape
import json
from pathlib import Path
import re

here = Path(__file__).resolve().parent
root = here.parent
js = root / 'bindings' / 'js'


def read(path):
    return path.read_text(encoding='utf-8')


def build():
    page = read(here / 'template.html')
    version = json.loads(read(js / 'package.json'))['version']
    core, count = re.subn(r"^import .*(?:batch|input|data-grid|text-area|picker)\.js.*$", '', read(js / 'index.js'), flags=re.M)
    if count != 5:
        raise ValueError('Expected batch.js, input.js, data-grid.js, text-area.js and picker.js imports in index.js')
    wasm = b64encode((js / 'tidal.wasm').read_bytes()).decode('ascii')
    demo = read(here / 'show.js').replace('WASM_BYTES', wasm)
    grid = re.sub(r'^export ', '', read(js / 'data-grid.js'), flags=re.M)
    area = re.sub(r'^export ', '', read(js / 'text-area.js'), flags=re.M)
    picker = re.sub(r'^export ', '', read(js / 'picker.js'), flags=re.M)
    module = '\n'.join((read(js / 'batch.js'), read(js / 'input.js'), grid, area, picker, core, read(here / "language.js"), demo))
    if '</script' in module.lower():
        raise ValueError('Unexpected script end tag in bundled sources')

    digest = b64encode(sha256(module.encode()).digest()).decode('ascii')
    page = (page.replace('SCRIPT_DIGEST', digest)
            .replace('KIT_VERSION', escape(version))
            .replace('KIT_LICENSE', escape(read(root / 'LICENSE'), quote=False))
            .replace('KIT_NOTICE', escape(read(root / 'NOTICE'), quote=False))
            .replace('/* MODULE */', module))
    (root / 'TidalKit.html').write_bytes(page.encode('utf-8'))


if __name__ == '__main__':
    build()
