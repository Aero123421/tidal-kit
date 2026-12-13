"""Exercise the real demo in Chromium, offline, with no server."""
from os import environ
from pathlib import Path
from xml.etree import ElementTree

from playwright.sync_api import expect, sync_playwright
from wasm_check import check_unavailable

source = Path(__file__).resolve().parents[1] / "TidalDemo.html"


def check(browser):
    page = browser.new_page(offline=True, locale="ja-JP", has_touch=True,
                            viewport={"width": 1280, "height": 800}, reduced_motion="reduce")
    errors = []
    page.on("pageerror", lambda exc: errors.append(str(exc)))
    page.on("console", lambda msg: errors.append(msg.text) if msg.type == "error" else None)
    page.on("request", lambda req: errors.append(req.url)
            if req.url != source.as_uri() and not req.url.startswith("blob:") else None)
    if environ.get("TIDAL_IN_MEMORY") == "1":
        page.set_content(source.read_text(encoding="utf-8"))
    else:
        page.goto(source.as_uri())

    canvas = page.locator("#term")
    play = page.locator("#play")
    sizes = page.locator("#sizes")
    title = page.locator("#how b")

    def painted():
        page.evaluate("() => new Promise(done => requestAnimationFrame(() => requestAnimationFrame(done)))")

    def save(method="click"):
        painted()
        with page.expect_download() as result:
            button = page.locator("#save")
            if method == "keyboard":
                button.press("Enter")
            elif method == "touch":
                button.tap()
            else:
                button.click()
        svg = ElementTree.fromstring(result.value.path().read_bytes())
        return " ".join(" ".join(svg.itertext()).split())

    expect(title).to_have_text("Horizon")
    expect(play).to_have_text("0.25秒進む")
    expect(canvas).to_have_accessible_name("Tidal Kit · Horizon · 100 × 30")
    assert "2.00 s" in save("keyboard")
    play.tap()
    box = canvas.bounding_box()
    page.mouse.move(box["x"] + box["width"] * 0.16, box["y"] + box["height"] * 0.42)
    page.mouse.down()
    page.mouse.move(box["x"] + box["width"] * 0.695, box["y"] + box["height"] * 0.46, steps=3)
    page.mouse.up()
    wave = save("touch")
    assert "Column 068" in wave and "2.25 s" in wave, wave[-300:]
    page.locator("#language").press("Enter")
    expect(play).to_have_text("Step 0.25 s")
    page.locator("#colors").tap()
    assert "Glacier" in save()

    canvas.press("Tab")
    expect(title).to_have_text("Orbit")
    before = save()
    canvas.press("a")
    assert before != save()
    canvas.press("r")
    assert before == save()
    page.emulate_media(reduced_motion="no-preference")
    expect(play).to_have_text("Play")
    play.click()
    expect(play).to_have_text("Pause")
    page.evaluate("window.still = document.querySelector('canvas').toDataURL()")
    page.wait_for_function("() => document.querySelector('canvas').toDataURL() !== window.still")
    page.emulate_media(reduced_motion="reduce")
    expect(play).to_have_text("Step 0.25 s")
    stopped = save()
    page.wait_for_timeout(140)
    assert stopped == save()

    page.get_by_role("button", name="Type", exact=True).tap()
    expect(title).to_have_text("Type")
    text = page.locator("#typed")
    for n in (500, 520):
        text.fill("a" * n)
        text.press("Enter")
        expect(text).to_have_value("a" * n)
        expect(page.locator("#notice")).to_contain_text("512")
    assert "U+6D77" in save()
    page.locator("#erase").click()
    text.fill("東京 e\u0301")
    text.press("Enter")
    expect(text).to_have_value("")
    page.locator("#scalar").click()
    assert "U+0301" in save()
    sizes.select_option("36 × 12")
    expect(canvas).to_have_accessible_name("Tidal Kit · Type · 36 × 12")
    assert "U+0301" in save()
    sizes.select_option("auto")
    for width in (320, 390, 768, 1440):
        page.set_viewport_size({"width": width, "height": 820})
        painted()
        assert page.evaluate("document.documentElement.scrollWidth <= innerWidth"), width
    canvas.press("Home")
    assert "U+6771" in save()
    canvas.press("Shift+Tab")
    expect(canvas).not_to_be_focused()
    canvas.press("Control+c")
    page.locator("#restart").click()
    expect(title).to_have_text("Horizon")
    assert "Column 033" in save()
    assert not errors, errors
    page.close()
    print("PASS offline terminal demo, controls, input, SVG, resize, reduced motion and restart")


if __name__ == "__main__":
    with sync_playwright() as playwright:
        browser = playwright.chromium.launch(executable_path=environ.get("CHROMIUM"))
        try:
            check(browser)
            check_unavailable(browser, source)
        finally:
            browser.close()
