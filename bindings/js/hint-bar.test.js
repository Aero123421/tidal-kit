import test from "node:test";
import { prepareHintBar, packHintBar } from "./abi.js";
import assert from "node:assert/strict";
import { Attr, Tidal } from "tidal-kit";
import { LineEditor } from "tidal-kit/line-editor";

const items = [
  { key: "Q", label: "Quit" },
  { key: "海", label: "潮位", compact: "", priority: 2 },
  { key: "e\u0301", label: "Edit", compact: "E", priority: 1 },
];

async function screen(t) {
  const ui = await Tidal.create(40, 6);
  t.after(() => ui.destroy());
  ui.fill(0, 0, 40, 6, ".");
  return ui;
}

test("cache-busted imports can reuse the ABI module", async t => {
  const fresh = await import("./index.js?reload");
  const ui = await fresh.Tidal.create(40, 6);
  t.after(() => ui.destroy());
  assert.equal(ui.hintBar(items).shown, items.length);
});

test("disabled indices survive measurement and redraw", async t => {
  const ui = await screen(t);
  for (const disabled of [[0], new Set([0])]) {
    const options = { disabled };
    assert.equal(ui.measureHintBar(40, 6, items, options).hit(0, 0), null);
    assert.equal(ui.hintBar(items, options).hit(0, 0), null);
  }
  assert.throws(() => ui.hintBar(items, { disabled: [0].values() }), TypeError);
});

test("keepGap trades low-priority shortcuts for readable spacing", async t => {
  const ui = await screen(t);
  const shortcuts = [{ key: "x" }, { key: "q", priority: 2 }];
  const bar = ui.region({ x: 1, y: 1, width: 3, height: 1 });
  assert.equal(ui.measureHintBar(3, 1, shortcuts).shown, 2);
  const options = { gap: 0, keepGap: true, surface: { bg: 0x112233 } };
  const planned = ui.measureHintBar(3, 1, shortcuts, options);
  assert.equal(planned.shown, 1);
  assert.equal(planned.hit(0, 0), 1);
  assert.equal(planned.background, 0x112233);
  assert.deepEqual(bar.hintBar(shortcuts, options), planned);
  const wrapped = ui.measureHintBar(3, 2, shortcuts, { ...options, wrap: true });
  assert.equal(wrapped.hit(0, 1), 1);
  assert.throws(() => bar.hintBar(shortcuts, { keepGap: 1 }), TypeError);
});

test("theme presets and role states round-trip through regions", async t => {
  const ui = await screen(t), pane = ui.region();
  assert.equal(pane.supportsDesign, true);
  for (const role of ["muted", "border", "keycap"])
    assert.deepEqual(ui.designStyle(role, { theme: {} }), ui.designStyle(role));
  for (const name of ["default", "dusk", "highContrastDark", "highContrastLight", "paper", "harbor"]) {
    const theme = pane.themePreset(name);
    assert.ok(Object.isFrozen(theme));
    assert.deepEqual(ui.designStyle("keycap", { theme }), { fg: theme.accent, bg: theme.surface, attrs: Attr.bold });
    assert.deepEqual(pane.designStyle("progress", { theme }), { fg: theme.accent, bg: theme.edge, attrs: 0 });
    for (const role of ["text", "muted", "accent", "border", "surface", "control", "keycap", "selection", "progress"]) {
      assert.deepEqual(ui.designStyle(role, { theme, disabled: true }),
        ui.designStyle(role, { theme, hovered: true, selected: true, focused: true, pressed: true, disabled: true }));
    }
  }
  assert.equal(ui.themePreset("paper").bg, 0xfff8e9);
  assert.equal(ui.themePreset("harbor").accent, 0x5feac6);
  assert.deepEqual(ui.designStyle("muted"), ui.designStyle("muted", { theme: ui.themePreset("default") }));
  assert.throws(() => ui.themePreset("unknown"), RangeError);
  assert.throws(() => ui.designStyle("unknown"), RangeError);
  assert.throws(() => ui.designStyle("text", { pressed: 1 }), TypeError);
  assert.throws(() => ui.designStyle("text", { theme: { accent: -1 } }), RangeError);
});

test("bar variants measure and paint the same local cells after clipping", async t => {
  const ui = await screen(t);
  const pane = ui.region({ x: 1, width: 35 }).region({ x: 1, y: 1 });
  assert.equal(pane.supportsHintBar, true);
  const theme = ui.themePreset("harbor");
  for (const variant of ["minimal", "keycaps", "segmented", "floating", "toolbar"]) {
    const options = { theme, variant, align: "center", disabled: [1], gap: 3, separator: "│" };
    ui.render();
    const plan = pane.measureHintBar(33, 4, items, options);
    assert.equal(ui.render().length, 0);
    assert.equal(plan.variant, variant);
    assert.equal(plan.shown, 3);
    assert.deepEqual(pane.hintBar(items, { ...options, x: 1, y: 1, width: 100, height: 100 }), plan);
    for (const [i, slot] of plan.slots.entries()) {
      assert.equal(slot.disabled, i === 1);
      assert.equal(ui.cellAt(3 + slot.key.x, 2 + slot.key.y).text, items[i].key);
      assert.equal(plan.hit(slot.cap.x, slot.cap.y), i === 1 ? null : i);
      if (slot.separator.width) assert.equal(plan.hit(slot.separator.x, slot.separator.y), null);
    }
    for (const state of ["hovered", "selected", "focused", "pressed"]) {
      assert.deepEqual(pane.hintBar(items, { ...options, x: 1, y: 1, [state]: 0 }), plan);
      if (variant === "keycaps") {
        const { x, y } = plan.slots[0].key;
        const { fg, bg, attrs } = ui.cellAt(3 + x, 2 + y);
        const expected = state === "hovered"
          ? { fg: theme.fg, bg: theme.surface, attrs: Attr.bold | Attr.underline }
          : ui.designStyle("keycap", { theme, [state]: true });
        assert.deepEqual({ fg, bg, attrs }, expected);
      }
    }
    assert.equal(plan.hit(1.5, 0), null);
    assert.equal(plan.hit(-1, 0), null);
    assert.equal(plan.hit(33, 0), null);
    assert.equal(plan.hit(0, 4), null);
  }
  for (let y = 0; y < 6; y++) {
    assert.equal(ui.cellAt(2, y).text, ".");
    assert.equal(ui.cellAt(36, y).text, ".");
  }
  ui.resize(1, 1);
  assert.equal(pane.hintBar(items).shown, 0);
});

test("primary accents the key and label while trailing splits centered items", async t => {
  const ui = await screen(t), theme = ui.themePreset("harbor");
  const options = { theme, align: "center", padding: 1, primary: 0 };
  const centered = ui.measureHintBar(40, 1, items, options);
  assert.ok(centered.slots[0].bounds.x > 0);
  const split = ui.hintBar(items, { ...options, trailing: 1 });
  assert.deepEqual(split, ui.measureHintBar(40, 1, items, { ...options, trailing: 1, primary: null }));
  assert.equal(split.background, theme.bg);
  const [first, second, last] = split.slots;
  assert.equal(first.bounds.x, 0);
  assert.equal(first.key.x, 1);
  assert.equal(first.cap.width, first.key.width);
  assert.equal(last.bounds.x + last.bounds.width, 40);
  assert.equal(second.bounds.x + second.bounds.width + split.gap, last.bounds.x);
  assert.equal(split.hit(second.bounds.x - 1, 0), null);
  for (const { x, y } of [first.key, first.label]) {
    const cell = ui.cellAt(x, y);
    assert.equal(cell.fg, theme.accent);
    assert.equal(cell.attrs, Attr.bold);
  }
});

test("wrapped rows, fallback, explicit zero padding and separators", async t => {
  const ui = await screen(t);
  for (const variant of ["floating", "toolbar"])
    assert.equal(ui.measureHintBar(12, 1, items, { variant }).variant, "keycaps");
  const wrap = ui.hintBar([{ key: "海" }, { key: "山" }], { width: 2, wrap: true });
  assert.equal(wrap.shown, 2);
  assert.equal(wrap.hit(1, 1), 1);
  assert.equal(wrap.frame.height, 2);
  const narrow = ui.measureHintBar(2, 1, items);
  assert.equal(narrow.hit(0, 0), 1);
  assert.equal(narrow.slots[1].compact, true);
  assert.equal(narrow.slots[0].bounds.width, 0);
  const options = { variant: "segmented", padding: 0, gap: 0, key: { fg: 0x123456, attrs: Attr.italic },
    label: { bg: 0x101010 }, divider: { fg: 0x112233 }, surface: { bg: 0x654321 } };
  const layout = ui.hintBar(items, options);
  assert.equal(layout.padding, 0);
  assert.equal(layout.gap, 2);
  const { key, label, separator } = layout.slots[1];
  assert.ok(separator.width > 0);
  assert.equal(ui.cellAt(key.x, key.y).fg, options.key.fg);
  assert.equal(ui.cellAt(key.x, key.y).attrs, Attr.italic);
  assert.equal(ui.cellAt(label.x, label.y).bg, options.label.bg);
  assert.equal(ui.cellAt(separator.x, separator.y).fg, options.divider.fg);
  assert.equal(ui.cellAt(39, 0).bg, options.surface.bg);
  assert.equal(ui.hintBar(items, { ...options, separator: "" }).slots[1].separator.width, 0);
});

test("reserved widths are validated and copied into shared scratch beside the item table", () => {
  for (const reserve of [[1, 2, 3, 4], [8193], [-1], [1.5], [NaN], ["4"]])
    assert.throws(() => prepareHintBar(items, { reserve }), RangeError);
  assert.throws(() => prepareHintBar(items, { reserve: 4 }), TypeError);
  const reserve = [4, 0, 8192];
  const bar = prepareHintBar(items, { reserve, separator: "|" });
  reserve[0] = 99;
  const memory = { buffer: new ArrayBuffer(16 + bar.bytes) };
  const area = { x: 0, y: 0, width: 12, height: 1 };
  const [table, count, opts, , , out] = packHintBar(memory, 16, area, bar);
  const data = new DataView(memory.buffer);
  const word = offset => data.getUint32(offset, true);
  const ptr = word(opts + 112);
  assert.equal(word(opts + 116), 3);
  assert.equal(ptr, table + count * 28);
  assert.equal(out, ptr + 12);
  assert.deepEqual([word(ptr), word(ptr + 4), word(ptr + 8)], [4, 0, 8192]);
  assert.equal(data.getUint8(word(opts + 104)), 124);
  packHintBar(memory, 16, area, prepareHintBar(items, {}));
  assert.deepEqual([word(opts + 112), word(opts + 116)], [0, 0]);
});

test("reserved cells stabilize later shortcuts without expanding hit targets", async t => {
  const ui = await screen(t);
  const pair = [{ key: "A" }, { key: "B" }];
  const options = { reserve: [4], gap: 2, padding: 0 };
  const plan = ui.measureHintBar(12, 1, pair, options);
  assert.deepEqual(ui.hintBar(pair, { ...options, width: 12, height: 1 }), plan);
  assert.equal(plan.slots[1].key.x, 6);
  assert.equal(plan.hit(3, 0), null);
  assert.equal(ui.measureHintBar(4, 1, pair, options).shown, 2);
});

test("64-bit disabled indices, memory growth and reentrant inputs preserve layout copies", async t => {
  const instantiate = WebAssembly.instantiate;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports } = await instantiate(...args);
    const api = { ...exports };
    for (const name of ["tidal_hint_bar", "tidal_design_style", "tidal_theme_preset"]) {
      api[name] = (...params) => {
        const result = exports[name](...params);
        exports.memory.grow(1);
        return result;
      };
    }
    return { exports: api };
  });
  const ui = await screen(t);
  const theme = ui.themePreset("harbor");
  const style = ui.designStyle("text", { theme });
  const disabled = new Set([0, 31, 32, 63]);
  const wide = ui.measureHintBar(8192, 1, Array(64).fill({ key: "x" }), { disabled });
  assert.equal(wide.shown, 64);
  ui.measureHintBar(1, 1, [{ key: "Q", label: "x".repeat((1 << 20) - 2), compact: "" }], { separator: "|" });
  for (const [i, { bounds }] of wide.slots.entries()) {
    assert.equal(wide.hit(bounds.x, bounds.y), disabled.has(i) ? null : i);
  }
  assert.deepEqual(style, { fg: theme.fg, bg: theme.bg, attrs: 0 });
  const pane = ui.region({ x: 2 });
  assert.equal(pane.hintBar([{ get key() { ui.resize(1, 1); return "Z"; } }]).shown, 0);
  assert.throws(() => pane.hintBar(items, { get separator() { ui.destroy(); return ""; } }), /closed/);
});

test("validation is atomic and editor coverage matches the painted rows", async t => {
  const ui = await screen(t);
  new LineEditor({ value: "x" }).draw(ui, { y: 2 });
  ui.render();
  for (const options of [{ variant: "unknown" }, { align: "start" }, { padding: -1 }, { gap: 8193 }, { padding: 8193 },
    { primary: 3 }, { trailing: -1 }, { disabled: [3] }, { disabled: [-1] }, { selected: 3 }, { focused: -1 }, { pressed: 0.2 }, { hovered: NaN },
    { theme: { surface: 0x1000000 } }, { divider: { attrs: 64 } }, { key: { fg: -1 } },
    { separator: "海".repeat(349525) }])
    assert.throws(() => ui.hintBar(items, options), RangeError);
  for (const options of [{ wrap: 1 }, { separator: null }, { theme: 2 }, { label: false }, { disabled: 1 }])
    assert.throws(() => ui.hintBar(items, options), TypeError);
  assert.throws(() => ui.hintBar(Array(65).fill(items[0])), RangeError);
  assert.throws(() => ui.measureHintBar(20, 8193, items), RangeError);
  assert.throws(() => ui.measureHintBar(8193, 1, items), RangeError);
  assert.equal(ui.render().length, 0);
  ui.hintBar(items);
  assert.deepEqual(ui.textCursor, { x: 1, y: 2 });
  ui.hintBar(items, { variant: "floating" });
  assert.equal(ui.textCursor, null);
});

test("older Wasm still supports one-row hints without design or bar exports", async t => {
  const instantiate = WebAssembly.instantiate;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports } = await instantiate(...args);
    return { exports: { ...exports, tidal_hint_bar: undefined, tidal_design_style: undefined, tidal_theme_preset: undefined } };
  });
  const ui = await screen(t);
  assert.equal(ui.supportsHintBar, false);
  assert.equal(ui.supportsDesign, false);
  assert.throws(() => ui.region().hintBar(items), /matching/);
  assert.throws(() => ui.measureHintBar(10, 1, items), /matching/);
  assert.throws(() => ui.designStyle("text"), /matching/);
  assert.throws(() => ui.themePreset("paper"), /matching/);
  assert.equal(ui.hints(items).shown, 3);
});
