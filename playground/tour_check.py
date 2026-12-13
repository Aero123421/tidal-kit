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
    assert page.locator("body > svg > title").text_content() == "Tidal Kit · Project review"
    assert page.locator("body > svg > desc").text_content().startswith("Type invoice")
    count = page.evaluate("""() => {
        const animations = document.getAnimations()
        for (const a of animations) a.pause()
        return animations.length
    }""")
    assert count == (0 if motion == "reduce" else 3)
    captures = []
    steps = ((10, "start", "6 of 6 projects"), (1600, "filter", "In progress"),
             (2900, "review", "Update project"), (4100, "complete", "100%"),
             (5100, "start", "6 of 6 projects"))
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
    assert captures[0] == captures[-1]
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


def check_readme(browser, motion):
    # An SVG loaded as an image can see different motion preferences from
    # the enclosing page. Test the actual picture markup in each README.
    responsive = ("horizon", "git-review-map", "git-review", "changes")
    files = (*responsive, *(name + "-narrow" for name in responsive), "coast", "coast-still")
    urls = {name: "data:image/svg+xml;base64," + b64encode(
        (ROOT / f"docs/{name}.svg").read_bytes()).decode("ascii") for name in files}
    for readme in ("README.md", "README.ja.md"):
        source = (ROOT / readme).read_text(encoding="utf-8")
        pictures = re.findall(r"<picture>.*?</picture>", source, re.S)
        assert len(pictures) == len(responsive) + 1
        html = "".join(pictures)
        for name, url in urls.items():
            html = html.replace(f"docs/{name}.svg", url)
        page = browser.new_page(offline=True, reduced_motion=motion,
                                viewport={"width": 960, "height": 900})
        page.set_content(html)
        for width, suffix in ((960, ""), (375, "-narrow"), (700, "-narrow"), (701, "")):
            screens = [urls[name + suffix] for name in responsive]
            page.set_viewport_size({"width": width, "height": 900})
            coast = "coast-still" if motion == "reduce" else "coast"
            page.wait_for_function("""expected => expected.every((url, i) => {
                const image = document.images[i]
                return image.currentSrc === url && image.complete && image.naturalWidth
            })""", arg=[*screens, urls[coast]], timeout=10000)
        page.close()


if __name__ == "__main__":
    if not __debug__:
        raise RuntimeError("Assertions required")
    with sync_playwright() as pw:
        browser = pw.chromium.launch(executable_path=environ.get("CHROMIUM"))
        for motion in ("reduce", "no-preference"):
            check(browser, motion)
            check_coast(browser, motion)
            check_readme(browser, motion)
        browser.close()
    print("PASS Projects and Coast replays, reduced motion and responsive README pictures in both languages")
