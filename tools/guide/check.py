"""Run the standalone manual offline in Chromium and check its links and controls."""
from base64 import b64decode
from pathlib import Path
import argparse
import os
from time import monotonic

from playwright.sync_api import sync_playwright


PAGES = r"""async includeFiles => {
  const pages = [...Object.keys(book.docs), 'gallery', 'index', ...Object.keys(book.dirs)];
  if (includeFiles) pages.push(...Object.keys(book.files), ...Object.keys(book.media));
  const refs = [], problems = [], headings = new Map();
  let links = 0;
  for (const path of pages) {
    if (path !== current) {
      const done = new Promise(resolve => window.addEventListener('hashchange',resolve,{once:true}));
      go(url(path));
      await done;
    }
    if (current !== path || !article.childElementCount) problems.push(path + ' route');
    if (document.documentElement.scrollWidth > innerWidth)
      problems.push([path, 'overflow', document.documentElement.scrollWidth, innerWidth]);
    // Paths can wrap. Actions must keep room for their icons and full labels
    // even when an overflowing label would still fit inside the page margin.
    for (const button of document.querySelectorAll('.path button')) {
      if (button.clientWidth && button.scrollWidth > button.clientWidth)
        problems.push([path, button.id, button.scrollWidth, button.clientWidth]);
    }
    const ids = Array.from(article.querySelectorAll("[id^='section-']"), e=>e.id.slice(8));
    if (new Set(ids).size !== ids.length) problems.push(path + ' duplicate headings');
    headings.set(path,new Set(ids));
    if (book.docs[path] || book.dirs[path] || ['gallery','index'].includes(path)) {
      for (const link of document.querySelectorAll("a[href^='#/']")) {
        const [dest,id] = link.getAttribute('href').slice(2).split('@').map(decodeURIComponent);
        links++;
        if (!known(dest)) problems.push([path, dest, 'missing file']);
        else if (id) refs.push([dest,id]);
      }
      for (const img of article.querySelectorAll('[data-image]')) {
        if (!book.media[img.dataset.image]) problems.push([path, img.dataset.image]);
      }
    }
  }
  for (const [path,id] of [...refs, ...book.index]) {
    if (id && !headings.get(path)?.has(id)) problems.push([path, id, 'missing anchor']);
  }
  return {pages: pages.length, links, problems: problems.slice(0,20)};
}"""

GALLERY = r"""async () => {
  const sections = article.querySelectorAll('section');
  const paths = new Set();
  const historyStart = history.length;
  const readLink = a => a.getAttribute('href').slice(2).split('@').map(decodeURIComponent);
  for (const section of sections) {
    const key = section.dataset.example;
    const captions = new Set();
    for (const button of section.querySelectorAll('button')) {
      button.click();
      const img = section.querySelector('img');
      await img.decode();
      const path = img.dataset.image;
      const note = section.querySelector('.demoCaption p').textContent;
      const [guide,source] = Array.from(section.querySelectorAll('.demoCaption a'), readLink);
      if (section.querySelectorAll('[aria-pressed=true]').length !== 1 ||
          button.getAttribute('aria-pressed') !== 'true' || !img.naturalWidth ||
          img.naturalWidth !== book.dimensions[path][0] || img.naturalHeight !== book.dimensions[path][1] ||
          paths.has(path) || !note || captions.has(note) ||
          !book.docs[guide[0]] || docFor(guide[0]) !== guide[0] || !book.files[source[0]] ||
          (guide[1] && !book.index.some(([p,id]) => p === guide[0] && id === guide[1])) ||
          (key === 'preferences' && path !== 'docs/preferences-'+language+'-'+button.value+'.png') ||
          document.documentElement.scrollWidth > innerWidth) throw Error([key,button.value,path,guide,source]);
      paths.add(path);
      captions.add(note);
    }
  }
  if (history.length !== historyStart) throw Error('The view buttons added a Back step');
  return [sections.length, paths.size];
}"""


def visit(page, path):
    page.evaluate("""async path => {
      if (path !== current) {
        const done = new Promise(r => window.addEventListener('hashchange',r,{once:true}));
        go(url(path));
        await done;
      }
      if (path !== current) throw Error(path);
    }""", path)


def wait_for_view(page, predicate, arg=None):
    # Playwright's wait_for_function evaluates a string in the page, which
    # the offline manual's CSP forbids. Sample the state directly on frames.
    deadline = monotonic() + 15
    while not page.evaluate(predicate, arg):
        if monotonic() >= deadline:
            raise TimeoutError(f"Manual did not restore view {arg}: {page.url}")
        page.evaluate("() => new Promise(resolve => requestAnimationFrame(resolve))")


def gallery_navigation(page):
    page.set_viewport_size({'width': 320, 'height': 690})
    visit(page, 'gallery')
    assert page.locator('#section-inspect + .demoModes [aria-pressed=true]').get_attribute('value') == 'narrow'
    assert page.locator('section[data-example=files] img').get_attribute('data-image') == 'docs/files-list.png'
    assert page.locator('section[data-example=sheet] img').get_attribute('data-image') == 'docs/sheet-narrow.png'

    def select(group, view):
        section = page.locator(f'section[data-example="{group}"]')
        button = section.locator(f'button[value="{view}"]')
        button.focus()
        page.keyboard.press('Enter')
        assert button.get_attribute('aria-pressed') == 'true'
        return section

    def restored(group, view):
        wait_for_view(page, """([key,view]) => {
          const section = article.querySelector('section[data-example="' + key + '"]');
          const button = section?.querySelector('[aria-pressed=true]');
          const heading = section?.querySelector('h2').getBoundingClientRect();
          return current === 'gallery' && button?.value === view && document.activeElement === button &&
            heading.top >= document.querySelector("header").getBoundingClientRect().bottom - 1 &&
            button.getBoundingClientRect().bottom <= innerHeight;
        }""", arg=[group, view])

    flags = select('files', 'paper').locator('.demoCaption code')
    assert flags.all_text_contents() == ['--theme paper', '--density spacious']
    assert flags.evaluate_all('els => els.every(el => el.getClientRects().length === 1)')
    files = select('files', 'layout')
    assert files.locator('img').get_attribute('data-image') == 'docs/layout-viewer.png'
    assert files.locator('.demoCaption a').last.get_attribute('href') == '#/examples/files_layout.zig'
    files.locator('img').press('Enter')
    page.wait_for_selector('.figure img')
    page.go_back()
    restored('files', 'layout')

    prefs = select('preferences', 'confirm')
    before = page.locator('html').get_attribute('lang')
    page.click('#language')
    restored('preferences', 'confirm')
    lang = page.locator('html').get_attribute('lang')
    assert lang != before
    assert prefs.locator('img').get_attribute('data-image') == f'docs/preferences-{lang}-confirm.png'
    # The in-memory harness has no file URL to reload. Drop all in-memory
    # selection and language state to exercise restoration from the fragment.
    if os.environ.get('TIDAL_IN_MEMORY') == '1':
        page.evaluate('gallerySelections.clear(); language = language === ja ? en : ja; render()')
    else:
        page.reload()
    restored('preferences', 'confirm')
    assert page.locator('html').get_attribute('lang') == lang

    sheet = select('sheet', 'detail')
    sheet.locator('.demoCaption a').last.click()
    wait_for_view(page, "() => current === 'examples/sheet_view.zig'")
    page.go_back()
    restored('sheet', 'detail')
    sheet.locator('.demoCaption a').first.click()
    wait_for_view(page, "() => current === docFor('docs/SHEET.md') && document.activeElement.localName === 'h2'")
    page.go_back()
    restored('sheet', 'detail')
    print('Gallery view, language, source, section links, Back and focus verified')


def readme_pictures(page, width):
    for path in ['README.md', 'README.ja.md']:
        visit(page, path)
        pictures = page.evaluate("""async () => {
          const checked = [];
          for (const picture of article.querySelectorAll('picture')) {
            const img = picture.querySelector('img');
            const compact = picture.querySelector('source').dataset.image;
            const wide = img.dataset.image;
            img.scrollIntoView({block:'center'});
            await img.decode();
            const expected = innerWidth <= 700 ? compact : wide;
            if (compact === wide || img.currentSrc !== book.media[expected])
              throw Error([current, innerWidth, expected]);
            checked.push(wide);
          }
          return checked;
        }""")
        assert {'docs/logs.png', 'docs/inspect.png'} <= set(pictures), (path, width, pictures)


def picture_tables(page, width):
    for name, count in [('PREFERENCES', 3), ('SHEET', 2)]:
        for suffix in ['', '.ja']:
            path = f'docs/{name}{suffix}.md'
            visit(page, path)
            result = page.evaluate("""async () => {
              const box = article.querySelector('.pictureTable');
              const visible = e => e.getClientRects().length > 0;
              const images = Array.from(box.querySelectorAll('img')).filter(visible);
              // Articles load screenshots lazily, including tables below the fold.
              for (const img of images) {
                img.scrollIntoView({block:'center'});
                await img.decode();
              }
              const labels = Array.from(box.querySelectorAll('th, figcaption')).filter(visible);
              return [images.length, labels.length, box.scrollWidth <= box.clientWidth,
                labels.every(el => el.textContent.trim() && el.scrollWidth <= el.clientWidth),
                images.every(img => img.naturalWidth && img.clientWidth && img.clientWidth <= box.clientWidth)];
            }""")
            assert result == [count, count, True, True, True], (path, width, result)


def run(page, file):
    page.set_default_timeout(15000)
    if os.environ.get('TIDAL_IN_MEMORY') == '1':
        page.set_content(file.read_text(encoding='utf-8'), timeout=90000)
    else:
        page.goto(file.resolve().as_uri(), timeout=90000)
    page.wait_for_selector('article h1')
    assert page.evaluate('current') == 'README.md'
    print('Loaded', page.title())
    assert page.evaluate("""() => {
        const label = book.checkout ? "Source " + book.revision.slice(0,7) : book.version;
        return document.querySelector('.version').textContent === label && document.title.includes(label);
    }""")
    page.click('#language')
    page.wait_for_selector('html[lang=ja] article[lang=ja] h1')
    assert page.evaluate('current') == 'README.ja.md'
    assert page.locator('html').get_attribute('lang') == 'ja'
    page.click('#theme')
    assert page.locator('html').get_attribute('data-mode') == 'dark'
    with page.expect_download() as result:
        page.click('#save')
    item = result.value
    assert item.suggested_filename == 'README.ja.md'
    assert item.path().read_bytes() == page.evaluate('book.docs[current].raw').encode()
    print('Language, theme and original Markdown download verified')

    gallery_navigation(page)
    for width in [1440, 320, 768, 390]:
        page.set_viewport_size({'width': width, 'height': 820})
        result = page.evaluate(PAGES, width in (320, 1440))
        print(width, result)
        assert not result['problems'], result['problems']
        readme_pictures(page, width)
        picture_tables(page, width)
        visit(page, 'gallery')
        for lang in ('en', 'ja'):
            if page.locator('html').get_attribute('lang') != lang:
                page.click('#language')
            states = page.evaluate(GALLERY)
            print('Gallery', lang, states)
            assert states == [13, 50]

    if page.locator('html').get_attribute('lang') != 'ja':
        page.click('#language')
    saved = page.locator('article img').first.get_attribute('data-image')
    page.click('article summary')
    for path in ['TidalDemo.html', 'TidalKit.html', 'TidalStudio.html', 'TidalSession.html']:
        page.locator('article details a[href="#/' + path + '"]').click()
        with page.expect_download() as result:
            page.click('article button')
        demo = result.value
        assert demo.suggested_filename == path
        assert demo.path().read_bytes() == b64decode(page.evaluate("book.media[current].split(',')[1]"))
        visit(page, 'gallery')
        page.click('article summary')
    print('Original bytes verified for all four downloadable browser examples')
    assert page.locator('article img').first.get_attribute('data-image') == saved
    page.locator('article img').first.click()
    page.wait_for_selector('.figure img')
    page.locator('.figure img').focus()
    page.keyboard.press('Space')
    assert page.locator('.figure.actual img').count() == 1
    page.click('#browse')
    assert page.evaluate('main.inert')
    page.keyboard.press('Escape')
    assert not page.evaluate('main.inert')
    page.click('#brand')
    page.wait_for_selector('article picture img')
    page.click('#sections')
    assert page.locator('#results a').count() > 0
    page.keyboard.press('Escape')
    page.keyboard.press('Control+k')
    page.fill('#query', 'no-result-34377688')
    assert page.locator('#results a').count() == 0
    page.fill('#query', '折り返し')
    assert page.locator('#results a').count() > 1
    page.keyboard.press('ArrowDown')
    assert page.locator('#query').get_attribute('aria-activedescendant') == 'result-1'
    page.keyboard.press('Escape')
    page.keyboard.press('/')
    page.fill('#query', 'python pick_many')
    chosen = page.locator('#results a').first.get_attribute('href')
    print('Selected search result', chosen)
    assert chosen.startswith('#/docs/PYTHON.md@')
    page.keyboard.press('Enter')
    page.wait_for_selector('article [id^="section-"]:focus')
    assert page.evaluate('location.hash') == chosen
    assert page.evaluate('current') == 'docs/PYTHON.md'
    print('Navigation, image zoom, responsive image, outline, search and keyboard verified')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('file', type=Path)
    args = parser.parse_args()
    errors = []
    with sync_playwright() as pw:
        browser = pw.chromium.launch(executable_path=os.environ.get('CHROMIUM'))
        print('Chromium', browser.version)
        page = browser.new_page(locale='en-US', color_scheme='light', offline=True, accept_downloads=True)
        page.on('pageerror', lambda error: errors.append(str(error)[:200]))
        page.on('console', lambda msg: errors.append(msg.text[:200]) if msg.type == 'error' else None)
        page.on('request', lambda req: errors.append(req.url[:120])
                if req.url != args.file.resolve().as_uri() and not req.url.startswith(('data:', 'blob:')) else None)
        try:
            run(page, args.file)
        finally:
            browser.close()
            if errors:
                print('Browser errors or unexpected requests:', errors[:5])
        assert not errors
    print('OK')


if __name__ == '__main__':
    main()
