"""Check the hosted playground, manual, and deferred assets under a Pages prefix."""
import argparse
from os import environ
from shutil import which

from playwright.sync_api import sync_playwright


def check(page, base, revision):
    errors = []
    page.on("pageerror", lambda error: errors.append(str(error)))
    page.on("response", lambda r: errors.append((r.status, r.url)) if r.status >= 400 else None)
    for lang, width in (("ja", 390), ("en", 1360)):
        page.set_viewport_size({"width": width, "height": 850})
        page.goto(base + "?lang=" + lang)
        page.locator("#waves[data-ready]").wait_for()
        print(page.url, page.title())
        paths = [page.locator(".implementation").get_attribute("href").split("#/")[1]]
        page.locator("[data-demo=map]").click()
        page.locator("#terrain[aria-busy=false] canvas").first.wait_for()
        assert "16,735" in page.locator("#demoStatus").text_content()
        print(page.url, "native terrain and change count verified")
        paths.append(page.locator(".implementation").get_attribute("href").split("#/")[1])
        page.locator("[data-demo=diff]").click()
        page.locator("#patch[src]").wait_for()
        page.locator("#patch").evaluate("el => el.decode()")
        page.locator("#screen").evaluate("el => el.decode()")
        print(page.url, page.title())
        assert page.locator("html").get_attribute("lang") == lang
        assert page.evaluate("document.documentElement.scrollWidth <= innerWidth")
        links = page.locator("a[href*='guide/']").evaluate_all("links => links.map(a => a.hash.slice(2))")
        links += paths
        assert "gallery" in links and len(links) >= 12
        for name in ("manual", "api", "examples"):
            page.locator("#" + name).click()
            page.locator(f"html[lang={lang}] article[lang={lang}] h1").wait_for()
            print(page.url, page.title())
            assert page.evaluate("document.documentElement.scrollWidth <= innerWidth")
            if revision:
                assert revision[:7] in page.locator(".version").text_content()
            if name == "manual":
                assert page.evaluate("paths => paths.every(known)", links)
                page.locator("#open").click()
                page.locator("#query").fill("Canvas")
                page.locator("#results a").first.wait_for()
                page.keyboard.press("Escape")
            if name == "examples":
                break
            page.go_back()
        example = page.locator("article section[data-example]").first
        image = example.locator("img")
        image.scroll_into_view_if_needed()
        image.evaluate("el => el.decode()")
        example.locator("a").last.click()
        page.locator("article.fileText .copy").wait_for()
        assert len(page.locator("article pre").text_content()) > 100
        print(page.url, "source loaded")
    assert not errors, errors


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("url")
    parser.add_argument("--revision")
    args = parser.parse_args()
    with sync_playwright() as pw:
        chrome = environ.get("CHROMIUM") or which("google-chrome") or which("chromium")
        browser = pw.chromium.launch(executable_path=chrome)
        try:
            check(browser.new_page(), args.url.rstrip("/") + "/", args.revision)
        finally:
            browser.close()
