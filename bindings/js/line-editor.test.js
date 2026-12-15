import { test } from "node:test";
import assert from "node:assert/strict";
import { LineEditor, copyText, osc52 } from "tidal-kit/line-editor";
import { Attr, Focus, Tidal, button, row, view } from "./index.js";

const key = (code, opts = {}) => ({ type: "key", code, text: "", ...opts });
const ctrl = (text, shift = false) => key("char", { text, ctrl: true, shift });
const paste = (text, truncated = false) => ({ type: "paste", text, truncated });
const click = (x, y = 1, kind = "press") => ({ type: "mouse", kind, button: "left", x, y });
const decode = bytes => new TextDecoder().decode(bytes);

test("committed IME text, Japanese kana and emoji are edited at grapheme anchors", () => {
  const editor = new LineEditor();
  const units = ["変", "換", "か\u3099", "ｶﾞ", "葛\u{e0100}", "🇯🇵", "🧑🏾‍🤝‍🧑🏻", "👩‍👩‍👧‍👦"];
  assert.ok(editor.handle(key("char", { text: units.join("") })));
  assert.equal(editor.cursor, editor.value.length);
  for (const expected of units.reverse()) {
    assert.ok(editor.handle(key("left", { shift: true })));
    assert.equal(editor.selectedText, expected);
    editor.handle(key("backspace"));
    assert.equal(editor.cursor, editor.anchor);
  }
  assert.equal(editor.value, "");
  editor.value = "👩👩";
  editor.select(2);
  assert.ok(editor.insert("\u200d"));
  assert.equal(editor.cursor, 5);
  for (const offset of [1, 2, 3, 4, 6, -1, 1.5]) assert.throws(() => editor.select(offset), RangeError);
  assert.equal(editor.cursor, 5);
  editor.handle(key("left"));
  assert.equal(editor.cursor, 0);
  editor.handle(key("delete"));
  assert.equal(editor.value, "");
});

test("byte limit, invalid controls and truncated paste preserve selection and undo state", () => {
  const ed = new LineEditor({ value: "大阪A", maxBytes: 7 });
  ed.select(2, 1);
  for (const [event, issue] of [
    [paste("東京"), "too_long"], [paste("a", true), "truncated"],
    [paste("\x1b"), "control"], [paste("\x9b"), "control"],
    [paste("\uDC00"), "unicode"], [key("char", { text: "\uD800" }), "unicode"],
  ]) {
    assert.ok(ed.handle(event));
    assert.equal(ed.lastError, issue);
    assert.equal(ed.value, "大阪A");
    assert.equal(ed.selectedText, "阪");
    assert.equal(ed.undo(), false);
  }
  assert.equal(ed.insert("\n"), false);
  assert.equal(ed.insert("京"), true);
  assert.equal(ed.value, "大京A");
  assert.equal(ed.lastError, null);
  assert.throws(() => { ed.value = "👩‍👩‍👧‍👦"; }, RangeError);
  assert.equal(ed.value, "大京A");
  ed.selectAll();
  ed.handle(paste("a\r\nb\tc\nz"));
  assert.equal(ed.value, "a b c z");
  ed.selectAll();
  ed.handle(paste(""));
  assert.equal(ed.selectedText, "a b c z");
  for (const maxBytes of [-1, 0, 1.1, Infinity, 65537]) assert.throws(() => new LineEditor({ maxBytes }));
  assert.throws(() => new LineEditor({ historyLimit: 257 }));
  assert.throws(() => new LineEditor({ value: 42 }), TypeError);
});

test("undo and redo restore oriented selections, honor bounds and invalidate branches", () => {
  const ed = new LineEditor({ value: "a海b", historyLimit: 2 });
  ed.select(2, 1);
  ed.insert("猫");
  ed.handle(ctrl("z"));
  assert.deepEqual([ed.value, ed.anchor, ed.cursor], ["a海b", 2, 1]);
  ed.handle(ctrl("y"));
  assert.equal(ed.value, "a猫b");
  ed.undo();
  ed.handle(ctrl("z", true));
  assert.equal(ed.value, "a猫b");
  ed.insert("A");
  ed.insert("B");
  assert.ok(ed.undo());
  assert.ok(ed.undo());
  assert.equal(ed.value, "a猫b");
  assert.equal(ed.undo(), false);
  ed.insert("X");
  assert.equal(ed.redo(), false);
  ed.value = "reset";
  assert.equal(ed.undo(), false);
  const noHistory = new LineEditor({ historyLimit: 0 });
  noHistory.insert("a");
  assert.equal(noHistory.undo(), false);
});

test("event ownership, word editing, extension and selection collapse", () => {
  const ed = new LineEditor({ value: "one two" });
  for (const e of [key("escape"), key("enter"), key("tab"), key("up"), ctrl("c"), key("char", { text: "s", alt: true })])
    assert.equal(ed.handle(e), false);
  ed.handle(key("left", { ctrl: true, shift: true }));
  assert.equal(ed.selectedText, "two");
  ed.handle(key("right"));
  assert.equal(ed.cursor, 7);
  ed.handle(ctrl("w"));
  assert.equal(ed.value, "one ");
  ed.handle(ctrl("a"));
  assert.equal(ed.selectedText, "one ");
  ed.handle(key("left"));
  assert.equal(ed.cursor, 0);
  ed.handle(key("right", { ctrl: true }));
  assert.equal(ed.cursor, 3);
  ed.handle(key("home", { shift: true }));
  assert.equal(ed.selectedText, "one");
  ed.handle(key("end"));
  assert.equal(ed.selectedText, "");
  assert.equal(ed.cursor, 4);
});

test("word movement snaps outward and replacing the selection commits a new history branch", () => {
  // A prepended sign belongs to the grapheme, even if the word starts later.
  const unit = "\u0d4e海";
  const ed = new LineEditor({ value: unit });
  ed.handle(key("left", { ctrl: true, shift: true }));
  assert.equal(ed.selectedText, unit);
  ed.insert("other");
  assert.ok(ed.undo());
  assert.equal(ed.selectedText, unit);
  ed.handle(paste(unit));
  assert.equal(ed.redo(), false);
  assert.ok(ed.undo());
  assert.deepEqual([ed.anchor, ed.cursor], [unit.length, 0]);
  ed.handle(ctrl("z", true));
  ed.handle(ctrl("w"));
  assert.equal(ed.value, "");
});

function screen(t) {
  const ui = { width: 14, height: 3 };
  const host = Tidal.create(ui.width, ui.height);
  return host.then(real => {
    t.after(() => real.destroy());
    const draws = [];
    Object.assign(ui, {
      draws, real, measure: s => real.measure(s),
      fill: (...args) => real.fill(...args),
      text(x, y, s, options) {
        const width = real.measure(s);
        assert.equal(options.maxWidth, width);
        assert.ok(x >= 0 && x + width <= ui.width && y >= 0 && y < ui.height);
        draws.push({ x, y, s, ...options });
        return real.text(x, y, s, options);
      },
    });
    return ui;
  });
}

test("a custom text surface can draw a theme but a system needs a Tidal screen or region", async t => {
  const ui = await screen(t), ed = new LineEditor({ value: "東京" });
  ed.draw(ui, { theme: { fg: 0x3388ff } });
  assert.equal(ui.draws[0].fg, 0x3388ff);
  const before = ui.real.snapshot();
  for (const system of [{}, ui.real.designSystem()]) {
    assert.throws(() => ed.draw(ui, { x: 4, system }), /system requires a Tidal screen or region/);
    assert.equal(ui.real.snapshot(), before);
  }
});

test("draw clips by cell, keeps caret visible and preserves zero-output idle frames", async t => {
  const ui = await screen(t);
  const ed = new LineEditor({ value: "abcか\u3099🌊" });
  const view = { x: 2, y: 1, width: 5 };
  ed.draw(ui, view);
  assert.deepEqual(ui.draws.map(d => [d.x, d.s]), [[2, "か\u3099🌊"], [6, " "]]);
  assert.equal(ui.draws[1].attrs, 16);
  // Terminal width guards may insert a move or an erase between glyphs.
  assert.ok(decode(ui.real.render()).replace(/\x1b\[[0-9;]*[HmX]/g, "").includes("か\u3099🌊"));
  ed.draw(ui, view);
  assert.equal(ui.real.render().length, 0);
  ed.select(5, 7);
  ui.draws.length = 0;
  ed.draw(ui, { ...view, selectionBg: 0x101010 });
  assert.equal(ui.draws.find(d => d.s === "🌊").bg, 0x101010);
  ed.select(5);
  ui.draws.length = 0;
  ed.draw(ui, { ...view, x: 13, cursorFg: 0xff0000 });
  assert.deepEqual(ui.draws.map(d => [d.x, d.s, d.fg]), [[13, " ", 0xff0000]]);
  ed.value = "";
  ui.draws.length = 0;
  ed.draw(ui, { ...view, focused: false, placeholder: "検索" });
  assert.equal(ui.draws[0].s, "検索");
  assert.equal(ui.draws[0].fg, 0x858894);
  assert.throws(() => ed.draw(ui, { placeholder: "bad\x1b" }));
  ed.draw(ui, { width: 0 });
  ed.draw(ui, { x: 14 });
  ed.draw(ui, { y: 3 });
  assert.equal(ui.draws.length, 1);
});

test("pointer selection uses the last drawn row and aligns clicks to wide glyphs", async t => {
  const ui = await screen(t);
  const ed = new LineEditor({ value: "a海🐟b" });
  assert.equal(ed.handle(click(2)), false);
  ed.draw(ui, { x: 2, y: 1, width: 8 });
  assert.equal(ed.handle(click(2, 0)), false);
  assert.equal(ed.handle(click(3)), true);
  assert.equal(ed.cursor, 1);
  ed.handle(click(6, 1, "move"));
  assert.equal(ed.selectedText, "海🐟");
  assert.equal(ed.handle(click(6, 1, "release")), true);
  assert.equal(ed.handle(click(8, 1, "move")), false);
  ed.handle(click(4));
  assert.equal(ed.cursor, 2);
  ed.handle(click(12, 1, "move"));
  assert.equal(ed.selectedText, "🐟b");
  assert.ok(ed.handle({ ...click(4, 1, "release"), cancelled: true }));
  assert.equal(ed.handle(click(4, 1, "move")), false);
  assert.equal(ed.selectedText, "🐟b");
  ed.handle(click(12));
  ed.handle({ type: "focus", focused: false });
  assert.equal(ed.handle(click(4, 1, "move")), false);
  ed.value = "";
  ed.draw(ui, { x: 2, y: 1, width: 4, placeholder: "検索" });
  assert.ok(ed.handle(click(4)));
  assert.equal(ed.cursor, 0);
});

test("edge drags keep scrolling on repeated moves but never on release", async t => {
  const ui = await screen(t);
  const ed = new LineEditor({ value: "海abcdefghi" });
  ed.select(0);
  const draw = () => ed.draw(ui, { x: 2, y: 1, width: 1 });
  draw();
  assert.ok(ed.handle(click(2)));
  for (const expected of ["海", "海a", "海ab"]) {
    assert.ok(ed.handle(click(3, 1, "move")));
    assert.equal(ed.selectedText, expected);
    draw();
  }
  assert.ok(ed.handle(click(3, 1, "release")));
  assert.equal(ed.selectedText, "海ab");
});

test("scrolling a clipped wide glyph into view cannot move a stationary selection", async t => {
  const ui = await Tidal.create(4, 1);
  t.after(() => ui.destroy());
  const ed = new LineEditor({ value: "abc海" }), focus = new Focus();
  const draw = () => ui.draw(view(ed, { id: "search" }), { focus });
  ed.select(0);
  draw();
  assert.equal(ui.snapshot(), "abc ");
  focus.dispatch(click(3, 0));
  draw();
  assert.equal(ui.snapshot(), "bc海");
  focus.dispatch(click(3, 0, "move"));
  focus.dispatch(click(3, 0, "release"));
  assert.deepEqual([ed.anchor, ed.cursor], [3, 3]);
  // A second click at the same cell now targets the right half of 海.
  focus.dispatch({ ...click(3, 0), shift: true });
  draw();
  focus.dispatch(click(3, 0, "release"));
  assert.equal(ed.selectedText, "海");
});

test("a release can finish a drag across focus gain, but never after blur or reflow", async t => {
  const ui = await screen(t);
  const ed = new LineEditor({ value: "a海🐟b" });
  const box = { x: 2, y: 1, width: 8 };
  ed.draw(ui, { ...box, focused: false });
  ed.handle(click(3));
  ed.draw(ui, box);
  assert.ok(ed.handle({ ...click(6, 1, "release"), button: "none" }));
  assert.equal(ed.selectedText, "海🐟");
  for (const lost of [{ ...click(6, 1, "move"), button: "none" }, { type: "focus", focused: false }]) {
    ed.handle(click(3));
    ed.handle(click(5, 1, "move"));
    assert.equal(ed.selectedText, "海");
    assert.equal(ed.handle(lost), false);
    assert.equal(ed.handle(click(6, 1, "move")), false);
    assert.equal(ed.handle({ ...click(6, 1, "release"), button: "none" }), false);
    assert.equal(ed.selectedText, "海");
  }
  for (const change of [{ focused: false }, { width: 4 }, { x: 1 }, { y: 0 }]) {
    ed.draw(ui, box);
    ed.handle(click(3));
    ed.draw(ui, { ...box, ...change });
    assert.equal(ed.handle(click(6, 1, "move")), false);
    assert.equal(ed.handle(click(6, 1, "release")), false);
    assert.deepEqual([ed.anchor, ed.cursor], [1, 1]);
  }
});

test("a custom caret within selected text stays distinct in monochrome", async t => {
  const ui = await Tidal.create(5, 1);
  t.after(() => ui.destroy());
  const ed = new LineEditor({ value: "海ab" });
  ed.select(3, 0);
  const cursorFg = 0x112233, cursorBg = 0xaabbcc;
  ui.setMode("mono");
  ed.draw(ui, { cursorFg, cursorBg });
  const cell = ui.cellAt(0, 0);
  assert.equal(cell.attrs, Attr.reverse | Attr.underline);
  assert.equal(ui.cellAt(2, 0).attrs, Attr.underline);
  assert.deepEqual([cell.bg, cell.fg], [cursorFg, cursorBg]);
  ed.select(0, 3);
  ed.draw(ui, { cursorFg, cursorBg });
  assert.equal(ui.cellAt(4, 0).attrs, Attr.reverse | Attr.underline);
});

test("clipboard requires an explicit destination, bounded UTF-8 and no raw commands", async () => {
  const sample = "a\t大阪\n🌊";
  let sent;
  await copyText(sample, async s => { sent = s; });
  assert.equal(sent, sample);
  assert.equal(decode(osc52(sample)), "\x1b]52;c;" + Buffer.from(sample).toString("base64") + "\x1b\\");
  await assert.rejects(copyText("ok"), TypeError);
  await assert.rejects(copyText("ok", () => { throw Error("offline"); }), /offline/);
  for (const invalid of ["", "\uD800", "a\x1bb", "a\x9b", "🐟".repeat(4097)]) {
    assert.throws(() => osc52(invalid), RangeError);
    await assert.rejects(copyText(invalid, () => { sent = "changed"; }), RangeError);
  }
  assert.equal(sent, sample);
  assert.ok(osc52("🐟".repeat(4096)).length);
});

test("mixed grapheme edits retain valid indices and measured cell positions", async t => {
  const ed = new LineEditor({ value: "👩‍🇿", maxBytes: 64 });
  const ui = await screen(t);
  ed.draw(ui, { width: 10 });
  const segments = new Intl.Segmenter();
  const input = ["こ", "\u3099", "ｶ", "ﾞ", "🇿", "a", " ", "\u200d", "👩", "🏻", "🧑‍🤝‍🧑", "#", "\ufe0f", "\u20e3"];
  let seed = 0x25e1;
  function random(n) {
    seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0;
    return (seed >>> 8) % n;
  }
  for (let i = 0; i < 1200; i++) {
    const op = random(16);
    if (op < 8) ed.insert(input[random(input.length)]);
    else if (op < 9) ed.undo();
    else if (op < 10) ed.redo();
    else if (op < 11) ed.handle(click(random(12)));
    else ed.handle(key(["left", "right", "home", "end", "backspace", "delete"][random(6)],
      { ctrl: !!random(2), shift: !!random(2) }));
    const parts = segments.segment(ed.value);
    for (const offset of [ed.anchor, ed.cursor]) {
      if (offset !== ed.value.length) assert.equal(parts.containing(offset).index, offset);
    }
    ui.draws.length = 0;
    ed.draw(ui, { x: 1, y: 1, width: random(12) + 1, focused: !!random(2) });
    ui.real.render();
  }
});

test("a clipped or inactive editor leaves other caret anchors alone", async t => {
  const ui = await Tidal.create(9, 2);
  t.after(() => ui.destroy());
  const left = ui.region({ width: 4 }), right = ui.region({ x: 5, width: 4 });
  const a = new LineEditor({ value: "a海海" }), b = new LineEditor();
  a.draw(left);
  assert.deepEqual(left.textCursor, { x: 2, y: 0 });
  b.draw(right, { placeholder: "次" });
  a.draw(left, { focused: false });
  assert.deepEqual(ui.textCursor, { x: 5, y: 0 });
  assert.deepEqual(right.textCursor, { x: 0, y: 0 });
  b.draw(right, { width: 0 });
  assert.equal(ui.textCursor, null);
  a.draw(left, { width: 1 });
  assert.deepEqual(ui.textCursor, { x: 0, y: 0 });
  a.draw(left, { y: 1, focused: false });
  assert.equal(ui.textCursor, null);
  ui.setTextCursor(0, 1);
  a.draw(left, { y: 1, focused: false });
  assert.deepEqual(ui.textCursor, { x: 0, y: 1 });
});

test("rejected text blocks submission until a real edit, restore or assignment", async t => {
  const ui = await Tidal.create(10, 2);
  t.after(() => ui.destroy());
  const ed = new LineEditor({ value: "海x", maxBytes: 4 });
  assert.ok(ed.canSubmit);
  ed.select(1, 0);
  ed.handle(paste("海海"));
  assert.equal(ed.selectedText, "海");
  assert.equal(ed.canSubmit, false);
  ed.draw(ui, { y: 1 });
  for (const event of [click(1), key("end"), key("delete"), key("home"), key("backspace"),
    ctrl("a"), paste(""), key("enter"), { type: "focus", focused: false }]) {
    ed.handle(event);
    assert.equal(ed.canSubmit, false);
  }
  assert.equal(ed.lastError, null);
  assert.equal(ed.undo(), false);
  assert.equal(ed.canSubmit, false);
  ed.select(1, 0);
  ed.handle(paste("海"));
  assert.equal(ed.value, "海x");
  assert.ok(ed.canSubmit);
  ed.handle(paste("partial", true));
  assert.equal(ed.canSubmit, false);
  ed.selectAll();
  ed.handle(paste("ok"));
  assert.ok(ed.canSubmit);
  for (const restore of [() => ed.undo(), () => ed.redo(), () => { ed.value = ""; }]) {
    ed.handle(paste("\x1b"));
    assert.equal(ed.canSubmit, false);
    restore();
    assert.ok(ed.canSubmit);
  }
});

test("moving a region cancels a drag and hit testing stays in screen coordinates", async t => {
  const ui = await Tidal.create(80, 16);
  t.after(() => ui.destroy());
  const line = new LineEditor({ value: "Note" });
  const options = { x: 2, y: 2, width: 15 };
  line.draw(ui.region({ x: 28, y: 3 }), options);
  assert.deepEqual(ui.textCursor, { x: 34, y: 5 });
  assert.equal(line.handle(click(3, 2)), false);
  assert.equal(line.handle(click(31, 5)), true);
  assert.equal(line.cursor, 1);
  line.draw(ui.region({ x: 29, y: 3 }), options);
  assert.equal(line.handle(click(35, 5, "move")), false);
  assert.equal(line.cursor, 1);
  assert.equal(line.handle(click(34, 5)), true);
  assert.equal(line.cursor, 3);
});

test("tabbing to Run restores exact-width signs, flags and wide glyphs", async t => {
  const ui = await Tidal.create(14, 1);
  t.after(() => ui.destroy());
  for (const value of ["-1234567", "--unsafe", "本番削除", "東京test"]) {
    const focus = new Focus(), field = new LineEditor({ value });
    const draw = () => ui.draw(row({}, view(field, { id: "value", width: 8 }),
      button("Run", { id: "run" })), { focus });
    draw();
    assert.ok(ui.textCursor);
    focus.dispatch(key("tab"));
    draw();
    assert.equal(focus.id, "run");
    assert.equal(ui.textCursor, null);
    assert.ok(ui.snapshot().startsWith(value));
    focus.dispatch(key("tab"));
    draw();
    assert.equal(field.cursor, value.length);
    assert.ok(ui.textCursor.x < 8);
  }
});

test("Persian half-spaces stay with their letter through typing, paste and selection", async t => {
  const ui = await Tidal.create(12, 1);
  t.after(() => ui.destroy());
  const word = "می\u200cخواهم";
  for (const events of [Array.from(word, text => key("char", { text })), [paste(word)]]) {
    const editor = new LineEditor();
    for (const event of events) {
      editor.handle(event);
      editor.draw(ui);
    }
    assert.equal(editor.value, word);
    assert.equal(ui.snapshot().trimEnd(), word);
    assert.deepEqual(ui.textCursor, { x: 7, y: 0 });
    assert.equal(ui.cellAt(1, 0).text, "ی\u200c");
    editor.select(3);
    editor.handle(key("left", { shift: true }));
    assert.equal(editor.selectedText, "ی\u200c");
    editor.handle(key("backspace"));
    assert.equal(editor.value, "مخواهم");
    editor.undo();
    assert.equal(editor.value, word);
  }
});

test("revision retires stale suggestions across accepted edits, assignment, undo and redo", async () => {
  const line = new LineEditor({ value: "ab", maxBytes: 4 });
  const original = line.revision;
  assert.equal(typeof original, "bigint");
  const suggestion = Promise.resolve().then(() => line.revision === original);
  line.selectAll();
  assert.equal(line.revision, original);
  line.insert("cd");
  const changed = line.revision;
  line.undo();
  assert.equal(line.value, "ab");
  assert.equal(await suggestion, false);
  const restored = line.revision;
  line.redo();
  const redone = line.revision;
  line.selectAll();
  line.insert("cd");
  const identical = line.revision;
  line.value = "cd";
  const assigned = line.revision;
  assert.equal(new Set([original, changed, restored, redone, identical, assigned]).size, 6);
  assert.equal(line.undo(), false);
  line.handle(key("home"));
  line.handle(key("backspace"));
  line.handle(key("end"));
  line.handle(key("delete"));
  line.handle(paste("extra"));
  assert.throws(() => { line.value = "overflow"; }, RangeError);
  line.clearHistory();
  assert.equal(line.revision, assigned);
  assert.equal(line.canSubmit, false);
});

test("the generated single-line policy matches the checked-in Unicode source", async t => {
  const { existsSync } = await import("node:fs");
  if (!existsSync(new URL("../../src/unicode.zig", import.meta.url))) return t.skip("source checkout only");
  const { execFileSync } = await import("node:child_process");
  const { fileURLToPath } = await import("node:url");
  execFileSync(process.execPath, [fileURLToPath(new URL("./line-editor-unicode.mjs", import.meta.url)), "--check"]);
});

test("invisible controls and detached half-spaces reject atomically through every line input path", async t => {
  const ui = await Tidal.create(30, 2);
  t.after(() => ui.destroy());
  const focus = new Focus(), line = new LineEditor({ value: "keep" });
  const submitted = [];
  function paint() {
    ui.draw(view(line, { id: "query", onSubmit: () => submitted.push(line.value) }), { focus });
  }
  const z = "\u200c";
  for (const text of [
    "x\u202ey", "\u200e", "\u2066", "\u061c", "\u0600", "\u200b", "\ufeff",
    "\u00ad", "\ufffb", "\ufdd0", "\u{1fffe}", "\u{10ffff}", "\u{e0061}",
    "\ufff0", "\ufff8", "\u{e0080}", "\u{e00ff}", "\u{e01f0}", "\u{e0fff}",
    z, "a" + z, "ی" + z + z, "ب" + "\u064e".repeat(3) + z, "١" + z, "ـ" + z,
  ]) {
    assert.equal(LineEditor.isValid(text), false);
    assert.throws(() => new LineEditor({ value: text }), RangeError);
    for (const reject of [
      () => assert.throws(() => { line.value = text; }, RangeError),
      () => assert.equal(line.insert(text), false),
      () => focus.dispatch(key("char", { text })),
      () => focus.dispatch(paste(text)),
    ]) {
      line.value = "keep";
      line.select(3, 1);
      const revision = line.revision;
      paint();
      reject();
      assert.equal(line.lastError, "control");
      assert.equal(line.canSubmit, false);
      assert.deepEqual([line.value, line.anchor, line.cursor, line.revision], ["keep", 3, 1, revision]);
      assert.equal(line.undo(), false);
      focus.dispatch(key("right"));
      paint();
      assert.ok(focus.dispatch(key("enter")));
      assert.equal(line.canSubmit, false);
    }
  }
  assert.deepEqual(submitted, []);
  line.selectAll();
  focus.dispatch(paste("می\u200cخواهم"));
  focus.dispatch(key("enter"));
  assert.deepEqual(submitted, ["می\u200cخواهم"]);
});

test("a leading ZWNJ uses retained text, including non-BMP marks and reversed selections", () => {
  const z = "\u200c";
  for (const prefix of ["ی", "ب\u0651\u064e", "ب\u{e0100}\u{e0101}"]) {
    const line = new LineEditor({ value: prefix + "xx" });
    line.select(line.value.length, prefix.length);
    assert.ok(line.insert(z));
    assert.equal(line.value, prefix + z);
    assert.ok(line.undo());
    assert.equal(line.selectedText, "xx");
    line.handle(paste(z + "👩‍💻"));
    assert.equal(line.value, prefix + z + "👩‍💻");
  }
  assert.ok(LineEditor.isValid("👩‍💻"));
  assert.ok(LineEditor.isValid("海", 3));
  assert.equal(LineEditor.isValid("海", 2), false);
  assert.throws(() => LineEditor.isValid("ok", 0), RangeError);
});

test("JS and Wasm agree on Arabic attachment, control ranges and exceptional marks", async t => {
  const ui = await Tidal.create(1, 1);
  t.after(() => ui.destroy());
  const area = ui.textArea();
  function compare(text) {
    let valid = true;
    try { area.value = text; }
    catch (e) { assert.ok(e instanceof RangeError); valid = false; }
    assert.equal(LineEditor.isValid(text), valid, JSON.stringify(text));
  }
  for (let cp = 0x600; cp < 0x900; cp++) compare(String.fromCodePoint(cp) + "\u200c");
  for (let cp = 0x2000; cp <= 0x2070; cp++) compare(String.fromCodePoint(cp));
  for (const cp of [0xffef, 0xfff0, 0xfff8, 0xe0080, 0xe00ff, 0xe0100, 0xe01ef, 0xe01f0, 0xe0fff, 0xe1000])
    compare(String.fromCodePoint(cp));
  for (const cp of [0x897, 0x1acf, 0x1171e, 0x11f5a, 0x1e6e6, 0x1e944, 0xe0100])
    compare("ی" + String.fromCodePoint(cp) + "\u200c");
});
