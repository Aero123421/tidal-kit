import test from "node:test";
import assert from "node:assert/strict";
import { Tidal } from "tidal-kit";

const decode = bytes => new TextDecoder("utf-8", { fatal: true }).decode(bytes);
const plain = { plain: true };

async function screen(t) {
  const ui = await Tidal.create(12, 3);
  t.after(() => ui.destroy());
  return ui;
}

test("plain live output preserves blank rows, sanitizes logs and leaves terminal diffs untouched", async t => {
  const ui = await screen(t);
  assert.equal(ui.supportsLive, true);
  ui.text(2, 0, "海  ");
  ui.text(0, 2, "tail");
  const preview = Symbol("preview");
  ui.render(preview);
  assert.equal(ui.renderLive("update", plain).length, 0);
  assert.equal(ui.renderLive("clear", plain).length, 0);
  assert.equal(decode(ui.renderLive("finish", plain)), "  海\n\ntail\n");
  assert.equal(decode(ui.renderLive("log", plain)), "\n");
  const text = "海\x1b[2J\r\n\x07\u202eend";
  const log = decode(ui.renderLive("log", { plain: true, text }));
  assert.match(log, /^海[^\r\n\x1b\x07\u202e]*end\n$/);
  assert.equal(ui.render(preview).length, 0);
  ui.text(0, 1, "next");
  assert.equal(decode(ui.renderLive("finish", plain)), "  海\nnext\ntail\n");
  assert.match(decode(ui.render(preview)), /next/);
});

test("live updates, history, clearing and finishing reuse one terminal block", async t => {
  const ui = await screen(t);
  ui.text(0, 0, "Build");
  assert.equal(ui.renderLive("clear").length, 0);
  const before = decode(ui.renderLive("log", { text: "ready" }));
  assert.match(before, /ready/);
  assert.doesNotMatch(before, /Build/);
  const first = decode(ui.renderLive());
  assert.match(first, /Build/);
  assert.equal(ui.renderLive().length, 0);
  ui.text(0, 1, "50%");
  assert.equal(ui.renderLive("clear", plain).length, 0);
  const diff = decode(ui.renderLive("update"));
  assert.match(diff, /50%/);
  assert.doesNotMatch(diff, /Build/);
  const history = decode(ui.renderLive("log", { text: "event\x1b[2J\r\n" }));
  assert.match(history, /event[\s\S]*Build/);
  assert.doesNotMatch(history, /\x1b\[2J/);
  assert.equal(ui.renderLive().length, 0);
  const clear = decode(ui.renderLive("clear"));
  assert.ok(clear.length);
  assert.equal(ui.renderLive("clear").length, 0);
  const last = decode(ui.renderLive("finish"));
  assert.match(last, /Build/);
  assert.equal(ui.renderLive("clear").length, 0);
  assert.match(decode(ui.renderLive()), /Build/);
  assert.ok(ui.renderLive("finish").length);
  for (const frame of [before, first, diff, history, clear, last])
    assert.doesNotMatch(frame, /\x1b\[\?|\x1b\[[\d;]*[Hfn]/);
  const terminal = Symbol("terminal");
  assert.match(decode(ui.renderInline(terminal)), /Build/);
  assert.match(decode(ui.renderLive()), /Build/);
  ui.renderLive("clear");
  assert.match(decode(ui.renderInline(terminal)), /Build/);
});

test("live validation protects the current frame and copied bytes outlive the screen", async t => {
  const ui = await screen(t);
  ui.text(0, 0, "Saved");
  const frame = ui.renderLive();
  const saved = frame.slice();
  for (const action of [0, "bogus", null, "LOG"])
    assert.throws(() => ui.renderLive(action), RangeError);
  for (const options of [null, false, [], "x", { plain: 1 }, { text: 1 }])
    assert.throws(() => ui.renderLive("log", options), TypeError);
  for (const action of ["update", "finish", "clear"])
    assert.throws(() => ui.renderLive(action, { text: "x" }), /Only log/);
  const text = "海".repeat(349525) + "A";
  assert.throws(() => ui.renderLive("log", { text: text + "A" }), RangeError);
  assert.equal(ui.renderLive("log", { text, plain: true }).length, (1 << 20) + 1);
  assert.equal(ui.renderLive().length, 0);
  ui.resize(24, 4);
  assert.throws(() => ui.renderLive("log", { get text() { ui.destroy(); return "x"; } }), /closed/);
  assert.equal(ui.supportsLive, false);
  assert.throws(() => ui.renderLive(), /closed/);
  assert.deepEqual(frame, saved);
});

test("legacy modules keep standard rendering and live errors never expose stale output", async t => {
  const instantiate = WebAssembly.instantiate;
  let legacy = true;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports: api } = await instantiate(...args);
    return { exports: {
      ...api,
      tidal_render_live: legacy ? undefined : () => -1,
    } };
  });
  const old = await screen(t);
  assert.equal(old.supportsLive, false);
  old.render();
  assert.throws(() => old.renderLive(), /matching tidal.wasm/);
  assert.equal(old.render().length, 0);
  legacy = false;
  const ui = await screen(t);
  assert.ok(ui.render().length);
  assert.throws(() => ui.renderLive(), /render failed/);
});
