import test from "node:test";
import assert from "node:assert/strict";
import {
  Attr, Focus, Tidal, box, button, column, defaultTheme, modal, progress, stack, text, themes, view,
} from "tidal-kit";
import { LineEditor } from "tidal-kit/line-editor";

async function screen(t) {
  const ui = await Tidal.create(24, 8);
  t.after(() => ui.destroy());
  return ui;
}

function style(ui, x, y) {
  const { fg, bg, attrs } = ui.cellAt(x, y);
  return { fg, bg, attrs };
}

test("legacy theme identity survives a system draw and explicit subtree reset", async t => {
  const ui = await screen(t), focus = new Focus();
  const editor = new LineEditor({ value: "Hello" });
  editor.select(0, 2);
  const root = box({}, button("Go", { id: "go" }), progress(0.5), view(editor, { height: 1, id: "editor" }));
  const sample = () => [[0, 0], [11, 1], [1, 2], [1, 3]].map(([x, y]) => style(ui, x, y));
  ui.draw(root, { focus });
  const baseline = sample();
  ui.render();
  ui.draw(root, { theme: themes.default, focus });
  assert.equal(ui.render().length, 0);
  ui.draw(root, { theme: { ...defaultTheme }, focus });
  assert.notDeepEqual(sample(), baseline);
  ui.draw(root, { system: {}, focus });
  assert.notDeepEqual(sample(), baseline);
  ui.draw(column({ theme: defaultTheme }, root), { system: {}, focus });
  assert.deepEqual(sample(), baseline);
  ui.draw(root, { focus });
  assert.deepEqual(sample(), baseline);
});

test("tree systems opt in at either level and return resolved styles to custom views", async t => {
  const ui = await screen(t);
  const sys = ui.designSystem({ styles: { title: { fg: 0x123456, add: Attr.italic } } });
  const other = { theme: ui.themePreset("paper") };
  let bounds;
  const tree = column({},
    text("Title", { part: "title" }),
    text("Override", { part: "title", fg: 0x321123, attrs: Attr.strike }),
    column({ height: 1, system: other }, text("Other", { part: "secondary" })),
    text("Legacy", { part: "title", theme: themes.dusk }),
    view((_, b) => { bounds = b; }, { height: 1 }));
  const before = ui.inspect(tree);
  assert.deepEqual(ui.inspect(tree, { system: sys }), before);
  assert.equal(bounds, undefined);
  ui.draw(tree, { system: sys });
  assert.deepEqual(style(ui, 0, 0), sys.style("title"));
  assert.deepEqual(style(ui, 0, 1), { fg: 0x321123, bg: sys.theme.bg, attrs: Attr.strike });
  assert.deepEqual(style(ui, 0, 2), ui.designSystem(other).style("secondary"));
  assert.deepEqual(style(ui, 0, 3), { fg: themes.dusk.fg, bg: themes.dusk.bg, attrs: 0 });
  assert.equal(bounds.system, sys);
  assert.equal(bounds.theme, sys.theme);
  ui.draw(tree);
  assert.equal("system" in bounds, false);
});

test("system panels match native headings and buttons keep the same release targets", async t => {
  const ui = await screen(t), focus = new Focus();
  const sys = ui.designSystem({ styles: {
    title: { fg: 0xabcdef, add: Attr.italic }, rule: { fg: 0x004466 },
    button: { fg: 0xffeecc, add: Attr.italic },
  } });
  let count = 0;
  const tree = box({ system: sys, title: "東京" },
    button("Save", { id: "save", activateOn: "release", onActivate() { count++; } }),
    button("Other", { id: "other", disabled: true }));
  const pane = ui.region({ x: 2, y: 1, width: 16, height: 5 });
  pane.draw(tree, { focus });
  assert.equal(ui.cellAt(5, 1).text, "東");
  assert.deepEqual(style(ui, 5, 1), sys.style("title"));
  assert.deepEqual(style(ui, 2, 1), sys.style("rule"));
  assert.deepEqual(style(ui, 3, 2), sys.style("button", { focused: true }));
  assert.deepEqual(style(ui, 3, 3), sys.style("button", { disabled: true }));
  assert.deepEqual(focus.bounds(), { x: 3, y: 2, width: 14, height: 1 });
  assert.equal(focus.hit(3, 3), undefined);
  const press = { type: "mouse", kind: "press", x: 3, y: 2, button: "left" };
  focus.dispatch(press);
  pane.draw(tree, { focus });
  assert.equal(focus.pressedId, "save");
  assert.deepEqual(style(ui, 3, 2), sys.style("button", { pressed: true, focused: true }));
  assert.equal(count, 0);
  focus.dispatch({ ...press, kind: "release" });
  assert.equal(count, 1);
  pane.draw(stack({ system: sys }, tree, modal({ id: "ask", title: "OK", width: 9, height: 3 },
    button("Yes", { id: "yes" }))), { focus });
  assert.equal(focus.id, "yes");
  assert.equal(focus.hit(3, 2), undefined);
  assert.equal(focus.bounds("save"), undefined);
});

test("manual panel colors and disabled headings preserve system patches", async t => {
  const ui = await screen(t);
  const system = ui.designSystem({ styles: {
    title: { fg: 0xeeeeff, opacity: 127, add: Attr.italic },
    rule: { fg: 0x334455, opacity: 100, add: Attr.bold },
  } });
  ui.draw(box({ title: "Title", system, border: 0x445588, bg: 0x223344, disabled: true }));
  assert.deepEqual(style(ui, 0, 0), { fg: 0x445588, bg: 0x223344, attrs: Attr.bold });
  assert.deepEqual(style(ui, 3, 0), { ...system.style("title", { disabled: true }), bg: 0x223344 });
  assert.equal(ui.cellAt(1, 1).bg, 0x223344);
});

test("explicit field patches preserve text selection, cursor and input identity", async t => {
  const ui = await screen(t);
  const line = new LineEditor({ value: "abc" }), area = ui.textArea({ value: "abc" });
  t.after(() => area.destroy());
  line.select(0, 2);
  const system = ui.designSystem({ styles: { field: { add: Attr.italic } } });
  for (const editor of [line, area]) {
    const focus = new Focus();
    const tree = view(editor, { id: "name", height: 2 });
    ui.draw(tree, { focus, theme: system.theme });
    const cursor = ui.textCursor, before = style(ui, 0, 0), key = editor.inputKey;
    ui.draw(tree, { focus, system });
    assert.deepEqual(ui.textCursor, cursor);
    assert.equal(editor.inputKey, key);
    assert.deepEqual(style(ui, 0, 0), { ...before, attrs: before.attrs | Attr.italic });
    assert.equal(focus.hit(0, 0), "name");
    if (editor === line) {
      assert.equal(line.selectedText, "ab");
      assert.equal(ui.cellAt(0, 1).attrs & Attr.italic, 0);
      focus.dispatch({ type: "key", code: "char", text: "X" });
      assert.equal(line.value, "Xc");
    }
  }
});

test("conflicting scopes fail closed even when the child has no cells", async t => {
  const ui = await screen(t), focus = new Focus();
  const both = { system: {}, theme: themes.default };
  ui.draw(button("Go", { id: "go" }), { focus });
  assert.equal(focus.id, "go");
  assert.throws(() => ui.draw(text("A"), { ...both, focus }), TypeError);
  assert.equal(focus.id, undefined);
  assert.throws(() => ui.inspect(column({}, text("A", { ...both, width: 0 }))), TypeError);
});

test("system changes preserve explicit button styles and keyboard cues in mono", async t => {
  const ui = await screen(t), focus = new Focus();
  ui.setMode("mono");
  const manual = { fg: 0x12ab34, bg: 0x405060, attrs: Attr.italic };
  const root = column({}, button("First", { id: "one" }), button("Manual", { id: "two", ...manual }));
  ui.draw(root, { focus, system: {} });
  assert.deepEqual(style(ui, 0, 1), manual);
  const bounds = focus.bounds("two");
  focus.dispatch({ type: "key", code: "tab" });
  ui.draw(root, { focus, system: { theme: ui.themePreset("paper") } });
  assert.equal(focus.id, "two");
  assert.deepEqual(focus.bounds(), bounds);
  const current = style(ui, 0, 1);
  assert.equal(current.bg, manual.bg);
  assert.ok(current.attrs & Attr.reverse);
  assert.equal(focus.hit(1, 1), "two");
});

test("scoped system styling does not shadow a sibling's events", async t => {
  const ui = await screen(t), focus = new Focus();
  const tree = column({ system: {} },
    view((screen, bounds) => screen.text(bounds.x, bounds.y, "Status", bounds.system.style("success")), { height: 1 }),
    button("Next", { id: "next", system: { theme: themes.highContrastLight } }),
    button("Cancel", { id: "cancel", theme: themes.default }));
  ui.draw(tree, { focus });
  assert.equal(focus.id, "next");
  assert.equal(focus.hit(1, 2), "cancel");
  assert.equal(style(ui, 1, 2).bg, defaultTheme.surface);
  assert.equal(ui.cellAt(0, 0).fg, ui.designSystem().style("success").fg);
});

test("terminal blur retains picker selection, scroll and warnings without active styling", async t => {
  const ui = await screen(t), focus = new Focus();
  for (const preset of ["harbor", "paper"]) {
    const picker = ui.picker(["Bee", "Crow", "Dove", "Eagle", "Fox", "Goat"]);
    const system = ui.designSystem({ theme: ui.themePreset(preset) });
    const draw = () => ui.draw(view(picker, { id: "animal", height: 4 }), { focus, system });
    draw();
    for (let i = 0; i < 5; i++) focus.dispatch({ type: "key", code: "down" });
    draw();
    const rows = ui.snapshot().split("\n").slice(1);
    assert.match(rows[2], /Goat/);
    for (const rejected of [false, true]) {
      if (rejected) focus.dispatch({ type: "paste", text: "", truncated: true });
      for (const focused of [false, true]) {
        focus.dispatch({ type: "focus", focused });
        draw();
        assert.equal(focus.id, "animal");
        assert.equal(picker.selected, 5);
        assert.deepEqual(ui.snapshot().split("\n").slice(1), rows);
        assert.equal(!!(ui.cellAt(0, 3).attrs & Attr.reverse), focused);
        assert.equal(!!ui.textCursor, focused && !rejected);
        if (rejected) {
          assert.equal(picker.confirmation, "rejected");
          assert.equal(ui.cellAt(0, 0).text, "!");
          assert.equal(!!(ui.cellAt(0, 0).attrs & Attr.reverse), focused);
        }
      }
    }
  }
});

test("direct and composed editors apply the field patch once across regions and palettes", async t => {
  const ui = await screen(t), focus = new Focus();
  const line = new LineEditor({ value: "東京X" }), area = ui.textArea({ value: "東京X" });
  assert.equal(area.supportsStyled, true);
  line.select(0, 2);
  area.selectBytes(0, 6);
  const pane = ui.region({ x: 2, y: 1, width: 18 }).region({ x: 1, height: 2 });
  const field = { bg: 0x203040, opacity: 90, add: Attr.bold };
  const cells = () => [3, 5, 7, 19].map(x => ui.cellAt(x, 1));
  for (const [width, height] of [[24, 6], [80, 24]]) {
    ui.resize(width, height);
    for (const theme of [ui.themePreset("harbor"), ui.themePreset("paper"), themes.highContrastDark]) {
      const system = ui.designSystem({ theme, styles: { field } });
      for (const editor of [line, area]) {
        const input = editor.inputKey;
        ui.fill(0, 0, width, height, ".");
        editor.draw(pane, { theme, height: 2 });
        pane.restyle({ ...field, height: editor === line ? 1 : 2 });
        const expected = cells();
        editor.draw(pane, { system, height: 2 });
        assert.deepEqual(cells(), expected);
        assert.equal(ui.cellAt(3, 1).attrs, Attr.bold | Attr.underline);
        assert.ok(ui.cellAt(7, 1).attrs & Attr.reverse);
        assert.deepEqual(ui.textCursor, { x: 7, y: 1 });
        assert.equal(ui.cellAt(2, 1).text, ".");
        assert.equal(ui.cellAt(20, 1).text, ".");
        if (editor === line) assert.equal(ui.cellAt(3, 2).text, ".");
        pane.draw(view(editor, { id: "edit" }), { focus, system });
        assert.deepEqual(cells(), expected);
        assert.equal(focus.hit(3, 1), "edit");
        assert.deepEqual(ui.textCursor, { x: 7, y: 1 });
        pane.draw(view(editor, { id: "edit", disabled: true }), { focus, system });
        assert.equal(ui.textCursor, null);
        assert.equal(focus.hit(3, 1), undefined);
        assert.equal(ui.cellAt(7, 1).attrs, Attr.bold | (theme === themes.highContrastDark ? Attr.italic : Attr.dim));
        if (editor === line) assert.equal(ui.cellAt(3, 2).attrs, 0);
        assert.equal(editor.inputKey, input);
        assert.equal(editor.selectedText, "東京");
      }
    }
  }
  area.destroy();
  assert.equal(area.supportsStyled, false);
});

test("disabled cues precede explicit field edits and preserve the placeholder and caret owner", async t => {
  const ui = await screen(t), line = new LineEditor(), area = ui.textArea();
  const system = ui.designSystem({ styles: { field: { add: Attr.bold, remove: Attr.dim } } });
  ui.setMode("mono");
  for (const editor of [line, area]) {
    editor.draw(ui, { system: {}, height: 1 });
    assert.deepEqual(ui.textCursor, { x: 0, y: 0 });
    editor.draw(ui, { theme: themes.highContrastDark, height: 1, disabled: true });
    assert.equal(ui.cellAt(0, 0).attrs, Attr.dim);
    editor.draw(ui, { system: { theme: themes.highContrastDark }, height: 1, disabled: true });
    assert.equal(ui.cellAt(0, 0).attrs, Attr.italic);
    editor.draw(ui, { system: {}, height: 1, disabled: true });
    assert.equal(ui.textCursor, null);
    assert.equal(ui.cellAt(0, 0).attrs, Attr.dim);
    editor.draw(ui, { system, height: 1, disabled: true, placeholder: "東京" });
    assert.equal(ui.cellAt(0, 0).attrs, Attr.bold);
    if (editor === line) {
      assert.equal(ui.cellAt(0, 0).text, "東");
      assert.equal(ui.cellAt(0, 0).fg, system.theme.muted);
    }
    const before = ui.cellAt(0, 0);
    assert.throws(() => editor.draw(ui, { theme: {}, system }), /either system or theme/);
    assert.throws(() => editor.draw(ui, { system, disabled: 1 }), TypeError);
    assert.throws(() => editor.draw(ui, { system: { styles: { field: { fg: -1 } } } }), RangeError);
    assert.deepEqual(ui.cellAt(0, 0), before);
  }
  line.draw(ui, { system, x: 2, y: 1 });
  area.draw(ui, { system, disabled: true, y: 2 });
  assert.deepEqual(ui.textCursor, { x: 2, y: 1 });
  assert.throws(() => area.draw(ui, { get system() { area.destroy(); return system; } }), /closed/);
});

test("older workspace modules keep TextArea field patches with restyle", async t => {
  const instantiate = WebAssembly.instantiate;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports } = await instantiate(...args);
    return { exports: { ...exports, tidal_textarea_draw_styled: undefined } };
  });
  const ui = await screen(t), area = ui.textArea({ value: "東京" });
  assert.equal(area.supportsStyled, false);
  ui.setMode("mono");
  area.draw(ui, { system: { theme: themes.highContrastLight }, disabled: true });
  assert.equal(ui.cellAt(0, 0).attrs, Attr.italic);
  const system = ui.designSystem({ theme: ui.themePreset("paper"),
    styles: { field: { bg: 7, add: Attr.italic, remove: Attr.dim } } });
  area.draw(ui, { system, disabled: true });
  assert.equal(ui.textCursor, null);
  assert.deepEqual(style(ui, 0, 0), { fg: system.theme.fg, bg: 7, attrs: Attr.italic });
  ui.draw(view(area, { id: "note" }), { focus: new Focus(), system });
  assert.equal(ui.cellAt(0, 0).bg, 7);
  assert.equal(ui.cellAt(4, 0).attrs, Attr.italic | Attr.reverse);
});
