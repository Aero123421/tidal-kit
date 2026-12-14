import test from "node:test";
import assert from "node:assert/strict";
import { Attr, Focus, Tidal, box, button, column, defaultTheme, progress, text, themes, view } from "tidal-kit";
import { LineEditor } from "tidal-kit/line-editor";

// Read the actual SGR stream, including partial color changes between runs.
// Indexed colors use the fixed xterm cube and neutral ramp, never slots 0–15.
function readColor(words) {
  const mode = words.shift();
  if (mode === 2) return words.splice(0, 3);
  assert.equal(mode, 5);
  const index = words.shift();
  assert.ok(index >= 16 && index <= 255);
  if (index >= 232) return Array(3).fill(8 + 10 * (index - 232));
  return [36, 6, 1].map(step => [0, 95, 135, 175, 215, 255][Math.floor((index - 16) / step) % 6]);
}

function runs(ui) {
  const ansi = new TextDecoder().decode(ui.render());
  const result = {};
  let fg, bg;
  for (const [, sgr, segment] of ansi.matchAll(/\x1b\[([\d;]+)m|\x1b\[[\d;]+H|([^\x1b]+)/g)) {
    if (segment) {
      result[segment.trim()] = { fg, bg };
      continue;
    }
    if (!sgr) continue;
    const words = sgr.split(";").map(Number);
    while (words.length) {
      const code = words.shift();
      if (!code) fg = bg = undefined;
      if (code === 38) fg = readColor(words);
      if (code === 48) bg = readColor(words);
    }
  }
  return result;
}

function contrast({ fg, bg }) {
  const luminance = rgb => rgb.reduce((sum, byte, i) => {
    const c = byte / 255;
    return sum + [0.2126, 0.7152, 0.0722][i] * (c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4);
  }, 0);
  const a = luminance(fg), b = luminance(bg);
  return (Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05);
}

const rgb = color => [color >> 16, color >> 8 & 255, color & 255];
const decode = bytes => new TextDecoder().decode(bytes);

test("the JS default retains original borders, buttons, and progress colors", async t => {
  assert.equal(themes.default, defaultTheme);
  assert.ok(Object.isFrozen(themes) && Object.values(themes).every(Object.isFrozen));
  const ui = await Tidal.create(8, 4), reference = await Tidal.create(8, 4);
  t.after(() => { ui.destroy(); reference.destroy(); });
  const focus = new Focus();
  const layout = box({}, button("Go", { id: "go" }), progress(0.5));
  ui.draw(layout, { focus });
  reference.panel(0, 0, 8, 4);
  reference.text(1, 1, "  Go  ", { fg: 0x69e1e5, bg: 0x1a2339, attrs: Attr.reverse | Attr.bold });
  reference.progress(1, 2, 6, 0.5, { fg: 0xf2f1fc, bg: 0x0b0e18 });
  assert.deepEqual(ui.render(), reference.render());
  ui.draw(layout, { focus, theme: themes.default });
  assert.equal(ui.render().length, 0);
});

test("Dusk and both contrast palettes reach text, borders, buttons, progress and editors", async t => {
  const ui = await Tidal.create(16, 9), focus = new Focus();
  t.after(() => ui.destroy());
  const field = new LineEditor({ value: "海A" });
  field.select(0, 1);
  const layout = box({}, text("Title"), button("Go", { id: "go" }),
    button("Other", { id: "other" }), button("Offline", { id: "off", disabled: true }),
    progress(0.5), view(field, { id: "field", height: 1 }));
  for (const theme of [themes.dusk, themes.highContrastDark, themes.highContrastLight]) {
    for (const mode of ["rgb", "indexed"]) {
      ui.setMode(mode);
      ui.draw(layout, { theme, focus });
      const styles = runs(ui);
      const border = styles["╭──────────────╮"];
      const bar = styles["███████"];
      const title = styles.Title;
      assert.deepEqual(border.fg, bar.bg);
      assert.deepEqual(bar.fg, styles.Go.fg);
      assert.deepEqual(styles.Go.bg, title.bg);
      assert.deepEqual(styles.Other.bg, styles.Offline.bg);
      assert.deepEqual(styles.Other.fg, title.fg);
      assert.deepEqual(styles["海"], { fg: bar.fg, bg: styles.Other.bg });
      assert.deepEqual(styles.A, title);
      if (mode === "rgb") {
        assert.deepEqual(title, { fg: rgb(theme.fg), bg: rgb(theme.bg) });
        assert.deepEqual(bar, { fg: rgb(theme.accent), bg: rgb(theme.edge) });
        assert.deepEqual(styles.Offline, { fg: rgb(theme.muted), bg: rgb(theme.surface) });
      }
      if (theme !== themes.dusk) {
        for (const label of ["Title", "Go", "Other", "Offline", "海", "A"])
          assert.ok(contrast(styles[label]) >= 7, mode + " " + label);
        assert.ok(contrast(border) >= 3 && contrast(bar) >= 3);
      }
      ui.draw(layout, { theme, focus });
      assert.equal(ui.render().length, 0);
    }
  }
  ui.setMode("mono");
  ui.draw(layout, { theme: themes.highContrastLight, focus });
  const out = decode(ui.render());
  assert.doesNotMatch(out, /38;|48;/);
  assert.match(out, /\x1b\[0;1;7m +Go/);
  assert.match(out, /\x1b\[0;4m海/);
  assert.ok(focus.focus("field"));
  ui.draw(layout, { theme: themes.highContrastLight, focus });
  assert.match(decode(ui.render()), /\x1b\[0;7mA/);
});

test("nested themes stay local to the region and explicit widget colors win", async t => {
  const ui = await Tidal.create(24, 6);
  t.after(() => ui.destroy());
  const pane = ui.region({ x: 4, y: 1, width: 16, height: 4 });
  ui.text(0, 0, "Outside");
  pane.draw(column({ theme: themes.dusk },
    text("Dusk"), column({ theme: themes.highContrastLight, height: 2 },
      text("Day"), progress(0.5, { fg: 0xabcdef, bg: 0x123456 })),
    text("Again")));
  const ink = runs(ui);
  assert.deepEqual(ink.Dusk, { fg: rgb(0xe5e8f4), bg: rgb(0x101321) });
  assert.deepEqual(ink.Again, ink.Dusk);
  assert.deepEqual(ink.Day, { fg: rgb(0x081420), bg: rgb(0xffffff) });
  assert.deepEqual(ink["████████"], { fg: rgb(0xabcdef), bg: rgb(0x123456) });
  assert.ok(ui.snapshot().startsWith("Outside"));
  const editor = new LineEditor();
  editor.draw(pane, { theme: themes.highContrastLight, placeholder: "Search", focused: false });
  assert.deepEqual(runs(ui).Search, { fg: rgb(0x30184a), bg: rgb(0xffffff) });
});

test("disabled controls stay distinct from unfocused fields in nested themes and mono", async t => {
  const ui = await Tidal.create(16, 6), focus = new Focus();
  t.after(() => ui.destroy());
  const line = new LineEditor({ value: "海A" });
  line.select(0, 1);
  const area = ui.textArea({ value: "notes" }), slider = ui.slider(10, 5), picker = ui.picker(["North"]);
  const draw = (disabled, theme) => ui.draw(column({},
    button("Next", { id: "next" }),
    column({ disabled, theme },
      view(line, { id: "line", height: 1 }),
      view(area, { id: "area", height: 1 }),
      view(slider, { id: "slider", height: 1 }),
      view(picker, { id: "picker", height: 1 }),
      button("Apply", { id: "apply" }))), { focus });
  for (const mode of ["rgb", "indexed", "mono"]) {
    ui.setMode(mode);
    for (const theme of [themes.default, themes.dusk, themes.highContrastLight, themes.highContrastDark]) {
      draw(false, theme);
      const before = Array.from({ length: 5 }, (_, i) => ui.cellAt(0, i + 1));
      assert.equal(focus.hit(0, 1), "line");
      draw(true, theme);
      const attr = mode === "mono" || theme === themes.default || theme === themes.dusk ? Attr.dim : Attr.italic;
      for (let i = 0; i < before.length; i++) {
        const cell = ui.cellAt(0, i + 1);
        assert.equal(cell.attrs, before[i].attrs | attr);
        assert.equal(focus.hit(0, i + 1), undefined);
      }
      assert.ok(ui.cellAt(0, 1).attrs & Attr.underline);
      assert.equal(ui.textCursor, null);
      assert.equal(focus.next(), true);
      assert.equal(focus.id, "next");
    }
  }
});

test("custom disabled styles require contrast on both backgrounds in both modes", async t => {
  const ui = await Tidal.create(10, 1);
  t.after(() => ui.destroy());
  const off = button("Off", { id: "off", disabled: true });
  const attrs = theme => {
    ui.draw(off, { theme });
    return ui.cellAt(4, 0).attrs;
  };
  const base = { bg: 0, surface: 0, muted: 0xdddddd };
  assert.equal(attrs(base), Attr.italic);
  assert.equal(attrs({ ...base, surface: 0x777777 }), Attr.dim);
  assert.equal(attrs({ ...base, bg: 0x777777 }), Attr.dim);
  // This gray reaches 7:1 against black in RGB but misses it on xterm.
  assert.equal(attrs({ ...base, muted: 0x959595 }), Attr.dim);
  ui.setMode("mono");
  assert.equal(attrs(base), Attr.dim);
});

test("legacy modules keep preset disabled cues without palette or contrast exports", async t => {
  const instantiate = WebAssembly.instantiate;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports } = await instantiate(...args);
    return { exports: { ...exports, tidal_theme_from_colors: undefined, tidal_contrast_ratio: undefined,
      tidal_oklch_from_rgb: undefined, tidal_indexed_color: undefined } };
  });
  const ui = await Tidal.create(12, 1);
  t.after(() => ui.destroy());
  const off = button("Off", { id: "off", disabled: true });
  assert.throws(() => ui.themeFromColors({ bg: 0, fg: 1, accent: 2 }), /matching/);
  assert.throws(() => ui.oklchFromRGB(0), /matching/);
  assert.throws(() => ui.indexedColor(0), /matching/);
  ui.draw(off, { theme: themes.highContrastLight });
  assert.equal(ui.cellAt(5, 0).attrs, Attr.italic);
  ui.draw(off);
  assert.equal(ui.cellAt(5, 0).attrs, Attr.dim);
});

test("themeFromColors keeps light and dark backgrounds and makes controls readable", async t => {
  const ui = await Tidal.create(16, 3), pane = ui.region({ x: 2, width: 12 });
  t.after(() => ui.destroy());
  for (const bg of [0x101820, 0xfffaf5]) for (const highContrast of [false, true]) {
    // Both requested inks are intentionally invisible.
    const options = { bg, fg: bg, accent: bg, highContrast };
    const theme = ui.themeFromColors(options);
    assert.deepEqual(pane.themeFromColors(options), theme);
    assert.ok(Object.isFrozen(theme));
    assert.equal(theme.bg, bg);
    assert.equal(theme.attrs, 0);
    for (const mode of ["rgb", "indexed"]) {
      for (const ink of [theme.fg, theme.accent, theme.muted])
        for (const paper of [bg, theme.surface])
          assert.ok(ui.contrastRatio(ink, paper, mode) >= (highContrast ? 7 : 4.5));
      assert.ok(ui.contrastRatio(theme.accent, theme.edge, mode) >= 3);
      if (highContrast) assert.ok(ui.contrastRatio(theme.edge, bg, mode) >= 3);
      ui.setMode(mode);
      pane.draw(column({}, text("Body"), button("Off", { id: "off", disabled: true }), progress(0.5)),
        { theme: { ...theme } });
      assert.equal(pane.cellAt(0, 0).fg, theme.fg);
      assert.equal(pane.cellAt(5, 1).bg, theme.surface);
      if (highContrast) assert.equal(pane.cellAt(5, 1).attrs, Attr.italic);
      assert.equal(pane.cellAt(0, 2).bg, theme.edge);
    }
  }
});

test("palette validation leaves the diff intact and returns independent styles", async t => {
  const ui = await Tidal.create(8, 1);
  t.after(() => ui.destroy());
  ui.text(0, 0, "stable");
  ui.render();
  const colors = { bg: 0, fg: 0xffffff, accent: 0x51e3c2 };
  const theme = ui.themeFromColors(colors);
  assert.deepEqual(theme, ui.themeFromColors({ ...colors, highContrast: false }));
  const saved = { ...theme };
  for (const bad of [{ bg: -1 }, { fg: 0x1000000 }, { accent: 1.5 }, { bg: 0x808080, highContrast: true }])
    assert.throws(() => ui.themeFromColors({ ...colors, ...bad }), RangeError);
  assert.throws(() => ui.themeFromColors({ ...colors, highContrast: 1 }), TypeError);
  ui.measure("a".repeat(1 << 20));
  assert.deepEqual(theme, saved);
  assert.equal(ui.render().length, 0);
  assert.throws(() => ui.region().themeFromColors({ ...colors, get accent() { ui.destroy(); return 0; } }), /closed/);
});

test("OKLCH round trips, wraps hue and distinguishes the blue gamut gap from its outer edge", async t => {
  const ui = await Tidal.create(8, 1), pane = ui.region();
  t.after(() => ui.destroy());
  for (let i = 0; i < 256; i++) {
    const gray = pane.oklchFromRGB(i * 0x010101);
    assert.equal(gray.c, 0);
    assert.equal(gray.h, 0);
    assert.equal(ui.oklchToRGB(gray), i * 0x010101);
  }
  for (const color of [0xff0000, 0x00ff00, 0x0000ff, 0x0100ff, 0x69e1e5, 0xffc447]) {
    const tone = ui.oklchFromRGB(color);
    assert.ok(pane.oklchInGamut(tone));
    assert.equal(pane.oklchToRGB(tone), color);
  }
  const blue = ui.oklchFromRGB(0x0000ff);
  assert.ok(Math.abs(blue.h - 264.052021) < 1e-5);
  assert.ok(Math.abs(pane.oklchMaxChroma(blue.l, blue.h) - 0.26559161) < 1e-7);
  assert.equal(ui.oklchInGamut({ ...blue, c: 0.28 }), false);
  assert.equal(ui.oklchToRGB({ ...blue, c: 0.28 }), 0x0031e5);
  assert.equal(ui.oklchToRGB({ ...blue, c: 0.33 }), 0x0000ff);
  for (const h of [-630, 90, 450]) {
    const c = ui.oklchMaxChroma(0.6, h);
    assert.ok(Math.abs(c - 0.12261436) < 1e-7);
    assert.equal(ui.oklchInGamut({ l: 0.6, c, h }), true);
    assert.equal(ui.oklchInGamut({ l: 0.6, c: c + 1e-6, h }), false);
    assert.equal(ui.oklchToRGB({ l: 0.6, c: 0.2, h }), 0x9d7c00);
  }
});

test("indexedColor matches the emitted xterm colors and reports stable tie breaks in every mode", async t => {
  const ui = await Tidal.create(8, 1), pane = ui.region({ width: 0 });
  t.after(() => ui.destroy());
  const nearest = pane.indexedColor(0x0d0d0d);
  assert.deepEqual(nearest, { index: 232, color: 0x080808 });
  ui.setMode("indexed");
  for (const fg of [0, 0xffffff, 0xff0000, 0x0d0d0d, 0x69e1e5, 0xffc447]) {
    const { index, color } = ui.indexedColor(fg);
    ui.text(0, 0, "x", { fg });
    assert.deepEqual(runs(ui).x.fg, rgb(color));
    assert.deepEqual(readColor([5, index]), rgb(color));
  }
  ui.setMode("mono");
  assert.deepEqual(ui.indexedColor(0xff0000), { index: 196, color: 0xff0000 });
  ui.measure("x".repeat(1 << 20));
  assert.deepEqual(pane.indexedColor(0x0d0d0d), nearest);
});

test("color inspection preserves numeric edge semantics, rejects coercion and leaves the frame alone", async t => {
  const ui = await Tidal.create(4, 1);
  t.after(() => ui.destroy());
  ui.text(0, 0, "keep");
  ui.render();
  const tone = ui.oklchFromRGB(0x69e1e5);
  for (const n of [NaN, Infinity, -Infinity]) {
    assert.equal(ui.oklchToRGB({ ...tone, l: n }), 0);
    assert.equal(ui.oklchToRGB({ l: 0.5, c: n, h: 120 }), 0x636363);
    assert.equal(ui.oklchToRGB({ ...tone, h: n }), ui.oklchToRGB({ ...tone, h: 0 }));
    assert.equal(ui.oklchMaxChroma(n, 90), 0);
    assert.equal(ui.oklchMaxChroma(0.5, n), ui.oklchMaxChroma(0.5, 0));
    for (const key of ["l", "c", "h"]) assert.equal(ui.oklchInGamut({ ...tone, [key]: n }), false);
  }
  for (const value of [null, "0.5", true, undefined, 1n]) {
    assert.throws(() => ui.oklchToRGB({ ...tone, l: value }), TypeError);
    assert.throws(() => ui.oklchInGamut({ ...tone, c: value }), TypeError);
    assert.throws(() => ui.oklchMaxChroma(0.6, value), TypeError);
  }
  for (const bad of [-1, 1.5, NaN, 0x1000000]) {
    assert.throws(() => ui.oklchFromRGB(bad), RangeError);
    assert.throws(() => ui.indexedColor(bad), RangeError);
  }
  ui.measure("x".repeat(1 << 20));
  assert.equal(ui.oklchToRGB(tone), 0x69e1e5);
  assert.equal(ui.render().length, 0);
  assert.throws(() => ui.region().oklchToRGB({ ...tone, get h() { ui.destroy(); return 0; } }), /closed/);
  assert.throws(() => ui.indexedColor(0), /closed/);
});
