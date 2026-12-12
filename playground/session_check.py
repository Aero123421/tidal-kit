"""Exercise the single-file demo from disk with network access disabled."""
from base64 import b64decode
from os import environ
from pathlib import Path

from playwright.sync_api import sync_playwright, expect

root = Path(__file__).resolve().parent.parent
with sync_playwright() as pw:
    browser = pw.chromium.launch(executable_path=environ.get("CHROMIUM"))
    page = browser.new_page(offline=True)
    errors, requests = [], []
    page.on("pageerror", lambda e: errors.append(str(e)))
    page.on("request", lambda r: requests.append(r.url) if r.url.startswith(("http:", "https:")) else None)
    page.goto((root / "TidalSession.html").as_uri())
    page.wait_for_selector("body[data-ready=true]")
    for i, name in enumerate(("desktop", "mobile")):
        raw = page.locator("#stage img").nth(i).get_attribute("src")
        assert b64decode(raw.split(",", 1)[1]) == (root / "examples/review" / (name+".png")).read_bytes()
    for w, h in [(1440, 900), (980, 740), (390, 844), (320, 660)]:
        page.set_viewport_size({"width": w, "height": h})
        page.wait_for_function("document.documentElement.scrollWidth <= window.innerWidth")
        page.locator("#reset").click()
        expect(page.locator("#readerStatus")).to_contain_text("7 / 7")
        page.locator("#mobile").click()
        expect(page.locator("#size")).to_have_text("390 × 790 px")
        page.locator("#zoom").click()
        expect(page.locator(".reader")).to_be_hidden()
        assert page.locator("#stage img").nth(1).bounding_box()["width"] == 390
        page.keyboard.press("Escape")
        page.locator("input").fill("縦長画面の検索に該当なし")
        expect(page.locator("#readerStatus")).to_have_text("該当なし")
        page.locator("input").fill("Mobile")
        expect(page.locator("#readerStatus")).to_contain_text("5 / 7")
        expect(page.locator("#fold")).to_have_text("折りたたむ")
        page.locator("#fold").click()
        expect(page.locator("#fold")).to_have_text("開く")
        page.locator("#prev").click()
        expect(page.locator("#accessible")).to_contain_text("grid-template")
        page.locator("#theme").click()
        expect(page.locator("body")).to_have_class("dark")
        page.locator("#theme").click()
        page.locator("#desktop").click()
        expect(page.locator("#file")).to_have_text("desktop.png")
        print("PASS", w, h, "search, diff, fold, original image, theme")
    page.locator("#reset").click()
    page.locator("#play").click()
    expect(page.locator("#readerStatus")).to_contain_text("2 / 2")
    page.locator("#play").click()
    page.locator("#prev").click()
    expect(page.locator("#readerStatus")).to_contain_text("1 / 2")
    page.locator("#play").click()
    expect(page.locator("#readerStatus")).to_contain_text("1 / 7", timeout=15000)
    page.locator("#end").click()
    expect(page.locator("#readerStatus")).to_contain_text("7 / 7")
    assert not requests and not errors, (requests, errors)
    print("PASS playback, pause, pinned selection, exact PNG bytes, no HTTP requests")
    browser.close()
