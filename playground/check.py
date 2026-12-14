"""Smoke-test TidalKit.html without a server, network access or package install."""
from os import environ
from pathlib import Path
from subprocess import run

from wasm_check import check_unavailable
from playwright.sync_api import expect, sync_playwright

root = Path(__file__).resolve().parent.parent
url = (root / "TidalKit.html").as_uri()


def fingerprint(page):
    # Sample the art only. Header and meter changes cannot pass a motion test.
    return page.locator("canvas").evaluate("""canvas => {
        const ctx = canvas.getContext("2d");
        const image = ctx.getImageData(0, 120, canvas.width, canvas.height - 280);
        let hash = 0;
        for (let i = 0; i < image.data.length; i += 4) {
            hash = Math.imul(31, hash) + image.data[i] | 0;
        }
        return hash;
    }""")


def open_page(browser, errors, motion, locale):
    page = browser.new_page(viewport={"width": 1300, "height": 900},
                            reduced_motion=motion, offline=True, locale=locale)
    page.on("pageerror", lambda err: errors.append(str(err)))
    page.on("console", lambda msg: errors.append(msg.text) if msg.type == "error" else None)
    page.on("request", lambda req: errors.append(req.url) if req.url != url else None)
    if environ.get("TIDAL_IN_MEMORY") == "1":
        page.set_content((root / "TidalKit.html").read_text(encoding="utf-8"))
    else:
        page.goto(url)
    expect(page.locator("#status")).to_have_text("PAUSED" if motion == "reduce" else "LIVE")
    assert not errors, errors
    assert page.inner_text("#bytes").endswith(" B")
    assert page.inner_text("#timing").endswith(" ms")
    return page


def check_sample(code):
    # Use the untouched default scene before any title input. Substitute only
    # the terminal host so the actual copied callbacks run on a headless grid.
    source = code.replace("await runApp(", "await checkSample(")
    run(["node", "--input-type=module"], cwd=root / "bindings/js", check=True, encoding="utf-8",
        input='import { checkSample } from "../../playground/sample_check.mjs";\n' + source)


def check_shortcuts(page, ja):
    canvas = page.locator("canvas")
    style = page.get_by_label("キーガイド" if ja else "Shortcut bar", exact=True)
    assert style.input_value() == "minimal"
    expect(page.locator("#res")).to_have_text("42 × 18")
    canvas.scroll_into_view_if_needed()
    for variant in ("toolbar", "floating", "segmented", "keycaps", "minimal"):
        style.select_option(variant)
        code = page.text_content("#code")
        assert f'variant: "{variant}"' in code and "ui.hintBar(" in code
        assert page.evaluate("document.documentElement.scrollWidth <= innerWidth")
        if not ja:
            check_sample(code)
        # The right edge of Reset is one cell inside the floating border.
        box = canvas.bounding_box()
        row = 16 if variant == "floating" else 17
        page.mouse.click(box["x"] + box["width"] * 37 / 42, box["y"] + box["height"] * (row + .5) / 18)
        expect(canvas).to_be_focused()
        initial = fingerprint(page)
        canvas.press("ArrowRight")
        assert fingerprint(page) != initial
        canvas.press("0")
        assert fingerprint(page) == initial

    def point(col, row):
        return box["x"] + box["width"] * (col + .5) / 42, box["y"] + box["height"] * (row + .5) / 18

    step = point(15, 17)
    page.mouse.move(*step)
    page.mouse.down()
    page.mouse.move(*point(15, 14))
    page.mouse.move(*step)
    page.mouse.up()
    assert fingerprint(page) == initial
    page.mouse.down()
    page.locator("#label").focus()
    page.mouse.up()
    assert fingerprint(page) == initial
    # Cancel even when a resize leaves the underlying 42-column grid intact.
    page.mouse.down()
    page.evaluate("window.dispatchEvent(new Event('resize'))")
    page.mouse.up()
    assert fingerprint(page) == initial
    page.mouse.click(*step)
    assert fingerprint(page) != initial
    page.mouse.click(*point(36, 17))
    assert fingerprint(page) == initial
    page.mouse.click(*point(3, 17))
    expect(page.locator("#status")).to_have_text("LIVE")
    canvas.press("Space")
    expect(page.locator("#status")).to_have_text("PAUSED")
    canvas.press("Tab")
    expect(page.locator("#label")).to_be_focused()
    page.keyboard.press("Space")
    assert page.inner_text("#status") == "PAUSED"


def check(browser, locale):
    ja = locale == "ja-JP"
    errors = []
    page = open_page(browser, errors, "reduce", locale)
    expect(page.locator("html")).to_have_attribute("lang", "ja" if ja else "en")
    assert page.inner_text("#status") == "PAUSED"
    assert int(page.inner_text("#bytes").split()[0]) > 0
    for name in ("LICENSE", "NOTICE"):
        assert page.text_content("#" + name.lower()) == (root / name).read_text(encoding="utf-8")

    modes = {"Signal": ("振幅" if ja else "Amplitude", "ui.line("), "Orbit": ("軌道の傾き" if ja else "Orbital tilt", "ui.batch("),
             "Bars": ("最大負荷" if ja else "Maximum load", "ui.draw(")}
    for width, cols in ((1300, 86), (980, 66), (768, 66), (380, 42), (320, 42)):
        page.set_viewport_size({"width": width, "height": 920})
        expect(page.locator("#res")).to_have_text(f"{cols} × {18 if cols == 42 else 22}")
        images = set()
        for name, (label, api) in modes.items():
            button = page.get_by_role("button", name=name, exact=True)
            button.click()
            assert button.get_attribute("aria-pressed") == "true"
            assert page.inner_text("#amount") == label
            sample = page.text_content("#code")
            if not ja and width == 1300:
                check_sample(sample)
            assert api in sample and "await runApp(" in sample
            assert "fps: 30" in sample and "reducedMotion" in sample and "onEvent(" in sample
            assert page.evaluate("document.documentElement.scrollWidth <= innerWidth")
            before = fingerprint(page)
            images.add(before)
            page.click("#step")
            assert page.inner_text("#status") == "PAUSED"
            assert fingerprint(page) != before
            assert not errors, errors
        assert len(images) == len(modes)

    check_shortcuts(page, ja)

    # User text stays in a quoted string and never becomes markup.
    title = '大阪 <script> "🌊" \u202e'
    page.fill("#label", title)
    page.get_by_role("button", name="Ember").click()
    page.get_by_role("button", name="Orbit").click()
    page.locator("#speed").press("End")
    page.locator("#height").press("Home")
    code = page.text_content("#code")
    assert '大阪 <script> \\"🌊\\" \\u202e' in code and page.locator("#code script").count() == 0
    assert "0xffc77b" in code and "speed: 3, amount: 0.05" in code
    assert page.inner_text("#rate") == "3.00×" and page.inner_text("#percent") == "5%"
    # Changing languages leaves the edited code and paused scene intact.
    page.click("#language")
    expect(page.locator("#amount")).to_have_text("Orbital tilt" if ja else "軌道の傾き")
    expect(page.locator("#pause")).to_have_text("Play" if ja else "再生")
    expect(page.locator("#step")).to_have_attribute("title", "Pause and advance one frame" if ja else "一時停止して 1 コマ進める")
    assert page.text_content("#code") == code
    page.click("#language")
    # Exercise clipboard and manual selection without touching the host clipboard.
    page.evaluate("""Object.defineProperty(navigator, "clipboard", {
        value: {writeText: async value => { window.copied = value; }}
    })""")
    page.click("#copy")
    expect(page.locator("#copy")).to_have_text("コピー済み" if ja else "Copied")
    assert page.evaluate("window.copied") == code
    page.evaluate("() => { navigator.clipboard.writeText = () => Promise.reject() }")
    page.click("#copy")
    expect(page.locator("#copy")).to_have_text("選択済み" if ja else "Selected")
    assert page.evaluate("getSelection().toString()") == code
    page.close()

    page = open_page(browser, errors, "no-preference", locale)
    assert page.inner_text("#status") == "LIVE"
    sample = page.text_content("#code")
    previous = fingerprint(page)
    page.wait_for_timeout(200)
    assert previous != fingerprint(page)
    page.click("#pause")
    previous = fingerprint(page)
    page.wait_for_timeout(150)
    assert previous == fingerprint(page)
    page.click("#pause")
    assert page.inner_text("#status") == "LIVE"
    # A live preference change stops the animation. Only Play resumes it.
    page.emulate_media(reduced_motion="reduce")
    expect(page.locator("#status")).to_have_text("PAUSED")
    expect(page.locator("#pause")).to_have_text("再生" if ja else "Play")
    assert page.text_content("#code") == sample
    previous = fingerprint(page)
    page.wait_for_timeout(150)
    assert previous == fingerprint(page)
    page.click("#step")
    assert previous != fingerprint(page)
    previous = fingerprint(page)
    page.emulate_media(reduced_motion="no-preference")
    page.wait_for_timeout(150)
    assert previous == fingerprint(page)
    page.click("#pause")
    expect(page.locator("#status")).to_have_text("LIVE")
    assert page.text_content("#code") == sample
    page.wait_for_timeout(200)
    assert previous != fingerprint(page)
    page.close()
    assert not errors, errors
    print("Offline playground OK · 3 scenes · 5 widths · shortcuts, motion, controls, copy and attribution")


if __name__ == "__main__":
    with sync_playwright() as playwright:
        browser = playwright.chromium.launch(executable_path=environ.get("CHROMIUM"),
                                             args=["--no-sandbox"])
        try:
            check_unavailable(browser, root / "TidalKit.html")
            for locale in ("ja-JP", "fr-FR"):
                check(browser, locale)
        finally:
            browser.close()
