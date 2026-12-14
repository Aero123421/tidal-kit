import { EventEmitter } from "node:events";
import { readFile } from "node:fs/promises";
import { setImmediate as tick } from "node:timers/promises";
import test from "node:test";
import assert from "node:assert/strict";
import { Tidal, runApp } from "tidal-kit";
import { TestScreen } from "tidal-kit/testing";
import { LineEditor } from "tidal-kit/line-editor";
import { runSession } from "./app.js";

const binary = await WebAssembly.compile(await readFile(new URL("./tidal.wasm", import.meta.url)));
const decode = bytes => Buffer.from(bytes).toString();
const full = "\r\x1b[0m\x1b[J";
const forbidden = /1049[hl]|\x1b\[[0-9;]*[Hfn]|\x1b_G/;

function terminal() {
  const host = new EventEmitter();
  host.platform = "linux";
  host.env = { TERM: "xterm-kitty", KITTY_WINDOW_ID: "1" };
  host.stdin = Object.assign(new EventEmitter(), {
    isTTY: true, readable: true, raw: [],
    setRawMode(raw) { this.raw.push(raw); this.isRaw = raw; },
    resume() { this.readableFlowing = true; },
    pause() { this.readableFlowing = false; },
    send(data) { this.emit("data", Buffer.from(data)); },
  });
  host.stdout = Object.assign(new EventEmitter(), {
    isTTY: true, writable: true, columns: 12, rows: 8, chunks: [],
    write(chunk) { this.chunks.push(decode(chunk)); return !this.writableNeedDrain; },
    resize(height) { this.rows = height; this.emit("resize"); },
    drain() { this.writableNeedDrain = false; this.emit("drain"); },
  });
  return host;
}

async function setup(t) {
  const ui = await Tidal.create(12, 2, binary);
  t.after(() => ui.destroy());
  const { exports: wasm } = await WebAssembly.instantiate(binary);
  const host = terminal();
  return { ui, wasm, host, ...host };
}

function restored(host) {
  const { stdin, stdout } = host;
  assert.deepEqual(stdin.raw, [true, false]);
  assert.equal(stdin.readableFlowing, false);
  for (const source of [host, stdin, stdout]) assert.deepEqual(source.eventNames(), []);
  assert.doesNotMatch(stdout.chunks.join(""), forbidden);
  assert.match(stdout.chunks.at(-1), /^\x1b\[0m\r\x1b\[J\x1b\[\?2004l.*\x1b\[\?7h\x1b\[\?25h$/);
}

test("inline validation happens before raw mode, writes and listeners", async t => {
  const { ui, wasm, host, stdin, stdout } = await setup(t);
  const overlay = { present: assert.fail, close: assert.fail };
  for (const options of [
    ...[true, -1, 2.5, 8193, Infinity, NaN, "1", null].map(inlineRows => ({ inlineRows })),
    { mouse: true }, { hover: true }, { mousePixels: "auto" }, { images: "kitty" }, { overlay },
  ]) {
    const app = { inlineRows: 2, draw: assert.fail, ...options };
    await assert.rejects(runSession(ui, wasm, app, host), /inlineRows/);
    await assert.rejects(TestScreen.create(app), /inlineRows/);
  }
  const app = { inlineRows: 2, draw: assert.fail };
  await assert.rejects(runSession(ui, { ...wasm, tidal_render_inline: undefined }, app, host), /matching/);
  host.platform = "win32";
  await assert.rejects(runSession(ui, wasm, app, host), /Windows/);
  assert.deepEqual(stdin.raw, []);
  assert.deepEqual(stdout.chunks, []);
  for (const source of [host, stdin, stdout]) assert.deepEqual(source.eventNames(), []);
});

test("public stderr prompt caps the first allocation even on a very tall terminal",
  { skip: process.platform === "win32" }, async t => {
    const { stdin, stdout: stderr } = terminal();
    stderr.rows = 9000;
    t.mock.getter(process, "stdin", () => stdin);
    t.mock.getter(process, "stderr", () => stderr);
    try {
      await runApp({
        terminal: "stderr", terminalOutput: "stream", inlineRows: 1, wasm: binary,
        draw(ui, { stop }) {
          assert.equal(ui.height, 1);
          ui.text(0, 0, "Prompt");
          stop();
        },
      });
    } finally { t.mock.restoreAll(); }
    assert.match(stderr.chunks.join(""), /Prompt/);
    assert.doesNotMatch(stderr.chunks.join(""), forbidden);
    assert.deepEqual(stdin.raw, [true, false]);
  });

test("relative frames update only dirty cells, preserve the IME anchor and keep auto images in cells", async t => {
  const { ui, wasm, host, stdin, stdout } = await setup(t);
  const events = [];
  let value = "A";
  const editor = new LineEditor({ value: "Q: " });
  const session = runSession(ui, { ...wasm, _tidal_images_begin: assert.fail }, {
    inlineRows: 2, images: "auto", focus: true,
    draw(grid) {
      editor.draw(grid);
      grid.text(0, 1, value);
      grid.drawRGB(1, 1, Uint8Array.of(20, 60, 230), { x: 4, y: 1, width: 4, height: 1 });
    },
    onEvent(e) {
      events.push(e.type);
      if (e.type === "key") value = e.text;
    },
  }, host, 1);
  await tick();
  assert.equal(stdout.chunks[0], "\x1b[?25l\x1b[?7l\x1b[?2004h\x1b[?1004h");
  assert.ok(stdout.chunks[1].startsWith(full));
  assert.ok(stdout.chunks[1].endsWith("\r\x1b[1A\x1b[3C"));
  stdin.send("\x1b[<0;2;2MB");
  await tick();
  assert.deepEqual(events, ["key"]);
  assert.match(stdout.chunks.at(-1), /^\r\n.*B.*\r\x1b\[1A\x1b\[3C$/);
  assert.doesNotMatch(stdout.chunks.at(-1), /Q: /);
  stdin.send("\x1b[O");
  await tick();
  assert.equal(stdout.chunks.at(-1), "\r");
  stdin.send("\x1b[I");
  await tick();
  assert.ok(stdout.chunks.at(-1).startsWith(full));
  assert.ok(stdout.chunks.at(-1).endsWith("\x1b[3C"));
  stdin.send("\x03");
  await session;
  assert.ok(stdout.chunks.at(-1).includes("\x1b[?1004l"));
  restored(host);
});

test("zero size, backpressure and resize above the cap keep input behind the painted layout", async t => {
  const { ui, wasm, host, stdin, stdout } = await setup(t);
  stdout.rows = 0;
  const log = [];
  let redraw;
  const session = runSession(ui, wasm, {
    inlineRows: 3,
    draw(grid, frame) {
      redraw = frame.redraw;
      log.push(grid.height);
      grid.text(0, 0, "prompt");
    },
    onEvent(event) { log.push(event.text); },
  }, host);
  stdin.send("\x1b[200~海\x1b[201~x");
  await tick();
  assert.deepEqual(log, []);
  stdout.resize(7);
  await tick();
  assert.deepEqual(log, [3, "海", "x"]);
  await tick(); // redraw requested by queued input
  assert.equal(stdout.chunks.length, 2);
  log.length = 0;
  stdout.writableNeedDrain = true;
  stdout.resize(8);
  stdin.send("a");
  await tick();
  assert.deepEqual(log, []);
  stdout.drain();
  await tick();
  assert.deepEqual(log, [3, "a"]);
  assert.ok(stdout.chunks[2].startsWith(full));
  stdout.resize(1);
  await tick();
  assert.equal(ui.height, 1);
  stdout.resize(10);
  await tick();
  assert.equal(ui.height, 3);
  host.emit("SIGWINCH");
  await tick();
  assert.ok(stdout.chunks[5].startsWith(full));
  stdout.rows = 11; // A scheduled draw can beat the stream's resize callback.
  redraw();
  await tick();
  assert.ok(stdout.chunks[6].startsWith(full));
  host.emit("SIGINT");
  await session;
  restored(host);
});

test("an inline draw error cleans up without replacing the primary failure", async t => {
  const { ui, wasm, host } = await setup(t);
  const error = new Error("prompt failed");
  await assert.rejects(runSession(ui, wasm, {
    inlineRows: 8192, draw() { throw error; },
  }, host), e => e === error);
  restored(host);
});

test("a manually stepped prompt uses the same height, relative output and first-row cursor policy", async t => {
  let row = 1;
  const screen = await TestScreen.create({
    inlineRows: 2, width: 12, height: 9000, mode: "mono",
    draw(ui) {
      ui.text(0, 0, "Q: ");
      ui.setTextCursor(3, row);
    },
    onEvent: assert.fail,
  });
  t.after(() => screen.close());
  const frame = await screen.render();
  assert.equal(frame.rows.length, 2);
  assert.ok(decode(frame.ansi).startsWith(full));
  assert.doesNotMatch(decode(frame.ansi), forbidden);
  assert.equal(screen.textCursor, null);
  screen.dispatch({ type: "mouse", button: "left", kind: "press", x: 3, y: 0 });
  row = 0;
  assert.equal(decode((await screen.render()).ansi), "\r\x1b[3C");
  assert.deepEqual(screen.textCursor, { x: 3, y: 0 });
  assert.equal((await screen.render()).ansi.length, 0);
  screen.resize(12, 6);
  assert.ok(decode((await screen.render()).ansi).startsWith(full));
  screen.resize(12, 1);
  assert.equal((await screen.render()).rows.length, 1);
});

test("manual relative and absolute destinations repaint independently after a switch", async t => {
  const ui = await Tidal.create(10, 3, binary);
  t.after(() => ui.destroy());
  const token = Symbol("terminal");
  ui.text(1, 0, "問");
  ui.text(2, 2, "tail");
  const absolute = ui.render(token);
  assert.match(decode(absolute), /\x1b\[1;1H/);
  const relative = ui.renderInline(token);
  assert.ok(decode(relative).startsWith(full));
  assert.doesNotMatch(decode(relative), forbidden);
  assert.equal(ui.renderInline(token).length, 0);
  assert.throws(() => ui.renderInline("invalid"), TypeError);
  assert.equal(ui.renderInline(token).length, 0);
  assert.deepEqual(ui.renderInline(Symbol("preview")), relative);
  assert.deepEqual(ui.render(), absolute);
  assert.equal(ui.render().length, 0);
});

test("runApp restores the terminal before disposal and keeps the first error", async t => {
  const aborted = { signal: AbortSignal.abort(), draw: assert.fail, onDispose: assert.fail };
  await runApp(aborted);
  await assert.rejects(runApp({ draw: assert.fail, onDispose: true }), /onDispose/);
  for (const failDraw of [true, false]) {
    let surface, disposals = 0;
    const { stdin, stdout: stderr } = terminal();
    t.mock.getter(process, "stdin", () => stdin);
    t.mock.getter(process, "stderr", () => stderr);
    try {
      await assert.rejects(runApp({
        terminal: "stderr", terminalOutput: "stream", wasm: binary,
        draw(ui, { stop }) {
          surface = ui;
          stop();
          if (failDraw) throw Error("first frame failed");
        },
        onDispose(ui) {
          assert.equal(ui, surface);
          assert.equal(ui.measure("海"), 2);
          assert.deepEqual(stdin.raw, [true, false]);
          disposals++;
          throw Error("cleanup failed");
        },
      }), failDraw ? /first frame failed/ : /cleanup failed/);
    } finally { t.mock.restoreAll(); }
    assert.equal(disposals, 1);
    assert.equal(surface.sizeRevision, undefined);
  }
});
