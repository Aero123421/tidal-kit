import assert from "node:assert/strict";
import test from "node:test";
import {
  Attr, Focus, Tidal, Viewport, ViewRecorder, box, button, column, grid, modal, progress, row,
  spacer, stack, text, view, virtualList,
} from "tidal-kit";
import { LineEditor } from "tidal-kit/line-editor";

async function setup(t) {
  const ui = await Tidal.create(36, 9);
  t.after(() => ui.destroy());
  return { ui, focus: new Focus(), recorder: new ViewRecorder() };
}

function verifyHits(ui, focus, recorder) {
  for (let y = 0; y < ui.height; y++) for (let x = 0; x < ui.width; x++) {
    const i = recorder.hit(x, y);
    assert.equal(i === undefined ? undefined : recorder.records[i].id, focus.hit(x, y), `hit at ${x},${y}`);
  }
}

test("recorder snapshots absolute geometry, clipped static nodes and immutable semantic samples", async t => {
  const { ui, focus, recorder } = await setup(t);
  const system = ui.designSystem({ styles: { title: { fg: 0x123456, add: Attr.italic } } });
  const root = box({ system, title: "Settings", paddingX: 1 },
    text("Hello there", { width: 4 }), button("Save", { id: "save" }),
    button("Skip", { id: "skip", disabled: true }), button("Last", { id: "last" }));
  const pane = ui.region({ x: 3, y: 1, width: 15, height: 5 });
  pane.draw(root, { focus, recorder });
  const items = recorder.records;
  assert.equal(recorder.stats.generation, 1);
  assert.equal(recorder.stats.seen, 5);
  assert.equal(recorder.stats.controls, 3);
  assert.equal(recorder.stats.disabled, 1);
  assert.deepEqual(items[0].outer, { x: 3, y: 1, width: 15, height: 5 });
  assert.deepEqual(items[0].content, { x: 5, y: 2, width: 11, height: 3 });
  assert.equal(items[0].part, "title");
  assert.deepEqual(items[0].style, system.style("title"));
  assert.equal(items[1].textCells, 11);
  assert.equal(items[1].reason, "text");
  assert.equal(items[1].constraints.width, 4);
  assert.equal(items[2].caption, "full");
  assert.ok(items[2].focused);
  assert.deepEqual(items[2].outer, focus.bounds());
  assert.equal(recorder.find("last"), 4);
  assert.ok(items[4].hidden && items[4].clipped);
  assert.equal(items[4].style, undefined);
  assert.equal(recorder.parent(1), 0);
  assert.equal(recorder.firstChild(0), 1);
  assert.equal(recorder.nextSibling(1), 2);
  assert.equal(recorder.nextSibling(4), undefined);
  assert.equal(recorder.pick(3, 1), 0);
  assert.equal(recorder.pick(5, 4), 3);
  verifyHits(ui, focus, recorder);
  assert.throws(() => { items[1].outer.x = 100; }, TypeError);
  assert.throws(() => { items[1].style.fg = 0; }, TypeError);
  assert.throws(() => items.pop(), TypeError);
  ui.draw(text("Plain"), { recorder });
  assert.equal(recorder.stats.generation, 2);
  assert.equal(recorder.hit(5, 3), undefined);
  assert.equal(recorder.pick(0, 0), 0);
  assert.equal(items[2].id, "save");
  assert.ok(items[2].focused);
  recorder.reset();
  assert.deepEqual(recorder.records, []);
});

test("recorder mirrors Focus under overlaps, transparent children, unreadable buttons and disabled layers", async t => {
  const { ui, focus, recorder } = await setup(t);
  const root = stack({},
    column({ id: "parent", focusable: true },
      text("Owned"), progress(0.25), spacer()),
    button("Wide label", { id: "back", x: 2, y: 3, width: 12, height: 1 }),
    text("遮", { x: 4, y: 3, width: 4 }),
    button("保存", { id: "tiny", x: 20, y: 2, width: 1, height: 1 }),
    button("No", { id: "disabled", x: 7, y: 3, width: 3, height: 1, disabled: true }));
  ui.draw(root, { recorder, focus });
  verifyHits(ui, focus, recorder);
  assert.equal(recorder.hit(1, 0), recorder.find("parent"));
  assert.equal(recorder.hit(7, 3), undefined);
  for (const id of ["back", "tiny", "disabled"])
    assert.equal(recorder.records[recorder.find(id)].caption, focus.buttonCaption(id));
  assert.equal(recorder.records[recorder.find("back")].caption, "partial");
  assert.equal(recorder.records[recorder.find("tiny")].caption, "hidden");
  assert.equal(recorder.hit(20, 2), undefined);
  assert.equal(recorder.hit(0.5, 1), undefined);
  assert.equal(recorder.pick(-1, 1), undefined);
});

test("recorder distinguishes pointer capture from hits and suspended modal targets", async t => {
  const { ui, focus, recorder } = await setup(t);
  let activated = 0;
  const action = button("Confirm", { id: "save", activateOn: "release", onActivate() { activated++; } });
  const tree = open => stack({}, action, ...(open ? [modal({ id: "dialog", width: 15, height: 4 },
    button("Cancel", { id: "save" }))] : []));
  ui.draw(tree(false), { focus, recorder });
  focus.dispatch({ type: "mouse", kind: "press", button: "left", x: 0, y: 0 });
  ui.draw(tree(false), { focus, recorder });
  assert.ok(recorder.records[1].pressed && recorder.records[1].captured);
  focus.dispatch({ type: "mouse", kind: "move", button: "left", x: 40, y: 9 });
  ui.draw(tree(false), { focus, recorder });
  assert.ok(recorder.records[1].captured && !recorder.records[1].pressed);
  ui.draw(tree(true), { focus, recorder });
  assert.equal(recorder.find("save"), 3);
  assert.equal(recorder.records[3].scope, 2);
  assert.ok(recorder.records[1].blocked && recorder.records[3].focused);
  assert.equal(recorder.hit(0, 0), undefined);
  assert.equal(activated, 0);
  verifyHits(ui, focus, recorder);
  ui.draw(stack({}, action, modal({ id: "dialog", width: 0 }, text("No room"))), { focus, recorder });
  assert.ok(recorder.records[1].blocked && recorder.records[2].hidden);
  verifyHits(ui, focus, recorder);
});

test("recorder visits each virtual row and painter once and ignores inspect and omitted draws", async t => {
  const { ui, focus, recorder } = await setup(t);
  const viewport = new Viewport();
  let calls = 0, paints = 0;
  const root = column({},
    virtualList({ id: "rows", viewport, pointer: true, count: 1000, height: 3 }, index => {
      calls++;
      return text(String(index));
    }), view(() => { paints++; }, { height: 1 }));
  ui.draw(root, { focus, recorder });
  const items = recorder.records;
  assert.deepEqual([calls, paints], [3, 1]);
  assert.deepEqual(items[1].virtual, { first: 0, rows: 3, count: 1000, selected: 0 });
  verifyHits(ui, focus, recorder);
  assert.deepEqual(ui.inspect(root, { recorder, focus }), ui.inspect(root));
  assert.deepEqual([calls, paints], [9, 1]);
  ui.draw(text("Replacement"), { focus });
  assert.equal(recorder.records, items);
  assert.equal(recorder.hit(0, 0), 1);
  assert.equal(recorder.stats.generation, 1);
});

test("recorder explains grid reflow, collapsed padding and a missing panel interior", async t => {
  const { ui, recorder } = await setup(t);
  const root = grid({ gap: 1, minColumnWidth: 10 }, text("A"), text("B"), text("C"));
  ui.draw(root, { recorder, width: 21 });
  assert.equal(recorder.records[0].columns, 2);
  assert.equal(recorder.records[1].outer.y, recorder.records[2].outer.y);
  ui.draw(root, { recorder, width: 20 });
  assert.equal(recorder.records[0].columns, 1);
  assert.ok(recorder.records[1].outer.y < recorder.records[2].outer.y);
  ui.draw(row({ paddingX: 4 }, text("A")), { recorder, width: 8 });
  assert.equal(recorder.records[0].reason, "padding");
  assert.equal(recorder.records[1].reason, "padding");
  ui.draw(box({}, text("B")), { recorder, width: 2 });
  assert.equal(recorder.records[0].reason, "border");
  assert.equal(recorder.records[1].reason, "border");
});

test("recorder retains no application text or painter state, and samples no option getters", async t => {
  const { ui, recorder, focus } = await setup(t);
  const editor = new LineEditor({ value: "secret draft" });
  const field = view(editor, { id: "line", height: 1 });
  Object.defineProperty(field.options, "wrap", { get() { throw Error("unused getter"); } });
  const tree = column({}, text("secret label"), field, button("secret command", { id: "go" }));
  ui.draw(tree, { focus, recorder });
  const snapshot = structuredClone(recorder.records);
  assert.ok(!JSON.stringify(snapshot).includes("secret"));
  assert.ok(!JSON.stringify(recorder.stats).includes("secret"));
  ui.destroy();
  assert.equal(recorder.hit(1, 1), recorder.find("line"));
  assert.deepEqual(recorder.records, snapshot);
});

test("recorder fails closed on aborted or invalid draws and honors reset during a painter", async t => {
  const { ui, focus, recorder } = await setup(t);
  ui.draw(button("First", { id: "first" }), { focus, recorder });
  assert.throws(() => ui.draw(view(() => { throw Error("private failure"); }), { focus, recorder }), /private failure/);
  assert.ok(recorder.stats.failed && recorder.records.length === 0);
  assert.equal(recorder.hit(0, 0), undefined);
  assert.ok(!JSON.stringify(recorder.stats).includes("private"));
  assert.throws(() => ui.draw(text("A"), { recorder, width: -1 }), RangeError);
  assert.throws(() => ui.draw(text("A"), { recorder: {} }), TypeError);
  ui.draw(view(() => recorder.reset()), { recorder });
  assert.equal(recorder.records.length, 0);
  ui.draw(view(() => ui.destroy()), { recorder });
  assert.equal(recorder.records.length, 0);
  assert.ok(recorder.stats.failed);
});

test("only the clipped keyboard owner in the active scope reports suspended focus", async t => {
  const { ui, focus, recorder } = await setup(t);
  const tree = stack({},
    button("Back", { id: "cancel" }),
    modal({ id: "confirm", width: 32, height: 4 },
      button("Delete", { id: "delete", onActivate: assert.fail }),
      button("Cancel", { id: "cancel" })));
  const draw = () => ui.draw(tree, { focus, recorder });
  draw();
  assert.ok(focus.focus("cancel"));
  ui.resize(36, 3);
  draw();
  const prior = recorder.records;
  assert.equal(focus.id, undefined);
  assert.deepEqual(prior.filter(r => r.focusSuspended).map(r => r.index), [4]);
  assert.equal(prior[4].reason, "track");
  assert.ok(prior[4].hidden && !prior[4].focused);
  assert.ok(focus.dispatch({ type: "key", code: "enter", text: "" }));
  draw();
  assert.ok(recorder.records[4].focusSuspended);
  ui.resize(36, 4);
  draw();
  assert.equal(focus.id, "cancel");
  assert.ok(recorder.records[4].focused);
  assert.ok(!recorder.records.some(r => r.focusSuspended));
  assert.ok(prior[4].focusSuspended);
});
