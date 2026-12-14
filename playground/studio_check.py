"""Offline interaction checks for Tidal Studio, using Playwright Chromium."""
from base64 import b64decode
from os import environ
from pathlib import Path
from wasm_check import check_unavailable
from playwright.sync_api import expect, sync_playwright

source = Path(__file__).resolve().parents[1] / "TidalStudio.html"
url = source.as_uri()


def fingerprint(page):
    return page.evaluate("""() => {
        const c = document.querySelector('canvas');
        const a = c.getContext('2d').getImageData(0,0,c.width,c.height).data;
        let hash = 0;
        for (let i=0; i<a.length; i+=68) hash=Math.imul(31, hash) + a[i] | 0;
        return hash;
    }""")


def check(browser, reduce):
    page = browser.new_page(offline=True, locale="ja-JP" if reduce else "en-GB", viewport=dict(width=980, height=600),
                            reduced_motion='reduce' if reduce else 'no-preference', has_touch=True)
    errors = []
    page.on('pageerror', lambda e: errors.append(str(e)))
    page.on('console', lambda m: errors.append(m.text) if m.type == 'error' else None)
    page.on('request', lambda req: errors.append(req.url) if req.url != url else None)
    frames = """window.nFrames = 0;
        const orig = CanvasRenderingContext2D.prototype.putImageData;
        CanvasRenderingContext2D.prototype.putImageData = function(...args) {
            ++window.nFrames; return orig.apply(this, args);
        }"""
    if environ.get("TIDAL_IN_MEMORY") == "1":
        page.evaluate("() => {" + frames + "}")
        page.set_content(source.read_text(encoding="utf-8"))
    else:
        page.add_init_script(frames)
        page.goto(url)
    def wait(condition):
        try:
            page.wait_for_function("() => { const s = +document.querySelector('canvas').dataset.status; return "+condition+"; }", timeout=5000)
        except Exception:
            print(errors, page.locator('#state').text_content(), page.locator('#studio').get_attribute('data-status'), page.evaluate('nFrames'))
            raise
    wait("nFrames>0 && (s & 3) === 0")
    expect(page.locator("html")).to_have_attribute("lang", "ja" if reduce else "en")
    expect(page.locator("#state")).to_contain_text("コマ送り" if reduce else "Playing")
    fp = fingerprint(page)
    if not reduce:
        # Startup can already have painted five frames by the first sample.
        # Compare against later frames even on a slow test host.
        sampled = page.evaluate("""() => {
            window.announcements = 0;
            new MutationObserver(() => ++window.announcements).observe(
                document.querySelector('#state'), {childList:true, subtree:true, characterData:true});
            return nFrames;
        }""")
        wait(f'nFrames >= {sampled + 4}')
        assert fp != fingerprint(page)
        assert page.evaluate('announcements') == 0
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
    def focused(en, ja):
        expect(page.locator("canvas")).to_be_focused()
        expect(page.locator("#state")).to_contain_text("フォーカス " + ja if reduce else "Focus on " + en)

    # A preceding tab stop stands in for the browser chrome in headless runs.
    page.evaluate("""() => {
        const before = document.createElement('button');
        before.id = 'before';
        before.style.position = 'fixed';
        document.body.prepend(before);
    }""")
    page.keyboard.press("Tab")
    focused("Hide controls", "操作を隠す")
    page.keyboard.press("Shift+Tab")
    expect(page.locator("#before")).to_be_focused()
    page.keyboard.press("Tab")
    focused("Hide controls", "操作を隠す")
    page.evaluate("document.querySelector('#before').remove()")
    for _ in range(8):
        page.keyboard.press("Tab")
    focused("Speed 1×", "速度 1倍")
    page.keyboard.press("Tab")
    expect(page.locator("#guide")).to_be_focused()
    page.keyboard.press("Enter")
    expect(page.locator("dialog")).to_be_visible()
    page.keyboard.press("Escape")
    expect(page.locator("#guide")).to_be_focused()
    page.keyboard.press("Shift+Tab")
    focused("Speed 1×", "速度 1倍")
    page.keyboard.press("a")
    wait('(s & 8) && !(s & 32)')
    page.keyboard.press("Shift+Tab")
    focused("Reset settings", "設定をリセット")
    page.keyboard.press("Shift+Tab")
    focused("Brightness 100%", "明るさ 100%")
    page.keyboard.press("n")
    focused("Brightness 95%", "明るさ 95%")
    page.keyboard.press("Shift+Tab")
    focused("Intensity 60%", "強さ 60%")
    page.keyboard.press("ArrowDown")
    focused("Intensity 55%", "強さ 55%")
    page.keyboard.press("?")
    expect(page.locator("dialog")).to_be_visible()
    page.keyboard.press("Escape")
    focused("Intensity 55%", "強さ 55%")
    page.keyboard.press("r")
    focused("Intensity 60%", "強さ 60%")
    page.keyboard.press("Escape")
    wait('!(s & 8) && !(s & 32)')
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
    expect(page.locator('#guide')).to_be_hidden()
    page.touchscreen.tap(60,100)
    wait('!(s & 16)')
    page.keyboard.press('?')
    dialog = page.get_by_role("dialog")
    expect(dialog).to_have_accessible_name("Studio の操作" if reduce else "Studio controls")
    page.keyboard.press("Tab")
    expect(page.locator("#language")).to_be_focused()
    page.keyboard.press("Enter")
    expect(page.locator("html")).to_have_attribute("lang", "en" if reduce else "ja")
    expect(dialog).to_have_accessible_name("Studio controls" if reduce else "Studio の操作")
    page.keyboard.press("Enter")
    page.keyboard.press("Escape")
    expect(dialog).to_be_hidden()
    expect(page.locator("canvas")).to_be_focused()
    for w,h in [(1300,760),(620,580),(270,205),(440,800),(360,720)]:
        old = page.evaluate('nFrames')
        page.set_viewport_size(dict(width=w,height=h))
        wait(f'nFrames > {old} && Math.abs(studio.width / studio.height - {w/h}) < 0.01')
        if (w,h) == (270,205):
            # The canvas wordmark ends at y=18 and the STUDY caption starts near y=70.
            guide = page.locator("#guide").bounding_box()
            assert guide["y"] > 18 and guide["y"] + guide["height"] < 70
    # The portrait deck omits Previous and Next. At a smaller size the
    # canvas has no interactive targets and must pass Tab straight through.
    page.keyboard.press("Shift+Tab")
    focused("Speed 1×", "速度 1倍")
    page.keyboard.press("Shift+Tab")
    focused("Next frame" if reduce else "Play", "次のコマ" if reduce else "再生")
    page.set_viewport_size(dict(width=240,height=300))
    wait("studio.width === 240")
    page.keyboard.press("Tab")
    expect(page.locator("#guide")).to_be_focused()
    page.set_viewport_size(dict(width=360,height=720))
    wait("studio.width === 360")
    page.tap("#guide")
    expect(page.locator("dialog")).to_be_visible()
    page.click("#language")
    expect(page.locator("#heading")).to_have_text("Studio controls" if reduce else "Studio の操作")
    expect(page.locator("#state")).to_contain_text("Step mode" if reduce else "一時停止")
    assert page.locator("dialog").evaluate("el => el.scrollWidth <= el.clientWidth")
    page.click("#language")
    page.keyboard.press("Escape")
    page.wait_for_selector("dialog[open]", state="hidden")
    page.touchscreen.tap(64,600)
    wait('(s & 3) === 0 && !(s & 32)')
    def check_export(action):
        png = page.locator('#studio').evaluate("el => el.toDataURL('image/png').split(',')[1]")
        with page.expect_download(timeout=5000) as saved:
            action()
        assert saved.value.suggested_filename == 'Tidal-Orbit.png'
        assert saved.value.path().read_bytes() == b64decode(png)

    check_export(lambda: page.keyboard.press('s'))
    page.tap('#guide')
    expect(page.locator('#save')).to_have_accessible_name('PNGを保存' if reduce else 'Save PNG')
    # An encoder failure must be visible and allow a retry on touch devices.
    page.evaluate("() => { studio.toDataURL = () => 'data:,'; }")
    page.tap('#save')
    expect(page.locator('#saveError')).to_be_visible()
    page.evaluate("() => { delete studio.toDataURL; }")
    check_export(lambda: page.tap('#save'))
    expect(page.locator('#saveError')).to_be_hidden()
    page.keyboard.press('Escape')
    expect(page.locator('#guide')).to_be_focused()
    # The title must describe the pixels on screen when S was pressed,
    # even if another scene is already queued for the next animation frame.
    check_export(lambda: page.evaluate("""() => {
        for (const key of ['2', 's']) window.dispatchEvent(new KeyboardEvent('keydown', {key}));
    }"""))
    wait('(s & 3) === 1 && !(s & 32)')
    assert not errors, errors
    print('PASS Studio offline desktop + touch, motion, idle, adjustments, resize and PNG, reduced =',reduce)
    page.close()


if __name__ == '__main__':
    with sync_playwright() as p:
        browser = p.chromium.launch(executable_path=environ.get('CHROMIUM'))
        check_unavailable(browser, source)
        for reduce in (False, True):
            check(browser, reduce)
        browser.close()
