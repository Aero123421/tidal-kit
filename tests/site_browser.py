"""Optional local smoke test. Requires Chromium and Python Playwright."""
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from os import environ
from shutil import which
from subprocess import run
from sys import executable
from tempfile import TemporaryDirectory
from threading import Thread

from playwright.sync_api import sync_playwright

ROOT = Path(__file__).resolve().parents[1]


def check_workbench(page):
    page.emulate_media(reduced_motion="reduce")
    wave = page.locator("#waves[data-ready]")
    wave.wait_for()
    assert page.locator("#motion").inner_text() == "Play"

    def frame():
        return wave.evaluate("c => c.toDataURL()")

    before = frame()
    wave.press("ArrowRight")
    assert frame() != before
    before = frame()
    page.locator("#height").press("Home")
    assert frame() != before
    with page.expect_download() as download:
        page.locator("#export").click()
    assert download.value.suggested_filename == "tidal-signal.svg"
    assert download.value.path().read_text(encoding="utf-8").startswith("<svg")
    page.locator("#motion").click()
    assert page.locator("#motion").inner_text() == "Pause"
    page.locator("#motion").click()

    page.locator("[data-demo=map]").click()
    page.locator("#terrain[aria-busy=false]").wait_for()
    assert "16,735" in page.locator("#demoStatus").text_content()
    wipe = page.locator("#wipe")
    wipe.press("ArrowRight")
    assert wipe.input_value() == "51"
    rect = wipe.bounding_box()
    wipe.click(position={"x": rect["width"] / 4, "y": rect["height"] / 2})
    assert 23 <= int(wipe.input_value()) <= 26
    page.locator("#mask").click()
    assert not wipe.is_visible()
    page.locator("#cells").click()
    page.locator("#terrain.cellMode").wait_for()
    assert page.locator("#oldRoute").get_attribute("width") == "160"
    assert wipe.is_visible()
    page.locator("#compare").click()
    assert page.locator("#oldRoute").get_attribute("width") == "1280"

    page.locator("[data-demo=diff]").click()
    patch = page.locator("#patch[src]")
    patch.wait_for()
    before = patch.get_attribute("src")
    patch.press("ArrowDown")
    assert patch.get_attribute("src") != before
    page.locator("#layout").click()
    assert page.locator("#layout").inner_text() == "Split"
    page.locator("#next").click()
    assert "2 / 3" in page.locator("#demoStatus").text_content()
    page.locator("#query").fill("Pine")
    assert "3 / 3" in page.locator("#demoStatus").text_content()
    page.locator("#query").fill("missing term")
    assert page.locator("#query").get_attribute("aria-invalid") == "true"
    page.locator("#query").fill("")
    for width in (320, 390, 768, 1360):
        page.set_viewport_size({"width": width, "height": 850})
        for demo in ("diff", "map", "wasm"):
            page.locator(f"[data-demo={demo}]").click()
            assert page.locator("#stage .console:visible").evaluate("el => el.scrollWidth <= el.clientWidth")


def check(page, url):
    errors = []
    page.on("pageerror", lambda error: errors.append(str(error)))
    page.on("console", lambda msg: errors.append(msg.text) if msg.type == "error" else None)
    page.goto(url)
    check_workbench(page)
    page.locator("#play > summary").click()
    page.wait_for_selector("#screen[src]", timeout=5000)
    tag = page.locator("#release").inner_text()
    for width in (1360, 320, 390, 960):
        page.set_viewport_size({"width": width, "height": 900})
        for lang in ("en", "ja"):
            assert page.locator("html").get_attribute("lang") == lang
            for button in page.locator("#catalog button").all():
                button.click()
                page.locator("#screen").evaluate("el => el.decode()")
                before = page.locator("#screen").get_attribute("src")
                page.locator("#value").press("ArrowRight")
                after = page.locator("#save").get_attribute("href")
                assert before != after and after.startswith("data:image/svg+xml")
                page.locator("#reset").click()
                assert page.locator("#screen").get_attribute("src") == before
            page.locator("#testLabel").fill("海辺 <&>")
            assert "海辺 <&>" in page.locator("#screen").get_attribute("alt")
            page.locator("#screen").evaluate("el => el.decode()")
            page.locator("#reset").click()
            page.locator("#catalog button").first.click()
            page.locator("#start summary").click()
            assert page.locator("#archive").inner_text() == f"TidalKit-{tag[1:]}.zip"
            assert page.locator("#archive").get_attribute("href").endswith(
                f"/releases/download/{tag}/TidalKit-{tag[1:]}.zip"
            )
            assert page.locator("#languages button").count() == 7
            for button in page.locator("#languages button").all():
                button.click()
                assert "Tidal" in page.locator("#call").inner_text()
                commands = page.locator("#commands").inner_text()
                assert commands.startswith("python3 tidal --version")
                assert "git clone" not in commands and "zig build" not in commands
                assert "--prefix" not in commands and "python3 tidal new " in commands
                page.locator("#origin button").last.click()
                source = page.locator("#commands").inner_text()
                assert source.startswith(f"git clone --branch {tag} ")
                native = button.inner_text() in ("Rust", "C", "Go", "Python")
                assert ("zig build" in source) == native
                assert ("--prefix zig-out" in source) == native
                page.locator("#origin button").first.click()
                assert page.locator("#commands").inner_text() == commands
                target = page.locator("#tools").get_attribute("href")
                assert "/blob/main/" in target and (ROOT / target.split("/blob/main/")[1]).is_file(), target
                assert page.evaluate("document.body.scrollWidth <= innerWidth")
            page.locator("#start summary").click()
            page.locator("#languages button").first.click()
            for href in page.locator("a[href*='/blob/main/']").evaluate_all("links => links.map(a => a.href)"):
                assert (ROOT / href.split("/blob/main/")[1]).is_file(), href
            page.locator("#code").click()
            assert "ui.snapshotSvg()" in page.locator("#example").inner_text()
            page.locator("#code").click()
            page.locator("#locale").click()
    assert not errors, errors


if __name__ == "__main__":
    with TemporaryDirectory() as tmp, sync_playwright() as pw:
        run([executable, "-I", ROOT / "tools/site.py", "--out", Path(tmp) / "kit"], check=True)
        handler = partial(SimpleHTTPRequestHandler, directory=tmp)
        with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
            Thread(target=server.serve_forever, daemon=True).start()
            chrome = environ.get("CHROMIUM") or which("google-chrome") or which("chromium")
            browser = pw.chromium.launch(executable_path=chrome)
            try:
                check(browser.new_page(), f"http://127.0.0.1:{server.server_port}/kit/")
                offline = browser.new_page()
                requests = []
                offline.on("request", lambda req: requests.append(req.url[:80]))
                offline.context.set_offline(True)
                offline.set_content((Path(tmp) / "kit/playground.html").read_text(encoding="utf-8"))
                check_workbench(offline)
                offline.locator("#play > summary").click()
                offline.wait_for_selector("#screen[src]")
                offline.locator("#locale").click()
                assert offline.locator("html").get_attribute("lang") == "ja"
                for button in offline.locator("#catalog button").all():
                    button.click()
                    offline.locator("#screen").evaluate("el => el.decode()")
                    old = offline.locator("#screen").get_attribute("src")
                    offline.locator("#value").press("ArrowRight")
                    assert old != offline.locator("#screen").get_attribute("src")
                # The map worker runs from in-memory bytes, even under file://.
                assert all(url.startswith("blob:") for url in requests), requests
            finally:
                browser.close()
                server.shutdown()
