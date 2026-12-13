"""Shared offline startup checks for the three generated demos."""
from os import environ

from playwright.sync_api import expect


def check_unavailable(browser, source):
    blocked = """() => {
        const reject = async () => { throw new WebAssembly.CompileError("disabled"); };
        WebAssembly.compile = WebAssembly.instantiate = reject;
    }"""
    for locale, setup in (("ja-JP", "() => { globalThis.WebAssembly = undefined; }"),
                          ("en-US", blocked)):
        page = browser.new_page(offline=True, locale=locale, viewport={"width": 320, "height": 600})
        errors = []
        page.on("pageerror", lambda error: errors.append(str(error)))
        page.on("request", lambda req: errors.append(req.url) if req.url != source.as_uri() else None)
        if environ.get("TIDAL_IN_MEMORY") == "1":
            page.evaluate(setup)
            page.set_content(source.read_text(encoding="utf-8"))
        else:
            page.add_init_script(f"({setup})();")
            page.goto(source.as_uri())
        alert = page.get_by_role("alert")
        for ja in (locale == "ja-JP", locale != "ja-JP"):
            expect(alert).to_contain_text("必要です" if ja else "needs WebAssembly")
            expect(page.locator("html")).to_have_attribute("lang", "ja" if ja else "en")
            expect(page.locator("#language")).to_have_accessible_name("English" if ja else "日本語")
            page.locator("#language").press("Enter")
        expect(page.locator("canvas")).to_have_count(0)
        page.locator("summary").click()
        expect(page.locator("details pre").first).to_contain_text("MIT")
        assert page.evaluate("document.documentElement.scrollWidth <= innerWidth")
        assert not errors, errors
        page.close()
    print("PASS", source.name, "missing WebAssembly, blocked compilation, language and credits")
