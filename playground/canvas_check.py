"""Check the public canvas presenter against real Wasm frames in offline Chromium."""
from os import environ
from pathlib import Path
import re

from playwright.sync_api import sync_playwright

sdk = Path(__file__).resolve().parent.parent / "bindings/js"
origin = "https://tidal.invalid/"
modules = {"index.js", "input.js", "batch.js", "abi.js", "data-grid.js", "diff-view.js", "text-area.js",
           "picker.js", "canvas.js", "browser-input.js", "tidal.wasm"}


def serve(route):
    url = route.request.url
    name = url.removeprefix(origin)
    if url == origin:
        route.fulfill(content_type="text/html", body='<canvas width="140" height="65"></canvas>')
    elif name in modules:
        mime = "application/wasm" if name.endswith(".wasm") else "text/javascript"
        route.fulfill(content_type=mime, path=sdk / name)
    else:
        route.abort()


def check_input(browser, guide):
    source = (sdk / guide).read_text(encoding="utf-8")
    recipe = re.search(r'```html\n(<label for="entry">.*?)\n```\n\n```js\n(.*?)\n```', source, re.S)
    assert recipe, f"IME example missing from {guide}"
    page = browser.new_page(offline=True)
    page.route("**/*", serve)
    page.goto(origin)
    page.set_content('<form>' + recipe[1] + '</form>')
    page.add_script_tag(type="module", content=recipe[2] + "\nwindow.cleanup = dispose;")
    page.wait_for_function("typeof window.cleanup === 'function'", timeout=5000)
    entry, mirror = page.locator("#entry"), page.locator("#committed")
    entry.focus()
    cdp = page.context.new_cdp_session(page)
    # Drive Chromium's preedit path without a desktop or installed IME.
    cdp.send("Input.imeSetComposition", {"text": "とうきょう", "selectionStart": 5, "selectionEnd": 5})
    assert mirror.input_value() == ""
    # A parent form may have an Enter shortcut. Do not submit while the
    # native IME is accepting its current candidate.
    entry.evaluate("""el => {
        el.form.addEventListener('keydown', e => { if (e.key === 'Enter') el.form.dataset.ran = '1'; });
        el.dispatchEvent(new KeyboardEvent('keydown', {key: 'Enter', isComposing: true, bubbles: true}));
    }""")
    assert not entry.evaluate("el => el.form.dataset.ran")
    cdp.send("Input.insertText", {"text": "東京Ａ"})
    assert mirror.input_value() == "東京Ａ" and entry.input_value() == ""
    entry.press("Shift+ArrowLeft")
    page.keyboard.type("x")
    assert mirror.input_value() == "東京x"
    entry.press("Control+z")
    assert mirror.input_value() == "東京Ａ"
    # Trusted cut/copy events and the system clipboard in this private
    # headless browser. Paste the result via the ordinary DOM route.
    entry.press("End")
    entry.press("Shift+ArrowLeft")
    entry.press("Control+x")
    assert mirror.input_value() == "東京"
    entry.press("Control+v")
    assert mirror.input_value() == "東京Ａ"
    # Distinguish the content box, CSS and backing-store sizes, then
    # select just the two columns belonging to 京 without losing IME focus.
    canvas = page.locator("#preview")
    canvas.evaluate("""c => { c.style.cssText =
        'display:block;width:300px;height:60px;padding:8px;border:4px solid;transform:scale(1.25);transform-origin:top left'; }""")
    box = canvas.bounding_box()
    x, y = box["x"] + 15, box["y"] + 15 + 9
    page.mouse.move(x + 2.2 * 375 / 40, y)
    page.mouse.down()
    page.mouse.move(x + 4.2 * 375 / 40, y, steps=3)
    page.mouse.up()
    assert entry.evaluate("el => document.activeElement === el")
    page.keyboard.press("Control+c")
    page.keyboard.press("End")
    page.keyboard.press("Control+v")
    assert mirror.input_value() == "東京Ａ京", mirror.input_value()
    page.keyboard.press("Control+z")
    assert mirror.input_value() == "東京Ａ"
    entry.press("End")
    entry.press("Enter")
    page.keyboard.type("z")
    assert mirror.input_value() == "東京Ａ\nz"
    entry.press("Tab")
    assert mirror.evaluate("e => document.activeElement === e")
    page.evaluate("cleanup()")
    page.close()
    print("PASS browser IME, scaled drag, clipboard, undo and keyboard focus", guide)


def check_recipe(browser, guide, *, width=800):
    source = (sdk / guide).read_text(encoding="utf-8")
    recipe = re.search(r"```html\n(<canvas .*?)\n```\n\n```js\n(.*?)\n```", source, re.S)
    assert recipe, f"Canvas example missing from {guide}"
    page = browser.new_page(offline=True, viewport={"width": width, "height": 240})
    page.route("**/*", serve)
    page.goto(origin)
    page.set_content(recipe[1])
    page.add_script_tag(type="module", content=recipe[2])
    page.wait_for_function('document.querySelector("input").hasAttribute("aria-valuetext")', timeout=5000)
    canvas = page.locator("canvas")
    slider = page.locator("input")
    assert slider.input_value() == "0"
    box = canvas.bounding_box()
    canvas.click(position={"x": box["width"] * 21.5 / 32, "y": box["height"] * 2.5 / 4})
    assert slider.input_value() == "19" and "32 ms" in slider.get_attribute("aria-valuetext")
    slider.press("ArrowLeft")
    assert slider.input_value() == "18" and "28 ms" in slider.get_attribute("aria-valuetext")
    page.close()
    print("PASS", guide, "Canvas sample, click and keyboard")


def check(browser):
    page = browser.new_page(offline=True)
    page.route("**/*", serve)
    page.goto(origin)
    page.evaluate("""async () => {
      const { Attr, Tidal } = await import("./index.js");
      const { CanvasRenderer } = await import("./canvas.js");
      const canvas = document.querySelector("canvas");
      const ctx = canvas.getContext("2d", { willReadFrequently: true });
      const fg = 0xff0055, bg = 0x19324b;
      const renderer = new CanvasRenderer(ctx, { fontFamily: "monospace", fontScale: .9, fg, bg });
      const ui = await Tidal.create(16, 4);
      // As in the session preview, hide the terminal footer. Both cell axes
      // have fractional backing sizes. No font or platform-specific goldens.
      const present = () => renderer.present(ui, { rows: 3 });
      const bitmap = () => ctx.getImageData(0, 0, canvas.width, canvas.height).data;
      const X = i => Math.round(i * canvas.width / ui.width);
      const Y = i => Math.round(i * canvas.height / 3);
      function expect(ok, message) { if (!ok) throw Error(message); }
      function sample(data, x, y, color) {
        const i = (y * canvas.width + x) * 4;
        const actual = (data[i] << 16) | (data[i+1] << 8) | data[i+2];
        expect(data[i+3] === 255 && actual === color, "unexpected pixel at " + x + "," + y);
      }

      ctx.globalAlpha = .5;
      ui.clear(bg);
      ui.fill(0, 3, 16, 1, "█", { fg: 0xff00ff });
      expect(present() > 0 && present() === 0, "initial and unchanged frames");
      expect(ctx.globalAlpha === .5, "host state restoration");
      for (let row = 0; row < 3; row++) for (let col = 0; col < 16; col++) {
        for (const [x, y] of [[X(col), Y(row)], [X(col+1)-1, Y(row+1)-1]]) {
          const p = renderer.point(x, y);
          expect(p?.x === col && p.y === row && !p.pixel, "snapped edge at " + x + "," + y);
        }
      }
      expect(renderer.point(140, 0) === null && renderer.point(0, 65) === null, "bitmap edge");

      // fillText's maxWidth alone cannot contain italic overhang. Outside
      // the changed cells, every pixel must still be opaque background.
      for (const [x, glyph] of [[1, "W"], [5, "海"]])
        ui.text(x, 1, glyph, { fg, bg, attrs: Attr.bold | Attr.italic });
      present();
      const ink = bitmap();
      for (const [a, b] of [[1, 2], [5, 7]]) {
        const glyph = ctx.getImageData(X(a), Y(1), X(b)-X(a), Y(2)-Y(1)).data;
        expect(glyph.some((v, i) => i % 4 === 0 && v !== (bg >> 16)), "missing ink in column " + a);
      }
      for (let y = 0; y < canvas.height; y++) for (let x = 0; x < canvas.width; x++) {
        if (y >= Y(1) && y < Y(2) && ((x >= X(1) && x < X(2)) || (x >= X(5) && x < X(7)))) continue;
        sample(ink, x, y, bg);
      }

      // Adjacent cells share one ANSI run but can form a different grapheme
      // if re-segmented together. Mark the actual next column with a block.
      let x = 0;
      for (const s of ["ᄀ", "ᅡ", "█", "👩", "🏻", "█", "👩‍💻", "█"]) x += ui.text(x, 0, s, { fg, bg });
      ui.text(12, 0, "▀", { fg, bg, attrs: Attr.reverse });
      ui.text(13, 0, "▚", { fg, bg });
      ui.text(6, 1, "x", { fg, bg }); // repair the second half of 海
      for (let i = 0; i < 16; i++) ui.text(i, 2, " ", { bg: i % 2 ? 0x769816 : 0x1133cc });
      present();
      const incremental = bitmap();
      for (const i of [3, 8, 11]) sample(incremental, X(i)+3, 6, fg);
      sample(incremental, X(12)+2, 3, bg);
      sample(incremental, X(12)+2, 17, fg);
      sample(incremental, X(13)+2, 3, fg);
      sample(incremental, X(14)-2, 3, bg);
      sample(incremental, X(14)-2, 17, fg);
      for (let i = 0; i < 16; i++) for (let px = X(i); px < X(i+1); px++)
        sample(incremental, px, Y(2), i % 2 ? 0x769816 : 0x1133cc);

      // A same-size backing reset, an out-of-band ANSI render, and a new
      // destination all need a complete image even without changed cells.
      canvas.width = canvas.width;
      renderer.invalidate();
      expect(present() > 0, "backing reset");
      const full = bitmap();
      expect(full.every((v, i) => v === incremental[i]), "incremental and full paints differ");
      ui.clear(fg);
      expect(ui.render().length > 0 && ui.render().length === 0, "ANSI baseline");
      expect(present() > 0 && present() === 0, "canvas baseline");
      sample(bitmap(), 139, 64, fg);

      // A partial frame must be retried in full, including unchanged corners.
      const failure = new Error("interrupted text draw");
      ui.text(2, 1, "x", { fg: bg, bg: fg });
      const fillText = ctx.fillText;
      ctx.fillText = () => { throw failure; };
      let caught;
      try { present(); } catch (error) { caught = error; }
      finally { ctx.fillText = fillText; }
      expect(caught === failure && renderer.point(0, 0) === null, "failed frame must retire its hits");
      ctx.clearRect(0, 0, 140, 65);
      expect(present() > 0 && present() === 0, "paint retry");
      sample(bitmap(), 0, 0, fg);

      // Edge 7 is exactly 57.5. Multiplying by a rounded ratio lands just
      // below the tie and makes pointer routing disagree with the image.
      ui.resize(14, 14);
      canvas.width = canvas.height = 115;
      ui.clear(bg);
      ui.fill(7, 7, 7, 7, "█", { fg, bg });
      renderer.present(ui);
      const tie = bitmap();
      sample(tie, 57, 58, bg);
      sample(tie, 58, 57, bg);
      sample(tie, 58, 58, fg);
      expect(renderer.point(57, 58).x === 6 && renderer.point(58, 57).y === 6, "half-pixel tie");

      canvas.width = 140;
      canvas.height = 280;
      expect(renderer.point(0, 0) === null, "resized backing");
      renderer.present(ui);
      const p = renderer.point(139, 279);
      expect(p.x === 13 && p.y === 13 && p.pixel.x === 139 && p.pixel.y === 279 &&
        p.pixel.cellWidth === 10 && p.pixel.cellHeight === 20, "integer cell pixels");
      ui.resize(14, 15);
      expect(renderer.point(0, 0) === null, "resized grid");
      ui.resize(14, 14);
      expect(renderer.point(0, 0) === null, "round-trip resize");
      expect(renderer.present(ui) > 0 && renderer.point(0, 0)?.x === 0, "post-resize repaint");
      ui.destroy();
      expect(renderer.point(0, 0) === null, "closed grid");

      // Check the actual raster on a detached worker-compatible target. Each
      // bit selects one quadrant in reading order, independent of font shape.
      const off = new OffscreenCanvas(160, 32);
      const pixels = off.getContext("2d", { willReadFrequently: true });
      const presenter = new CanvasRenderer(pixels, { fg: 0xffffff, bg: 0 });
      const mini = await Tidal.create(16, 2);
      const assertPixel = (x, y, rgb) => {
        const p = pixels.getImageData(x, y, 1, 1).data;
        const color = p[0] << 16 | p[1] << 8 | p[2];
        expect(p[3] === 255 && color === rgb, "pixel at " + x + "," + y + " got " + color.toString(16));
      };
      const pair = { fg: 0xff005f, bg: 0x080808 };
      mini.text(0, 0, " ▘▝▀▖▌▞▛▗▚▐▜▄▙▟█", pair);
      mini.text(0, 1, " ", { ...pair, attrs: Attr.strike | Attr.underline });
      mini.text(1, 1, "█", { ...pair, attrs: Attr.dim });
      mini.text(2, 1, "▀", { ...pair, attrs: Attr.reverse });
      mini.text(3, 1, "░▒▓", pair);
      mini.text(6, 1, "⠁⢀", pair);
      for (const mode of ["rgb", "indexed", "mono"]) {
        mini.setMode(mode);
        expect(presenter.present(mini) > 0 && presenter.present(mini) === 0, mode);
        const a = mode === "mono" ? 0xffffff : pair.fg;
        const b = mode === "mono" ? 0 : pair.bg;
        for (let mask = 0; mask < 16; mask++) for (let bit = 0; bit < 4; bit++)
          assertPixel(10 * mask + (bit % 2 ? 7 : 2), bit < 2 ? 3 : 12, mask & (1 << bit) ? a : b);
        for (let y = 0; y < 16; y++) assertPixel(0, y + 16, y === 7 || y === 14 ? a : b);
        assertPixel(13, 24, mode === "mono" ? 0x999999 : 0x9c033c);
        assertPixel(24, 20, b);
        assertPixel(24, 28, a);
        assertPixel(62, 18, a);
        assertPixel(67, 18, b);
        assertPixel(77, 30, a);
        assertPixel(72, 30, b);
      }
      for (let i = 0; i < 3; i++) assertPixel(35 + 10 * i, 20, [0x404040, 0x808080, 0xbfbfbf][i]);
      mini.destroy();
    }""")
    page.close()
    print("PASS canvas glyphs, fractional cells, clipping, incremental pixels and destination changes")


if __name__ == "__main__":
    with sync_playwright() as pw:
        browser = pw.chromium.launch(executable_path=environ.get("CHROMIUM"))
        try:
            check(browser)
            check_recipe(browser, "README.md")
            check_recipe(browser, "README.ja.md", width=257)
            check_input(browser, "README.md")
            check_input(browser, "README.ja.md")
        finally:
            browser.close()
