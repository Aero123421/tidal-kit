import test from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { Focus, Tidal, Viewport, button, column, modal, stack, text, view, virtualList } from "tidal-kit";
import { LineEditor } from "tidal-kit/line-editor";
import { decoder } from "./app.js";

const key = (code, props) => ({ type: "key", code, ...props });
const type = text => key("char", { text });
const paste = (text, truncated = false) => ({ type: "paste", text, truncated });
const enter = key("enter");
const field = (line, options) => view(line, { id: "filter", ...options });

async function setup(t) {
  const ui = await Tidal.create(40, 10);
  t.after(() => ui.destroy());
  return { ui, focus: new Focus(), line: new LineEditor() };
}

test("a pending tree validates edits without painting, fitting lists or changing the hit map", async t => {
  const { ui, focus, line } = await setup(t);
  const seen = [], list = new Viewport();
  let paints = 0, count = 100;
  const tree = () => column({},
    field(line, { height: 1, onEdit() { seen.push(line.value); focus.invalidate({ ui, tree }); },
      onSubmit() { seen.push("submit " + line.value); } }),
    view(() => { paints++; }, { height: 1 }),
    virtualList({ viewport: list, id: "items", count, pointer: true }, i => text("item " + i)),
  );
  ui.draw(tree(), { focus });
  const before = ui.snapshot();
  assert.equal(list.count, 100);
  assert.equal(paints, 1);
  count = 0;
  for (const event of [type("a"), paste("海"), type("e"), type("\u0301"), key("left"), type("!"),
      key("char", { text: "z", ctrl: true }), enter])
    assert.equal(focus.dispatch(event), true);
  assert.deepEqual(seen, ["a", "a海", "a海e", "a海é", "a海!é", "a海é", "submit a海é"]);
  assert.equal(list.count, 100);
  assert.equal(paints, 1);
  assert.equal(ui.snapshot(), before);
  assert.equal(focus.hit(0, 0), undefined);
  ui.draw(tree(), { focus });
  assert.equal(list.count, 0);
  assert.equal(paints, 2);
  assert.equal(focus.hit(0, 0), "filter");
});

test("native multiline editing includes Enter, paste and undo, without reading the whole document", async t => {
  const { ui, focus } = await setup(t);
  const area = ui.textArea({ maxBytes: 8 });
  const revisions = [];
  const tree = () => field(area, { onSubmit: assert.fail, onEdit() {
    revisions.push(area.revision);
    focus.invalidate({ ui, tree });
  } });
  ui.draw(tree(), { focus });
  Object.defineProperty(area, "value", { configurable: true, get: assert.fail });
  for (const event of [type("海"), enter, paste("note"), paste("!"), key("left")])
    assert.ok(focus.dispatch(event));
  assert.equal(area.canSubmit, false);
  assert.equal(revisions.length, 3);
  focus.dispatch(key("char", { text: "z", ctrl: true }));
  assert.equal(area.canSubmit, true);
  assert.deepEqual(revisions.slice(3), [revisions[1]]);
  delete area.value;
  assert.equal(area.value, "海\n");
  area.destroy();
  assert.doesNotThrow(() => focus.dispatch(type("x")));
});

test("pending edits require one exposed and enabled owner in the same dialog and screen", async t => {
  const { ui, focus, line } = await setup(t);
  const other = await Tidal.create(ui.width, ui.height);
  t.after(() => other.destroy());
  const wrong = new LineEditor();
  const onSubmit = () => assert.fail("unpainted submit");
  const item = () => field(line, { onSubmit });
  const cases = [
    () => field(line, { id: "replacement" }),
    () => column({}, item(), item()),
    () => field(wrong),
    () => column({ disabled: true }, item()),
    () => field(line, { focusable: false }),
    () => stack({}, item(), view(() => assert.fail("probe paint"))),
    () => stack({}, item(), button("hidden", { id: "top", disabled: true })),
    () => column({}, text("first", { height: 10 }), item()),
    () => modal({ id: "new" }, item()),
    () => stack({}, item(), modal({ id: "sheet", width: 0, height: 0 })),
    () => field(line, { onEvent: assert.fail }),
    () => virtualList({ count: 1, viewport: new Viewport(), pointer: true, id: "rows" }, item),
    () => { focus.invalidate(); return item(); },
  ];
  for (const tree of cases) {
    ui.draw(item(), { focus });
    focus.invalidate({ ui, tree });
    focus.dispatch(type("x"));
    focus.invalidate({ ui, tree: item });
    focus.dispatch(paste("y"));
    focus.dispatch(enter);
    assert.equal(line.value, "", String(tree));
    assert.equal(wrong.value, "");
  }
  ui.draw(item(), { focus });
  focus.invalidate({ ui: other, tree: item });
  focus.dispatch(type("x"));
  assert.equal(line.value, "");
  ui.draw(item(), { focus });
  focus.invalidate({ ui, tree: item });
  ui.resize(32, 7);
  focus.dispatch(type("x"));
  assert.equal(line.value, "");
});

test("an inset layout uses the painted clip, including partial occlusion and modal ancestry", async t => {
  const { ui, line, focus } = await setup(t);
  const pane = ui.region({ x: 5, y: 2, width: 20, height: 6 });
  const tree = (id, width) => modal({ id }, stack({}, field(line), text("x", { width, bg: 0x303030 })));
  for (const [id, width, expected] of [["main", 8, "x"], ["main", 18, "x"], ["sibling", 1, "x"]]) {
    pane.draw(tree("main", 1), { focus });
    focus.invalidate({ ui, tree: () => tree(id, width) });
    focus.dispatch(type("x"));
    assert.equal(line.value, expected);
  }
});

test("implicit activation, interceptors and an added submit callback cannot run on pending input", async t => {
  const { ui, focus, line } = await setup(t);
  for (const options of [{ onActivate: assert.fail }, { onEvent: assert.fail }, {}]) {
    const node = field(line, options);
    ui.draw(node, { focus });
    focus.invalidate({ ui, tree: () => field(line, { ...options, onSubmit: assert.fail }) });
    focus.dispatch(enter);
  }
  const tree = () => field(line, { onSubmit: assert.fail });
  ui.draw(tree(), { focus });
  focus.invalidate();
  focus.invalidate({ ui, tree });
  focus.dispatch(type("x"));
  assert.equal(line.value, "");
});

test("changing a document or selection discards a partial paste but accepts the next one", async t => {
  const { ui, focus, line } = await setup(t);
  const { instance } = await WebAssembly.instantiate(await readFile(new URL("./tidal.wasm", import.meta.url)));
  const input = decoder(instance.exports, e => focus.dispatch(e), 128);
  t.after(() => input.destroy());
  const start = Buffer.from("\x1b[200~!");
  const end = Buffer.from("\x1b[201~");
  for (const editor of [line, ui.textArea()]) {
    const draw = () => ui.draw(field(editor), { focus });
    editor.value = "saved";
    draw();
    input.feed(start);
    const old = editor.inputKey;
    editor.value = "other";
    assert.notEqual(editor.inputKey, old);
    draw();
    input.feed(end);
    assert.equal(editor.value, "other");
    const current = editor.inputKey;
    input.feed(start);
    if (editor === line) editor.select(0, 5);
    else editor.selectBytes(0, 5);
    input.feed(end);
    assert.equal(editor.value, "other");
    assert.equal(editor.selectedText, "other");
    input.feed(start);
    input.feed(end);
    assert.equal(editor.value, "!");
    assert.equal(editor.inputKey, current);
  }
});

test("pending custom editor opt-in requires a stable controller and document identity", async t => {
  const { ui, focus, line } = await setup(t);
  const controller = {
    get inputKey() { return line.inputKey; },
    draw(...args) { line.draw(...args); },
    handle(event) { return line.handle(event); },
  };
  const tree = () => field(controller);
  ui.draw(tree(), { focus });
  focus.invalidate({ ui, tree });
  focus.dispatch(type("a"));
  assert.equal(line.value, "a");
  line.value = "new";
  focus.dispatch(type("b"));
  assert.equal(line.value, "new");
  ui.draw(tree(), { focus });
  focus.invalidate({ ui, tree: () => field({ ...controller }) });
  focus.dispatch(type("c"));
  assert.equal(line.value, "new");
});

test("synchronous edit and submit callbacks report async mistakes", async t => {
  const { ui, focus, line } = await setup(t);
  for (const [callback, event] of [["onEdit", type("x")], ["onSubmit", enter]]) {
    const tree = () => field(line, { [callback]: async () => {} });
    ui.draw(tree(), { focus });
    focus.invalidate({ ui, tree });
    assert.throws(() => focus.dispatch(event), new RegExp(callback + " must be synchronous"));
  }
});
