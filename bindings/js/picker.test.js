import test from "node:test";
import assert from "node:assert/strict";
import { Attr, Focus, Picker, Tidal, ViewRecorder, button, column, modal, view } from "tidal-kit";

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

test("scoped picker parts reach both modes without changing input or clip geometry", async t => {
  const ui = await screen(t), focus = new Focus();
  const pane = ui.region({ x: 1, y: 1, width: 38, height: 6 });
  const system = ui.designSystem({ styles: {
    field: { bg: 0x091320 }, body: { fg: 0xf2eeed }, marker: { fg: 0x81f2da },
    row: { bg: 0x112f50 }, footer: { fg: 0xffb587 }, warning: { fg: 0xff0088 },
  } });
  for (const multiple of [false, true]) {
    const p = ui.picker(["Blue", "Red"], { multiple });
    assert.ok(p.supportsStyled);
    const calls = [];
    const tree = view(p, { id: "color", onActivate() { calls.push(p.selected); } });
    ui.fill(0, 0, 40, 8, ".");
    pane.draw(tree, { focus, system });
    assert.equal(ui.cellAt(0, 1).text, ".");
    assert.equal(ui.cellAt(39, 1).text, ".");
    assert.deepEqual(ui.textCursor, { x: 1, y: 1 });
    assert.equal(ui.cellAt(3, 1).bg, 0x091320);
    assert.equal(ui.cellAt(1, 2).fg, 0x81f2da);
    assert.equal(ui.cellAt(13, 2).bg, 0x112f50);
    assert.equal(ui.cellAt(multiple ? 7 : 3, 3).fg, 0xf2eeed);
    if (multiple) assert.equal(ui.cellAt(1, 6).fg, 0xffb587);
    assert.ok(focus.dispatch(click(10, 3)));
    assert.equal(p.selected, 1);
    focus.dispatch(key("enter"));
    assert.deepEqual(calls, [1]);
    focus.dispatch(paste("rejected", true));
    pane.draw(tree, { focus, system });
    assert.equal(ui.cellAt(1, 1).text, "!");
    assert.equal(ui.cellAt(1, 1).fg, 0xff0088);
    assert.equal(ui.textCursor, null);
    focus.dispatch(key("enter"));
    assert.deepEqual(calls, [1]);
    p.destroy();
    assert.equal(p.supportsStyled, false);
  }
});

test("direct picker drawing preserves explicit disabled patches and validates options before drawing", async t => {
  const ui = await screen(t), p = ui.picker(["Sea"]);
  const system = ui.designSystem({ styles: { field: { bg: 7, add: Attr.italic, remove: Attr.dim } } });
  p.draw(ui, { system: { styles: system.styles }, disabled: true });
  assert.equal(ui.textCursor, null);
  assert.equal(ui.cellAt(0, 0).bg, 7);
  assert.equal(ui.cellAt(0, 0).attrs, Attr.italic);
  const before = ui.cellAt(0, 0);
  ui.draw(view(p, { id: "picker", disabled: true, system }), { focus: new Focus() });
  assert.deepEqual(ui.cellAt(0, 0), before);
  assert.throws(() => p.draw(ui, { theme: {}, system }), /either system or theme/);
  assert.throws(() => p.draw(ui, { disabled: 1, system }), TypeError);
  assert.throws(() => p.draw(ui, { system: { styles: { row: { fg: -1 } } } }), RangeError);
  assert.deepEqual(ui.cellAt(0, 0), before);
  ui.draw(view((screen, bounds) => p.draw(screen, bounds), { system }));
  assert.equal(ui.cellAt(0, 0).bg, 7);
  p.draw(ui, { system, focused: true });
  assert.deepEqual(ui.textCursor, { x: 0, y: 0 });
  p.draw(ui, { system, width: 2, height: 1 });
  assert.equal(ui.textCursor, null);
  assert.equal(ui.cellAt(0, 0).text, "↔");
  assert.throws(() => p.draw(ui, { get system() { p.destroy(); return system; } }), /closed/);
});

test("older picker modules keep the system palette and legacy drawing without a styled export", async t => {
  const instantiate = WebAssembly.instantiate;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports } = await instantiate(...args);
    return { exports: { ...exports, tidal_picker_draw_styled: undefined } };
  });
  const ui = await screen(t), p = ui.picker(["Sea"]), focus = new Focus();
  const system = ui.designSystem({ theme: ui.themePreset("paper"), styles: { field: { bg: 3 } } });
  assert.equal(p.supportsStyled, false);
  p.draw(ui, { theme: system.theme });
  const before = ui.cellAt(0, 1);
  ui.render();
  p.draw(ui, { system });
  assert.equal(ui.render().length, 0);
  ui.draw(view(p, { id: "find", system }), { focus });
  assert.deepEqual(ui.cellAt(0, 1), before);
  assert.equal(ui.cellAt(2, 0).bg, system.theme.surface);
  assert.equal(focus.hit(0, 1), "find");
});

test("picker confirmation predicts plain Enter without changing checks or selection", async t => {
  const ui = await screen(t);
  for (const multiple of [false, true]) {
    const p = ui.picker(["Oslo", "Tokyo", "Toronto"], { multiple });
    function expect(state) {
      assert.equal(p.confirmation, state);
      assert.equal(p.canConfirm, state === "checked" || state === "current");
    }
    assert.ok(p.supportsConfirmation);
    expect("current"); // headless selection is valid
    if (multiple) assert.equal(p.checkedCount, 0);
    p.draw(ui);
    p.handle(paste("to"));
    p.handle(click(2, 2)); // targets the previous filter's rows
    expect("stale");
    assert.equal(p.handle(key("enter")).type, "ignored");
    p.draw(ui);
    expect("current");
    assert.equal(p.selected, 1);
    p.handle(paste("xyz"));
    expect("noMatches");
    if (multiple) {
      p.setChecked(2);
      expect("checked");
      assert.deepEqual(p.handle(key("enter")), { type: "confirmed", indices: [2] });
    }
    p.handle(paste("cut", true));
    expect("rejected");
    assert.equal(p.handle(key("enter")).type, "rejected");
    p.reset();
    p.draw(ui);
    ui.resize(ui.width + 1, ui.height);
    expect("stale");
    p.draw(ui, { width: 5, height: 1 });
    expect("tooSmall");
    p.draw(ui);
    expect("current");
    p.destroy();
    assert.equal(p.supportsConfirmation, false);
    assert.throws(() => p.confirmation, /closed/);
    assert.throws(() => p.canConfirm, /closed/);
  }
});

test("the recorder snapshots only built-in confirmation codes at each picker paint", async t => {
  const ui = await screen(t), recorder = new ViewRecorder(), focus = new Focus();
  const p = ui.picker(["海", "private label"]), checks = ui.picker(["private check"], { multiple: true });
  checks.setChecked(0);
  checks.handle(paste("private filter"));
  for (const name of ["confirmation", "canConfirm", "supportsConfirmation", "query", "checked"])
    Object.defineProperty(p, name, { get: assert.fail });
  const custom = { draw() {}, get confirmation() { assert.fail(); } };
  const tree = column({},
    view(p, { id: "tiny", width: 5, height: 1 }),
    view(p, { id: "narrow", width: 1, height: 4 }),
    view(p, { id: "ready", height: 1 }),
    view(checks, { id: "checked", height: 1 }),
    view(custom, { height: 1 }),
    view(p, { id: "hidden" }));
  for (const controller of [undefined, focus]) {
    ui.draw(tree, { recorder, focus: controller, system: {} });
    const records = recorder.records;
    assert.deepEqual(records.map(r => r.confirmation),
      [undefined, "tooSmall", "unreadable", "current", "checked", undefined, undefined]);
    assert.equal(records[1].reason, "minimum");
    assert.equal(records[2].reason, "caption");
    assert.ok(records[6].hidden);
    assert.ok(!JSON.stringify(records).includes("private"));
  }
  const before = recorder.records;
  checks.handle(paste("private", true));
  ui.draw(view(checks, { id: "checked" }), { recorder });
  checks.destroy();
  assert.equal(recorder.records[0].confirmation, "rejected");
  assert.equal(before[4].confirmation, "checked");
});

test("older picker modules omit confirmation diagnostics and keep existing selection", async t => {
  const instantiate = WebAssembly.instantiate;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports } = await instantiate(...args);
    return { exports: { ...exports, tidal_picker_confirmation: undefined } };
  });
  const ui = await screen(t), recorder = new ViewRecorder(), p = ui.picker(["Sea"]);
  assert.equal(p.supportsConfirmation, false);
  assert.throws(() => p.confirmation, /matching tidal.wasm/);
  assert.throws(() => p.canConfirm, /matching tidal.wasm/);
  ui.draw(view(p, { id: "choice" }), { recorder });
  assert.ok(!("confirmation" in recorder.records[0]));
  assert.deepEqual(p.handle(key("enter")), { type: "chosen", index: 0 });
});

test("a paste is pending until the final byte sequence has been accepted", async t => {
  let picker;
  const states = [], instantiate = WebAssembly.instantiate;
  // The JS API sends a whole paste synchronously. Observe the native
  // boundary between the opening delimiter, one byte and the terminator.
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports } = await instantiate(...args);
    return { exports: { ...exports, tidal_picker_event(...args) {
      const effect = exports.tidal_picker_event(...args);
      states.push(picker.confirmation);
      return effect;
    } } };
  });
  const ui = await screen(t);
  picker = ui.picker(["Sea"]);
  picker.handle(paste("S"));
  assert.deepEqual(states, ["pendingPaste", "pendingPaste", "current"]);
});

test("F3 review keeps source indices and restores the scrolled search, caret and selection", async t => {
  const ui = await screen(t);
  const p = ui.picker(["a.js", "b.js", "c.js", "d.txt", "b.js", "z.js"], { multiple: true });
  const draw = () => p.draw(ui, { height: 5 });
  for (const i of [1, 3, 4]) p.setChecked(i);
  p.handle(paste(".js"));
  p.handle(key("left"));
  for (let i = 0; i < 3; i++) p.handle(key("down"));
  draw();
  const caret = ui.textCursor, rows = () => ui.snapshot().split("\n").slice(1, 4);
  const before = rows();
  assert.equal(p.selected, 4);
  assert.equal(p.handle(key("f3")).type, "ignored");
  p.setReviewEnabled(true);
  assert.equal(p.reviewing, false);
  assert.equal(p.handle(key("f3")).type, "changed");
  assert.equal(p.reviewing, true);
  assert.equal(p.count, 3);
  assert.equal(p.selected, 4);
  assert.equal(p.confirmation, "stale");
  for (const event of [key("enter"), click(2, 2), key("f2")]) assert.equal(p.handle(event).type, "ignored");
  draw();
  assert.match(ui.snapshot(), /d\.txt/);
  assert.equal(ui.textCursor, null);
  p.handle(key("up"));
  assert.equal(p.selected, 3);
  p.handle(key("f2"));
  assert.deepEqual(p.checked, [1, 4]);
  assert.equal(p.handle(key("escape")).type, "changed");
  assert.equal(p.reviewing, false);
  assert.equal(p.query, ".js");
  assert.equal(p.selected, 4);
  assert.equal(p.handle(key("enter")).type, "ignored");
  draw();
  assert.deepEqual(ui.textCursor, caret);
  assert.deepEqual(rows(), before);
  assert.deepEqual(p.handle(key("enter")), { type: "confirmed", indices: [1, 4] });
});

test("empty review cannot fall back to the current row and F2 restores a removed check", async t => {
  const ui = await screen(t);
  const p = ui.picker(["a", "b"], { multiple: true });
  assert.throws(() => p.setReviewEnabled(1), TypeError);
  p.setReviewEnabled(true);
  p.handle(paste("missing"));
  p.draw(ui);
  assert.equal(p.handle(key("f3")).type, "ignored");
  p.setChecked(1);
  p.handle(key("f3"));
  p.draw(ui);
  p.handle(key("f2"));
  p.draw(ui);
  assert.equal(p.reviewing, true);
  assert.equal(p.confirmation, "noMatches");
  assert.equal(p.handle(key("enter")).type, "ignored");
  assert.deepEqual(p.checked, []);
  p.handle(key("f2"));
  assert.deepEqual(p.handle(key("enter")), { type: "confirmed", indices: [1] });
  p.handle(key("f3"));
  assert.equal(p.reviewing, false);
  assert.equal(p.canConfirm, false);
  p.draw(ui);
  p.handle(key("f3"));
  assert.equal(p.reviewing, true);
  p.setChecked(1, true); // No change.
  assert.equal(p.reviewing, true);
  p.setChecked(0);
  assert.equal(p.reviewing, false);
  assert.equal(p.canConfirm, false);
  p.draw(ui);
  p.handle(key("f3"));
  assert.equal(p.reviewing, true);
  p.setReviewEnabled(false);
  assert.equal(p.reviewing, false);
  assert.equal(p.canConfirm, false);
  p.draw(ui);
  assert.equal(p.handle(key("f3")).type, "ignored");
  p.destroy();
  assert.throws(() => p.setReviewEnabled(true), /closed/);
  assert.throws(() => p.reviewing, /closed/);
});

test("review consumes Escape before modal dismissal and leaves Tab to Focus", async t => {
  const ui = await screen(t), focus = new Focus();
  const p = ui.picker(["a", "b"], { multiple: true });
  p.setReviewEnabled(true);
  p.setChecked(1);
  let dismissed = 0, activated = 0;
  const draw = () => ui.draw(modal({ id: "dialog", onDismiss() { dismissed++; } },
    view(p, { id: "items", height: 5, onActivate() { activated++; } }),
    button("Back", { id: "back" })), { focus });
  draw();
  focus.dispatch(key("f3"));
  focus.dispatch(key("enter"));
  assert.equal(activated, 0);
  draw();
  focus.dispatch(key("tab"));
  assert.equal(focus.id, "back");
  focus.dispatch(key("tab", { shift: true }));
  assert.equal(focus.id, "items");
  assert.equal(p.reviewing, true);
  focus.dispatch(key("escape"));
  assert.equal(p.reviewing, false);
  assert.equal(dismissed, 0);
  draw();
  focus.dispatch(key("enter"));
  assert.equal(activated, 1);
  focus.dispatch(key("f3"));
  draw();
  const { x, y } = focus.bounds("items");
  const press = click(x + 2, y + 1);
  focus.dispatch(press);
  assert.equal(p.checkedCount, 0);
  assert.equal(focus.capturedId, "items");
  focus.dispatch(key("escape"));
  assert.equal(p.reviewing, false);
  assert.equal(focus.capturedId, undefined);
  assert.equal(dismissed, 0);
  draw();
  focus.dispatch({ ...press, kind: "release" });
  assert.equal(p.checkedCount, 0);
  focus.dispatch(key("escape"));
  assert.equal(dismissed, 1);
});

test("single and legacy pickers keep their original keyboard behavior without review", async t => {
  const single = (await screen(t)).picker(["a"]);
  assert.equal(single.reviewing, false);
  assert.throws(() => single.setReviewEnabled(true), /multiple/);
  const instantiate = WebAssembly.instantiate;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports } = await instantiate(...args);
    return { exports: { ...exports, tidal_picker_reviewing: undefined, tidal_picker_set_review_enabled: undefined } };
  });
  const ui = await screen(t), p = ui.picker(["a", "b"], { multiple: true });
  assert.equal(p.reviewing, false);
  p.setReviewEnabled(false);
  assert.throws(() => p.setReviewEnabled(true), /review requires a matching tidal.wasm/);
  p.draw(ui);
  p.handle(key("f2"));
  assert.deepEqual(p.handle(key("enter")), { type: "confirmed", indices: [0] });
});
