"""Exercise the single-file demo from disk with network access disabled."""
from base64 import b64decode
from os import environ
from pathlib import Path

from wasm_check import check_unavailable
from playwright.sync_api import sync_playwright, expect

root = Path(__file__).resolve().parent.parent


def check(browser, locale):
    ja = locale == "ja-JP"
    page = browser.new_page(offline=True, locale=locale)
    errors, requests = [], []
    page.on("pageerror", lambda e: errors.append(str(e)))
    page.on("request", lambda r: requests.append(r.url) if r.url.startswith(("http:", "https:")) else None)
    source = root / "TidalSession.html"
    if environ.get("TIDAL_IN_MEMORY") == "1":
        page.set_content(source.read_text(encoding="utf-8"))
    else:
        page.goto(source.as_uri())
    page.wait_for_selector("body[data-ready=true]")
    expect(page.locator("html")).to_have_attribute("lang", "ja" if ja else "en")
    expect(page.locator("#accessible")).to_contain_text("双鯉" if ja else "Twin Koi")
    expect(page.locator("input")).to_have_accessible_name("ログを検索" if ja else "Search log")
    expect(page.locator("#prev")).to_have_accessible_name("前の記録" if ja else "Previous entry")
    page.keyboard.press("/")
    expect(page.locator("input")).to_be_focused()
    page.locator("input").fill("x" * 200)
    expect(page.locator("#readerStatus")).to_have_text("該当なし" if ja else "No matches")
    live = page.locator("#accessible")
    query = page.locator("input")
    expect(live).to_have_text("該当なし" if ja else "No matches")
    live.evaluate("el => window.lastMessage = el.firstChild")
    query.press("Backspace")
    assert live.evaluate("el => el.firstChild === window.lastMessage")
    query.fill("東京\u200b")
    expect(live).to_have_text("検索できない文字があります" if ja else "Invalid search text")
    # IME candidate cancellation must leave the draft and focus intact.
    for marker in ({"isComposing": True}, {"keyCode": 229}):
        query.dispatch_event("keydown", {"key": "Escape", **marker})
        expect(query).to_have_value("東京\u200b")
        expect(query).to_be_focused()
    page.keyboard.press("Escape")
    expect(query).to_have_value("")
    expect(page.locator("canvas")).to_be_focused()
    expect(live).to_contain_text("双鯉" if ja else "Twin Koi")
    page.locator("#next").press("/")
    expect(query).to_be_focused()
    query.fill("Mobile")
    expect(live).to_contain_text("Mobile")
    query.press("Escape")
    expect(page.locator("#next")).to_be_focused()
    query.focus()
    query.press("Escape")
    expect(page.locator("canvas")).to_be_focused()
    expect(page.locator("#readerStatus")).to_contain_text("7 / 7")
    page.locator("#license").press("Enter")
    expect(page.get_by_role("dialog")).to_have_accessible_name("Tidal Kit · MIT")
    page.keyboard.press("Escape")
    expect(page.locator("#license")).to_be_focused()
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
        expect(page.locator("#readerStatus")).to_have_text("該当なし" if ja else "No matches")
        page.locator("input").fill("Mobile")
        expect(page.locator("#readerStatus")).to_contain_text("5 / 7")
        expect(page.locator("#fold")).to_have_text("折りたたむ" if ja else "Collapse")
        page.locator("#fold").click()
        expect(page.locator("#fold")).to_have_text("開く" if ja else "Expand")
        page.locator("#language").press("Enter")
        expect(page.locator("html")).to_have_attribute("lang", "en" if ja else "ja")
        expect(page.locator("#prev")).to_have_accessible_name("Previous entry" if ja else "前の記録")
        expect(page.locator("#fold")).to_have_text("Expand" if ja else "開く")
        expect(page.locator("#file")).to_have_text("mobile.png")
        expect(page.locator("input")).to_have_value("Mobile")
        expect(page.locator("#readerStatus")).to_contain_text("5 / 7")
        page.click("#language")
        page.locator("#prev").click()
        expect(page.locator("#accessible")).to_contain_text("grid-template")
        page.locator("#theme").click()
        expect(page.locator("body")).to_have_class("dark")
        page.locator("#theme").click()
        page.locator("#desktop").click()
        expect(page.locator("#file")).to_have_text("desktop.png")
        print("PASS", w, h, "search, diff, fold, original image, theme")
    # At phone width the full-resolution desktop image needs horizontal panning.
    for selector, key in (("canvas", "z"), ("#zoom", "Enter")):
        source_control = page.locator(selector)
        source_control.press(key)
        expect(page.locator("#stage")).to_be_focused()
        page.keyboard.press("ArrowRight")
        expect(page.locator("#stage")).not_to_have_js_property("scrollLeft", 0)
        page.keyboard.press("Escape")
        expect(source_control).to_be_focused()
    page.locator("#reset").click()
    page.locator("#play").click()
    expect(page.locator("#readerStatus")).to_contain_text("2 / 2")
    expect(page.locator("#readerStatus")).to_contain_text("4 / 4")
    page.locator("#play").click()
    page.click("#language")
    expect(page.locator("#readerStatus")).to_contain_text("4 / 4")
    expect(page.locator("#accessible")).to_contain_text("grid-template")
    expect(page.locator("#play")).to_have_text("Resume" if ja else "続き")
    page.click("#language")
    page.keyboard.press("Home")
    expect(page.locator("#readerStatus")).to_contain_text("1 / 4")
    page.locator("#play").click()
    expect(page.locator("#readerStatus")).to_contain_text("1 / 7", timeout=15000)
    page.locator("#end").click()
    expect(page.locator("#readerStatus")).to_contain_text("7 / 7")
    assert not requests and not errors, (requests, errors)
    print("PASS playback, pause, pinned selection, exact PNG bytes, no HTTP requests")
    page.close()


if __name__ == "__main__":
    with sync_playwright() as pw:
        browser = pw.chromium.launch(executable_path=environ.get("CHROMIUM"))
        check_unavailable(browser, root / "TidalSession.html")
        for locale in ("en-US", "ja-JP"):
            check(browser, locale)
        browser.close()
