import test from "node:test";
import { readFile } from "node:fs/promises";
import { decoder } from "./app.js";
import assert from "node:assert/strict";
import { Focus, TextArea, Tidal, button, column, modal, themes, view } from "tidal-kit";
import { TestScreen } from "tidal-kit/testing";

const key = (code, mods) => ({ type: "key", code, ...mods });
const ctrl = text => key("char", { text, ctrl: true });
const mouse = (x, y, kind = "press", button = "left") => ({ type: "mouse", kind, button, x, y });
const paste = (text, truncated = false) => ({ type: "paste", text, truncated });
async function screen(t, width = 32, height = 8) {
  const ui = await Tidal.create(width, height);
  t.after(() => ui.destroy());
  return ui;
}

test("multiline state uses terminal columns and UTF-8 selection offsets, edits preserve history", async t => {
  const ui = await screen(t);
  const area = ui.textArea({ value: "ab\n海e\u0301" });
  assert.ok(area instanceof TextArea);
  assert.deepEqual(area.state, { row: 1, column: 3, lineCount: 2, selectionStart: 9, selectionEnd: 9 });
  assert.equal(area.handle(key("left", { shift: true })), "moved");
  assert.deepEqual(area.state, { row: 1, column: 2, lineCount: 2, selectionStart: 6, selectionEnd: 9 });
  area.insert("🌊");
  assert.equal(area.value, "ab\n海🌊");
  assert.equal(area.handle(ctrl("z")), "edited");
  assert.equal(area.value, "ab\n海e\u0301");
  assert.equal(area.state.selectionStart, 6);
  assert.equal(area.handle(ctrl("y")), "edited");
  assert.equal(area.handle(ctrl("a")), "moved");
  assert.equal(area.handle(ctrl("x")), "edited");
  assert.equal(area.value, "");
  assert.equal(area.handle(ctrl("v")), "edited");
  assert.equal(area.value, "ab\n海🌊");
  area.value = "a\r\nb";
  assert.equal(area.handle(ctrl("z")), "ignored");
  assert.equal(area.handle(ctrl("v")), "ignored");
  assert.equal(area.handle(key("enter")), "edited");
  assert.equal(area.handle(key("tab")), "edited");
  assert.equal(area.value, "a\r\nb\r\n\t");
  assert.equal(area.state.lineCount, 3);
});

test("pastes are atomic, CR is normalized only on paste and rejected edits leave selection intact", async t => {
  const ui = await screen(t), area = ui.textArea({ value: "abc海", maxBytes: 9 });
  area.handle(key("left", { shift: true }));
  const before = area.state;
  for (const bad of ["\r", "\0", "\x1b", "\udfff", "x\ud800", "水水水水"]) {
    assert.throws(() => { area.value = bad; }, RangeError);
    assert.throws(() => area.insert(bad), RangeError);
    assert.deepEqual(area.state, before);
  }
  for (const event of [
    paste("too long"), paste("水水水水"), paste("ok", true), paste("ab\x1b"), paste("🪷\ud800"),
    key("char", { text: "A\ud800" }), key("char", { text: "\ud800" }), key("char", { text: "ab" }),
  ]) {
    assert.equal(area.handle(event), "rejected");
    assert.equal(area.value, "abc海");
    assert.deepEqual(area.state, before);
  }
  assert.equal(area.handle(paste("")), "ignored");
  area.insert("");
  assert.deepEqual(area.state, before);
  assert.equal(area.handle(paste("a\rb\r\nc")), "edited");
  assert.equal(area.value, "abca\nb\r\nc");
  assert.equal(area.handle(ctrl("z")), "edited");
  assert.equal(area.value, "abc海");
  assert.deepEqual(area.state, before);
});

test("draw clips nested regions, anchors the caret and uses only the last valid absolute hit map", async t => {
  const ui = await screen(t), area = ui.textArea({ value: "abc\ndef" });
  const pane = ui.region({ x: 3, y: 1, width: 12 }).region({ x: 1, y: 1, height: 3 });
  const opts = { x: 1, y: 1, theme: themes.highContrastLight };
  ui.fill(0, 0, ui.width, ui.height, ".");
  assert.equal(area.handle(mouse(5, 3)), "ignored");
  area.draw(pane, opts);
  assert.equal(ui.cellAt(4, 3).text, ".");
  assert.equal(ui.cellAt(5, 3).text, "a");
  assert.equal(ui.cellAt(5, 3).fg, opts.theme.fg);
  assert.equal(ui.cellAt(16, 3).text, ".");
  assert.equal(ui.cellAt(5, 5).text, ".");
  assert.deepEqual(ui.textCursor, { x: 8, y: 4 });
  ui.render();
  area.draw(pane, opts);
  assert.equal(ui.render().length, 0);
  assert.equal(area.handle(mouse(4, 3)), "ignored");
  assert.equal(area.handle(mouse(6, 3)), "moved");
  assert.equal(area.handle(mouse(7, 4, "move")), "moved");
  const range = { row: 1, column: 2, lineCount: 2, selectionStart: 1, selectionEnd: 6 };
  assert.deepEqual(area.state, range);
  area.handle({ ...mouse(0, 0, "release"), cancelled: true });
  assert.equal(area.handle(mouse(8, 4, "move")), "ignored");
  assert.deepEqual(area.state, range);
  area.draw(pane, { ...opts, focused: false });
  assert.equal(ui.textCursor, null);
  area.handle(mouse(6, 3));
  ui.resize(35, 8);
  assert.equal(area.handle(mouse(7, 4)), "ignored");
  area.draw(pane, opts);
  assert.equal(area.handle(mouse(7, 4, "move")), "ignored");
  area.draw(pane, { width: 0 });
  assert.equal(area.handle(mouse(5, 3)), "ignored");
  assert.equal(ui.textCursor, null);
});

test("TestScreen and Focus route multiline effects, capture beyond bounds and cancel on focus changes", async t => {
  let area;
  const focus = new Focus();
  const app = await TestScreen.create({
    width: 15, height: 4,
    draw(ui) {
      area ??= ui.textArea({ maxBytes: 12 });
      ui.draw(column({}, view(area, { id: "draft", height: 3 }), button("Save", { id: "save" })), { focus });
    },
    onEvent(event) { focus.dispatch(event); },
  });
  t.after(() => app.close());
  await app.render();
  app.paste("ab\r海");
  app.press("enter");
  app.press("c");
  assert.deepEqual((await app.render()).rows.slice(0, 3).map(s => s.trim()), ["ab", "海", "c"]);
  assert.deepEqual(app.textCursor, { x: 1, y: 2 });
  app.dispatch(mouse(0, 0));
  await app.render();
  assert.equal(focus.capturedId, "draft");
  app.dispatch(mouse(10, 3, "release"));
  assert.equal(focus.id, "draft");
  assert.equal(focus.capturedId, undefined);
  assert.equal(area.state.selectionEnd, 8);
  app.paste("bad", true);
  assert.equal(area.value, "ab\n海\nc");
  app.dispatch(mouse(0, 0));
  app.press("tab");
  assert.equal(focus.id, "save");
  assert.equal(focus.capturedId, undefined);
  app.dispatch(mouse(6, 1, "move"));
  assert.equal(area.state.selectionEnd, 0);
  await app.render();
  assert.equal(app.textCursor, null);
  app.press("tab", { shift: true });
  app.dispatch({ type: "focus", focused: false });
  await app.render();
  assert.equal(app.textCursor, null);
  app.dispatch({ type: "focus", focused: true });
  await app.render();
  assert.deepEqual(app.textCursor, { x: 0, y: 0 });
  await app.close();
  assert.throws(() => area.value, /closed/);
});

test("modal Escape collapses an editor selection, then dismisses without trapping focus", async t => {
  const ui = await screen(t), focus = new Focus(), area = ui.textArea({ value: "draft" });
  ui.draw(view(area, { id: "note" }), { focus });
  assert.equal(focus.dispatch(key("escape")), false);
  let dismissed = 0;
  ui.draw(modal({ id: "dialog", onDismiss() { dismissed++; } }, view(area, { id: "body" })), { focus });
  focus.dispatch(ctrl("a"));
  assert.equal(focus.dispatch(key("escape")), true);
  assert.equal(dismissed, 0);
  assert.equal(area.state.selectionEnd, area.state.selectionStart);
  focus.dispatch(key("escape"));
  assert.equal(dismissed, 1);
});

test("editor storage survives large reallocations and closes exactly once with the screen", async t => {
  const instantiate = WebAssembly.instantiate;
  let releases = 0, memory;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports: api } = await instantiate(...args);
    memory = api.memory;
    return { exports: { ...api, tidal_textarea_destroy(ptr) {
      releases++;
      api.tidal_textarea_destroy(ptr);
    } } };
  });
  const ui = await screen(t);
  const limit = 1 << 20, value = "🙂".repeat(limit / 4);
  const a = ui.textArea({ value, maxBytes: limit }), b = ui.textArea();
  memory.grow(1);
  assert.equal(a.value, value);
  assert.throws(() => a.insert("x"), RangeError);
  a.handle(ctrl("a"));
  assert.equal(a.handle(paste("small")), "edited");
  memory.grow(1);
  assert.equal(a.value, "small");
  a.draw(ui);
  a.destroy();
  a.destroy();
  assert.equal(ui.textCursor, null);
  assert.equal(releases, 1);
  ui.destroy();
  b.destroy();
  assert.equal(releases, 2);
  assert.throws(() => b.handle(key("up")), /closed/);
  assert.throws(() => b.state, /closed/);
  assert.throws(() => b.draw(ui), /closed/);
});

test("invalid options, closed or foreign screens and partial older binaries are rejected safely", async t => {
  const ui = await screen(t), other = await screen(t);
  assert.throws(() => new TextArea(), /ui.textArea/);
  for (const maxBytes of [0, -1, 1.5, 1048577]) assert.throws(() => ui.textArea({ maxBytes }), RangeError);
  assert.throws(() => ui.textArea({ value: "\ud800" }), RangeError);
  assert.throws(() => ui.textArea({ value: "海", maxBytes: 2 }), RangeError);
  const area = ui.textArea();
  assert.throws(() => area.draw(other.region()), /original screen/);
  assert.throws(() => area.handle(key("unknown")), RangeError);
  assert.throws(() => area.draw(ui, { get x() { area.destroy(); return 0; } }), /closed/);
  assert.throws(() => ui.textArea({ get value() { ui.destroy(); return ""; } }), /closed/);
  const instantiate = WebAssembly.instantiate;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports: api } = await instantiate(...args);
    return { exports: { ...api, tidal_textarea_paste: undefined } };
  });
  const old = await screen(t);
  assert.throws(() => old.textArea(), /matching/);
  assert.equal(old.measure("海"), 2);
});

test("older editors still accept input without the optional cursor operations", async t => {
  const instantiate = WebAssembly.instantiate;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports: api } = await instantiate(...args);
    return { exports: { ...api, tidal_textarea_select: undefined, tidal_textarea_selected: undefined,
      tidal_textarea_move_to: undefined, tidal_textarea_revision: undefined, tidal_textarea_modified: undefined,
      tidal_textarea_mark_saved: undefined, tidal_textarea_find: undefined, tidal_textarea_cancel_paste: undefined,
      tidal_textarea_submission_state: undefined, tidal_textarea_submission: undefined,
      tidal_textarea_acknowledge_rejection: undefined,
      tidal_textarea_wrap: undefined, tidal_textarea_set_wrap: undefined, tidal_textarea_height: undefined } };
  });
  const ui = await screen(t);
  const area = ui.textArea({ value: "old" });
  area.insert("!");
  area.cancelPaste();
  assert.throws(() => area.selectedText, /matching/);
  assert.throws(() => area.selectBytes(1), /matching/);
  assert.throws(() => area.moveTo(0, 1), /matching/);
  assert.throws(() => area.revision, /matching/);
  assert.throws(() => area.modified, /matching/);
  assert.throws(() => area.markSaved(1n), /matching/);
  assert.throws(() => area.find("old"), /matching/);
  assert.throws(() => ui.textArea({ wrap: "word" }), /matching/);
  assert.throws(() => area.wrap, /matching/);
  assert.throws(() => { area.wrap = "glyph"; }, /matching/);
  assert.throws(() => area.heightForWidth(1), /matching/);
  assert.equal(area.value, "old!");
  area.handle(paste("", true));
  assert.equal(area.submission(), null);
  assert.equal(area.acknowledgeRejection(), true);
  assert.equal(area.submission(), "old!");
});

test("select a search result by UTF-8 bytes, extend in display cells and undo a replacement", async t => {
  const ui = await screen(t, 5, 1);
  const area = ui.textArea({ value: "a海\r\ne\u0301\t東京" });
  const match = ui.find(area.value, "E");
  assert.deepEqual(match, { start: 6, end: 7 });
  area.selectBytes(match.end, match.start);
  assert.equal(area.selectedText, "e\u0301");
  const reverse = area.state;
  assert.deepEqual(reverse, { row: 1, column: 0, lineCount: 2, selectionStart: 6, selectionEnd: 9 });
  for (const n of [2, 3, 8, -1, 17, 2 ** 32, Number.NaN, true, 0.2]) {
    assert.throws(() => area.selectBytes(n), RangeError);
    assert.throws(() => area.selectBytes(0, n), RangeError);
  }
  assert.throws(() => area.moveTo(0, 1, 1), TypeError);
  assert.throws(() => area.moveTo(-1, 0), RangeError);
  assert.throws(() => area.moveTo(0, Number.MAX_VALUE), RangeError);
  assert.deepEqual(area.state, reverse);
  area.insert("E");
  assert.equal(area.value, "a海\r\nE\t東京");
  assert.equal(area.handle(ctrl("z")), "edited");
  assert.deepEqual(area.state, reverse);
  area.selectBytes(5);
  assert.equal(area.selectedText, "");
  assert.equal(area.state.column, 3);
  area.moveTo(1, 3, true);
  assert.equal(area.selectedText, "\r\ne\u0301");
  area.moveTo(0, 2);
  area.draw(ui);
  assert.deepEqual(ui.textCursor, { x: 1, y: 0 });
  area.moveTo(2 ** 40, 2 ** 40, true);
  assert.equal(area.selectedText, "海\r\ne\u0301\t東京");
  area.draw(ui);
  assert.equal(area.state.column, 8);
  assert.equal(area.handle(ctrl("y")), "edited");
  area.destroy();
  assert.throws(() => area.selectedText, /closed/);
  assert.throws(() => area.moveTo(0, 0), /closed/);
  assert.throws(() => area.selectBytes(0), /closed/);
});

test("view exposes rejected edits to a Save handler even before the next frame", async t => {
  const ui = await screen(t), focus = new Focus(), saved = [];
  const draft = ui.textArea({ value: "old", maxBytes: 4 });
  const draw = () => ui.draw(column({}, view(draft, { id: "draft", height: 3 }),
    button("Save", { id: "save", onActivate() {
      const text = draft.submission();
      if (text !== null) saved.push(text);
    } })), { focus });
  draw();
  assert.equal(draft.canSubmit, true);
  for (const bad of [paste("partial", true), paste("rejected"), key("char", { text: "\ud800" })]) {
    draft.value = "old";
    focus.focus("draft");
    assert.ok(focus.dispatch(bad));
    assert.equal(draft.submissionState, "rejected");
    assert.equal(draft.submission(), null);
    assert.equal(draft.canSubmit, false);
    focus.dispatch(key("left"));
    focus.dispatch(key("tab"));
    focus.dispatch(key("enter"));
    draw();
    focus.dispatch(key("enter"));
    assert.equal(draft.canSubmit, false);
    assert.equal(draft.value, "old");
    assert.deepEqual(saved, []);
  }
  draft.selectBytes(0, 3);
  draft.insert("");
  assert.equal(draft.canSubmit, false);
  focus.focus("draft");
  focus.dispatch(paste("new"));
  assert.equal(draft.canSubmit, true);
  focus.dispatch(key("tab"));
  focus.dispatch(key("enter"));
  assert.deepEqual(saved, ["new"]);
  for (const action of [ctrl("z"), ctrl("y")]) {
    draft.handle(paste("", true));
    assert.equal(draft.canSubmit, false);
    assert.equal(draft.handle(action), "edited");
    assert.equal(draft.canSubmit, true);
  }
  draft.handle(paste("too large"));
  draft.insert("!");
  assert.equal(draft.canSubmit, true);
  draft.destroy();
  assert.equal(draft.canSubmit, false);
  assert.throws(() => draft.submissionState, /closed/);
  assert.throws(() => draft.submission(), /closed/);
  assert.throws(() => draft.acknowledgeRejection(), /closed/);
});

test("acknowledging rejected input keeps the draft, selection, revision and history", async t => {
  const draft = (await screen(t)).textArea({ maxBytes: 4 });
  assert.equal(draft.submission(), "");
  assert.equal(draft.acknowledgeRejection(), false);
  assert.throws(() => draft.insert("large"), RangeError);
  assert.equal(draft.submissionState, "ready");
  draft.insert("海");
  draft.handle(ctrl("a"));
  const { revision, state } = draft;
  for (const bad of [paste("large"), key("char", { text: "ab" })]) {
    assert.equal(draft.handle(bad), "rejected");
    draft.insert("");
    draft.handle(paste(""));
    draft.handle(ctrl("c"));
    assert.throws(() => { draft.value = "large"; }, RangeError);
    assert.equal(draft.submission(), null);
    assert.equal(draft.value, "海");
    assert.equal(draft.acknowledgeRejection(), true);
    assert.equal(draft.acknowledgeRejection(), false);
    assert.equal(draft.canSubmit, true);
    assert.equal(draft.submissionState, "ready");
    assert.equal(draft.submission(), "海");
    assert.deepEqual(draft.state, state);
    assert.equal(draft.revision, revision);
    assert.equal(draft.modified, true);
  }
  assert.equal(draft.handle(ctrl("z")), "edited");
  assert.equal(draft.submission(), "");
  draft.handle(paste("", true));
  assert.equal(draft.markSaved(), true);
  assert.equal(draft.submission(), null);
  draft.value = "";
  assert.equal(draft.submission(), "");
});

test("an async save marks the written revision even after edits, undo and redo", async t => {
  const area = (await screen(t)).textArea({ value: "A" });
  const initial = area.revision;
  assert.equal(typeof initial, "bigint");
  assert.equal(area.modified, false);
  area.insert("B");
  assert.equal(area.modified, true);
  const revision = area.revision, text = area.value;
  const write = Promise.resolve(text).then(saved => {
    assert.equal(saved, "AB");
    return area.markSaved(revision);
  });
  area.insert("C");
  const newer = area.revision;
  assert.equal(await write, true);
  assert.equal(area.value, "ABC");
  assert.equal(area.modified, true);
  area.handle(ctrl("z"));
  assert.equal(area.revision, revision);
  assert.equal(area.modified, false);
  area.handle(ctrl("z"));
  assert.equal(area.revision, initial);
  assert.equal(area.modified, true);
  area.handle(ctrl("y"));
  assert.equal(area.modified, false);
  area.handle(ctrl("y"));
  assert.equal(area.revision, newer);
  assert.equal(area.modified, true);
  assert.equal(area.markSaved(), true);
  assert.equal(area.modified, false);
  assert.throws(() => { area.value = "\0"; }, RangeError);
  assert.equal(area.revision, newer);
  area.value = area.value;
  assert.notEqual(area.revision, newer);
  for (const invalid of [initial, revision, newer, 0n, -1n, area.revision + 1n, area.revision + (1n << 64n)])
    assert.equal(area.markSaved(invalid), false);
  assert.throws(() => area.markSaved(1), TypeError);
  assert.equal(area.modified, false);
  area.destroy();
  assert.throws(() => area.revision, /closed/);
  assert.throws(() => area.modified, /closed/);
  assert.throws(() => area.markSaved(newer), /closed/);
});

test("reverse Unicode search wraps once, expands CRLF and combining glyphs, and scrolls a clipped pane", async t => {
  const ui = await screen(t, 6, 2);
  const area = ui.textArea({ value: "海É\r\nxé\r\nxE\u0301" });
  const revision = area.revision;
  const prev = { backward: true, ignoreCase: true };
  assert.equal(area.find("é", { wrap: false }), false);
  assert.equal(area.find("é", prev), true);
  assert.deepEqual(area.state, { row: 1, column: 1, lineCount: 3, selectionStart: 8, selectionEnd: 10 });
  assert.equal(area.find("é", { backward: true, wrap: false }), false);
  assert.equal(area.find("é", prev), true);
  assert.equal(area.selectedText, "É");
  assert.equal(area.find("é", { ...prev, wrap: false }), false);
  assert.deepEqual(area.state, { row: 0, column: 2, lineCount: 3, selectionStart: 3, selectionEnd: 5 });
  const pane = ui.region({ x: 3, y: 1, width: 12, height: 4 });
  area.draw(pane);
  assert.deepEqual(ui.textCursor, { x: 5, y: 1 });
  assert.equal(area.find("\n"), true);
  assert.equal(area.selectedText, "\r\n");
  area.draw(pane);
  assert.deepEqual(ui.textCursor, { x: 3, y: 1 });
  assert.equal(area.find("\u0301", { backward: true }), true);
  assert.equal(area.selectedText, "E\u0301");
  assert.equal(area.state.column, 1);
  assert.equal(area.revision, revision);
  assert.equal(area.modified, false);
  area.insert("Z");
  assert.equal(area.value, "海É\r\nxé\r\nxZ");
  area.handle(ctrl("z"));
  assert.equal(area.selectedText, "E\u0301");
  assert.equal(area.modified, false);
});

test("find validates before touching selection and cancels only an existing drag on a hit", async t => {
  const ui = await screen(t), area = ui.textArea({ value: "ab\ncd", maxBytes: 5 });
  area.draw(ui);
  area.handle(mouse(0, 0));
  const before = area.state;
  for (const q of ["", "missing", "🌊".repeat(128)]) assert.equal(area.find(q), false);
  for (const q of ["\ud800", "🌊".repeat(128) + "a"]) assert.throws(() => area.find(q), RangeError);
  assert.throws(() => area.find(null), TypeError);
  for (const field of ["backward", "ignoreCase", "wrap"]) assert.throws(() => area.find("a", { [field]: 1 }), TypeError);
  assert.deepEqual(area.state, before);
  assert.equal(area.handle(mouse(1, 0, "move")), "moved");
  assert.equal(area.selectedText, "a");
  assert.equal(area.find("cd"), true);
  assert.equal(area.handle(mouse(2, 0, "move")), "ignored");
  assert.equal(area.handle(mouse(0, 0, "release")), "ignored");
  assert.equal(area.selectedText, "cd");
  area.draw(ui);
  assert.equal(area.handle(mouse(1, 1)), "moved");
  assert.equal(area.state.column, 1);
  assert.equal(area.handle(paste("partial", true)), "rejected");
  assert.equal(area.find("ab"), true);
  assert.equal(area.markSaved(), true);
  assert.equal(area.canSubmit, false);
  assert.throws(() => area.find("a", { get wrap() { area.destroy(); return true; } }), /closed/);
});

test("a delayed terminal paste cannot replace a newer search selection or document", async t => {
  const ui = await screen(t), area = ui.textArea({ value: "abc" }), focus = new Focus();
  const bytes = await readFile(new URL("./tidal.wasm", import.meta.url));
  const { instance } = await WebAssembly.instantiate(bytes);
  const parser = decoder(instance.exports, event => focus.dispatch(event), 64);
  t.after(() => parser.destroy());
  ui.draw(view(area, { id: "draft" }), { focus });
  const begin = () => parser.feed(Buffer.from("\x1b[200~x"));
  const finish = () => parser.feed(Buffer.from("\x1b[201~"));
  for (const redirect of [
    () => assert.equal(area.find("b"), true),
    () => area.selectBytes(0, 1),
    () => area.cancelPaste(),
    () => area.moveTo(0, 2),
    () => focus.dispatch(key("left", { shift: true })),
    () => focus.dispatch(key("char", { text: "q" })),
    () => focus.dispatch(ctrl("z")),
    () => { area.value = "def"; },
  ]) {
    begin();
    await Promise.resolve();
    redirect();
    const state = area.state, revision = area.revision;
    finish();
    assert.equal(area.revision, revision);
    assert.deepEqual(area.state, state);
  }
  // Publish the replacement document before beginning a fresh paste.
  ui.draw(view(area, { id: "draft" }), { focus });
  begin();
  assert.equal(area.find("abc"), false);
  assert.throws(() => area.find("\udfff"), RangeError);
  area.markSaved();
  area.wrap = "word";
  ui.draw(view(area, { id: "draft" }), { focus });
  finish();
  assert.equal(area.value, "defx");
  assert.equal(area.modified, true);
});

test("soft wrap measures editable rows without changing the logical document or hit map", async t => {
  const ui = await screen(t, 6, 3);
  const area = ui.textArea();
  assert.equal(area.wrap, null);
  assert.equal(area.heightForWidth(1), 1);
  area.value = "abc defg";
  const { revision, inputKey, state } = area;
  assert.equal(area.heightForWidth(6), 1);
  area.wrap = "word";
  assert.equal(area.heightForWidth(0), 0);
  assert.equal(area.heightForWidth(6, 0), 0);
  assert.equal(area.heightForWidth(6, 1), 1);
  assert.equal(area.heightForWidth(6), 2);
  assert.equal(area.heightForWidth(8192, 0xffffffff), 1);
  area.draw(ui);
  assert.equal(ui.cellAt(0, 1).text, "d");
  assert.deepEqual(ui.textCursor, { x: 4, y: 1 });
  assert.deepEqual(area.state, state);
  assert.equal(area.revision, revision);
  assert.equal(area.inputKey, inputKey);
  assert.equal(area.modified, false);
  area.handle(mouse(0, 0));
  area.wrap = "word";
  assert.equal(area.heightForWidth(2, 3), 3);
  assert.equal(area.handle(mouse(0, 1, "move")), "moved");
  assert.equal(area.selectedText, "abc ");
  area.wrap = "glyph";
  assert.equal(ui.textCursor, null);
  assert.equal(area.handle(mouse(1, 0, "release")), "ignored");
  assert.equal(area.handle(mouse(1, 0)), "ignored");
  assert.equal(area.selectedText, "abc ");
  area.draw(ui);
  assert.equal(ui.cellAt(0, 1).text, "f");
  area.handle(mouse(0, 1));
  assert.equal(area.state.selectionStart, 6);
  area.value = "abcdef";
  assert.equal(area.wrap, "glyph");
  assert.equal(area.heightForWidth(3), 3);
  area.value = "A海B";
  assert.equal(area.heightForWidth(3), 2);
  area.moveTo(0, 0);
  area.draw(ui, { width: 1 });
  assert.equal(ui.cellAt(0, 1).text, "…");
});

test("prose wraps punctuation without losing editable spaces or the last caret row", async t => {
  const ui = await screen(t, 4, 4);
  const value = "海辺。明日";
  const area = ui.textArea({ value, wrap: "prose" });
  assert.equal(area.wrap, "prose");
  assert.equal(area.heightForWidth(4), 4);
  area.draw(ui);
  assert.equal(ui.snapshot(), "海  \n辺。\n明日\n    ");
  assert.deepEqual(ui.textCursor, { x: 0, y: 3 });
  assert.equal(area.handle(mouse(0, 1)), "moved");
  assert.equal(area.state.selectionStart, 3);
  const { revision, state } = area;
  for (const mode of ["glyph", null, "word", "prose"]) {
    area.wrap = mode;
    assert.equal(area.wrap, mode);
    assert.equal(area.handle(mouse(0, 2, "release")), "ignored");
    assert.deepEqual(area.state, state);
    assert.equal(area.revision, revision);
    assert.equal(area.value, value);
  }
  area.value = "a   b";
  assert.equal(area.wrap, "prose");
  area.draw(ui);
  assert.equal(area.handle(mouse(0, 1)), "moved");
  assert.equal(area.state.selectionStart, 4);
  assert.equal(area.value, "a   b");
});

test("wrap toggles preserve source bytes, rejection, clipboard and edit history", async t => {
  const ui = await screen(t), value = "  a\t海 \r\ne\u0301🍊 ";
  const area = ui.textArea({ value, wrap: "glyph" });
  assert.equal(area.wrap, "glyph");
  area.selectBytes(4, 7);
  const { state, revision } = area;
  assert.equal(area.handle(ctrl("x")), "edited");
  assert.equal(area.handle(paste("", true)), "rejected");
  area.wrap = "word";
  assert.equal(area.modified, true);
  assert.equal(area.canSubmit, false);
  assert.equal(area.handle(ctrl("z")), "edited");
  assert.equal(area.value, value);
  assert.equal(area.revision, revision);
  assert.equal(area.modified, false);
  assert.deepEqual(area.state, state);
  area.wrap = null;
  assert.equal(area.wrap, null);
  assert.equal(area.handle(ctrl("y")), "edited");
  assert.equal(area.handle(ctrl("v")), "edited");
  assert.equal(area.value, value);
  assert.equal(area.heightForWidth(2), 2);
});

test("a growing wrapped view keeps logical positions, routes visual arrows and cancels stale capture", async t => {
  let area, edits = 0, cancellations = 0, clicks = 0;
  const focus = new Focus();
  const app = await TestScreen.create({
    width: 6, height: 4,
    draw(ui) {
      area ??= ui.textArea({ wrap: "word", value: "abc defg" });
      const height = area.heightForWidth(ui.width, ui.height - 1);
      ui.draw(column({}, view(area, {
        id: "body", height, onEdit() { edits++; }, onPointerCancel() { cancellations++; },
        onEvent(e) { if (e.type === "mouse") clicks++; },
      }), button("OK", { id: "ok" })), { focus });
    },
    onEvent(event) { focus.dispatch(event); },
  });
  t.after(() => app.close());
  assert.deepEqual((await app.render()).rows.slice(0, 2).map(s => s.trim()), ["abc", "defg"]);
  assert.equal(focus.bounds("ok").y, 2);
  area.moveTo(0, 0);
  app.press("down", { shift: true });
  assert.equal(area.selectedText, "abc ");
  assert.equal(area.state.row, 0);
  assert.equal(area.state.column, 4);
  app.dispatch(mouse(0, 0));
  assert.equal(focus.capturedId, "body");
  area.wrap = "glyph";
  assert.equal(focus.capturedId, undefined);
  assert.equal(focus.hit(0, 0), undefined);
  await app.render();
  assert.equal(cancellations, 1);
  app.dispatch(mouse(0, 1, "release"));
  assert.equal(area.state.selectionStart, 0);
  app.dispatch(mouse(0, 1));
  assert.equal(area.state.column, 6);
  area.wrap = "word";
  app.dispatch(mouse(0, 0));
  assert.equal(clicks, 2);
  assert.equal(cancellations, 2);
  const state = area.state;
  app.resize(10, 3);
  await app.render();
  assert.deepEqual(area.state, state);
  assert.equal(focus.bounds("ok").y, 1);
  assert.equal(edits, 0);
  app.paste("海");
  assert.equal(edits, 1);
  assert.equal(area.value, "abc de海fg");
});

test("invalid wrap and height arguments leave a live editor intact", async t => {
  const ui = await screen(t), area = ui.textArea({ wrap: null });
  for (const wrap of [false, 0, "none", "WORD", {}, ["word"]]) {
    assert.throws(() => ui.textArea({ wrap }), RangeError);
    assert.throws(() => { area.wrap = wrap; }, RangeError);
  }
  assert.throws(() => { area.wrap = undefined; }, RangeError);
  for (const n of [null, -1, 1.5, 2 ** 32, NaN, Infinity, false, "2"]) {
    assert.throws(() => area.heightForWidth(n), RangeError);
    assert.throws(() => area.heightForWidth(1, n), RangeError);
  }
  assert.throws(() => area.heightForWidth(8193), RangeError);
  assert.equal(area.wrap, null);
  area.destroy();
  assert.throws(() => area.wrap, /closed/);
  assert.throws(() => { area.wrap = null; }, /closed/);
  assert.throws(() => area.heightForWidth(6), /closed/);
});

test("wrap allocation failure releases a new editor once and leaves an existing editor usable", async t => {
  const instantiate = WebAssembly.instantiate;
  let releases = 0, mode = 2;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports: api } = await instantiate(...args);
    return { exports: { ...api, tidal_textarea_wrap: () => mode, tidal_textarea_set_wrap: () => 0,
      tidal_textarea_height: () => -1, tidal_textarea_destroy(ptr) {
        releases++;
        api.tidal_textarea_destroy(ptr);
      } } };
  });
  const ui = await screen(t);
  assert.throws(() => ui.textArea({ wrap: "word" }), /memory/);
  assert.equal(releases, 1);
  const area = ui.textArea({ value: "ok" });
  area.draw(ui);
  assert.throws(() => { area.wrap = "glyph"; }, /memory/);
  assert.equal(area.wrap, null);
  assert.equal(area.handle(mouse(1, 0)), "moved");
  assert.throws(() => area.heightForWidth(4), /measure/);
  mode = -1;
  assert.throws(() => area.wrap, /Cannot read/);
  ui.destroy();
  assert.equal(releases, 2);
});
