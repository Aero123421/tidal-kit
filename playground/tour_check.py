"""Check the README and starter replays in an offline Chromium document, including motion opt-out."""
from base64 import b64encode
from os import environ
import re
from pathlib import Path
from playwright.sync_api import sync_playwright


ROOT = Path(__file__).resolve().parents[1]


def check(browser, motion):
    page = browser.new_page(viewport={"width": 920, "height": 480},
                            reduced_motion=motion, offline=True)
    page.set_content('<style>body{margin:0}</style>' +
                     (ROOT / "docs/tour.svg").read_text(encoding="utf-8"))
    assert page.locator("script, image, foreignObject, use").count() == 0
    assert page.locator("body > svg > title").text_content() == "Review a project"
    assert page.locator("body > svg > desc").text_content().startswith("Type invoice")
    count = page.evaluate("""() => {
        const animations = document.getAnimations()
        for (const a of animations) a.pause()
        return animations.length
    }""")
    assert count == (0 if motion == "reduce" else 3)
    captures = []
    steps = ((10, "start", "1/6"), (1600, "filter", "In progress"),
             (3100, "review", "Mark complete?"), (5000, "complete", "100%"),
             (9000, "complete", "Reopen"))
    for now, layer, text in steps:
        top = page.evaluate("""(t) => {
            for (const a of document.getAnimations()) a.currentTime = t
            const frames = [...document.querySelectorAll("body > svg > g[class]")]
            return frames.filter(f => getComputedStyle(f).opacity === "1").at(-1).getAttribute("class")
        }""", now)
        if motion == "reduce":
            assert top == "start"
        else:
            assert top == layer
            assert text in page.locator(f"g.{layer}").text_content()
        captures.append(page.screenshot())
    assert len(set(captures)) == (1 if motion == "reduce" else 4)
    assert captures[-2] == captures[-1]
    page.close()


def check_coast(browser, motion):
    page = browser.new_page(viewport={"width": 800, "height": 360},
                            reduced_motion=motion, offline=True)
    page.set_content('<style>body{margin:0}svg{width:100%;height:auto}</style>' +
                     (ROOT / "docs/coast.svg").read_text(encoding="utf-8"))
    assert not page.locator("script, image, foreignObject, use").count()
    assert page.locator("body > svg > title").text_content() == "Tidal Kit"
    count = page.evaluate("""() => {
        const animations = document.getAnimations()
        for (const a of animations) a.pause()
        return animations.length
    }""")
    assert count == (0 if motion == "reduce" else 47)
    captures = []
    for now in (0, 850, 2350, 4750, 4900):
        visible = page.evaluate("""(t) => {
            for (const a of document.getAnimations()) a.currentTime = t
            return [...document.querySelectorAll(".patch")].filter(
                layer => getComputedStyle(layer).visibility === "visible").length
        }""", now)
        assert visible == (0 if motion == "reduce" or now >= 4800 else now // 100)
        captures.append(page.screenshot())
    assert len(set(captures)) == (1 if motion == "reduce" else 4)
    assert captures[0] == captures[-1]
    page.close()


def check_readme(browser):
    # Load the actual bilingual picture markup and images without a server.
    responsive = (("logs", "logs-compact"),
                  ("inspect", "inspect-narrow"), ("projects", "projects-compact"),
                  ("files", "files-list"), ("plot", "plot-narrow"))
    files = [name for pair in responsive for name in pair]
    urls = {name: "data:image/png;base64," + b64encode(
        (ROOT / f"docs/{name}.png").read_bytes()).decode("ascii") for name in files}
    for readme in ("README.md", "README.ja.md"):
        source = (ROOT / readme).read_text(encoding="utf-8")
        pictures = re.findall(r"<picture>.*?</picture>", source, re.S)
        assert len(pictures) == len(responsive), readme
        # Fail with the changed picture name instead of waiting ten seconds
        # for a browser to load an obsolete set of URLs.
        for picture, (wide, narrow) in zip(pictures, responsive):
            assert f'src="docs/{wide}.png"' in picture, (readme, wide, picture)
            assert f'srcset="docs/{narrow}.png"' in picture, (readme, narrow, picture)
        html = '<style>body{margin:0}img{max-width:100%;height:auto}</style>' + "".join(pictures)
        for name, url in urls.items():
            html = html.replace(f"docs/{name}.png", url)
        page = browser.new_page(offline=True, viewport={"width": 960, "height": 900})
        page.set_content(html)
        for width in (1200, 960, 375, 320, 700, 701):
            screens = [urls[narrow if width <= 700 else wide] for wide, narrow in responsive]
            page.set_viewport_size({"width": width, "height": 900})
            page.wait_for_function("""expected => expected.every((url, i) => {
                const image = document.images[i]
                return image.currentSrc === url && image.complete && image.naturalWidth && image.alt.trim()
            })""", arg=screens, timeout=10000)
            assert page.evaluate("document.documentElement.scrollWidth === innerWidth"), (readme, width)
        page.close()


if __name__ == "__main__":
    if not __debug__:
        raise RuntimeError("Assertions required")
    with sync_playwright() as pw:
        browser = pw.chromium.launch(executable_path=environ.get("CHROMIUM"))
        for motion in ("reduce", "no-preference"):
            check(browser, motion)
            check_coast(browser, motion)
        check_readme(browser)
        browser.close()
    print("PASS Projects and Coast replays, reduced motion and responsive README pictures in both languages")
