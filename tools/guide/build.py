"""Build an offline reference using the Markdown and examples in a Tidal Kit source archive."""
import argparse
from base64 import b64encode
from concurrent.futures import ThreadPoolExecutor
from hashlib import sha256
import json
from pathlib import Path, PurePosixPath
import posixpath
import re
import struct
import subprocess
import tarfile
import unicodedata
from urllib.parse import unquote, urlsplit, quote

from lxml import html as dom

HERE = Path(__file__).parent
IMAGES = {'.svg': 'image/svg+xml', '.jpg': 'image/jpeg', '.png': 'image/png'}
HEADINGS = {'h1', 'h2', 'h3', 'h4', 'h5', 'h6'}
BLOCKS = HEADINGS | {'a', 'p', 'ol', 'ul', 'li', 'strong', 'em', 'del', 'br', 'hr', 'code', 'pre',
                    'blockquote', 'picture', 'source', 'img', 'summary', 'details', 'table', 'thead',
                    'tbody', 'td', 'th', 'tr', 'span', 'div', 'sup', 'sub', 'kbd', 's', 'b', 'i',
                    'input', 'dl', 'dt', 'dd', 'caption', 'figure', 'figcaption', 'section', 'colgroup', 'col'}


def read_source(archive):
    files = {}
    with tarfile.open(archive, 'r:gz') as src:
        revision = src.pax_headers.get('comment', '')
        for entry in src:
            if entry.isdir():
                continue
            rel = PurePosixPath(entry.name)
            if not entry.isfile() or len(rel.parts) < 2 or '..' in rel.parts or rel.is_absolute():
                raise ValueError(f'Unexpected file {entry.name}')
            path = PurePosixPath(*rel.parts[1:]).as_posix()
            if path in files:
                raise ValueError(path)
            files[path] = src.extractfile(entry).read()
    return revision, files


def convert(item):
    path, data = item
    output = subprocess.run(['pandoc', '--from=gfm', '--to=html5', '--wrap=none', '--no-highlight'],
                            input=data, stdout=subprocess.PIPE, check=True).stdout
    return path, dom.fragment_fromstring(output.decode(), create_parent='div')


def key(text):
    return re.sub(r'[^\w -]', '', unicodedata.normalize("NFC", text.lower())).replace(' ', '-')


def address(path, anchor=''):
    route = '#/' + quote(path, safe="/.-_")
    return route + ('@' + quote(anchor, safe="-_") if anchor else '')


def clean_text(node):
    return ' '.join(node.text_content().split())


def local(source, url):
    parsed = urlsplit(url)
    if parsed.scheme or parsed.netloc:
        if parsed.scheme not in ('https', 'http', 'mailto'):
            raise ValueError((source, url))
        return None, ''
    path = posixpath.normpath(posixpath.join(posixpath.dirname(source), unquote(parsed.path))) if parsed.path else source
    return path, unquote(parsed.fragment)


def compile_book(archive, jobs, *, checkout=False, asset_dir=None):
    revision, files = read_source(archive)
    if checkout and not re.fullmatch(r'(?:[a-f0-9]{40}|[a-f0-9]{64})', revision):
        raise ValueError('Use git archive on a commit to identify this source checkout')
    sources = sorted((p, d) for p, d in files.items() if p.endswith('.md'))
    with ThreadPoolExecutor(max_workers=jobs) as pool:
        pages = dict(pool.map(convert, sources))
    ids, names, index, docs, media, copies, dirs = {}, {}, [], {}, {}, {}, {}
    problems, stats = [], {'internal': 0, 'outgoing': 0, 'fragments': 0}

    for path, root in pages.items():
        targets = ids[path] = {}
        names[path] = {}
        seen = set()
        for node in root.iterdescendants():
            tag = node.tag
            if not isinstance(tag, str):
                continue
            if tag not in BLOCKS:
                raise ValueError(f'Unexpected <{tag}> in {path}')
            for attr in list(node.attrib):
                if attr not in {'href', 'src', 'srcset', 'alt', 'media', 'title', 'width', 'height',
                                'id', 'class', 'start', 'checked', 'disabled', 'type', 'open', 'align',
                                'rowspan', 'colspan'}:
                    del node.attrib[attr]
            if tag == 'input':
                node.set('disabled', '')
                node.set('type', 'checkbox')
            if tag in HEADINGS:
                title = clean_text(node)
                slug = node.get('id') or key(title) or 'section'
                ident = slug
                n = 0
                while ident in seen:
                    n += 1
                    ident = f'{slug}-{n}'
                seen.add(ident)
                node.set('id', ident)
                names[path][ident] = title
                for name in (ident, key(title), slug):
                    targets.setdefault(name, ident)
        if not names[path]:
            names[path][''] = PurePosixPath(path).stem

    def asset(binary, extension):
        name = sha256(binary).hexdigest() + extension
        (asset_dir / name).write_bytes(binary)
        return './assets/' + name

    def embed(path):
        if path in media or path in copies or path in dirs or path in docs:
            return
        if path not in files:
            start = path.rstrip('/') + '/' if path not in ('.', '') else ''
            children = sorted(p for p in files if p.startswith(start))
            if not children:
                raise ValueError(f'Unknown folder {path}')
            dirs[path] = children
            for child in children:
                if child not in pages:
                    embed(child)
            return
        extension = PurePosixPath(path).suffix.lower()
        binary = files[path]
        if extension in IMAGES or extension in ('.wasm', '.html', '.bin', '.zip'):
            if asset_dir is not None:
                # HTML demos must remain downloads, never pages on the documentation origin.
                media[path] = asset(binary, extension if extension in IMAGES else '.bin')
                return
            mime = IMAGES.get(extension, 'application/octet-stream')
            media[path] = 'data:' + mime + ';base64,' + b64encode(binary).decode('ascii')
        else:
            copies[path] = asset(binary, '.txt') if asset_dir else binary.decode('utf-8')

    for path, root in pages.items():
        other = None
        for a in root.iter('a'):
            href = a.get('href')
            if not href:
                continue
            target, fragment = local(path, href)
            if target is None:
                a.set('target', '_blank')
                a.set('rel', 'noopener noreferrer')
                stats['outgoing'] += 1
                continue
            if target not in pages:
                embed(target)
            if fragment and target in ids:
                dest = ids[target].get(fragment) or ids[target].get(key(fragment))
                if not dest:
                    problems.append((path, target, fragment))
                else:
                    fragment = dest
                stats['fragments'] += 1
            elif fragment and target not in pages:
                if not re.fullmatch('L[0-9]+(-L[0-9]+)?', fragment):
                    problems.append((path, target, fragment))
            a.set('href', address(target, fragment))
            if not other and target in pages and target != path and clean_text(a).lower() in {'english', '日本語', 'en', '日本語版'}:
                other = target
            stats['internal'] += 1

        for node in root.xpath('.//img | .//source'):
            attr = 'src' if node.tag == 'img' else 'srcset'
            if attr not in node.attrib:
                continue
            target, _ = local(path, node.attrib.pop(attr))
            if not target or PurePosixPath(target).suffix not in IMAGES:
                raise ValueError(f'Expected a local image in {path}')
            embed(target)
            node.set('data-image', target)
            if node.tag == 'img':
                node.set('loading', 'lazy')
            stats['internal'] += 1

        title = next(iter(names[path].values()))
        japanese = len(re.findall(r'[\u3041-\u309f\u30a1-\u30fa]', clean_text(root)))
        locale = 'ja' if (japanese > 200 or path.endswith('.ja.md') or
                          re.search(r'[\u3040-\u30ff\u3400-\u9fff]', title)) else 'en'
        if path == 'docs/README.md':
            locale, other = 'en', None
        docs[path] = {'title': title, 'lang': locale, 'other': other,
                      'body': ''.join(dom.tostring(n, encoding='unicode', method='html') for n in root),
                      'raw': asset(files[path], '.txt') if asset_dir else files[path].decode()}
        part, ident, buf = title, '', []
        for node in root:
            if isinstance(node.tag, str) and node.tag in HEADINGS:
                if buf or ident:
                    index.append([path, ident, part, ' '.join(buf)])
                part, ident, buf = clean_text(node), node.get('id'), []
            else:
                buf.append(clean_text(node))
        if buf or ident:
            index.append([path, ident, part, ' '.join(buf)])

    if problems:
        print('Unresolved anchors', len(problems), problems[:20])
        raise ValueError('Check heading IDs before distributing the book')

    # Prefer an exact filename pair, then the document's own translation link.
    for path, doc in docs.items():
        if path.endswith(('.ja.md', '.en.md')):
            peer = path[:-6] + '.md'
            if peer in docs and docs[peer]['lang'] != doc['lang']:
                doc['other'] = peer
                docs[peer]['other'] = path
    for first, second in [('docs/VALIDATION.md', 'docs/VERIFICATION.md'),
                          ('docs/PORTING.md', 'docs/MIGRATION.md'),
                          ('docs/SIXEL-PANES.md','docs/SIXEL.md')]:
        if first in docs and second in docs:
            docs[first]['other'], docs[second]['other'] = second, first
    for path, doc in docs.items():
        if doc['other'] and docs[doc['other']]['lang'] == doc['lang']:
            doc['other'] = None

    # Reserve space above deep links before the browser decodes the gallery.
    dimensions = {}
    for filename in files:
        if filename.startswith('docs/') and filename.endswith('.png'):
            embed(filename)
            dimensions[filename] = struct.unpack_from('>II', files[filename], 16)
    print('Docs', len(docs), 'sections', len(index), 'media', len(media),
          'sources', len(copies), 'folders', len(dirs), 'links', stats)
    print('Folders', ', '.join(dirs)[:240])
    version = json.loads(files["bindings/js/package.json"])["version"]
    if not re.fullmatch(r"[0-9]+[.][0-9]+[.][0-9]+", version):
        raise ValueError("Expected a numeric SDK version")
    return dict(web=asset_dir is not None, revision=revision, version=version, checkout=checkout, docs=docs, index=index,
                media=media, dimensions=dimensions, files=copies, dirs=dirs, stats=stats)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('archive', type=Path)
    parser.add_argument('output', type=Path)
    parser.add_argument('--jobs', type=int, default=2)
    parser.add_argument('--checkout', action='store_true',
                        help='label an unreleased guide with the Git revision in the source archive')
    parser.add_argument('--web', action='store_true',
                        help='serve media and source files on demand from a sibling assets directory')
    args = parser.parse_args()
    asset_dir = args.output.parent / 'assets' if args.web else None
    if asset_dir is not None:
        asset_dir.mkdir(parents=True, exist_ok=True)
    data = compile_book(args.archive, args.jobs, checkout=args.checkout, asset_dir=asset_dir)
    viewer = (HERE/'viewer.html').read_text(encoding='utf-8')
    if args.web:
        viewer = viewer.replace("connect-src 'none'", "connect-src 'self'")
        viewer = viewer.replace('img-src data: blob:', "img-src 'self' data: blob:")
    viewer = viewer.replace('@@GALLERY@@', (HERE/'gallery.js').read_text(encoding='utf-8'))
    viewer = viewer.replace('@@VIEWER@@', (HERE/'viewer.js').read_text(encoding='utf-8'))
    label = 'Source ' + data['revision'][:7] if args.checkout else data['version']
    viewer = viewer.replace('@@VERSION@@', label)
    if viewer.count('@@BOOK@@') != 1:
        raise ValueError('Missing or repeated manual placeholder')
    payload = json.dumps(data, ensure_ascii=False, separators=(',', ':')).replace('<', '\\u003c')
    text = viewer.replace('@@BOOK@@',payload)
    args.output.write_bytes(text.encode())
    print(len(text.encode()), sha256(text.encode()).hexdigest(), args.output.name)


if __name__ == '__main__':
    main()
