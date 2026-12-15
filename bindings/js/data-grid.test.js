import { test } from "node:test";
import assert from "node:assert/strict";
import { Attr, DataGrid, Tidal, themes } from "tidal-kit";
import { TestScreen } from "tidal-kit/testing";

const key = (code, mods) => ({ type: "key", code, ...mods });
const mouse = (x, y, kind = "press", button = "left") => ({ type: "mouse", x, y, kind, button });
const cell = (row, column) => row + "/" + column;

async function screen(t, width = 80, height = 5) {
  const ui = await Tidal.create(width, height);
  t.after(() => ui.destroy());
  return ui;
}

test("a million records produce only visible labels, including at the far corner", async t => {
  const ui = await screen(t);
  const widths = Uint32Array.of(8, 12, 16, 10);
  const grid = ui.dataGrid({ rows: 1000000, widths, frozen: 1 });
  assert.ok(grid instanceof DataGrid);
  widths[0] = 99;
  assert.equal(grid.width(0), 8);
  const calls = [], headings = [];
  const headers = ["ID", "Name", "Category", "Price"];
  const draw = () => {
    calls.length = headings.length = 0;
    return grid.draw(ui, {
      headers: new Proxy(headers, { get(labels, i) {
        if (i !== "length") headings.push(Number(i));
        return labels[i];
      } }),
      cell(row, col) { calls.push([row, col]); return cell(row, col); },
    });
  };
  const first = draw();
  assert.deepEqual(first.body, { x: 0, y: 1, width: 79, height: 4 });
  assert.deepEqual(first.track, { x: 79, y: 1, width: 1, height: 4 });
  assert.deepEqual(first.spans[0], { column: 0, x: 0, width: 8, separator: 8 });
  assert.deepEqual([first.first, first.end, first.frozen], [0, 4, 1]);
  assert.deepEqual(headings, [0, 1, 2, 3]);
  assert.equal(calls.length, 16);
  assert.deepEqual(calls.slice(0, 5), [[0, 0], [0, 1], [0, 2], [0, 3], [1, 0]]);
  assert.ok(ui.render().length);
  draw();
  assert.equal(ui.render().length, 0);
  assert.deepEqual(grid.handle(key("end", { ctrl: true })), { type: "changed" });
  ui.resize(20, 5);
  const last = draw();
  assert.deepEqual([last.first, last.end, last.frozen], [999996, 1000000, 1]);
  assert.deepEqual(headings, [0, 3]);
  assert.equal(calls.length, 8);
  assert.deepEqual(calls.at(-1), [999999, 3]);
  assert.equal(last.spans.at(-1).separator, null);
  assert.equal(last.thumb.y + last.thumb.height, last.track.y + last.track.height);
  ui.resize(1, 1);
  const tiny = draw();
  assert.deepEqual(grid.cursorBounds(), { x: 0, y: 0, width: 1, height: 1 });
  assert.equal(tiny.header.height, 0);
  assert.equal(tiny.frozen, 0);
  assert.deepEqual(headings, []);
  assert.deepEqual(calls, [[999999, 3]]);
  assert.deepEqual(grid.handle(key("enter")), { type: "activate", row: 999999, column: 3 });
  assert.equal(first.first, 0);
  assert.equal(first.spans.length, 4);
});

test("nested regions clip an aligned and themed grid using absolute hit targets", async t => {
  const ui = await screen(t, 28, 8);
  const grid = ui.dataGrid({ rows: 2, widths: [6, 5, 4], frozen: 1 });
  const pane = ui.region({ x: 3, y: 1, width: 20 }).region({ x: 1, y: 1, height: 4 });
  const theme = themes.highContrastLight;
  ui.fill(0, 0, 28, 8, ".");
  const opts = { x: 1, y: 1, width: 100, headers: ["名前", "ID", "Unit"],
    alignments: ["left", "right", "center"], theme, cell: (r, c) => ["海風", "42", "A"][c] };
  const frame = grid.draw(pane, opts);
  assert.deepEqual(grid.cursorBounds(), { x: 5, y: 4, width: 6, height: 1 });
  assert.deepEqual(frame.header, { x: 5, y: 3, width: 18, height: 1 });
  assert.deepEqual(frame.body, { x: 5, y: 4, width: 18, height: 2 });
  assert.equal(ui.cellAt(4, 4).text, ".");
  assert.equal(ui.cellAt(23, 4).text, ".");
  assert.equal(ui.cellAt(5, 6).text, ".");
  assert.equal(ui.cellAt(11, 4).text, "┃");
  assert.equal(ui.cellAt(16, 4).text, "2");
  assert.equal(ui.cellAt(19, 4).text, "A");
  assert.deepEqual(ui.cellAt(5, 4), { text: "海", width: 2, fg: theme.accent,
    bg: theme.surface, attrs: Attr.reverse | Attr.bold });
  assert.equal(grid.handle(mouse(0, 1)).type, "ignored");
  grid.handle(mouse(12, 5));
  grid.handle(mouse(12, 5, "release", "none"));
  assert.deepEqual(grid.cursorBounds(), { x: 12, y: 5, width: 5, height: 1 });
  grid.select(0, 0, true);
  const state = grid.state;
  assert.deepEqual([state.rowStart, state.rowEnd, state.columnStart, state.columnEnd], [0, 2, 0, 2]);
  ui.setMode("mono");
  grid.draw(pane, { ...opts, focused: false });
  assert.equal(ui.cellAt(5, 4).attrs, Attr.underline | Attr.bold);
  assert.equal(ui.cellAt(12, 5).attrs, Attr.underline);
  assert.equal(grid.handle(key("escape")).type, "changed");
  assert.equal(grid.state.columnEnd, 1);
  const hidden = grid.draw(pane, { x: 20, cell: assert.fail });
  assert.equal(hidden.spans.length, 0);
  assert.equal(hidden.end, hidden.first);
  assert.equal(grid.handle(mouse(12, 5)).type, "ignored");
});

test("empty grids navigate headings and emit sort intents without changing host order", async t => {
  const ui = await screen(t, 24, 1);
  const grid = ui.dataGrid({ widths: [6, 8] });
  const draw = () => grid.draw(ui, { headers: ["File", "Time"], cell: assert.fail });
  assert.equal(draw().header.height, 1);
  assert.throws(() => grid.select(0, 0), RangeError);
  assert.equal(grid.handle(key("enter")).type, "ignored");
  assert.equal(grid.handle(key("left")).type, "handled");
  assert.equal(grid.handle(key("right")).type, "changed");
  assert.deepEqual(grid.state, { rows: 0, columns: 2, frozen: 0, row: 0, column: 1, rowStart: 0,
    rowEnd: 0, columnStart: 0, columnEnd: 0, order: "none", sortColumn: null, dragging: false });
  assert.deepEqual(grid.handle(key("char", { text: "s" })),
    { type: "sort", column: 1, order: "ascending" });
  assert.equal(grid.state.order, "none");
  grid.setSort(1, "ascending");
  draw();
  assert.equal(ui.cellAt(14, 0).text, "↑");
  assert.deepEqual(grid.handle(mouse(7, 0)), { type: "sort", column: 1, order: "descending" });
  grid.setSort(1, "descending");
  draw();
  assert.equal(ui.cellAt(14, 0).text, "↓");
  grid.setSort(0, "none");
  assert.equal(grid.state.sortColumn, null);
  grid.setRows(0xffffffff);
  grid.handle(key("end"));
  const frame = grid.draw(ui, { cell });
  assert.deepEqual([frame.first, frame.end], [0xfffffffe, 0xffffffff]);
  assert.equal(grid.state.rowEnd, 0xffffffff);
  ui.resize(24, 4);
  grid.select(0xfffffffe, 1);
  const bottom = grid.draw(ui, { headers: ["File", "Time"], cell });
  assert.deepEqual([bottom.first, bottom.end], [0xfffffffc, 0xffffffff]);
  assert.equal(bottom.header.height, 1);
  assert.equal(ui.cellAt(7, 0).text, "T");
  assert.equal(ui.cellAt(7, 3).attrs, Attr.reverse | Attr.bold);
  assert.deepEqual(grid.handle(key("enter")), { type: "activate", row: 0xfffffffe, column: 1 });
});

test("selection drag, resize, scrolling and cancellation use published geometry", async t => {
  const ui = await screen(t, 30, 6);
  const grid = ui.dataGrid({ rows: 100, widths: [6, 8, 10] });
  const draw = () => grid.draw(ui, { cell });
  const frame = draw();
  grid.handle(key("end"));
  grid.handle(mouse(1, 1));
  assert.equal(grid.state.row, 0);
  grid.handle(mouse(9, 3, "move"));
  assert.equal(grid.state.dragging, true);
  assert.equal(grid.state.rowEnd, 3);
  assert.equal(grid.state.columnEnd, 2);
  grid.handle(mouse(9, 3, "release"));
  const cancel = { ...mouse(9, 3, "release"), cancelled: true };
  assert.equal(grid.handle(cancel).type, "ignored");
  grid.cancelPointer();
  assert.equal(grid.state.columnEnd, 2);
  assert.equal(grid.state.dragging, false);
  grid.handle(mouse(6, 0));
  grid.handle(mouse(10, 0, "move"));
  assert.equal(grid.width(0), 10);
  assert.equal(grid.handle(cancel).type, "changed");
  assert.equal(grid.width(0), 6);
  draw();
  grid.handle(mouse(6, 0));
  grid.handle(mouse(10, 0, "move"));
  assert.equal(grid.handle({ type: "focus", focused: false }).type, "changed");
  assert.equal(grid.width(0), 6);
  draw();
  grid.handle(mouse(6, 0));
  assert.deepEqual(grid.handle(mouse(8, 0, "release")), { type: "resized", column: 0, width: 8 });
  grid.select(0, 0);
  assert.deepEqual(grid.handle(key("right", { alt: true })), { type: "resized", column: 0, width: 9 });
  grid.setWidth(0, 6);
  grid.freeze(1);
  assert.equal(draw().frozen, 1);
  grid.handle(mouse(0, 1, "press", "wheel_down"));
  assert.equal(grid.state.row, 3);
  grid.handle(mouse(frame.track.x, frame.track.y + 4));
  assert.equal(grid.state.row, 8);
  const bar = draw();
  grid.handle(mouse(bar.thumb.x, bar.thumb.y));
  grid.handle(mouse(bar.thumb.x, bar.track.y + 4, "move"));
  grid.handle(mouse(bar.thumb.x, bar.track.y + 4, "release"));
  assert.equal(draw().end, 100);
});

test("activation can precede layout, but cursor bounds require a visible committed cell", async t => {
  const ui = await screen(t);
  const grid = ui.dataGrid({ widths: [6], rows: 10 });
  const enter = () => grid.handle(key("enter")).type;
  grid.setRows(12);
  ui.resize(10, 3);
  assert.equal(grid.cursorBounds(), null);
  grid.handle(key("down"));
  assert.equal(enter(), "activate");
  grid.draw(ui, { cell() {
    assert.equal(grid.cursorBounds(), null);
    return "row";
  } });
  const rect = grid.cursorBounds();
  assert.deepEqual(rect, { x: 0, y: 2, width: 6, height: 1 });
  grid.handle(key("up"));
  assert.deepEqual(grid.cursorBounds(), { ...rect, y: 1 });
  grid.handle(key("end"));
  assert.equal(grid.cursorBounds(), null);
  assert.equal(enter(), "activate");
  grid.draw(ui, { cell });
  assert.deepEqual(grid.cursorBounds(), rect);

  for (const hide of [
    () => ui.resize(11, 3),
    () => grid.draw(ui, { cell, height: 0 }),
    () => assert.throws(() => grid.withLayout(ui, () => { throw Error("cancel"); }), /cancel/),
    () => assert.throws(() => grid.draw(ui, { cell() { throw Error("abort"); } }), /abort/),
  ]) {
    hide();
    assert.equal(grid.cursorBounds(), null);
    assert.equal(enter(), "ignored");
    grid.handle(key("up"));
    assert.equal(enter(), "ignored");
    grid.withLayout(ui, () => assert.equal(grid.cursorBounds(), null));
    assert.ok(grid.cursorBounds());
    assert.equal(enter(), "activate");
  }
  grid.setRows(0);
  grid.draw(ui, { cell });
  assert.equal(grid.cursorBounds(), null);
  assert.equal(enter(), "ignored");
  grid.destroy();
  assert.throws(() => grid.cursorBounds(), /closed/);
});

test("replacing records and resizing block stale press plus Enter but allow keyboard selection", async t => {
  const ui = await screen(t);
  const grid = ui.dataGrid({ rows: 10, widths: [8, 12] });
  grid.draw(ui, { cell });
  grid.setRows(10);
  assert.equal(grid.cursorBounds(), null);
  grid.handle(key("up")); // No movement at the first row.
  assert.equal(grid.handle(key("enter")).type, "ignored");
  grid.handle(key("down"));
  assert.equal(grid.cursorBounds(), null);
  assert.deepEqual(grid.handle(key("enter")), { type: "activate", row: 1, column: 0 });
  for (const invalidate of [() => grid.setRows(10), () => ui.resize(40, 4)]) {
    grid.draw(ui, { cell });
    invalidate();
    assert.equal(grid.handle(mouse(1, 1)).type, "ignored");
    grid.handle(mouse(1, 1, "release"));
    assert.equal(grid.handle(key("enter")).type, "ignored");
    grid.draw(ui, { cell });
    assert.equal(grid.handle(key("enter")).type, "activate");
  }
});

test("custom frames publish once on success and never expose tickets", async t => {
  const ui = await screen(t);
  const grid = ui.dataGrid({ rows: 15, widths: [5, 5] });
  const pane = ui.region({ x: 3, y: 1 });
  const frame = grid.withLayout(pane, ({ spans, body, first }) => {
    for (const span of spans) ui.text(span.x, body.y, cell(first, span.column));
  }, { x: 2, width: 12 });
  assert.equal("ticket" in frame, false);
  assert.equal(frame.body.x, 5);
  assert.match(ui.snapshot(), /0\/0   0\/1/);
  grid.handle(mouse(11, 2));
  grid.handle(mouse(11, 2, "release"));
  assert.equal(grid.state.column, 1);
  for (const painter of [() => { throw Error("cancel"); }, async () => {}, async () => { throw Error("oops"); }]) {
    assert.throws(() => grid.withLayout(ui, painter), /cancel|synchronous/);
    assert.equal(grid.handle(mouse(1, 1)).type, "ignored");
  }
});

test("providers may borrow scratch, grow Wasm memory and draw a sibling", async t => {
  const ui = await screen(t, 24, 6);
  const grid = ui.dataGrid({ rows: 2, widths: [4, 6] });
  const sibling = ui.dataGrid({ rows: 1, widths: [4] });
  grid.draw(ui, { width: 12, headers: ["A", "B"], cell(row, column) {
    if (!row && !column) {
      assert.equal(ui.measure("a".repeat(400000)), 400000);
      sibling.draw(ui.region({ x: 13 }), { cell: () => "side" });
    }
    assert.equal(grid.state.rows, 2);
    assert.ok(grid.width(column));
    return cell(row, column);
  } });
  assert.match(ui.snapshot(), /0\/0 .*0\/1 .*side/);
  assert.equal(grid.handle(mouse(5, 1)).type, "changed");
  grid.handle(mouse(5, 1, "release"));
  assert.equal(grid.state.column, 1);
});

test("failed providers leave no published targets or partial default paint", async t => {
  const ui = await screen(t);
  const grid = ui.dataGrid({ rows: 5, widths: [6] });
  grid.draw(ui, { cell });
  const original = ui.snapshot();
  for (const bad of [
    () => { throw Error("provider failed"); }, () => undefined, async () => "", async () => { throw Error("oops"); },
    () => grid.draw(ui, { cell }), () => grid.select(0, 0), () => grid.handle(key("down")),
    () => grid.setRows(3), () => grid.withLayout(ui, () => {}),
  ]) {
    assert.throws(() => grid.draw(ui, { cell: row => row ? bad() : "new" }));
    assert.equal(grid.handle(mouse(0, 1)).type, "ignored");
    assert.equal(ui.snapshot(), original);
    grid.draw(ui, { cell });
  }
  assert.throws(() => grid.draw(ui, { cell() { ui.resize(10, 3); return "old"; } }), /resized/);
  assert.throws(() => grid.withLayout(ui, () => ui.resize(20, 4)), /resized/);
  grid.draw(ui, { cell });
  assert.equal(grid.handle(mouse(0, 1)).type, "changed");
});

test("destroying a grid or screen during a callback never commits a recycled handle", async t => {
  const ui = await screen(t);
  const one = ui.dataGrid({ rows: 2, widths: [4] });
  let two;
  assert.throws(() => one.draw(ui, { cell() {
    one.destroy();
    two = ui.dataGrid({ rows: 2, widths: [4] });
    return "stale";
  } }), /closed/);
  one.destroy();
  assert.throws(() => one.width(0), /closed/);
  assert.equal(two.state.rows, 2);
  const three = ui.dataGrid({ rows: 2, widths: [3] });
  assert.throws(() => two.withLayout(ui, () => ui.destroy()), /closed/);
  for (const grid of [two, three]) {
    assert.throws(() => grid.state, /closed/);
    assert.throws(() => grid.draw(ui, { cell }), /closed/);
    grid.destroy();
  }
  assert.throws(() => ui.dataGrid({ widths: [4] }), /closed/);
});

test("input bounds, UTF-8 batch size, screen ownership and controller lifetime", async t => {
  const ui = await screen(t), other = await screen(t);
  for (const widths of [[], [0], [8193], [1.5], new Array(257).fill(2)])
    assert.throws(() => ui.dataGrid({ widths }), RangeError);
  assert.throws(() => ui.dataGrid({ widths: [1], frozen: 2 }), RangeError);
  assert.throws(() => ui.dataGrid({ widths: [1], rows: 2 ** 32 }), RangeError);
  const grid = ui.dataGrid({ rows: 1, widths: [8] });
  for (const bad of [
    () => grid.setWidth(0, 0), () => grid.width(1), () => grid.select(1, 0),
    () => grid.select(0, 1), () => grid.setRows(-1), () => grid.freeze(2),
    () => grid.setSort(1, "ascending"), () => grid.setSort(0, "sideways"),
    () => grid.draw(ui, { cell, alignments: ["up"] }), () => grid.draw(ui, { cell, headers: [] }),
  ]) assert.throws(bad, RangeError);
  assert.throws(() => grid.draw(other.region(), { cell }), /original screen/);
  assert.throws(() => grid.withLayout(other, assert.fail), /original screen/);
  grid.draw(ui, { cell: () => "Hi" + "海".repeat(400000) });
  assert.equal(ui.cellAt(0, 1).text, "H");
  assert.throws(() => grid.draw(ui, { cell: () => "海".repeat(5592406) }), /16 MiB/);
  grid.draw(ui, { cell });
  assert.equal(ui.cellAt(0, 1).text, "0");
});

test("one controller survives headless draws and closes with TestScreen", async t => {
  let grid;
  const host = await TestScreen.create({ width: 12, height: 3, draw(ui) {
    grid ??= ui.dataGrid({ rows: 10, widths: [6] });
    grid.draw(ui, { cell });
  }, onEvent(e) { grid.handle(e); } });
  t.after(() => host.close());
  await host.render();
  host.press("down");
  await host.render();
  assert.equal(host.cellAt(0, 2).attrs, Attr.reverse | Attr.bold);
  assert.equal((await host.render()).ansi.length, 0);
  await host.close();
  assert.throws(() => grid.state, /closed/);
});

test("a warm frame crosses Wasm twice and each grid is released once before its screen", async t => {
  const instantiate = WebAssembly.instantiate, calls = [];
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports } = await instantiate(...args);
    const traced = { ...exports };
    for (const name of Object.keys(exports)) {
      if (name.startsWith("tidal_")) traced[name] = (...params) => {
        calls.push(name);
        return exports[name](...params);
      };
    }
    return { exports: traced };
  });
  const ui = await screen(t, 100, 40);
  const grid = ui.dataGrid({ rows: 1000000, widths: [10, 10, 10, 10] });
  ui.dataGrid({ widths: [4] });
  grid.draw(ui, { cell });
  calls.length = 0;
  grid.draw(ui, { cell });
  assert.deepEqual(calls, ["tidal_grid_begin", "tidal_grid_paint"]);
  grid.destroy();
  grid.destroy();
  ui.destroy();
  ui.destroy();
  assert.deepEqual(calls.filter(name => name.endsWith("destroy")),
    ["tidal_grid_destroy", "tidal_grid_destroy", "tidal_destroy"]);
});

test("streamed rows retain published hits, committed selections and cancellable previews", async t => {
  const ui = await screen(t, 30, 6);
  const grid = ui.dataGrid({ rows: 2, widths: [6, 8] });
  const draw = () => grid.draw(ui, { cell });
  draw();
  grid.appendRows(3);
  assert.equal(grid.state.rows, 5);
  grid.handle(mouse(9, 2));
  grid.handle(mouse(9, 2, "release"));
  assert.equal(grid.state.row, 1);
  assert.equal(grid.state.column, 1);
  grid.handle(mouse(1, 4)); // row 3 has not been painted yet
  grid.handle(mouse(1, 4, "release"));
  assert.equal(grid.state.row, 1);
  draw();
  grid.handle(mouse(1, 4));
  grid.handle(mouse(1, 4, "release"));
  assert.equal(grid.state.row, 3);
  grid.select(1, 1, true);
  const saved = grid.state;
  grid.handle(mouse(6, 0));
  grid.handle(mouse(10, 0, "move"));
  grid.appendRows(1);
  assert.equal(grid.state.dragging, true);
  assert.equal(grid.width(0), 10);
  assert.equal(grid.cancelDrag(), true);
  assert.equal(grid.width(0), 6);
  assert.equal(grid.cancelDrag(), false);
  assert.deepEqual(grid.state, { ...saved, rows: 6 });
  assert.notEqual(grid.handle(mouse(10, 0, "release")).type, "resized");
});

test("row append limits, ownership and old grid cancellation fallback", async t => {
  const ui = await screen(t);
  const grid = ui.dataGrid({ rows: 0xfffffffe, widths: [6] });
  grid.appendRows(1);
  grid.appendRows(0);
  for (const n of [-1, 1, 1.5, 0x100000000]) assert.throws(() => grid.appendRows(n), RangeError);
  assert.equal(grid.state.rows, 0xffffffff);
  grid.withLayout(ui, () => {
    assert.throws(() => grid.appendRows(1), /during a draw/);
    assert.throws(() => grid.cancelDrag(), /during a draw/);
  });
  grid.destroy();
  assert.throws(() => grid.appendRows(0), /closed/);
  assert.throws(() => grid.cancelDrag(), /closed/);
  const instantiate = WebAssembly.instantiate;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports } = await instantiate(...args);
    return { exports: { ...exports, tidal_grid_append_rows: undefined, tidal_grid_cancel_drag: undefined,
      tidal_grid_cursor_bounds: undefined } };
  });
  const legacy = await screen(t), old = legacy.dataGrid({ rows: 2, widths: [6, 8] });
  assert.throws(() => old.appendRows(1), /matching/);
  old.draw(legacy, { cell });
  assert.throws(() => old.cursorBounds(), /matching/);
  old.handle(mouse(6, 0));
  old.handle(mouse(8, 0, "move"));
  assert.equal(old.width(0), 8);
  assert.equal(old.cancelDrag(), true);
  assert.equal(old.width(0), 6);
  assert.equal(old.cancelDrag(), false);
});
