import assert from "node:assert/strict";
import test from "node:test";
import { Tidal, DiffView, Focus, button, column, view, themes } from "tidal-kit";

const patch = "--- a/old\n+++ b/海\0name\n@@ -10,2 +20,2 @@\n before\n-old\n+\uFEFFnew\0海\n" +
  "\\ No newline at end of file\n@@ -30 +40 @@\n-another\n+Kelvin\n";
const key = (code, text) => ({ type: "key", code, text });
const click = (x, y) => ({ type: "mouse", kind: "press", button: "left", x, y });

async function screen(t) {
  const ui = await Tidal.create(80, 10);
  t.after(() => ui.destroy());
  return ui;
}

test("rows copy raw labels, byte-counted text and source positions independently of navigation", async t => {
  const ui = await screen(t), diff = ui.diffView(patch);
  assert.ok(diff instanceof DiffView);
  const start = diff.info;
  assert.deepEqual(start, { files: 1, hunks: 2, additions: 2, deletions: 2,
    rows: 8, selected: 0, hunk: 0, split: false, offset: 0 });
  assert.ok(Object.isFrozen(start));
  assert.deepEqual(diff.selectedRow, diff.row(0));
  for (const [index, kind, text, oldLine, newLine] of [
    [0, "header", "@@ -10,2 +20,2 @@", null, null],
    [1, "context", "before", 10, 20],
    [2, "removed", "old", 11, null],
    [3, "added", "\uFEFFnew\0海", null, 21],
    [4, "note", "\\ No newline at end of file", null, null],
  ]) {
    const row = diff.row(index);
    assert.deepEqual(row, { index, kind, text, path: "b/海\0name", hunk: 0, oldLine, newLine });
    assert.ok(Object.isFrozen(row));
  }
  assert.deepEqual(diff.info, start);
  assert.equal(diff.selectRow(3), true);
  const added = diff.selectedRow;
  for (const index of [-1, 0.5, NaN, 8, 0xffffffff, 2 ** 32 + 1]) {
    assert.equal(diff.row(index), null);
    assert.equal(diff.selectRow(index), false);
  }
  assert.deepEqual(diff.selectedRow, added);
  assert.equal(diff.selectRow(7), true);
  assert.equal(diff.selectedRow.hunk, 1);
  assert.equal(start.selected, 0);
  diff.destroy();
  diff.destroy();
  assert.equal(added.text, "\uFEFFnew\0海");
  assert.equal(added.newLine, 21);
  assert.throws(() => diff.row(3), /closed/);
});

test("search wraps over source text, not headers or notes, and handles navigation in Zig", async t => {
  const ui = await screen(t), diff = ui.diffView(patch);
  assert.equal(diff.find("KELVIN"), true);
  assert.equal(diff.info.selected, 7);
  assert.equal(diff.find("new\0海"), true);
  assert.equal(diff.info.selected, 3);
  diff.draw(ui);
  const highlight = ui.render();
  assert.ok(highlight.length);
  diff.clearMatch();
  diff.draw(ui);
  assert.ok(ui.render().length);
  assert.equal(diff.find("newline"), false);
  assert.equal(diff.find("@@"), false);
  assert.equal(diff.find(""), false);
  assert.equal(diff.info.selected, 3);
  assert.equal(diff.find("e", true), true);
  assert.equal(diff.info.selected, 1);
  assert.equal(diff.handle(key("char", "n")), true);
  assert.equal(diff.info.hunk, 1);
  assert.equal(diff.handle(key("char", "p")), true);
  assert.equal(diff.info.hunk, 0);
  assert.equal(diff.handle(key("end")), true);
  assert.equal(diff.handle(key("end")), false);
  assert.equal(diff.info.selected, 7);
  assert.equal(diff.handle({ ...key("home"), ctrl: true }), false);
  assert.equal(diff.handle({ type: "paste", text: "g" }), false);
  assert.throws(() => diff.handle(key("unknown")), /event/);
  assert.throws(() => diff.find("x", 1), TypeError);
  assert.throws(() => diff.find("\udc00"), /Unicode/);
  assert.equal(diff.info.selected, 7);
});

test("extending a previous miss clears a later highlight without moving the selected row", async t => {
  const ui = await screen(t), diff = ui.diffView(patch);
  assert.equal(diff.find("new\0海岸"), false);
  assert.equal(diff.find("new\0海", true), true);
  diff.draw(ui);
  ui.render();
  const before = diff.info;
  assert.throws(() => diff.find("new\0海岸\ud800"), /Unicode/);
  diff.draw(ui);
  assert.equal(ui.render().length, 0);
  assert.equal(diff.find("new\0海岸線"), false);
  diff.draw(ui);
  assert.ok(ui.render().length);
  assert.deepEqual(diff.info, before);
  assert.equal(diff.find("KELVIN"), true);
  assert.equal(diff.selectedRow.text, "Kelvin");
});

test("both painters use local clips and absolute hits, including split pairs and the Dusk overview", async t => {
  const ui = await screen(t), diff = ui.diffView(patch);
  const region = ui.region({ x: 2, width: 76 }).region({ x: 1, y: 1, width: 73 });
  ui.fill(0, 0, 80, 10, ".");
  assert.equal(diff.selectAt(6, 5), false);
  diff.setSplit(true);
  diff.draw(region, { x: 1, y: 1, width: 200, height: 6, theme: { ...themes.paper, bg: 0x123456 } });
  assert.equal(diff.info.split, true);
  assert.equal(ui.cellAt(3, 2).text, ".");
  assert.equal(ui.cellAt(76, 2).text, ".");
  assert.equal(ui.cellAt(5, 8).text, ".");
  assert.equal(ui.cellAt(6, 4).bg, 0x123456);
  assert.equal(diff.handle(click(68, 5)), false);
  assert.equal(diff.info.selected, 0);
  assert.equal(diff.selectAt(68, 5), true);
  assert.equal(diff.selectedRow.kind, "added");
  assert.equal(diff.selectAt(39, 5), false);
  assert.equal(diff.selectAt(6, 5), true);
  assert.equal(diff.selectedRow.kind, "removed");
  for (const x of [3, 76, -1, 5.5, 2 ** 32 + 5]) assert.equal(diff.selectAt(x, 5), false);
  diff.draw(region, { x: 2, theme: "dusk" });
  assert.equal(diff.info.split, false);
  diff.draw(ui, { theme: "dusk" });
  assert.equal(diff.info.split, true);
  const overview = ui.snapshot().split("\n")[0].lastIndexOf("█");
  assert.ok(overview > 0);
  assert.equal(diff.selectAt(overview + 1, 0), true); // 海 occupies two cells.
  assert.equal(diff.info.hunk, 1);
  ui.resize(71, 10);
  ui.resize(80, 10);
  assert.equal(diff.selectAt(68, 3), false);
  diff.draw(ui);
  assert.equal(diff.selectAt(68, 3), true);
  diff.setSplit(false);
  diff.draw(ui);
  assert.equal(diff.info.split, false);
});

test("composed clicks activate the correct side and ignore misses, empty views and stale frames", async t => {
  const ui = await screen(t), diff = ui.diffView(patch), focus = new Focus(), seen = [];
  diff.setSplit(true);
  const draw = painter => ui.draw(view(painter, { id: "patch", onActivate() {
    seen.push(painter.selectedRow?.index);
  } }), { focus });
  draw(diff);
  focus.dispatch(click(60, 3));
  focus.dispatch(click(39, 3));
  focus.dispatch(click(2, 3));
  focus.dispatch(key("enter"));
  assert.deepEqual(seen, [3, 2, 2]);
  ui.resize(70, 8);
  focus.dispatch(click(3, 2));
  focus.dispatch(key("enter"));
  assert.deepEqual(seen, [3, 2, 2]);
  draw(diff);
  focus.dispatch(click(3, 2));
  assert.deepEqual(seen, [3, 2, 2, 1]);
  const empty = ui.diffView("");
  assert.equal(empty.info.hunk, null);
  assert.equal(empty.selectedRow, null);
  draw(empty);
  focus.dispatch(key("enter"));
  focus.dispatch(click(3, 2));
  assert.deepEqual(seen, [3, 2, 2, 1]);
});

test("Enter and Space wait for the selected diff row to be drawn, including after refocus", async t => {
  const ui = await screen(t), diff = ui.diffView(patch), focus = new Focus(), seen = [];
  const draw = () => ui.draw(column({},
    view(diff, { id: "patch", height: 3, onActivate() { seen.push(diff.selectedRow.index); } }),
    button("Other", { id: "other" })), { focus });
  draw();
  const enter = () => focus.dispatch(key("enter"));
  focus.dispatch(key("end"));
  assert.equal(diff.selectedRow.index, 7);
  assert.doesNotMatch(ui.snapshot(), /Kelvin/);
  assert.equal(enter(), true);
  assert.equal(focus.dispatch(key("char", " ")), true);
  assert.deepEqual(seen, []);
  draw();
  enter();
  assert.deepEqual(seen, [7]);
  focus.dispatch(key("tab"));
  assert.equal(focus.id, "other");
  assert.equal(diff.find("before"), true);
  assert.equal(diff.selectedRow.index, 1);
  focus.focus("patch");
  enter();
  assert.deepEqual(seen, [7]);
  draw();
  enter();
  diff.selectRow(2);
  enter();
  assert.deepEqual(seen, [7, 1]);
  draw();
  enter();
  assert.deepEqual(seen, [7, 1, 2]);
});

test("invalid input and old modules fail only at the requested operation", async t => {
  const ui = await screen(t);
  assert.throws(() => new DiffView(), /ui.diffView/);
  assert.throws(() => ui.diffView(null), TypeError);
  assert.throws(() => ui.diffView("\ud800"), /Unicode/);
  assert.throws(() => ui.diffView("海".repeat(2800000)), /8 MiB/);
  assert.throws(() => ui.diffView("@@ -1 +1 @@\n-old\n"), /unified patch/);
  const diff = ui.diffView(patch);
  assert.throws(() => diff.setSplit(1), TypeError);
  assert.throws(() => diff.draw(ui, { theme: "light" }), TypeError);
  assert.throws(() => diff.draw(ui, { theme: { fg: -1 } }), /color/);
  assert.throws(() => diff.draw(ui, { width: -1 }), /width/);
  const instantiate = WebAssembly.instantiate;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports } = await instantiate(...args);
    return { exports: { ...exports, tidal_diff_get_row: undefined } };
  });
  const other = await screen(t);
  assert.throws(() => other.diffView(patch), /DiffView requires a matching tidal.wasm/);
  assert.equal(other.measure("海"), 2);
});

test("owned patches survive scratch reuse and release once even when a getter destroys the view", async t => {
  const instantiate = WebAssembly.instantiate, calls = [];
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports } = await instantiate(...args);
    const wasm = { ...exports };
    for (const name of ["tidal_diff_destroy", "tidal_destroy"]) {
      wasm[name] = ptr => { calls.push(name); exports[name](ptr); };
    }
    return { exports: wasm };
  });
  const ui = await screen(t), other = await screen(t);
  const diff = ui.diffView(patch);
  diff.draw(ui);
  assert.throws(() => diff.draw(other.region({})), /original screen/);
  assert.equal(diff.selectAt(2, 3), false);
  const long = "z".repeat(1 << 20);
  const large = ui.diffView("@@ -0,0 +1 @@\n+" + long);
  assert.equal(large.find(long), true);
  assert.equal(large.selectedRow.text, long);
  large.draw(ui);
  assert.ok(large.handle(key("right")));
  assert.ok(large.info.offset > 0);
  large.selectRow(1);
  assert.equal(large.info.offset, 0);
  assert.deepEqual(diff.row(3).text, "\uFEFFnew\0海");
  assert.throws(() => diff.draw(ui, { get x() { diff.destroy(); return 0; } }), /closed/);
  diff.destroy();
  assert.throws(() => large.handle({ type: "key", get code() { ui.destroy(); return "up"; } }), /closed/);
  assert.throws(() => large.info, /closed/);
  assert.throws(() => large.selectAt(1, 1), /closed/);
  assert.deepEqual(calls, ["tidal_diff_destroy", "tidal_diff_destroy", "tidal_destroy"]);
});

test("a pointer-only release cannot commit a stale row after a resize", async t => {
  const ui = await screen(t), focus = new Focus(), diff = ui.diffView(patch), seen = [];
  const draw = () => ui.draw(view(diff, { id: "changes", pointerOnly: true, activateOn: "release",
    onActivate() { seen.push(diff.info.selected); } }), { focus });
  const down = click(2, 3), up = { ...down, kind: "release" };
  draw();
  focus.dispatch(down);
  assert.equal(diff.info.selected, 2);
  ui.resize(72, 8);
  draw();
  focus.dispatch(up);
  assert.deepEqual(seen, []);
  focus.dispatch(down);
  focus.dispatch(up);
  assert.deepEqual(seen, [2]);
});
