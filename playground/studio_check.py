"""Offline interaction checks for Tidal Studio, using Playwright Chromium."""
from os import environ
from pathlib import Path
from playwright.sync_api import sync_playwright

url = (Path(__file__).resolve().parents[1] / "TidalStudio.html").as_uri()


def fingerprint(page):
    return page.evaluate("""() => {
        const c = document.querySelector('canvas');
        const a = c.getContext('2d').getImageData(0,0,c.width,c.height).data;
        let hash = 0;
        for (let i=0; i<a.length; i+=68) hash=Math.imul(31, hash) + a[i] | 0;
        return hash;
    }""")


def check(browser, reduce):
    page = browser.new_page(offline=True, viewport=dict(width=980, height=600),
                            reduced_motion='reduce' if reduce else 'no-preference', has_touch=True)
    errors = []
    page.on('pageerror', lambda e: errors.append(str(e)))
    page.on('console', lambda m: errors.append(m.text) if m.type == 'error' else None)
    page.on('request', lambda req: errors.append(req.url) if req.url != url else None)
    page.add_init_script("""window.nFrames = 0;
        const orig = CanvasRenderingContext2D.prototype.putImageData;
        CanvasRenderingContext2D.prototype.putImageData = function(...args) {
            ++window.nFrames; return orig.apply(this, args);
        }""")
    page.goto(url)
    def wait(condition):
        try:
            page.wait_for_function("() => { const s = +document.querySelector('canvas').dataset.status; return "+condition+"; }", timeout=5000)
        except Exception:
            print(errors, page.locator('#state').text_content(), page.locator('#studio').get_attribute('data-status'), page.evaluate('nFrames'))
            raise
    wait("nFrames>0 && (s & 3) === 0")
    fp = fingerprint(page)
    if not reduce:
        wait('nFrames > 4')
        assert fp != fingerprint(page)
        page.mouse.click(490, 520)
        wait('s & 4')
    wait('!(s & 32)')
    frame = page.evaluate('nFrames')
    page.wait_for_timeout(300)
    assert frame == page.evaluate('nFrames')
    if reduce:
        page.keyboard.press('Space')
        wait(f'nFrames>{frame}')
        assert fp != fingerprint(page)
    page.mouse.click(195,520)
    wait('(s & 3) === 1 && !(s & 32)')
    page.mouse.click(823,43)
    wait('(s & 8) && !(s & 32)')
    base = fingerprint(page)
    page.mouse.move(845,251)
    page.mouse.down()
    page.mouse.move(668,251,steps=4)
    page.mouse.up()
    page.mouse.move(823,43)
    page.wait_for_timeout(360)
    assert fingerprint(page) != base
    page.keyboard.press('Escape')
    wait('!(s & 8) && !(s & 32)')
    page.mouse.move(734,520)
    page.mouse.down()
    page.mouse.move(960,420,steps=4)
    page.mouse.up()
    wait('(s >>> 8) === 200')
    page.keyboard.press('r')
    wait('(s >>> 8) === 100')
    page.keyboard.press('ArrowRight')
    wait('(s & 3) === 2 && !(s & 32)')
    page.keyboard.press('h')
    wait('s & 16')
    page.touchscreen.tap(60,100)
    wait('!(s & 16)')
    page.keyboard.press('?')
    page.wait_for_selector('dialog[open]')
    page.keyboard.press('Escape')
    page.wait_for_selector('dialog[open]', state='hidden')
    for w,h in [(1300,760),(620,580),(270,205),(440,800),(360,720)]:
        old = page.evaluate('nFrames')
        page.set_viewport_size(dict(width=w,height=h))
        wait(f'nFrames > {old} && Math.abs(studio.width / studio.height - {w/h}) < 0.01')
    page.touchscreen.tap(64,600)
    wait('(s & 3) === 0 && !(s & 32)')
    with page.expect_download(timeout=5000) as save:
        page.keyboard.press('s')
    assert save.value.suggested_filename == 'Tidal-Orbit.png'
    assert save.value.path().read_bytes().startswith(b'\x89PNG')
    assert not errors, errors
    print('PASS Studio offline desktop + touch, motion, idle, adjustments, resize and PNG, reduced =',reduce)
    page.close()


if __name__ == '__main__':
    with sync_playwright() as p:
        browser = p.chromium.launch(executable_path=environ.get('CHROMIUM'))
        for reduce in (False, True):
            check(browser, reduce)
        browser.close()
