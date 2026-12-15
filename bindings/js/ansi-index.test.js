import assert from "node:assert/strict";
import test from "node:test";
import { Attr, Focus, IndexedAnsiLine, Tidal, button, row, view } from "tidal-kit";
import { LineEditor } from "tidal-kit/line-editor";

async function screen(t, width = 20, height = 3) {
  const ui = await Tidal.create(width, height);
  t.after(() => ui.destroy());
  return ui;
}

test("an indexed ANSI line owns its bytes and searches only visible terminal columns", async t => {
  const ui = await screen(t);
  const bytes = Buffer.from("A\t\x1b]8;;https://hidden.invalid\x07東\x1b[1;31m京\x1b]8;;\x07\x1b[0m\0!\nignored");
  const pane = ui.region({ x: 1 }).region({ x: 2, y: 1, width: 10, height: 1 });
  assert.ok(pane.supportsIndexedAnsiLine);
  const line = pane.indexAnsiLine(bytes);
  bytes.fill(0);
  assert.ok(line instanceof IndexedAnsiLine);
  assert.equal(line.width, 9);
  assert.equal(line.find(""), null);
  for (const query of ["hidden", "31m", "ignored", "\0"]) assert.equal(line.find(query), null);
  const hit = line.find("東京");
  assert.deepEqual(hit, { start: 4, end: 8 });
  assert.deepEqual(line.find(Buffer.from("a   東京")), { start: 0, end: 8 });
  assert.deepEqual(line.find("京!"), { start: 6, end: 9 });
  const base = { fg: 12, bg: 34, attrs: Attr.italic };
  ui.fill(0, 0, ui.width, ui.height, ".");
  assert.equal(line.draw(pane, { ...base, highlight: hit }), 9);
  for (const [x, text] of [[4, "東"], [6, "京"]])
    assert.deepEqual(pane.cellAt(x, 0), { text, width: 2, fg: base.bg, bg: base.fg, attrs: 0 });
  assert.equal(ui.snapshot().split("\n")[1], "...A   東京!........");
  assert.equal(line.draw(pane, { y: 1 }), 0);
  const style = { fg: 1, bg: 2, attrs: Attr.bold };
  assert.equal(line.draw(pane, { scroll: 5, maxWidth: 3, colors: "plain", highlight: { ...hit, ...style } }), 3);
  assert.deepEqual(pane.cellAt(0, 0), { text: " ", width: 1, ...style });
  assert.deepEqual(pane.cellAt(1, 0), { text: "京", width: 2, ...style });
  assert.equal(ui.indexAnsiLine(Uint8Array.of(65, 0, 255, 9, 66)).find("�").start, 1);
  assert.deepEqual(ui.indexAnsiLine("Ke\x1b[31mlvin").find("KELVIN"), { start: 0, end: 6 });
});

test("indexed panning across checkpoints preserves ansiLine styles, clipping and scroll", async t => {
  const ui = await screen(t, 12, 2);
  const input = "\x1b[1;7;38;2;9;8;7;48;2;4;5;6m" + "p".repeat(8191) + "\t海\x1b[0mEND";
  for (const tabStop of [0, 8, 255]) {
    const line = ui.indexAnsiLine(input, { tabStop });
    assert.equal(line.width, ui.ansiWidth(input, { tabStop }));
    for (const colors of ["all", "foreground", "plain"]) {
      for (const scroll of [0, 4095, line.width - 8, line.width - 4, line.width, 0xffffffff]) {
        const style = { scroll, colors, fg: 7, bg: 12, attrs: Attr.strike, maxWidth: 9 };
        ui.fill(0, 0, 12, 2, ".");
        const n = ui.ansiLine(1, 0, input, { tabStop, ...style });
        assert.equal(line.draw(ui, { ...style, x: 1, y: 1, highlight: null }), n);
        for (let x = 0; x < 12; x++) assert.deepEqual(ui.cellAt(x, 0), ui.cellAt(x, 1));
      }
    }
  }
  const pane = ui.region({ x: 4, width: 1 }), line = ui.indexAnsiLine("海X\x1b[0m");
  assert.equal(line.draw(pane, { ellipsis: true }), 1);
  assert.equal(pane.cellAt(0, 0).text, "…");
  line.draw(pane, { scroll: 2, ellipsis: true });
  assert.equal(pane.cellAt(0, 0).text, "X");
  ui.resize(4, 2);
  assert.equal(line.draw(pane), 0);
  ui.resize(5, 2);
  assert.equal(line.draw(pane, { scroll: 2 }), 1);
});

test("indexed search can choose the last overlapping match and preserve case", async t => {
  const ui = await screen(t);
  const line = ui.indexAnsiLine("aba\x1b[31mba ABA\x1b]0;aba\x07\naba");
  assert.deepEqual(line.find("aba"), { start: 0, end: 3 });
  assert.deepEqual(line.find("ABA", { caseSensitive: true }), { start: 6, end: 9 });
  assert.deepEqual(line.find("aba", { backward: true }), { start: 6, end: 9 });
  const exact = { caseSensitive: true, backward: true };
  assert.deepEqual(line.find(Buffer.from("aba"), exact), { start: 2, end: 5 });
  assert.equal(line.find("Aba", exact), null);
  assert.equal(line.find("", exact), null);
  assert.throws(() => line.find(Uint8Array.of(255), exact), RangeError);
  const wide = ui.indexAnsiLine("K海\tK\x1b[0m海");
  assert.deepEqual(wide.find("K海", exact), { start: 0, end: 3 });
  assert.deepEqual(wide.find("K海", { backward: true }), { start: 4, end: 7 });
  for (const invalid of [true, null, [], { backward: 1 }, { caseSensitive: "false" }])
    assert.throws(() => line.find("aba", invalid), TypeError);
  assert.throws(() => line.find("aba", { get backward() { line.destroy(); return true; } }), /closed/);
});

test("indexed draws respect adjacent controls, hit targets and the editor caret", async t => {
  const ui = await screen(t, 16, 1), focus = new Focus();
  const line = ui.indexAnsiLine("lengthy message");
  ui.draw(row({}, view(line, { width: 3 }), button("Run", { id: "run" })), { focus });
  assert.equal(ui.snapshot().slice(0, 3), "len");
  assert.match(ui.snapshot(), /Run/);
  assert.equal(focus.hit(2, 0), undefined);
  assert.equal(focus.hit(3, 0), "run");
  const editor = new LineEditor({ value: "東京" });
  editor.select(0, 0);
  editor.draw(ui, { x: 4 });
  line.draw(ui, { maxWidth: 4 });
  assert.deepEqual(ui.textCursor, { x: 4, y: 0 });
  line.draw(ui, { x: 5, maxWidth: 1 });
  assert.equal(ui.textCursor, null);
});

test("invalid indexed ANSI calls leave cells intact and check byte limits including the tail after LF", async t => {
  const ui = await screen(t), other = await screen(t);
  const max = 1 << 20, input = "a".repeat(max);
  const line = ui.indexAnsiLine(input);
  assert.equal(line.width, max);
  assert.deepEqual(line.find("a".repeat(512)), { start: 0, end: 512 });
  assert.equal(ui.indexAnsiLine("").draw(ui), 0);
  assert.equal(ui.indexAnsiLine("X\n" + "a".repeat(max - 2)).width, 1);
  line.draw(ui, { scroll: max - 2 });
  ui.render();
  for (const data of ["\n" + input, "海".repeat(350000), new Uint8Array(max + 1)])
    assert.throws(() => ui.indexAnsiLine(data), RangeError);
  assert.throws(() => ui.indexAnsiLine("x", { tabStop: 256 }), RangeError);
  assert.throws(() => ui.indexAnsiLine(null), TypeError);
  assert.throws(() => ui.indexAnsiLine("x", 8), TypeError);
  assert.throws(() => line.draw(ui, 1, 2), TypeError);
  for (const query of ["a".repeat(513), "海".repeat(171), "\ud800", Uint8Array.of(0xff)])
    assert.throws(() => line.find(query), RangeError);
  for (const options of [{ colors: "unsafe" }, { attrs: 64 }, { fg: 1 << 24 }, { bg: -1 },
    { x: -1 }, { y: 0.1 }, { scroll: 2 ** 32 }, { maxWidth: -1 }, { height: 0, maxWidth: null },
    { highlight: { start: 2, end: 1 } }, { highlight: { start: 2, end: max + 1 } },
    { highlight: { start: 1, end: 1, attrs: 64 } }])
    assert.throws(() => line.draw(ui, options), RangeError);
  assert.throws(() => line.draw(ui, { ellipsis: 1 }), TypeError);
  assert.throws(() => line.draw(ui, { tabStop: 1 }), TypeError);
  assert.throws(() => line.draw(other.region({})), /original screen/);
  assert.throws(() => new IndexedAnsiLine(), /indexAnsiLine/);
  assert.equal(ui.render().length, 0);
});

test("repeated ANSI draws reuse one index and release it once even through reentrant options", async t => {
  const instantiate = WebAssembly.instantiate;
  const calls = [];
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports } = await instantiate(...args);
    const wasm = { ...exports };
    for (const op of ["create", "destroy", "draw"]) {
      const name = "tidal_ansi_index_" + op;
      wasm[name] = (...values) => { calls.push(op); return exports[name](...values); };
    }
    return { exports: wasm };
  });
  const ui = await screen(t), pane = ui.region({});
  const line = pane.indexAnsiLine("東京");
  line.draw(ui);
  line.draw(pane, { highlight: { get start() { ui.measure("x".repeat(10000)); return 1; }, end: 3 } });
  assert.throws(() => line.draw(ui, {
    highlight: { start: 0, end: 1, get fg() { line.destroy(); return 0; } },
  }), /closed/);
  line.destroy();
  const next = ui.indexAnsiLine("log");
  assert.throws(() => next.draw(pane, { get scroll() { ui.destroy(); return 1; } }), /closed/);
  assert.equal(ui.supportsIndexedAnsiLine, false);
  for (const handle of [line, next]) {
    assert.throws(() => handle.width, /closed/);
    assert.throws(() => handle.find("x"), /closed/);
    assert.throws(() => handle.draw(ui), /closed/);
    handle.destroy();
  }
  assert.deepEqual(calls, ["create", "draw", "draw", "destroy", "create", "destroy"]);
});

test("older ANSI indexes keep folded forward search without extended search", async t => {
  const instantiate = WebAssembly.instantiate;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports } = await instantiate(...args);
    return { exports: { ...exports, tidal_ansi_index_find_ex: undefined } };
  });
  const ui = await screen(t);
  assert.ok(ui.supportsIndexedAnsiLine);
  const line = ui.indexAnsiLine("LOG log");
  for (const options of [{ caseSensitive: true }, { backward: true }])
    assert.throws(() => line.find("log", options), /requires a matching tidal.wasm/);
  assert.deepEqual(line.find("log"), { start: 0, end: 3 });
  assert.deepEqual(line.find("log", { backward: false, caseSensitive: false }), { start: 0, end: 3 });
});

test("older Wasm still measures and draws ordinary ANSI lines", async t => {
  const instantiate = WebAssembly.instantiate;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports } = await instantiate(...args);
    return { exports: { ...exports, tidal_ansi_index_find: undefined } };
  });
  const ui = await screen(t);
  assert.equal(ui.supportsIndexedAnsiLine, false);
  assert.throws(() => ui.indexAnsiLine("log"), /indexAnsiLine requires a matching tidal.wasm/);
  assert.equal(ui.ansiWidth("\x1b[1m東京"), 4);
  assert.equal(ui.ansiLine(0, 0, "\x1b[1m東京"), 4);
});
