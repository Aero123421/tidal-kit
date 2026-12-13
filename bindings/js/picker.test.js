import test from "node:test";
import assert from "node:assert/strict";
import { Focus, Picker, Tidal, button, column, modal, view } from "tidal-kit";

const key = (code, mods) => ({ type: "key", code, ...mods });
const ctrl = text => key("char", { text, ctrl: true });
const click = (x, y, shift = false) => ({ type: "mouse", kind: "press", button: "left", x, y, shift });
const paste = (text, truncated = false) => ({ type: "paste", text, truncated });
async function screen(t) {
  const ui = await Tidal.create(40, 8);
  t.after(() => ui.destroy());
  return ui;
}

test("single picker copies labels and reports original indices even for duplicate Unicode matches", async t => {
  const ui = await screen(t), labels = ["Oslo", "CAFÉ 海", "CAFÉ 海"];
  const p = ui.picker(labels.values());
  labels.splice(0);
  assert.ok(p instanceof Picker);
  assert.equal(p.multiple, false);
  assert.equal(p.handle(paste("café")).type, "changed");
  assert.equal(p.handle(key("char", { text: " " })).type, "changed");
  assert.equal(p.query, "café ");
  assert.equal(p.count, 2);
  assert.equal(p.selected, 1);
  p.handle(key("down"));
  assert.deepEqual(p.handle(key("enter")), { type: "chosen", index: 2 });
  assert.equal(p.handle(key("escape")).type, "cancelled");
  p.handle(paste("missing"));
  assert.equal(p.selected, null);
  assert.equal(p.handle(key("enter")).type, "ignored");
  p.reset();
  assert.equal(p.count, 3);
  assert.equal(p.selected, 0);
  assert.throws(() => p.checked, /multiple/);
  assert.throws(() => p.setChecked(0), /multiple/);
});

test("multi checks survive filtering, Ctrl+T affects matches only and confirmation is a snapshot", async t => {
  const ui = await screen(t);
  const p = ui.picker(["red", "blue", "red", "sky blue"], { multiple: true });
  assert.ok(p.multiple);
  p.setChecked(3);
  p.setChecked(3);
  assert.equal(p.checkedCount, 1);
  assert.equal(p.handle(key("tab")).type, "changed");
  assert.equal(p.selected, 1);
  p.handle(key("tab", { shift: true }));
  assert.equal(p.selected, 0);
  assert.deepEqual(p.checked, [0, 1, 3]);
  p.setChecked(1, false);
  p.handle(paste("red"));
  assert.equal(p.count, 2);
  p.handle(ctrl("t"));
  assert.deepEqual(p.checked, [0, 2, 3]);
  p.draw(ui);
  assert.match(ui.snapshot(), /3 checked  1 hidden/);
  p.handle(ctrl("t"));
  assert.deepEqual(p.checked, [3]);
  p.handle(key("f2"));
  assert.equal(p.selected, 0);
  assert.ok(p.isChecked(0));
  p.handle(key("down", { shift: true }));
  assert.deepEqual(p.checked, [0, 2, 3]);
  p.handle(paste("absent"));
  assert.equal(p.count, 0);
  const result = p.handle(key("enter"));
  p.reset();
  assert.deepEqual(result, { type: "confirmed", indices: [0, 2, 3] });
  assert.deepEqual(p.checked, []);
  assert.equal(p.query, "");
  p.handle(key("down"));
  assert.deepEqual(p.handle(key("enter")), { type: "confirmed", indices: [1] });
  assert.deepEqual(p.checked, [1]);
});

test("query input is atomic and a rejected paste prevents confirmation until recovery", async t => {
  const ui = await screen(t);
  for (const multiple of [false, true]) {
    const text = "🌊".repeat(256);
    const p = ui.picker([text], { multiple });
    assert.equal(p.handle(paste(text)).type, "changed");
    assert.equal(p.query, text);
    assert.equal(p.handle(paste("a")).type, "rejected");
    p.reset();
    for (const bad of [paste("a", true), paste("\ud800"), paste(text + "!"), paste("\x1b"),
      key("char", { text: "ab" }), key("char", { text: "\udfff" })]) {
      assert.equal(p.handle(bad).type, "rejected");
      assert.equal(p.query, "");
      assert.equal(p.handle(key("enter")).type, "rejected");
      p.handle(ctrl("u"));
    }
    assert.equal(p.handle(key("enter")).type, multiple ? "confirmed" : "chosen");
    assert.equal(ui.picker([], { multiple }).handle(key("enter")).type, "ignored");
  }
});

test("absolute cell input, IME cursor and resize respect the drawn region", async t => {
  const ui = await screen(t), p = ui.picker(["京", "海", "空"], { multiple: true });
  p.draw(ui.region({ x: 3, y: 2, width: 30, height: 5 }));
  assert.deepEqual(ui.textCursor, { x: 3, y: 2 });
  p.handle(click(2, 4));
  assert.equal(p.checkedCount, 0);
  p.handle(click(5, 4));
  assert.deepEqual(p.checked, [1]);
  p.handle(click(5, 5, true));
  assert.deepEqual(p.checked, [1, 2]);
  ui.resize(4, 2);
  assert.equal(p.handle(click(5, 4)).type, "ignored");
  assert.equal(p.handle(key("f2")).type, "ignored");
  assert.equal(p.handle(key("enter")).type, "ignored");
  p.draw(ui);
  assert.match(ui.snapshot(), /Grow/);
  assert.equal(p.handle(key("enter")).type, "ignored");
  ui.resize(36, 1);
  p.draw(ui);
  assert.match(ui.snapshot(), /空.*2 checked/);
  assert.deepEqual(p.handle(key("enter")), { type: "confirmed", indices: [1, 2] });
  p.destroy();
  assert.equal(ui.textCursor, null);
});

test("view activates only on valid Enter, including after stale clicks, and leaves Tab and Escape to Focus", async t => {
  const ui = await screen(t);
  for (const multiple of [false, true]) {
    const p = ui.picker(["Oslo", "Tokyo", "Toronto"], { multiple });
    const focus = new Focus(), accepted = [];
    const picker = view(p, { id: "city", height: 6, onActivate() {
      accepted.push(multiple ? p.checked : p.selected);
    } });
    const redraw = () => ui.draw(column({}, picker, button("Back", { id: "back" })), { focus });
    redraw();
    focus.dispatch(click(2, 4));
    focus.dispatch(paste("to"));
    focus.dispatch(click(2, 2));
    focus.dispatch(key("enter"));
    assert.deepEqual(accepted, []);
    redraw();
    focus.dispatch(key("tab"));
    assert.equal(focus.id, "back");
    focus.dispatch(key("tab", { shift: true }));
    assert.equal(focus.id, "city");
    if (multiple) {
      assert.equal(p.checkedCount, 0);
      focus.dispatch(key("f2"));
      assert.deepEqual(p.checked, [1]);
    }
    focus.dispatch(key("enter"));
    focus.dispatch(paste("x", true));
    focus.dispatch(key("enter"));
    assert.deepEqual(accepted, multiple ? [[1]] : [1]);
    let dismissed = 0;
    ui.draw(modal({ id: "dialog", onDismiss() { dismissed++; } }, picker), { focus });
    focus.dispatch(key("escape"));
    assert.equal(dismissed, 1);
  }
});

test("limits, packed data, memory growth and destruction", async t => {
  const instantiate = WebAssembly.instantiate;
  let memory, released = 0;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports: api } = await instantiate(...args);
    memory = api.memory;
    return { exports: { ...api, tidal_picker_destroy(ptr) {
      released++;
      api.tidal_picker_destroy(ptr);
    } } };
  });
  const other = await screen(t), ui = await screen(t);
  assert.throws(() => new Picker(), /ui.picker/);
  for (const bad of ["label", ["a\0b"], ["\udfff"], [1], Array(131073).fill("")])
    assert.throws(() => ui.picker(bad));
  const labels = Array(131072).fill("same");
  const p = ui.picker(labels, { multiple: true });
  for (const i of [-1, 0.5, 131072, 2 ** 32]) {
    assert.throws(() => p.isChecked(i), RangeError);
    assert.throws(() => p.setChecked(i), RangeError);
  }
  p.setChecked(131071);
  memory.grow(1);
  assert.deepEqual(p.checked, [131071]);
  const small = ui.picker(["a"], { multiple: true });
  assert.throws(() => small.setChecked(1), RangeError);
  assert.throws(() => small.isChecked(1), RangeError);
  assert.throws(() => small.handle(key("unknown")), RangeError);
  assert.throws(() => small.draw(other), /original screen/);
  assert.throws(() => small.draw(ui, { get x() { small.destroy(); return 0; } }), /closed/);
  small.destroy();
  assert.equal(released, 1);
  function* closing() { yield "a"; ui.destroy(); }
  assert.throws(() => ui.picker(closing()), /closed/);
  assert.throws(() => p.checked, /closed/);
  p.destroy();
  assert.equal(released, 2);
});

test("older Wasm with no multi export keeps single selection available", async t => {
  const instantiate = WebAssembly.instantiate;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports: api } = await instantiate(...args);
    return { exports: { ...api, tidal_picker_create_multi: undefined } };
  });
  const ui = await screen(t);
  assert.throws(() => ui.picker([], { multiple: true }), /matching/);
  assert.equal(ui.picker(["海"]).count, 1);
});
