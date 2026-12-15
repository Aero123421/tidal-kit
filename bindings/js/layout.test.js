import test from "node:test";
import assert from "node:assert/strict";
import { Tidal, Focus, Viewport, button, column, row, grid, virtualList,
  stack, modal, text, view, Attr, box } from "./index.js";

const key = (code, more = {}) => ({ type: "key", code, ...more });
const click = (x,y) => ({ type: "mouse", x,y, kind: "press", button: "left" });
async function screen(t, w = 32, h = 9) {
  const ui = await Tidal.create(w, h);
  t.after(() => ui.destroy());
  return ui;
}

test("arrange keeps absolute track slots across resizes and shrinks gaps first", async t => {
  const ui = await screen(t, 1, 1);
  ui.render();
  const tracks = [{ min: 12, max: 16, priority: 1 }, { min: 24 }, { min: 10, max: 10, priority: 2 }];
  const columns = width => ui.arrange({ x: 3, y: 5, width, height: 8 }, "columns", 2, tracks);
  const hidden = { x: 0, y: 0, width: 0, height: 0 };
  const wide = columns(66);
  assert.deepEqual(columns(35), {
    rects: [hidden, { x: 3, y: 5, width: 24, height: 8 }, { x: 28, y: 5, width: 10, height: 8 }],
    fits: true, shown: 2, gap: 1, spare: 0,
  });
  assert.deepEqual(columns(33), {
    rects: [hidden, { x: 3, y: 5, width: 33, height: 8 }, hidden],
    fits: true, shown: 1, gap: 0, spare: 0,
  });
  assert.deepEqual(columns(23), {
    rects: [hidden, hidden, hidden], fits: false, shown: 0, gap: 0, spare: 23,
  });
  assert.deepEqual(wide, {
    rects: [{ x: 3, y: 5, width: 16, height: 8 }, { x: 21, y: 5, width: 36, height: 8 },
      { x: 59, y: 5, width: 10, height: 8 }],
    fits: true, shown: 3, gap: 2, spare: 0,
  });
  assert.equal(ui.render().length, 0);
});

test("arrange accepts regions, shares extra rows by weight and reports unused cells", async t => {
  const ui = await screen(t, 8, 12);
  const pane = ui.region({ x: 2, y: 3 });
  const layout = ui.arrange(pane, "rows", 1, [{ weight: 2 }, {
    get weight() { ui.measure("x".repeat(2048)); return 0; },
  }]);
  assert.deepEqual(layout.rects, [
    { x: 2, y: 3, width: 6, height: 5 }, { x: 2, y: 9, width: 6, height: 3 },
  ]);
  assert.equal(ui.arrange(pane, "rows", 1, [{ max: 2 }, { max: 3 }]).spare, 3);
  const empty = ui.arrange(ui.region({ width: 0 }), "rows", 1, [{}]);
  assert.equal(empty.fits, false);
  assert.equal(empty.spare, 12);
  const full = ui.arrange({ x: 8128, y: 8191, width: 64, height: 1 }, "columns", 8192,
    Array(64).fill({ min: 0, weight: 65535, priority: 255 }));
  assert.equal(full.shown, 64);
  assert.deepEqual(full.rects[63], { x: 8191, y: 8191, width: 1, height: 1 });
});

test("arrange rejects invalid requests before coercion and checks lifetime after getters", async t => {
  const ui = await screen(t);
  const bounds = ui.region();
  const arrange = tracks => ui.arrange(bounds, "columns", 1, tracks);
  for (const invalid of [null, {}, [null], [1], [[]], Array(1)])
    assert.throws(() => arrange(invalid), TypeError);
  for (const invalid of [[], Array(65).fill({}), [{ min: 3, max: 2 }], [{ min: 8193 }], [{ max: -1 }],
    [{ priority: 256 }], [{ weight: 65536 }], [{ weight: 1.5 }], [{ min: "1" }], [{ max: null }]])
    assert.throws(() => arrange(invalid), RangeError);
  assert.throws(() => ui.arrange(bounds, "column", 0, [{}]), RangeError);
  assert.throws(() => ui.arrange(bounds, "rows", 8193, [{}]), RangeError);
  assert.throws(() => ui.arrange({ x: 1, y: 0, width: 8192, height: 1 }, "rows", 0, [{}]), RangeError);
  assert.throws(() => arrange([{ get min() { ui.destroy(); return 1; } }]), /closed/);
});

test("older Wasm modules allow ordinary drawing without arrange", async t => {
  const instantiate = WebAssembly.instantiate;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports } = await instantiate(...args);
    return { exports: { ...exports, tidal_arrange: undefined } };
  });
  const ui = await screen(t);
  assert.throws(() => ui.arrange(ui.region(), "rows", 0, [{}]), /matching/);
  assert.equal(ui.text(0, 0, "ok"), 2);
});

test("grid responds to constrained bounds, distributes exact cells, and inspect does not render", async t => {
  const ui = await screen(t);
  ui.render();
  const tree = grid({ minColumnWidth: 5, columns: 3, gap: 1, rowHeight: 2 },
    text("1"), text("2"), text("3"), text("4"), text("5"), text("6"));
  const boxes = width => ui.inspect(tree, { width, x: 5, y: 2 })
    .slice(1).map(r => [r.x, r.y, r.width, r.height]);
  assert.deepEqual(boxes(18), [[5,2,5,2],[11,2,5,2],[17,2,6,2],[5,5,5,2],[11,5,5,2],[17,5,6,2]]);
  assert.deepEqual(boxes(12), [[5,2,5,2],[11,2,6,2],[5,5,5,2],[11,5,6,2],[5,8,5,1],[11,8,6,1]]);
  assert.deepEqual(boxes(2), [[5,2,2,2],[5,5,2,2],[5,8,2,1]]);
  assert.equal(ui.render().length, 0);
  assert.throws(() => ui.draw(grid({ columns: 0 })), RangeError);
  assert.throws(() => ui.draw(grid({ minColumnWidth: 0 })), RangeError);
  assert.throws(() => ui.draw(grid({ rowHeight: 0 }, text("x"))), RangeError);
});

test("wrapping flex respects basis, text width, gap and opposite-axis clipping", async t => {
  const ui = await screen(t, 12, 6);
  const nodes = ui.inspect(row({ wrap: true, gap: 1, lineGap: 1, lineSize: 2 },
    text("東海"), text("a", { basis: 3, flex: 1 }), text("b", { basis: 3, flex: 2 }),
    text("c", { basis: 2, flex: 1 })));
  assert.deepEqual(nodes.slice(1).map(n => [n.x, n.y, n.width, n.height]),
    [[0,0,4,2],[5,0,3,2],[9,0,3,2],[0,3,12,2]]);
  const vertical = ui.inspect(column({ wrap: true, gap: 1, lineSize: 8 },
    text("a", { height: 4 }), text("b", { height: 2 })));
  assert.deepEqual(vertical.slice(1).map(n => [n.x,n.width]), [[0,8],[9,3]]);
  const centered = ui.inspect(row({ justify: "center", alignItems: "end" },
    text("AB", { height: 1 })));
  assert.deepEqual([centered[1].x, centered[1].y], [5,5]);
});

test("modal traps keyboard and pointer, skips disabled controls and restores focus", async t => {
  const ui = await screen(t);
  const fired = [], focus = new Focus();
  const act = id => button(id, { id, onActivate: () => fired.push(id) });
  const first = row({ height: 1, gap: 1 }, act("One"), button("Two", { id: "Two", disabled: true }), act("Three"));
  ui.draw(first, { focus });
  assert.equal(focus.id, "One");
  assert.equal(focus.dispatch(key("tab")), true);
  assert.equal(focus.id, "Three");
  const dialog = modal({ id: "help", width: 14, height: 5, onDismiss: () => fired.push("close") },
    act("OK"), act("Cancel"));
  ui.draw(stack({}, first, dialog), { focus });
  assert.equal(focus.modalId, "help");
  assert.equal(focus.id, "OK");
  focus.dispatch(click(1,0));
  assert.deepEqual(fired, []);
  assert.equal(focus.dispatch(key("tab", { shift: true })), true);
  assert.equal(focus.id, "Cancel");
  focus.dispatch(key("enter"));
  focus.dispatch(click(11,3));
  assert.equal(focus.id, "OK");
  assert.equal(focus.dispatch(key("escape")), true);
  assert.deepEqual(fired, ["Cancel", "OK", "close"]);
  ui.draw(first, { focus });
  assert.equal(focus.id, "Three");
  assert.equal(focus.dispatch(key("escape")), false);
  focus.dispatch(click(3,0));
  assert.equal(focus.id, "One");
  assert.equal(fired.at(-1), "One");
  assert.throws(() => ui.draw(row({}, act("x"), act("x")), { focus }), /unique/);
  ui.draw(first, { focus, width: 0 });
  assert.equal(focus.id, undefined);
});

test("nested dialog and single-control event delivery", async t => {
  const ui = await screen(t);
  const f = new Focus();
  const events = [];
  const input = text("input", { id: "query", focusable: true,
    onEvent(event) { events.push(event); return true; } });
  const yes = button("Yes", { id: "ok" });
  const parent = (...children) => modal({ id:"outer" }, input, yes, ...children);
  ui.draw(parent(), { focus:f });
  assert.ok(f.dispatch({ type:"paste", text:"q" }));
  assert.equal(events.length, 1);
  assert.ok(f.focus("ok"));
  ui.draw(parent(modal({id:"inner", height:3}, button("No", {id:"no"}))), { focus:f });
  assert.equal(f.id,"no");
  ui.draw(parent(), { focus:f });
  assert.equal(f.id,"ok");
});

test("million-row virtual list invokes only visible factories and clamps after deletion", async t => {
  const ui = await screen(t, 30, 6);
  const visible = [], viewport = new Viewport();
  const list = count => virtualList({ count, viewport }, (i, active, width) => {
    visible.push([i,active,width]);
    return text(String(i), { attrs: active ? Attr.bold : 0 });
  });
  ui.draw(list(1_000_000));
  assert.equal(visible.length, 6);
  assert.deepEqual(visible[0], [0,true,30]);
  assert.equal(viewport.handle(key("end")), true);
  assert.equal(viewport.first, 999994);
  visible.length = 0;
  ui.draw(list(1_000_000));
  assert.equal(visible.length, 6);
  assert.deepEqual(visible.at(-1), [999999,true,30]);
  ui.inspect(list(5));
  assert.equal(viewport.count, 1_000_000);
  assert.equal(viewport.first, 999994);
  viewport.handle(key("page_up"));
  assert.equal(viewport.selected, 999993);
  assert.equal(viewport.first, 999993);
  viewport.handle({ type:"mouse", kind:"press", button:"wheel_up" });
  assert.equal(viewport.selected, 999990);
  ui.draw(list(3));
  assert.equal(viewport.selected, 2);
  assert.equal(viewport.first, 0);
  ui.draw(list(0));
  assert.equal(viewport.selected, 0);
  assert.equal(viewport.first, 0);
});

test("virtual list placement retains neighboring rows and validates before mutation", () => {
  const v = new Viewport();
  const check = (index, row, expected) => {
    v.place(index, row);
    assert.deepEqual([v.selected, v.first], expected);
  };
  check(15, 0, [0, 0]);
  v.fit(30, 9);
  check(15, 4, [15, 11]);
  check(15, 100, [15, 7]);
  check(2, 4, [2, 0]);
  check(100, 0, [29, 21]);
  assert.throws(() => v.place(1, -1), RangeError);
  assert.throws(() => v.place(NaN, 1), RangeError);
  assert.deepEqual([v.selected, v.first], [29, 21]);
  v.fit(30, 0);
  check(29, 4, [29, 29]);
  v.fit(30, 99);
  check(10, 6, [10, 0]);
});

test("theme cascades, explicit props win, paint stays in supplied bounds", async t => {
  const ui = await screen(t);
  const control = await screen(t);
  const theme = { fg: 0xabc001, bg: 0x010203, accent: 0x0a0b0c };
  const node = box({}, text("X"), text("Y", { theme: { fg: 0xaabbcc } }),
    text("Z", { theme: { fg: 0x040506 }, fg: 0x778899 }));
  ui.draw(node, { theme, x: 2, y: 1, width: 10, height: 7 });
  control.panel(2,1,10,7,{fg:theme.accent,bg:theme.bg});
  control.text(3,2,"X",theme);
  control.text(3,3,"Y",{ fg:0xaabbcc,bg:theme.bg });
  control.text(3,4,"Z",{ fg:0x778899,bg:theme.bg });
  assert.deepEqual(ui.render(),control.render());
  assert.throws(() => ui.draw(node,{ theme: { fg: -1 } }), RangeError);
});

test("mode change invalidates, mono preserves attributes", async t => {
  const ui = await screen(t);
  ui.text(0, 0, "ABC", { attrs:Attr.bold });
  ui.render();
  assert.equal(ui.setMode("mono"), true);
  const decoder = new TextDecoder();
  const frame = decoder.decode(ui.render());
  assert.match(frame,/ABC/);
  assert.doesNotMatch(frame,/38;|48;/);
  assert.equal(ui.setMode("indexed"), true);
  assert.match(decoder.decode(ui.render()),/38;5;/);
  assert.throws(() => ui.setMode("invalid"), RangeError);
});

test("invalidating interactive virtual rows blocks old clicks and Enter until repaint", async t => {
  const ui = await screen(t);
  const focus = new Focus(), viewport = new Viewport();
  let rows = ["one", "two"];
  const actions = [];
  const draw = () => ui.draw(virtualList({ count: rows.length, viewport }, i =>
    button(rows[i], { id: rows[i], onActivate() { actions.push(rows[i]); } })), { focus });
  draw();
  // The new records have the same count and occupy the same cells.
  rows = ["three", "four"];
  focus.invalidate();
  assert.ok(focus.dispatch(click(1, 0)));
  assert.ok(focus.dispatch(key("enter")));
  assert.deepEqual(actions, []);
  draw();
  assert.ok(focus.dispatch(click(1, 1)));
  assert.deepEqual(actions, ["four"]);
});

const wheel = (x, y) => ({ ...click(x, y), button: "wheel_down" });

test("a focusable viewport selects the painted row before activation and limits wheel to its cells", async t => {
  const ui = await screen(t, 18, 7);
  const focus = new Focus(), viewport = new Viewport(), opened = [];
  const list = count => virtualList({
    id: "files", focusable: true, viewport, count,
    onEvent: e => viewport.handle(e), onActivate: () => opened.push(viewport.selected),
  }, i => text(String(i)));
  const draw = (count = 20) => ui.draw(column({}, text("Header"), list(count)), { focus });
  draw();
  assert.ok(focus.dispatch(click(17, 4)));
  assert.deepEqual(opened, [3]);
  assert.equal(focus.dispatch(wheel(1, 0)), false);
  assert.equal(viewport.handle(wheel(1, 0)), false);
  assert.equal(viewport.selected, 3);
  assert.ok(focus.dispatch(wheel(1, 4)));
  assert.equal(viewport.selected, 6);
  assert.ok(focus.dispatch(wheel(1, 4))); // repeat before paint
  assert.equal(viewport.selected, 9);
  viewport.place(17, 3);
  draw();
  ui.inspect(list(3), { height: 1 });
  assert.ok(focus.dispatch(click(0, 6)));
  assert.equal(viewport.selected, 19);
  draw(2);
  assert.ok(focus.dispatch(click(1, 3))); // blank below the final row
  assert.deepEqual(opened, [3, 19]);
  draw(0);
  assert.ok(focus.dispatch(click(2, 1)));
  assert.ok(focus.dispatch(key("enter")));
  assert.deepEqual(opened, [3, 19]);
});

test("pointer-only lists preserve keyboard focus, respect child ownership and use absolute cell hits", async t => {
  const ui = await screen(t);
  const focus = new Focus(), viewport = new Viewport(), calls = [];
  const pane = ui.region({ x: 2, y: 2, width: 15, height: 6 });
  const tree = column({}, button("Filter", { id: "query", onActivate: () => calls.push("query") }),
    stack({}, virtualList({ count: 1e6, viewport, pointer: true, id: "rows" }, i => row({},
      text(String(i), { flex: 1 }),
      button("Pin", { width: 4, id: "pin-" + i, onActivate: () => calls.push(i) }))),
    button("No", { x: 2, width: 3, height: 1, disabled: true })));
  pane.draw(tree, { focus });
  assert.equal(focus.focus("rows"), false);
  assert.deepEqual(focus.bounds("rows"), { x: 2, y: 3, width: 15, height: 5 });
  assert.equal(focus.hit(12, 6), "rows");
  assert.equal(focus.dispatch(click(1, 6)), false);
  assert.ok(focus.dispatch(click(12, 6)));
  assert.equal(viewport.selected, 3);
  assert.equal(focus.id, "query");
  assert.ok(focus.dispatch(key("enter")));
  assert.ok(focus.dispatch(click(5, 3)));
  assert.equal(viewport.selected, 3);
  assert.equal(viewport.handle(wheel(5, 3)), false);
  assert.equal(viewport.handle(wheel(13, 5)), false);
  assert.ok(focus.dispatch(click(13, 5)));
  assert.equal(focus.id, "pin-2");
  assert.equal(viewport.selected, 3);
  assert.deepEqual(calls, ["query", 2]);
  assert.ok(focus.dispatch(wheel(10, 4)));
  assert.equal(viewport.selected, 6);
  pane.draw(stack({}, tree, modal({ id: "dialog" })), { focus });
  assert.equal(viewport.handle(wheel(10, 4)), false);
  assert.ok(focus.dispatch(click(10, 4)));
  assert.equal(viewport.selected, 6);
});

test("a stale list press also blocks Enter until repaint, keyboard-only navigation still works", async t => {
  const ui = await screen(t, 20, 4);
  const focus = new Focus(), viewport = new Viewport(), opened = [];
  const draw = () => ui.draw(virtualList({
    count: 20, viewport, id: "files", focusable: true,
    onEvent: e => viewport.handle(e), onActivate: () => opened.push(viewport.selected),
  }, i => row({}, text(String(i), { flex: 1 }), button("X", { width: 2, id: "x" + i, onActivate: assert.fail }))),
  { focus });
  draw();
  assert.ok(focus.dispatch(key("end")));
  assert.ok(focus.dispatch(key("enter")));
  assert.deepEqual(opened, [19]);
  for (const [change, x] of [
    [() => viewport.place(9, 0), 1], [() => viewport.fit(20, 4), 19],
    [() => viewport.fit(20, 4), 1], [() => ui.resize(21, 4), 1],
  ]) {
    change();
    assert.ok(focus.dispatch(click(x, 2)));
    assert.ok(focus.dispatch(key("enter")));
    assert.deepEqual(opened, [19]);
    draw();
  }
  assert.ok(focus.dispatch(click(1, 2)));
  assert.deepEqual(opened, [19, 11]);
  ui.draw(text("gone"), { focus });
  assert.equal(viewport.handle(wheel(1, 2)), false);
});

test("a stale click on a picker blocks Enter without dropping edits or navigation", async t => {
  const ui = await screen(t, 20, 4);
  const focus = new Focus(), viewport = new Viewport(), events = [];
  const draw = () => ui.draw(column({},
    button("Filter", { id: "filter", onEvent: e => { events.push(e.code); } }),
    virtualList({ id: "results", count: 4, viewport, pointer: true }, i => text(String(i)))),
  { focus });
  draw();
  viewport.fit(4, 3); // same count, new query
  assert.ok(focus.dispatch(click(1, 2)));
  assert.ok(focus.dispatch(key("enter")));
  assert.equal(focus.dispatch(key("down")), false);
  focus.dispatch({ ...key("char"), text: "x" });
  assert.deepEqual(events, ["down", "char"]);
  assert.equal(focus.id, "filter");
  draw();
  assert.ok(focus.dispatch(click(1, 2)));
  assert.equal(viewport.selected, 1);
  focus.dispatch(key("enter"));
  assert.equal(events.at(-1), "enter");
});

test("pointer routing can be disabled for applications with custom list gestures", async t => {
  const ui = await screen(t);
  const focus = new Focus(), viewport = new Viewport();
  const draw = options => ui.draw(virtualList({ id: "list", count: 8, ...options }, i => text(String(i))), { focus });
  assert.throws(() => draw({ pointer: true }), /viewport/);
  assert.throws(() => draw({ pointer: 1, viewport }), /boolean/);
  assert.throws(() => draw({ id: undefined, pointer: true, viewport }), /unique/);
  draw({ focusable: true, viewport, pointer: false });
  assert.ok(focus.dispatch(click(1, 3)));
  assert.equal(viewport.selected, 0);
});

test("custom list gestures leave activation to the keyboard and respect covered rows", async t => {
  const ui = await screen(t, 12, 3), focus = new Focus(), viewport = new Viewport();
  const names = ["Alpha", "Beta", "Gamma"], opened = [], presses = [];
  const list = virtualList({
    id: "jobs", count: names.length, focusable: true, viewport, pointer: false,
    onEvent(e) {
      if (e.type === "mouse") presses.push(e.y);
      else return viewport.handle(e);
    },
    onActivate() { opened.push(names[viewport.selected]); },
  }, i => text(names[i]));
  const draw = (...layers) => ui.draw(stack({}, list, ...layers), { focus });
  draw(text("Loading…", { height: 1 }));
  assert.equal(focus.id, "jobs");
  assert.equal(viewport.activationIndex, null);
  assert.ok(focus.dispatch(key("enter")));
  assert.ok(focus.dispatch(key("char", { text: " " })));
  assert.ok(focus.dispatch(click(0, 2)));
  assert.deepEqual(presses, [2]);
  assert.equal(viewport.selected, 0);
  assert.deepEqual(opened, []);
  focus.dispatch(key("down"));
  assert.equal(viewport.activationIndex, 1);
  focus.dispatch(key("enter"));
  draw();
  focus.dispatch(click(1, 2));
  assert.deepEqual(presses, [2, 2]);
  focus.dispatch(wheel(1, 1));
  assert.equal(viewport.selected, 1);
  assert.deepEqual(opened, ["Beta"]);
  draw(modal({ id: "info" }, button("Close", { id: "close" })));
  assert.equal(viewport.activationIndex, null);
  draw();
  assert.equal(focus.id, "jobs");
  assert.equal(viewport.activationIndex, 1);
});

test("a viewport activates only after a successful draw in a nonempty clip", async t => {
  const ui = await screen(t, 12, 4), viewport = new Viewport();
  const items = (count, render = i => text(String(i))) => virtualList({ count, viewport }, render);
  const pane = ui.region({ x: 3, y: 1 });
  const max = 0x7fffffff;
  viewport.fit(max, 3);
  assert.equal(viewport.activationIndex, null);
  pane.draw(items(0));
  assert.equal(viewport.activationIndex, null);
  viewport.fit(max, 3);
  viewport.handle(key("end"));
  assert.equal(viewport.activationIndex, max - 1);
  const seen = [];
  pane.draw(items(max, i => {
    assert.equal(viewport.activationIndex, null); // still building the row
    seen.push(i);
    return text("row");
  }));
  assert.deepEqual(seen, [max - 3, max - 2, max - 1]);
  ui.inspect(items(1), { width: 0 });
  assert.equal(viewport.activationIndex, max - 1);
  for (const options of [{ width: 0 }, { height: 0 }, { x: 9 }, { y: 3 }]) {
    pane.draw(items(4), options);
    assert.equal(viewport.activationIndex, null);
    pane.draw(items(4));
    assert.equal(viewport.activationIndex, 3);
  }
  pane.draw(column({}, text("Title", { height: 3 }), items(4)));
  assert.equal(viewport.activationIndex, null);
  pane.draw(items(4));
  assert.throws(() => pane.draw(items(4, i => {
    if (i === 2) throw Error("bad row");
    return text("item");
  })), /bad row/);
  assert.equal(viewport.activationIndex, null);
  pane.draw(items(4));
  assert.throws(() => pane.draw(items(-1)), /count/);
  assert.equal(viewport.activationIndex, null);
  pane.draw(items(4));
  ui.resize(14, 4);
  assert.equal(viewport.activationIndex, null);
  ui.draw(items(4));
  assert.equal(viewport.activationIndex, 3);
  ui.destroy();
  assert.equal(viewport.activationIndex, null);
});

test("a stale press blocks activation through refits, edits and movement, only inside the last clip", async t => {
  const ui = await screen(t, 10, 4), viewport = new Viewport();
  const draw = () => ui.region({ x: 2, y: 1, width: 100 }).draw(
    virtualList({ count: 2, viewport }, i => text(String(i))));
  for (const size of [2, 0]) {
    draw();
    viewport.fit(size, viewport.rows);
    for (const e of [click(2, 0), click(1, 2), click(10, 1), click(2, 4),
      { ...click(3, 2), shift: true }, { ...click(2, 1), button: "right" }])
      assert.equal(viewport.handle(e), false);
    viewport.fit(2, viewport.rows);
    viewport.handle(key("down"));
    assert.equal(viewport.activationIndex, 1);
    viewport.fit(size, viewport.rows);
    assert.equal(viewport.handle(click(9, 3)), false);
    viewport.fit(3, viewport.rows);
    viewport.handle(key("home"));
    assert.equal(viewport.selected, 0);
    assert.equal(viewport.activationIndex, null);
    draw();
    assert.equal(viewport.activationIndex, 0);
  }
});

test("focused picks use painted rows across keyboard scrolling and retire blocked maps", async t => {
  const ui = await screen(t, 14, 4), focus = new Focus(), viewport = new Viewport();
  const items = virtualList({ id: "results", pointer: true, viewport, count: 50 }, i => text(String(i)));
  const draw = (...layers) => ui.draw(stack({}, items, ...layers), { focus });
  draw();
  viewport.handle(key("end"));
  assert.equal(viewport.activationIndex, 49);
  assert.equal(focus.dispatch(click(0, 1)), true);
  assert.equal(viewport.activationIndex, 1);
  draw();
  viewport.fit(50, 4);
  assert.equal(focus.dispatch(click(2, 2)), true);
  assert.equal(viewport.activationIndex, null);
  viewport.fit(1, 4);
  assert.equal(viewport.activationIndex, null);
  draw(button("Covered", { id: "cover", height: 4 }));
  assert.equal(viewport.activationIndex, null);
  draw(modal({ id: "dialog" }));
  assert.equal(viewport.activationIndex, null);
  draw();
  assert.equal(viewport.activationIndex, 0);
  ui.draw(text("gone"), { focus });
  assert.equal(viewport.activationIndex, null);
  draw();
  assert.throws(() => draw(view(() => { throw Error("failed overlay"); })), /failed overlay/);
  assert.equal(viewport.activationIndex, null);
  draw();
  focus.reset();
  assert.equal(viewport.activationIndex, null);
});

test("tiles round uneven cells into an absolute grid with gutters and a ragged last row", async t => {
  const ui = await screen(t);
  const area = ui.region({ x: 5, y: 1, width: 18, height: 8 });
  const opts = { minWidth: 5, minHeight: 3, gapX: 1, gapY: 1, first: 5 };
  const p = ui.tiles(area, 11, opts);
  assert.deepEqual(p.area, { x: 5, y: 1, width: 18, height: 8 });
  assert.deepEqual([p.count, p.columns, p.rows, p.gapX, p.gapY, p.first, p.end], [11, 3, 2, 1, 1, 3, 9]);
  assert.deepEqual(p.rect(3), { x: 5, y: 1, width: 5, height: 3 });
  assert.deepEqual(p.rect(8), { x: 17, y: 5, width: 6, height: 4 });
  assert.equal(p.rect(2), null);
  assert.equal(p.rect(9), null);
  const last = ui.tiles(area, 11, { ...opts, reveal: 10 });
  assert.deepEqual([last.first, last.end], [6, 11]);
  assert.equal(ui.tiles(area, 11, { ...opts, first: 10, reveal: 2 }).first, 0);
  // Cross-check every hit, including both gaps, the unused slot and margins.
  const painted = new Map();
  for (let i = last.first; i < last.end; i++) {
    const rect = last.rect(i);
    for (let y = rect.y; y < rect.y + rect.height; y++)
      for (let x = rect.x; x < rect.x + rect.width; x++) painted.set(y * ui.width + x, i);
  }
  for (let y = 0; y < ui.height; y++)
    for (let x = 0; x < ui.width; x++) assert.equal(last.hit(x, y), painted.get(y * ui.width + x) ?? null);
  assert.equal(p.hit(5, 1), 3);
  for (const [index, code, to] of [[0, "left", null], [2, "right", null], [6, "up", 3],
    [0, "page_down", 6], [10, "page_up", 4], [8, "down", 10], [8, "page_down", 10],
    [0, "end", 10], [10, "home", 0], [1, "right", 2], [1, "left", 0],
    [10, "end", null], [11, "home", null], [0, "enter", null]])
    assert.equal(p.step(index, code), to, index + " " + code);
});

test("tiles keep capacity for empty data, shrink into tiny areas and navigate full u32 counts", async t => {
  const ui = await screen(t);
  const opts = { minWidth: 1, minHeight: 1 };
  const area = { x: 8188, y: 8190, width: 4, height: 2 };
  const empty = ui.tiles(area, 0, { ...opts, maxColumns: 2, maxRows: 1 });
  assert.deepEqual([empty.columns, empty.rows, empty.first, empty.end], [2, 1, 0, 0]);
  assert.equal(empty.rect(0), null);
  assert.equal(empty.hit(area.x, area.y), null);
  assert.equal(empty.step(0, "right"), null);
  for (const dim of ["width", "height"]) {
    const hidden = ui.tiles({ ...area, [dim]: 0 }, 10, opts);
    assert.deepEqual([hidden.columns, hidden.rows, hidden.first, hidden.end], [0, 0, 0, 0]);
    assert.equal(hidden.step(0, "end"), null);
  }
  const one = ui.tiles(area, 11, { minWidth: 99, minHeight: 20, gapX: 8192, reveal: 40 });
  assert.deepEqual(one.rect(10), area);
  const max = 0xffffffff;
  const p = ui.tiles(area, max, { ...opts, first: max });
  assert.deepEqual([p.first, p.end, p.hit(8190, 8191), p.hit(8191, 8191)], [max - 7, max, max - 1, null]);
  assert.equal(p.step(0, "end"), max - 1);
  assert.equal(p.step(max - 4, "down"), max - 1);
  assert.deepEqual(p.rect(max - 1), { x: 8190, y: 8191, width: 1, height: 1 });
  assert.equal(p.rect(-2), null);
  assert.equal(p.hit(8190 + 2 ** 32, 8191), null);
  assert.equal(p.step(0.5, "end"), null);
});

test("tile snapshots validate inputs and survive reentry, scratch reuse and resize until disposal", async t => {
  const ui = await screen(t);
  const area = { x: 3, y: 4, width: 10, height: 3 };
  const opts = { minWidth: 4, minHeight: 2 };
  for (const bad of [{ minWidth: 0 }, { minHeight: -1 }, { first: 1.1 }, { gapX: 8193 },
    { maxRows: 1.5 }, { reveal: 2 ** 32 }]) assert.throws(() => ui.tiles(area, 1, { ...opts, ...bad }), RangeError);
  assert.throws(() => ui.tiles(area, 2 ** 32, opts), RangeError);
  assert.throws(() => ui.tiles({ ...area, x: 8190 }, 1, opts), RangeError);
  const p = ui.tiles(area, 8, { ...opts, get first() { return ui.tiles(area, 3, opts).end; } });
  assert.ok(Object.isFrozen(p) && Object.isFrozen(p.area));
  area.x = 1;
  p.rect(2).x = 100;
  ui.measure("x".repeat(240000));
  ui.resize(1, 1);
  assert.equal(p.area.x, 3);
  assert.equal(p.hit(3, 4), 2);
  assert.equal(p.rect(2).x, 3);
  assert.equal(p.step(2, "page_down"), 4);
  assert.throws(() => ui.tiles(area, 1, { ...opts, get gapY() { ui.destroy(); return 1; } }), /closed/);
  assert.throws(() => p.rect(2), /closed/);
  assert.throws(() => p.hit(3, 4), /closed/);
  assert.throws(() => p.step(2, "up"), /closed/);
});

test("a visible list cannot confirm a covered row or the remaining half of a wide label", async t => {
  const ui = await screen(t, 8, 3), focus = new Focus(), viewport = new Viewport(), opened = [];
  const items = virtualList({
    id: "results", viewport, count: 3, focusable: true,
    onEvent: e => viewport.handle(e), onActivate: () => opened.push(viewport.selected),
  }, i => i === 2 ? row({}, text("Composite")) : text(i ? "B" : "東", { align: "right" }));
  const draw = (...layers) => ui.draw(stack({}, items, ...layers), { focus });
  draw(button("Overlay", { id: "overlay", height: 1 }));
  assert.equal(focus.id, "results");
  assert.equal(viewport.activationIndex, null);
  assert.ok(focus.dispatch(key("enter")));
  draw(text("X", { x: 7, height: 1 }));
  assert.equal(viewport.activationIndex, null);
  assert.ok(focus.dispatch(click(1, 0)));
  assert.ok(focus.dispatch(key("enter")));
  assert.deepEqual(opened, []);
  focus.dispatch(key("down"));
  assert.equal(viewport.activationIndex, 1);
  focus.dispatch(key("enter"));
  focus.dispatch(key("down"));
  draw(button("Overlay", { id: "overlay", y: 2, height: 1 }));
  assert.equal(viewport.activationIndex, null);
  focus.dispatch(key("enter"));
  draw();
  assert.equal(viewport.activationIndex, 2);
  focus.dispatch(key("enter"));
  assert.deepEqual(opened, [1, 2]);
  viewport.select(0);
  ui.draw(items, { focus, width: 1 });
  assert.equal(viewport.activationIndex, null);
  focus.dispatch(key("enter"));
  ui.draw(items, { focus, width: 2 });
  focus.dispatch(key("enter"));
  assert.deepEqual(opened, [1, 2, 0]);
});

test("a button can own an entire virtual row but cannot confirm stale data before repaint", async t => {
  const ui = await screen(t, 12, 2), focus = new Focus(), viewport = new Viewport(), opened = [];
  const draw = () => ui.draw(virtualList({ id: "rows", viewport, pointer: true, count: 20 }, i =>
    button("Open", { id: "row-" + i, onActivate() { opened.push(i); } })), { focus });
  draw();
  assert.equal(viewport.activationIndex, 0);
  assert.equal(focus.id, "row-0");
  focus.dispatch(key("enter"));
  for (const change of [() => viewport.fit(20, 2), () => viewport.select(19), () => viewport.handle(key("end"))]) {
    change();
    assert.equal(focus.buttonCaption("row-0"), "hidden");
    assert.ok(focus.dispatch(key("enter")));
    assert.ok(focus.dispatch(key("char", { text: " " })));
    viewport.select(0);
    draw();
  }
  focus.dispatch(key("enter"));
  assert.deepEqual(opened, [0, 0]);
});

test("an empty keyboard-only virtual list ignores activation without intercepting navigation", async t => {
  const ui = await screen(t), focus = new Focus(), viewport = new Viewport();
  ui.draw(column({},
    virtualList({ id: "empty", count: 0, viewport, focusable: true, pointer: false, onActivate: assert.fail }, assert.fail),
    button("Continue", { id: "continue" })), { focus });
  assert.equal(focus.id, "empty");
  assert.ok(focus.dispatch(key("enter")));
  assert.ok(focus.dispatch(key("tab")));
  assert.equal(focus.id, "continue");
});

test("row factories and deferred painters cannot change the selection being drawn", async t => {
  const ui = await screen(t, 12, 3), viewport = new Viewport(), focus = new Focus(), opened = [];
  const list = render => virtualList({
    id: "jobs", count: 10, viewport, focusable: true,
    onActivate: () => opened.push(viewport.activationIndex),
  }, render);
  const row = (i, selected) => text((selected ? "*" : "-") + i);
  const draw = () => ui.draw(list(row), { focus });
  draw();
  for (const mutate of [
    () => viewport.select(9), () => viewport.place(2, 0), () => viewport.fit(1, 1),
    () => viewport.handle(key("down")), () => ui.draw(list(row)),
  ]) {
    assert.throws(() => ui.draw(list((i, selected) => {
      if (i === 1) mutate();
      return row(i, selected);
    }), { focus }), /Cannot change Viewport/);
    assert.deepEqual([viewport.first, viewport.selected, viewport.count, viewport.rows], [0, 0, 10, 3]);
    assert.equal(viewport.activationIndex, null);
    focus.dispatch(key("enter"));
    assert.deepEqual(opened, []);
    draw();
    assert.equal(viewport.activationIndex, 0);
  }
  assert.throws(() => ui.draw(list(() => view(() => viewport.select(9))), { focus }), /Cannot change Viewport/);
  assert.equal(viewport.activationIndex, null);
  viewport.select(9);
  draw();
  assert.match(ui.snapshot(), /\*9/);
  focus.dispatch(key("enter"));
  assert.deepEqual(opened, [9]);
});
