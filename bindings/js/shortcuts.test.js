import test from "node:test";
import assert from "node:assert/strict";
import { Tidal } from "tidal-kit";
import { TestScreen } from "tidal-kit/testing";

async function screen(t) {
  const ui = await Tidal.create(80, 4);
  t.after(() => ui.destroy());
  return ui;
}

const char = text => ({ code: "char", text });
const key = (code, extra) => ({ type: "key", code, ...extra });

test("shortcuts use decoded case and modifiers, independent of captions", async t => {
  const ui = await screen(t);
  const scope = ui.shortcuts([
    { id: 0, key: { ...char("s"), ctrl: true }, label: "Save" },
    { id: 1, key: char("Y"), caption: "Accept" },
    { id: 2, key: char("海") },
    { id: 3, key: { code: "backspace", ctrl: true, alt: true, shift: true } },
    { id: 4, key: { code: "up" } },
    { id: 5, key: char(" ") },
    { id: 6, key: { code: "f12" } },
    { id: 7, key: char("🐋") },
  ]);
  assert.deepEqual(scope.hints.map(h => h.key),
    ["Ctrl+s", "Accept", "海", "Ctrl+Alt+Shift+Backspace", "↑", "Space", "F12", "🐋"]);
  const events = [];
  const host = await TestScreen.create({ draw() {}, onEvent(event) { events.push(scope.matchUnhandled(event)); } });
  t.after(() => host.close());
  await host.render();
  host.feed(Buffer.from("\x13Yy海\x1b[A 🐋"));
  assert.deepEqual(events, [0, 1, null, 2, 4, 5, 7]);
  assert.equal(scope.matchUnhandled(key("backspace", { ctrl: true, alt: true, shift: true })), 3);
  for (const event of [key("char", { text: "s" }), key("char", { text: "S", ctrl: true }),
    key("char", { text: "Y", shift: true }), key("char", { text: "海", alt: true }),
    key("char", { text: "Yy" }), key("up", { text: "x" }), key("up", { shift: 0 }),
    { type: "paste", text: "Y" }, { type: "focus", focused: true }, { type: "mouse", code: "up" }])
    assert.equal(scope.matchUnhandled(event), null);
});

test("each layout owns visible click targets while hidden shortcuts remain available", async t => {
  const ui = await screen(t);
  const scope = ui.shortcuts([
    { id: "save", key: { code: "enter" }, caption: "改行", label: "保存する", compact: "保存", priority: 1 },
    { caption: "↑↓", label: "Move" },
    { id: "stage", key: char("Y"), label: "Stage", pointer: false },
    { id: "next", key: char("海"), label: "Next" },
    { id: "quit", key: char("q"), label: "Quit", disabled: true },
  ]);
  assert.deepEqual(scope.disabled, [4]);
  const wide = scope.draw(ui, { y: 1, height: 1 });
  const narrow = scope.draw(ui.region({ x: 5, y: 2, width: 9, height: 1 }));
  assert.equal(narrow.shown, 1);
  assert.equal(narrow.slots[0].compact, true);
  assert.equal(narrow.actionAt(narrow.hit(0, 0)), "save");
  assert.equal(narrow.actionAt(3), null);
  assert.equal(wide.actionAt(wide.hit(wide.slots[3].bounds.x, 0)), "next");
  assert.equal(wide.slots[4].disabled, true);
  for (const i of [null, undefined, -1, 1, 2, 4, 5, 1.5, "0"]) assert.equal(wide.actionAt(i), null);
  assert.equal(scope.matchUnhandled(key("char", { text: "海" })), "next");
  assert.equal(scope.matchUnhandled(key("char", { text: "Y" })), "stage");
  assert.equal(scope.matchUnhandled(key("char", { text: "q" })), null);
  assert.throws(() => scope.draw(ui, { disabled: [] }), /disabled/);
});

test("tables snapshot entries and can be reused on a different screen", async t => {
  const ui = await screen(t), other = await screen(t);
  const spec = { id: "open", key: char("o"), label: "Open" };
  const first = ui.shortcuts([spec]);
  spec.id = "overwrite";
  spec.label = "Overwrite";
  const second = ui.shortcuts([spec]);
  spec.key.text = "x";
  ui.destroy();
  assert.equal(first.hints[0].label, "Open");
  assert.equal(first.matchUnhandled(key("char", { text: "o" })), "open");
  assert.equal(second.matchUnhandled(key("char", { text: "o" })), "overwrite");
  assert.equal(first.draw(other).actionAt(0), "open");
  for (const value of [first, first.hints, first.hints[0], first.disabled]) assert.ok(Object.isFrozen(value));
  const aliases = other.shortcuts([
    { id: "open", key: char("o") }, { id: "open", key: { code: "enter" } },
  ]);
  assert.equal(aliases.matchUnhandled(key("enter")), "open");
  assert.equal(aliases.matchUnhandled(key("char", { text: "o" })), "open");
  assert.equal(other.shortcuts(Array(64).fill({ caption: "Help" })).hints.length, 64);
});

test("invalid chords and duplicate disabled keys cannot hide behind a caption", async t => {
  const ui = await screen(t);
  const save = { id: "save", key: char("s") };
  for (const bad of [null, {}, { code: "unknown" }, { code: "tab", text: "a" },
    char(""), char("ab"), char("\ud800"), char("\u200b"), char("\u0301"), { ...char("s"), ctrl: 1 }])
    assert.throws(() => ui.shortcuts([{ ...save, key: bad, caption: "S" }]), RangeError);
  assert.throws(() => ui.shortcuts([save, { id: "other", key: { ...char("s"), alt: false }, disabled: true }]), /Duplicate/);
  for (const entries of [[], Array(65).fill(save), Array(1), [null], [{}], [{ id: 0, caption: "A" }],
    [{ key: char("s") }], [{ ...save, pointer: 0 }], [{ ...save, disabled: 1 }], [{ ...save, priority: 256 }],
    [{ caption: " \u2800" }], [{ caption: "" }], [{ ...save, caption: "Ctrl\ns" }], [{ ...save, compact: null }], [{ ...save, label: "海".repeat(350000) }]])
    assert.throws(() => ui.shortcuts(entries));
  assert.throws(() => ui.shortcuts([{ id: 1, key: { get code() { ui.destroy(); return "up"; } } }]), /closed/);
});

test("older Wasm modules support ordinary hints without shortcut tables", async t => {
  const instantiate = WebAssembly.instantiate;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports } = await instantiate(...args);
    return { exports: { ...exports, tidal_key_caption: undefined } };
  });
  const ui = await screen(t);
  assert.throws(() => ui.shortcuts([{ caption: "↑↓" }]), /matching/);
  assert.equal(ui.hintBar([{ key: "↑↓" }]).shown, 1);
});
