import test from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { readFile } from "node:fs/promises";
import { Tidal, Attr, FilterIndex, Focus, Split, Viewport, button, view, box, column, row, stack, modal, text, progress, spacer, virtualList } from "./index.js";

const utf8 = new TextDecoder("utf-8", { fatal: true });

async function screen(t, w = 40, h = 8, binary) {
  const ui = await Tidal.create(w, h, binary);
  t.after(() => ui.destroy());
  return ui;
}

test("default module, explicit Wasm and independent screens", async t => {
  const bytes = await readFile(new URL("./tidal.wasm", import.meta.url));
  const a = await screen(t);
  const b = await screen(t, 40, 8, bytes);
  const c = await screen(t, 40, 8, await WebAssembly.compile(bytes));
  for (const ui of [a, b, c]) ui.clear(0x123456);
  a.text(1, 1, "Hello");
  b.text(1, 1, "Other");
  c.text(1, 1, "Hello");
  const first = a.render();
  assert.deepEqual(first, c.render());
  assert.notDeepEqual(first, b.render());
  assert.match(utf8.decode(first), /Hello/);
  assert.equal(a.render().length, 0);
  a.invalidate();
  assert.deepEqual(a.render(), first);
});

test("Unicode width, cell clipping and text data boundaries", async t => {
  const ui = await screen(t);
  for (const [s, n] of [["",0],["ASCII",5],["大阪",4],["e\u0301",1],["🇯🇵",2]])
    assert.equal(ui.measure(s), n);
  assert.equal(ui.text(0, 0, "海風", { maxWidth: 3 }), 2);
  assert.equal(ui.text(39, 0, "海"), 0);
  assert.equal(ui.text(40, 0, "x"), 0);
  assert.equal(ui.text(0, 0, "x", { maxWidth: 0 }), 0);
  ui.text(0, 1, "A\x1b]2;title\x07B\r\n\u202e");
  const frame = utf8.decode(ui.render());
  assert.match(frame, /海/);
  assert.doesNotMatch(frame, /風|\x1b\]|\x07|\u202e/);
});

test("owned output survives growth, resize, and teardown", async t => {
  const ui = await screen(t);
  ui.text(0, 0, "immutable");
  const saved = ui.render();
  const copy = saved.slice();
  assert.equal(ui.measure("x".repeat(1 << 20)), 1 << 20);
  assert.throws(() => ui.measure("海".repeat(360000)), RangeError);
  ui.resize(120, 40);
  assert.equal(ui.width, 120);
  assert.equal(ui.height, 40);
  ui.text(100, 1, "resized");
  assert.match(utf8.decode(ui.render()), /resized/);
  ui.destroy();
  assert.deepEqual(saved, copy);
  assert.throws(() => ui.render(), /closed/);
  assert.throws(() => ui.measure("x"), /closed/);
  ui.destroy();
});

test("declarative tree matches direct drawing, exact flex remainders", async t => {
  const ui = await screen(t, 26, 5);
  const manual = await screen(t, 26, 5);
  const fg = 0xabcdef, bg = 0x181923, border = 0x123456;
  const tree = box({ fg, bg, border, paddingX: 1 },
    column({},
      row({ height: 1, gap: 1 }, text("海"), spacer(), text("X", { attrs: Attr.bold })),
      row({ height: 1, gap: 1 }, text("alpha", { flex: 1, align: "right" }),
        text("beta", { flex: 2, align: "center" })),
      progress(0.625)));
  ui.draw(tree);
  manual.panel(0, 0, 26, 5, { fg: border, bg });
  manual.text(2, 1, "海", { fg, bg });
  manual.text(23, 1, "X", { fg, bg, attrs: Attr.bold });
  manual.text(4, 2, "alpha", { fg, bg });
  manual.text(15, 2, "beta", { fg, bg });
  manual.progress(2, 3, 22, 0.625, { fg, bg });
  assert.deepEqual(ui.render(), manual.render());
  ui.draw(tree);
  assert.equal(ui.render().length, 0);
});

test("clipped subtrees, short rows and direct graphics", async t => {
  const ui = await screen(t, 10, 4);
  ui.fill(0, 0, 10, 4, ".");
  ui.draw(row({}, text("abcdef"), text("Z")), { x: 7, y: 0, height: 1 });
  ui.draw(box({ padding: 2 }, text("never")), { x: 8, y: 1, width: 2, height: 2 });
  ui.line(0, 12, 17, 15, 0xabcdef);
  const frame = utf8.decode(ui.render());
  assert.match(frame, /abc/);
  assert.doesNotMatch(frame, /def|Z|never/);
  assert.match(frame, /[\u2801-\u28ff]/u);
});

test("reject unsupported dimensions and values before coercion", async t => {
  for (const [w, h] of [[0,1],[-1,2],[1,1.2],[8193,1],[4096,4096]])
    await assert.rejects(Tidal.create(w, h), RangeError);
  const ui = await screen(t);
  assert.throws(() => ui.resize(Infinity, 1), RangeError);
  assert.throws(() => ui.text(-1, 0, "x"), RangeError);
  assert.throws(() => ui.fill(0,0,1,1,"two"), TypeError);
  assert.throws(() => ui.measure(42), TypeError);
  assert.throws(() => ui.progress(0,0,1,NaN), RangeError);
  assert.throws(() => ui.clear(0x1000000), RangeError);
  assert.throws(() => ui.text(0,0,"x",{ attrs: 64 }), RangeError);
  assert.throws(() => ui.draw(column({ gap: -1 }, text("x"))), RangeError);
  assert.throws(() => new Tidal(), TypeError);
  await assert.rejects(Tidal.create(1,1,new Uint8Array([0,97,115,109,1,0,0,0])), /ABI v1/);
});

import { EventEmitter } from "node:events";
import { Writable } from "node:stream";
import { setImmediate as tick } from "node:timers/promises";
import { decoder, runSession } from "./app.js";

async function core() {
  const bytes = await readFile(new URL("./tidal.wasm", import.meta.url));
  return (await WebAssembly.instantiate(bytes, {})).instance.exports;
}

test("Zig input decoder handles chunk boundaries, modifiers, focus, mouse, ESC and bounded paste", async () => {
  const wasm = await core();
  const events = [];
  const input = decoder(wasm, e => {
    events.push(e);
    if (events.length === 1) wasm.memory.grow(1);
  }, 6);
  try {
    const raw = Buffer.from("海\x1b[1;5A\x1b[<4;20;9M\x1b[I\x1b[O\x1b[200~a\x1b[2z\x03q\x1b[201~u\x1b");
    for (const byte of raw) input.feed(Uint8Array.of(byte));
    input.timeout();
    assert.equal(events.length, 8);
    assert.equal(events[0].text, "海");
    assert.equal(events[1].code, "up");
    assert.ok(events[1].ctrl);
    assert.deepEqual(events[2], { type: "mouse", kind: "press", x: 19, y: 8, button: "left",
      shift: true, ctrl: false, alt: false });
    assert.deepEqual(events[3], { type: "focus", focused: true });
    assert.deepEqual(events[4], { type: "focus", focused: false });
    assert.deepEqual(events[5], { type: "paste", text: "a\x1b[2z\x03", truncated: true });
    assert.equal(events[6].text, "u");
    assert.equal(events[7].code, "escape");
  } finally { input.destroy(); }
});

test("bracketed paste preserves a leading U+FEFF in consecutive payloads", async t => {
  const events = [];
  const input = decoder(await core(), event => events.push(event), 4);
  t.after(() => input.destroy());
  const paste = text => "\x1b[200~" + text + "\x1b[201~";
  const raw = Buffer.from(paste("\ufeffA") + paste("\ufeff") + paste("\ufeffBC"));
  input.feed(raw.subarray(0, 7)); // Split the first UTF-8 sequence.
  input.feed(raw.subarray(7));
  assert.deepEqual(events, [
    { type: "paste", text: "\ufeffA", truncated: false },
    { type: "paste", text: "\ufeff", truncated: false },
    { type: "paste", text: "\ufeffB", truncated: true },
  ]);
});

function terminal() {
  const host = new EventEmitter();
  host.stdin = Object.assign(new EventEmitter(), {
    setRawMode(raw) { this.isRaw = raw; },
    resume() { this.readableFlowing = true; },
    pause() { this.readableFlowing = false; },
  });
  host.stdout = Object.assign(new EventEmitter(), {
    columns: 20, rows: 6, writable: true, output: [],
    write(bytes) { this.output.push(bytes); return !this.writableNeedDrain; },
  });
  return host;
}

test("the session resolves color hints with the same precedence as native applications", async t => {
  const wasm = await core();
  for (const [env, mode, expected] of [
    [{ TERM: "Screen-256Color" }, undefined, "indexed"],
    [{ TERM: "xterm-256color", WT_SESSION: "yes" }, undefined, "rgb"],
    [{ TERM: "xterm-256color", COLORTERM: "24BIT" }, undefined, "rgb"],
    [{ TERM: "DUMB", COLORTERM: "truecolor" }, undefined, "mono"],
    [{ NO_COLOR: "1", WT_SESSION: "yes" }, undefined, "mono"],
    [{ NO_COLOR: "1" }, "rgb", "rgb"],
  ]) {
    const host = terminal(), ui = await screen(t);
    host.env = env;
    const session = runSession(ui, wasm, {
      mode, draw(grid) { grid.text(0, 0, "paint"); },
    }, host);
    await tick();
    host.stdin.emit("data", Buffer.of(3));
    await session;
    const output = Buffer.concat(host.stdout.output.map(s => Buffer.from(s))).toString();
    assert.match(output, /paint/);
    for (const code of ["38;", "48;"]) {
      assert.equal(output.includes(code + "2;"), expected === "rgb", JSON.stringify(env));
      assert.equal(output.includes(code + "5;"), expected === "indexed", JSON.stringify(env));
    }
  }
});

test("job control is opt-in and rejects unsupported hosts and output modes before entry", async t => {
  const host = terminal(), ui = await screen(t), wasm = await core();
  host.on("SIGTSTP", assert.fail).on("SIGCONT", assert.fail);
  for (const options of [{ jobControl: 1 }, {}, { terminalOutput: "stream" }, { inlineRows: 2 },
    { overlay: { present: assert.fail, close: assert.fail } }, { measureCells: true }, { images: "auto" }]) {
    await assert.rejects(runSession(ui, wasm, { draw: assert.fail, jobControl: true, ...options }, host), /jobControl/);
  }
  assert.equal(host.stdin.isRaw, undefined);
  assert.deepEqual(host.stdout.output, []);
  const session = runSession(ui, wasm, { draw() {} }, host);
  assert.deepEqual(host.listeners("SIGTSTP"), [assert.fail]);
  assert.deepEqual(host.listeners("SIGCONT"), [assert.fail]);
  host.emit("SIGTERM");
  await session;
  assert.deepEqual(host.listeners("SIGTSTP"), [assert.fail]);
  assert.deepEqual(host.listeners("SIGCONT"), [assert.fail]);
});

test("event-driven session coalesces redraws, respects backpressure and restores modes", async t => {
  const host = terminal();
  const { stdin, stdout } = host;
  const ui = await screen(t);
  const received = [];
  let draws = 0;
  const session = runSession(ui, await core(), {
    mouse: true, focus: true,
    draw(grid) { draws++; grid.text(0,0,"ready"); },
    onEvent(e) { received.push(e); },
  }, host);
  await tick();
  assert.equal(draws, 1);
  assert.ok(stdin.isRaw);
  assert.ok(stdout.output[0].includes("\x1b[?1004h"));
  assert.ok(stdout.output[0].includes("\x1b[?1006h\x1b[?1002h"));
  assert.ok(!stdout.output[0].includes("1003"));
  stdout.writableNeedDrain = true;
  stdout.columns = 32;
  stdout.emit("resize");
  stdin.emit("data", Buffer.from("\x1b[200~\x03\x1b[201~xy"));
  await tick();
  assert.equal(draws, 1);
  assert.deepEqual(received, []);
  stdout.writableNeedDrain = false;
  stdout.emit("drain");
  await tick();
  assert.equal(ui.width, 32);
  assert.equal(draws, 2);
  assert.equal(received[0].type, "paste");
  assert.equal(received[0].text, "\x03");
  assert.equal(received[2].text, "y");
  stdin.emit("data", Buffer.of(3));
  await session;
  assert.equal(stdin.isRaw, false);
  assert.equal(stdin.readableFlowing, false);
  assert.equal(host.eventNames().length + stdout.eventNames().length + stdin.eventNames().length, 0);
  assert.ok(stdout.output.at(-1).includes("\x1b[?1049l"));
  assert.ok(stdout.output.at(-1).includes("\x1b[?1002l\x1b[?1006l"));
});

test("hover is opt-in and preserves event order while output is blocked", async t => {
  const ui = await screen(t);
  const host = terminal(), wasm = await core();
  t.mock.method(performance, "now", () => 0); // Keep this burst within one callback budget.
  const { stdin, stdout } = host;
  const events = [];
  let draws = 0;
  const options = {
    hover: true,
    draw() { draws++; },
    onEvent(event) {
      if (event.text === "q") throw Error("event failed");
      events.push(event);
    },
  };
  await assert.rejects(runSession(ui, wasm, options, host), /requires mouse/);
  await assert.rejects(runSession(ui, wasm, { ...options, mouse: true, hover: 1 }, host), TypeError);
  assert.deepEqual(stdout.output, []);
  assert.equal(stdin.isRaw, undefined);
  const session = runSession(ui, wasm, { ...options, mouse: true }, host);
  await tick();
  assert.ok(stdout.output[0].includes("\x1b[?1006h\x1b[?1003h"));
  assert.doesNotMatch(stdout.output[0], /1002|1016/);
  stdout.writableNeedDrain = true;
  stdout.emit("resize"); // A notification with unchanged geometry cannot block input.
  stdin.emit("data", Buffer.from("\x1b[<39;7;"));
  stdin.emit("data", Buffer.from("4M" + "\x1b[<35;3;2M".repeat(512) +
    "\x1b[<0;3;2M\x1b[<32;4;4M\x1b[<0;5;5m海"));
  assert.deepEqual(events[0], { type: "mouse", kind: "move", button: "none",
    x: 6, y: 3, shift: true, alt: false, ctrl: false });
  assert.equal(events.length, 517);
  assert.deepEqual(events.slice(-5).map(e => e.kind ?? e.text), ["move", "press", "move", "release", "海"]);
  assert.equal(events.at(-3).button, "left");
  assert.equal(draws, 1);
  stdout.writableNeedDrain = false;
  stdout.emit("drain");
  await tick();
  assert.equal(draws, 2);
  stdin.emit("data", Buffer.from("q"));
  await assert.rejects(session, /event failed/);
  assert.ok(stdout.output.at(-1).includes("\x1b[?1003l\x1b[?1006l"));
  assert.doesNotMatch(stdout.output.at(-1), /1002|1016/);
  assert.equal(stdin.isRaw, false);
});

test("handler failure rejects and restores the previous raw state", async t => {
  const host = terminal();
  host.stdin.isRaw = true;
  const ui = await screen(t);
  await assert.rejects(runSession(ui, await core(), {
    draw() { throw new Error("draw failed"); },
  }, host), /draw failed/);
  assert.equal(host.stdin.isRaw, true);
  assert.equal(host.stdin.listenerCount("data"), 0);
  assert.equal(host.listenerCount("SIGINT"), 0);
  assert.ok(host.stdout.output.at(-1).includes("\x1b[?2004l"));
});

test("failing to acquire raw input never enters screen mode or starts reading", async t => {
  const host = terminal();
  const ui = await screen(t);
  host.stdin.setRawMode = () => host.stdin.emit("error", new Error("raw input unavailable"));
  await assert.rejects(runSession(ui, await core(), { draw: assert.fail }, host), /raw input unavailable/);
  assert.deepEqual(host.stdout.output, []);
  assert.equal(host.stdin.readableFlowing, undefined);
  assert.deepEqual(host.stdin.eventNames(), []);
  assert.deepEqual(host.stdout.eventNames(), []);
  assert.deepEqual(host.eventNames(), []);
});

test("piped standard streams never receive terminal setup or cleanup controls", () => {
  const script = `
    import assert from "node:assert/strict";
    import { runApp } from "./index.js";
    const initial = process.stdin.readableFlowing;
    for (const terminal of ["stdio", "stderr"]) {
      await assert.rejects(runApp({ terminal, draw: assert.fail }), /interactive terminal/);
      assert.equal(process.stdin.readableFlowing, initial);
    }
  `;
  const child = spawnSync(process.execPath, ["--input-type=module", "-e", script], {
    cwd: new URL(".", import.meta.url), encoding: "utf8", timeout: 5000,
  });
  assert.equal(child.status, 0, child.stderr);
  assert.equal(child.stdout, "");
  assert.equal(child.stderr, "");
});

test("stderr owns frames, overlays, and cleanup while stdout remains untouched", async t => {
  const host = terminal();
  host.stderr = Object.assign(terminal().stdout, { fd: 2, columns: 25, isTTY: true });
  host.env = { TERM: "xterm-kitty" };
  const ui = await screen(t);
  const wasm = await core();
  const guarded = { ...wasm, _tidal_images_begin: () => assert.fail("auto must stay in cells") };
  for (const overlay of [undefined, {
    async present(write) { await write(Buffer.from("pane")); },
    async close(write) { await write(Buffer.from("remove")); },
  }]) {
    const session = runSession(ui, guarded, {
      images: "auto", overlay,
      draw(grid) { grid.text(0, 0, "ready"); },
    }, host, 1, host.stderr);
    await tick();
    assert.equal(ui.width, 25);
    host.emit("SIGTERM");
    await session;
    assert.equal(host.stdin.isRaw, false);
    assert.deepEqual(host.stdout.output, []);
    assert.deepEqual(host.stderr.eventNames(), []);
    assert.deepEqual(host.eventNames(), []);
    assert.deepEqual(host.stdin.eventNames(), []);
    assert.ok(host.stderr.output.at(-1).includes("\x1b[?1049l"));
  }
  assert.match(Buffer.concat(host.stderr.output.map(chunk => Buffer.from(chunk))).toString(), /ready.*paneremove/s);
});

function wrappedTTY(write, options) {
  return Object.assign(new Writable({ write, ...options }), { columns: 20, rows: 6, isTTY: true });
}

test("a borrowed Writable acknowledges frames, overlays and reset before handoff", async t => {
  const host = terminal(), wasm = await core();
  const writes = [];
  const out = host.stderr = wrappedTTY((chunk, encoding, callback) => {
    // Delay past the first scheduled render, even with room in the buffer.
    setImmediate(() => setImmediate(() => { writes.push(chunk.toString()); callback(); }));
  });
  for (let i = 0; i < 3; i++) {
    let finish;
    await runSession(await screen(t), wasm, {
      terminalOutput: "stream",
      draw(grid, { stop }) {
        assert.match(writes.at(-1), /\x1b\[\?1049h/);
        grid.text(0, 0, "frame");
        finish = stop;
      },
      overlay: {
        async present(write) {
          assert.match(writes.at(-1), /frame/);
          await write(Buffer.from("pane"));
          assert.equal(writes.at(-1), "pane");
          finish();
        },
        async close(write) {
          await write(Buffer.from("remove"));
          assert.equal(writes.at(-1), "remove");
        },
      },
    }, host, undefined, out);
    assert.match(writes.at(-1), /\x1b\[\?1049l/);
    assert.equal(writes.length, 5);
    writes.length = 0;
    assert.equal(out.writableLength, 0);
    assert.ok(out.writable);
    assert.equal(host.stdin.isRaw, false);
    assert.deepEqual(host.stdout.output, []);
    assert.deepEqual(out.eventNames(), []);
  }
});

test("late Writable failures reject a stopped session and preserve a prior application error", async t => {
  const wasm = await core();
  for (const phase of ["setup", "frame", "reset", "draw", "input"]) {
    const host = terminal(), original = new Error(phase);
    const appFailure = phase === "draw" || phase === "input";
    const outputPhase = appFailure ? "reset" : phase;
    const outputError = appFailure ? new Error("reset failed") : original;
    const out = host.stdout = wrappedTTY((chunk, encoding, callback) => {
      const stage = chunk.includes("\x1b[?1049h") ? "setup" : chunk.includes("\x1b[?1049l") ? "reset" : "frame";
      setImmediate(() => callback(stage === outputPhase ? outputError : null));
    }, {
      // An error event may follow its write callback by another turn.
      destroy(error, callback) { setImmediate(() => callback(error)); },
    });
    const closed = new Promise(resolve => out.once("close", resolve));
    const session = runSession(await screen(t), wasm, {
      terminalOutput: "stream",
      draw(grid, { stop }) {
        if (phase === "draw") throw original;
        grid.text(0, 0, "frame");
        if (phase === "input") setImmediate(() => host.stdin.emit("data", Buffer.from("x")));
        else stop();
      },
      onEvent() { throw original; },
    }, host);
    await assert.rejects(session, error => error === original);
    await closed;
    assert.equal(host.stdin.isRaw, false);
    assert.deepEqual(out.eventNames(), []);
  }
});

test("a stalled Writable releases the TTY and contains a late error", { timeout: 4000 }, async t => {
  for (const stall of ["\x1b[?1049h", "frame", "\x1b[?1049l"]) {
    const host = terminal();
    let delayed;
    const out = host.stdout = wrappedTTY((chunk, encoding, callback) => {
      if (chunk.includes(stall)) delayed = callback;
      else callback();
    }, { highWaterMark: 1 });
    const session = runSession(await screen(t), await core(), {
      terminalOutput: "stream", draw(grid, { stop }) { grid.text(0, 0, "frame"); stop(); },
    }, host);
    if (stall === "\x1b[?1049h") host.emit("SIGINT");
    await assert.rejects(session, /stream reset timed out/);
    assert.equal(host.stdin.isRaw, false);
    assert.ok(out.writable);
    assert.deepEqual(out.eventNames(), []);
    const closed = new Promise(resolve => out.once("close", resolve));
    delayed(new Error("late failure"));
    await closed;
    assert.deepEqual(out.eventNames(), []);
  }
});

test("session suspends idle animation and allows explicit Ctrl+C ownership", async t => {
  const host = terminal();
  const ui = await screen(t);
  let hits = 0;
  const states = [];
  let finish;
  const session = runSession(ui, await core(), {
    fps: 120, focus: true, animating: () => false, quitOnCtrlC: false,
    onEvent(e, {stop}) {
      if (e.type === "key" && e.text === "c" && e.ctrl) hits++;
      finish = stop;
    },
    draw(grid, frame) {
      states.push(frame.focused);
      grid.text(0,0,"active");
    },
  }, host);
  await tick();
  await new Promise(resolve => setTimeout(resolve, 42));
  assert.deepEqual(states, [true]);
  host.stdin.emit("data", Buffer.from("\x1b[O"));
  await tick();
  host.stdin.emit("data", Buffer.from("\x1b[I\x03"));
  await tick();
  assert.deepEqual(states, [true, false, true]);
  assert.equal(hits, 1);
  finish();
  await session;
});

test("slow image output coalesces redraws and accepts input, then closes before TTY restoration", async t => {
  const host = terminal();
  const { stdin, stdout } = host;
  const ui = await screen(t);
  let frames = 0, events = 0, closed = false;
  const session = runSession(ui, await core(), {
    draw(grid) { frames++; grid.text(0,0,String(events)); },
    onEvent() { events++; },
    overlay: {
      async present(write) {
        if (frames === 1) stdout.writableNeedDrain = true;
        await write(Buffer.from("image"));
      },
      async close(write) {
        await write(Buffer.from("close"));
        closed=true;
      },
    }
  },host);
  await tick();
  stdin.emit("data", Buffer.from("x".repeat(128)));
  await tick();
  assert.equal(events,128);
  assert.equal(frames,1);
  stdout.writableNeedDrain = false;
  stdout.emit("drain");
  await tick(); await tick();
  assert.equal(frames,2);
  stdin.emit("data", Buffer.of(3));
  await session;
  assert.ok(closed);
  assert.equal(stdout.output.at(-2).toString(),"close");
  assert.equal(stdin.isRaw,false);
});
test("split Japanese over a slow PTY, bounded redraw rate, no spin at zero size", async t => {
  const host = terminal();
  const { stdin, stdout } = host;
  const ui = await screen(t);
  stdout.columns = 0;
  let frames=0;
  const keys=[];
  const session = runSession(ui, await core(), {
    maxRedrawFps:5,
    draw(){frames++;},
    onEvent(e){keys.push(e.text);}
  },host);
  await tick();
  assert.equal(frames,0);
  stdout.columns = 60;
  stdout.emit("resize");
  await tick();
  const data = Buffer.from("語");
  stdin.emit("data", data.subarray(0,1));
  await new Promise(resolve => setTimeout(resolve,65));
  stdin.emit("data", data.subarray(1));
  stdin.emit("data", Buffer.from("xyz"));
  assert.deepEqual(keys,["語","x","y","z"]);
  assert.equal(frames,1);
  stdin.emit("data", Buffer.of(3));
  await session;
  assert.equal(stdin.isRaw,false);
});

test("AbortSignal cancels active sessions and closes image placement before restoring the terminal", async t => {
  const host = terminal();
  const controller = new AbortController();
  const ui = await screen(t);
  const order = [];
  const session = runSession(ui, await core(), {
    signal: controller.signal, terminalOutput: "stream",
    draw(grid) { grid.text(0,0,"active"); },
    overlay: {
      async present() { order.push("present"); },
      async close() {
        assert.ok(host.stdin.isRaw);
        order.push("close");
      },
    },
  }, host);
  await tick();
  controller.abort();
  await session;
  assert.deepEqual(order, ["present","close"]);
  assert.equal(host.stdin.isRaw, false);
  assert.ok(host.stdout.output.at(-1).includes("\x1b[?1049l"));
  assert.equal(host.eventNames().length + host.stdout.eventNames().length + host.stdin.eventNames().length, 0);
});

test("measureImage clips to live screens and nested panes without committing a frame", async t => {
  const ui = await screen(t, 12, 6);
  const bounds = { x: 2, y: 1, width: 11, height: 3 };
  const pane = ui.region({ x: 1, y: 1, width: 9, height: 4 }).region({ x: 2, y: 1 });
  const small = { width: 16, height: 16, rasterWidth: 8, rasterHeight: 8, kind: "cells" };
  ui.text(0, 0, "ready");
  const saved = ui.measureImage(bounds);
  assert.match(utf8.decode(ui.render()), /ready/);
  assert.deepEqual(pane.measureImage(), {
    width: 56, height: 48, rasterWidth: 28, rasterHeight: 24, kind: "cells",
  });
  assert.deepEqual(pane.measureImage({ x: 5, y: 2, width: 50 }), small);
  assert.equal(pane.measureImage({ x: 7 }), null);
  assert.equal(ui.measureImage({ y: 6 }), null);
  assert.equal(ui.measureImage({ width: 0 }), null);
  for (const target of [ui, pane]) {
    assert.throws(() => target.measureImage("full"), TypeError);
    assert.throws(() => target.measureImage({ width: "5" }), RangeError);
    assert.throws(() => target.measureImage({ y: -1 }), RangeError);
  }
  assert.equal(ui.render().length, 0);
  ui.measure("字".repeat(5000));
  ui.resize(5, 3);
  ui.setMode("mono");
  assert.deepEqual(pane.measureImage(), small);
  ui.resize(3, 2);
  assert.equal(pane.measureImage(), null);
  ui.destroy();
  assert.throws(() => pane.measureImage(), /closed/);
  assert.deepEqual(saved, { width: 80, height: 48, rasterWidth: 40, rasterHeight: 24, kind: "cells" });
});

test("image raster recommendations respect pixel and axis caps without shrinking the target", async t => {
  const ui = await screen(t, 512, 256);
  const square = ui.measureImage();
  assert.equal(square.width, 4096);
  assert.equal(square.height, 4096);
  assert.equal(square.rasterWidth, square.rasterHeight);
  assert.ok(square.rasterWidth > 0 && square.rasterWidth * square.rasterHeight <= 1048576);
  ui.resize(8192, 1);
  const strip = ui.measureImage();
  assert.equal(strip.width, 65536);
  assert.equal(strip.rasterWidth, 4096);
  assert.equal(strip.rasterHeight, 1);
});

test("drawRGB fits after clipping, layers text and commits only changes", async t => {
  const ui = await screen(t, 5, 2);
  assert.equal(ui.supportsDrawRGB, true);
  const src = new Uint8ClampedArray(26).subarray(1, 25);
  for (const i of [0, 2, 5, 7]) src.set([250, 22, 2], i * 3);
  const draw = () => {
    ui.clear();
    ui.drawRGB(2, 4, src, { x: 4, y: 1, width: 32, height: 3 });
    ui.text(0, 1, "海風");
  };
  draw();
  assert.equal(ui.snapshot(), "     \n海風▚");
  assert.match(utf8.decode(ui.render()), /38;2;250;22;2;48;2;0;0;0m▚/);
  draw();
  ui.drawRGB(2, 4, src, { width: 0 });
  ui.drawRGB(2, 4, src, { y: 2 });
  src.fill(0);
  assert.equal(ui.render().length, 0);
  draw();
  assert.equal(ui.snapshot(), "     \n海風 ");
  assert.ok(ui.render().length);
});

test("drawRGB validates sources and placement before touching the frame", async t => {
  const ui = await screen(t, 4, 1);
  const pixel = Buffer.from([50, 100, 200]);
  ui.text(0, 0, "keep");
  ui.render();
  for (const placement of [{ mode: "kitty" }, { fit: "scale" }, { background: -1 },
                           { x: NaN }, { height: -1 }, { width: 0.2 }])
    assert.throws(() => ui.drawRGB(1, 1, pixel, placement), RangeError);
  assert.throws(() => ui.drawRGB(1, 1, [0, 0, 0]), TypeError);
  assert.throws(() => ui.drawRGB(1, 1, pixel.subarray(1)), /length/);
  assert.throws(() => ui.drawRGB(8192, 2049, pixel), /pixels/);
  assert.throws(() => ui.drawRGB(8193, 1, pixel), /srcWidth/);
  assert.equal(ui.render().length, 0);
  ui.destroy();
  assert.throws(() => ui.drawRGB(1, 1, pixel), /closed/);
});

test("drawRGB uses mono glyphs on colorless terminals and survives large source transfers", async t => {
  const ui = await screen(t, 4, 1);
  const src = Buffer.alloc(1024 * 512 * 3);
  for (let y = 0; y < 512; y++) src.fill(255, (1024*y + 512)*3, (1024*y + 1024)*3);
  ui.measure("text");
  ui.drawRGB(1024, 512, src, { mode: "mono", fit: "stretch" });
  assert.equal(ui.snapshot(), "  @@");
  ui.setMode("mono");
  ui.drawRGB(1024, 512, src, { fit: "cover" });
  ui.text(0, 0, "x");
  assert.equal(ui.snapshot(), "x @@");
  assert.doesNotMatch(utf8.decode(ui.render()), /[34]8;[25];/);
});

test("overlay errors on resize reject through the session and restore the TTY", async t => {
  const host = terminal();
  const ui = await screen(t);
  const session = runSession(ui, await core(), {
    draw() {},
    overlay: { async present() {}, async close() {}, invalidate() { throw Error("bad resize"); } },
  }, host);
  await tick();
  host.stdout.emit("resize");
  await assert.rejects(session, /bad resize/);
  assert.equal(host.stdin.isRaw, false);
  assert.equal(host.stdout.listenerCount("resize"), 0);
});

test("a stalled overlay cannot retain raw mode or write after restoration", { timeout: 3000 }, async t => {
  const host = terminal();
  const ui = await screen(t);
  let delayed;
  const session = runSession(ui, await core(), {
    draw() {},
    overlay: {
      async present() {},
      close(write) { delayed = write; return new Promise(() => {}); },
    },
  }, host);
  await tick();
  host.stdin.emit("data", Buffer.of(3));
  await assert.rejects(session, /Overlay close timed out/);
  assert.equal(host.stdin.isRaw, false);
  await assert.rejects(delayed(Buffer.from("late")), /closed/);
  assert.ok(host.stdout.output.at(-1).includes("\x1b[?1049l"));
});

test("image pane selection is opt-in, local and compatible with older cell modules", async t => {
  const ui = await screen(t);
  const host = terminal();
  host.stdout.isTTY = true;
  const wasm = await core();
  const old = { ...wasm, _tidal_images_begin: undefined };
  const draw = () => {};
  const overlay = { async present() {}, async close() {} };
  await assert.rejects(runSession(ui, wasm, { images: "png", draw }, host), /protocol/);
  await assert.rejects(runSession(ui, wasm, { images: "kitty", draw, overlay }, host), /exclusive/);
  await assert.rejects(runSession(ui, old, { images: "kitty", draw }, host, 1), /matching/);
  assert.equal(host.stdout.output.length, 0);

  let requests = 0;
  const hooks = { ...wasm, _tidal_images_begin: () => { requests++; return 0; } };
  for (const [env, options, module = hooks] of [
    [{}, { images: "cells" }], [{}, {}], [{}, { images: "auto", overlay }],
    [{ SSH_TTY: "/dev/pts/4" }, { images: "auto" }], [{ STY: "screen" }, { images: "auto" }],
    [{ TMUX: "session" }, { images: "auto" }], [{ NO_COLOR: "1" }, { images: "auto" }],
    [{}, { images: "kitty", mode: "mono" }], [{}, { images: "auto" }, old],
  ]) {
    host.env = { TERM: "xterm-kitty", ...env };
    await runSession(ui, module, { ...options, draw(grid, frame) { frame.stop(); } }, host, 1);
    assert.equal(requests, 0);
  }
  host.env = { TERM_PROGRAM: "ghostty" };
  await runSession(ui, hooks, { images: "auto", draw(grid, frame) { frame.stop(); } }, host, 1);
  assert.equal(requests, 1);
});

test("cellAt expands glyphs and returns original style without consuming the diff", async t => {
  const ui = await screen(t, 8, 1);
  ui.setMode("mono");
  const style = { fg: 0x123456, bg: 0xabcdef, attrs: Attr.italic | Attr.strike };
  const family = "👩‍👩‍👧‍👦";
  ui.text(0, 0, family + "か\u3099", style);
  const copy = ui.cellAt(0, 0);
  assert.deepEqual(copy, { text: family, width: 2, ...style });
  assert.deepEqual(ui.cellAt(1, 0), { text: "", width: 0, ...style });
  assert.deepEqual(ui.cellAt(2, 0), { text: "か\u3099", width: 2, ...style });
  copy.text = "!";
  assert.equal(ui.cellAt(0, 0).text, family);
  for (const x of [-1, 0.5, 8, 2 ** 32]) assert.equal(ui.cellAt(x, 0), null);
  assert.ok(utf8.decode(ui.render()).includes(family));
  assert.equal(ui.cellAt(0, 0).fg, style.fg);
  assert.equal(ui.render().length, 0);
});

test("ANSI lines expand tabs, skip control payloads and respect the trusted base style", async t => {
  const ui = await screen(t, 12, 3);
  const input = "\x1b]8;;https://example.org\x07\x1b[1;7;38;2;1;2;3;48;2;4;5;6m海" +
    "\x1b]8;;\x07\x1b[2J\tX\x1b[0m!\nignored";
  const bytes = new TextEncoder().encode(input);
  const base = { fg: 5, bg: 10, attrs: Attr.underline };
  const styled = { text: "海", width: 2, fg: 0x010203, bg: 0x040506,
    attrs: base.attrs | Attr.bold | Attr.reverse };
  assert.equal(ui.ansiWidth(input), 6);
  assert.equal(ui.ansiWidth(bytes, { tabStop: 8 }), 10);
  assert.equal(ui.ansiWidth(bytes, { tabStop: 0 }), 5);
  assert.equal(ui.ansiLine(0, 0, bytes, base), 6);
  assert.deepEqual(ui.cellAt(0, 0), styled);
  assert.deepEqual(ui.cellAt(5, 0), { ...base, text: "!", width: 1 });
  ui.ansiLine(0, 1, input, { ...base, colors: "foreground" });
  assert.deepEqual(ui.cellAt(0, 1), { ...styled, bg: 10, attrs: base.attrs | Attr.bold });
  ui.ansiLine(0, 2, input, { ...base, colors: "plain" });
  assert.deepEqual(ui.cellAt(0, 2), { ...styled, ...base });
  assert.deepEqual(ui.snapshot().split("\n"), Array(3).fill("海  X!      "));
  assert.doesNotMatch(utf8.decode(ui.render()), /example|\x1b\[2J|\x1b\]|ignored/);
  for (const options of [{ tabStop: 256 }, { scroll: -1 }, { colors: "raw" }, { attrs: 64 }])
    assert.throws(() => ui.ansiLine(0, 0, input, options), RangeError);
  assert.equal(ui.ansiWidth(""), 0);
  assert.equal(ui.ansiWidth("a".repeat(1 << 20)), 1 << 20);
  assert.throws(() => ui.ansiLine(0, 0, new Uint8Array((1 << 20) + 1)), RangeError);
  assert.throws(() => ui.ansiWidth("海".repeat(400000)), RangeError);
  assert.equal(ui.render().length, 0);
});

test("nested panes clip styled lines and expose only their own cursor and cells", async t => {
  const ui = await screen(t, 8, 3);
  ui.fill(0, 0, 8, 3, ".");
  const pane = ui.region({ x: 1, y: 1 }).region({ x: 1, width: 3, height: 1 });
  const other = ui.region({ x: 5 });
  assert.equal(pane.ansiWidth("海a海"), 5);
  assert.equal(pane.ansiLine(0, 0, "\x1b[4m海a海", { scroll: 1 }), 3);
  assert.equal(pane.ansiLine(0, 1, "oops"), 0);
  assert.equal(pane.cellAt(0, 0).attrs, Attr.underline);
  assert.equal(pane.cellAt(-1, 0), null);
  assert.equal(pane.cellAt(3, 0), null);
  assert.equal(ui.snapshot().split("\n")[1], ".. a ...");
  assert.equal(ui.textCursor, null);
  pane.setTextCursor(1, 0);
  assert.deepEqual(pane.textCursor, { x: 1, y: 0 });
  assert.deepEqual(ui.textCursor, { x: 3, y: 1 });
  assert.equal(other.textCursor, null);
  assert.throws(() => pane.setTextCursor(3, 0), RangeError);
  assert.throws(() => ui.setTextCursor(0, 3), RangeError);
  other.clearTextCursor();
  assert.ok(utf8.decode(ui.render()).endsWith("\x1b[2;4H"));
  assert.equal(ui.render().length, 0);
  ui.setTextCursor(2, 1);
  assert.equal(utf8.decode(ui.render()), "\x1b[2;3H");
  pane.clear();
  assert.equal(ui.textCursor, null);
  ui.setTextCursor(0, 0);
  pane.clear();
  assert.deepEqual(ui.textCursor, { x: 0, y: 0 });
  ui.clear();
  assert.equal(ui.textCursor, null);
  pane.setTextCursor(2, 0);
  ui.resize(2, 1);
  assert.equal(ui.textCursor, null);
  assert.throws(() => pane.setTextCursor(0, 0), RangeError);
  ui.destroy();
  assert.throws(() => ui.cellAt(0, 0), /closed/);
  assert.throws(() => ui.ansiWidth("a"), /closed/);
});

test("find returns original UTF-8 byte ranges without changing the screen or diff", async t => {
  const ui = await screen(t, 3, 1);
  ui.text(0, 0, "yes");
  ui.render();
  assert.deepEqual(ui.find("海Kſ", "ks"), { start: 3, end: 8 });
  assert.deepEqual(ui.region().find("ςσ", "Σ"), { start: 0, end: 2 });
  assert.deepEqual(ui.find("a\0\nb", "\0\n"), { start: 1, end: 3 });
  assert.deepEqual(ui.find("", ""), { start: 0, end: 0 });
  assert.equal(ui.find("ß", "SS"), null);
  assert.equal(ui.find("é", "e\u0301"), null);
  assert.equal(ui.find(Uint8Array.of(0xff), "�"), null);
  assert.throws(() => ui.find("a", Uint8Array.of(0xff)), RangeError);
  assert.throws(() => ui.find("\ud800", ""), RangeError);
  assert.throws(() => ui.find("a", "海".repeat(171)), RangeError);
  const large = new Uint8Array((1 << 20) + 1);
  large[large.length - 1] = 65;
  assert.deepEqual(ui.find(large, "a"), { start: large.length - 1, end: large.length });
  assert.equal(ui.snapshot(), "yes");
  assert.equal(ui.render().length, 0);
  ui.destroy();
  assert.throws(() => ui.find("a", "b"), /closed/);
});

test("an appended batch can be searched alone with original row indices", async t => {
  const index = await FilterIndex.create(["CAFÉ", "sea", "café"]);
  t.after(() => index.destroy());
  const hits = new Uint32Array(6).fill(99);
  const count = index.filterInto("afé", hits);
  const first = index.length;
  for (const label of ["", "海".repeat(25000), "café", "Café", "cafE"]) index.append(label);
  const added = index.filterInto("afé", hits.subarray(count), first);
  assert.equal(added, 2);
  assert.deepEqual(hits, Uint32Array.of(0, 2, 5, 6, 99, 99));
  assert.deepEqual(index.filter("afé"), hits.slice(0, count + added));
  assert.deepEqual(index.filter("afé", first), Uint32Array.of(5, 6));
  assert.deepEqual(index.filter("", index.length), new Uint32Array());
  assert.equal(index.filterInto("", hits.subarray(2, 3), first), 5);
  assert.deepEqual(hits, Uint32Array.of(0, 2, 3, 6, 99, 99));
  assert.equal(index.filterInto("CAFÉ", new Uint32Array(), first), 2);
  for (const invalid of [-1, null, 2.5, NaN, "1", index.length + 1, 2 ** 32]) {
    assert.throws(() => index.filterInto("", hits, invalid), RangeError);
  }
  assert.throws(() => index.filterInto(Uint8Array.of(255), hits, index.length), RangeError);
  assert.deepEqual(hits, Uint32Array.of(0, 2, 3, 6, 99, 99));
  index.clear();
  assert.throws(() => index.filter("q", first), RangeError);
});

test("FilterIndex copies labels, preserves row order and only writes matched slots", async t => {
  const raw = Uint8Array.of(255, 75, 83);
  const wasm = await WebAssembly.compile(await readFile(new URL("./tidal.wasm", import.meta.url)));
  const index = await FilterIndex.create(["", "海Kſ", "k", "s", raw, "kS", "", "a\0\nb"], wasm);
  t.after(() => index.destroy());
  raw.fill(0);
  const matches = index.filter("ks");
  assert.deepEqual(matches, Uint32Array.of(1, 4, 5));
  assert.deepEqual(index.find(1, "KS"), { start: 3, end: 8 });
  assert.deepEqual(index.find(4, "ks"), { start: 1, end: 3 });
  assert.equal(index.find(4, "�"), null);
  assert.deepEqual(index.filter("\0\n"), Uint32Array.of(7));
  assert.deepEqual(index.find(0, ""), { start: 0, end: 0 });
  assert.throws(() => index.find(index.length, "ks"), RangeError);
  const out = Uint32Array.of(8, 9, 10, 11);
  assert.equal(index.filterInto(Uint8Array.of(75, 83), out.subarray(1, 3)), 3);
  assert.deepEqual(out, Uint32Array.of(8, 1, 4, 11));
  assert.equal(index.filterInto("", new Uint32Array(0)), 8);
  assert.equal(index.filterInto("海", out), 1);
  assert.deepEqual(out, Uint32Array.of(1, 1, 4, 11));
  for (const query of ["\udfff", Uint8Array.of(255), "a".repeat(513), "é".repeat(257)]) {
    assert.throws(() => index.filterInto(query, out), RangeError);
    assert.deepEqual(out, Uint32Array.of(1, 1, 4, 11));
  }
  assert.throws(() => index.filterInto("", new Uint8Array(4)), TypeError);
  assert.throws(() => index.append(22), TypeError);
  assert.equal(index.length, 8);
  index.clear();
  assert.deepEqual(index.filter(""), new Uint32Array());
  assert.equal(index.append("é".repeat(256)), 0);
  assert.deepEqual(index.filter("É".repeat(256)), Uint32Array.of(0));
  index.destroy();
  assert.throws(() => index.filter(""), /closed/);
  assert.throws(() => index.append("a"), /closed/);
  assert.deepEqual(matches, Uint32Array.of(1, 4, 5));
});

test("host records can grow between queries while only visible matches become views", async t => {
  const ui = await screen(t, 20, 4);
  const index = await FilterIndex.create();
  t.after(() => index.destroy());
  const rows = [], hits = new Uint32Array(100000);
  for (const limit of [100, 5000, 100000]) {
    while (rows.length < limit) {
      const name = (rows.length % 10 === 0 ? "海" : "山") + rows.length;
      index.append(name);
      rows.push({ name });
    }
    assert.equal(index.filterInto("海", hits), limit / 10);
    assert.equal(hits[limit / 10 - 1], limit - 10);
    assert.equal(index.filterInto("", hits), limit);
    assert.equal(hits[limit - 1], limit - 1);
  }
  const count = index.filterInto("海", hits);
  let rendered = 0;
  ui.draw(virtualList({ count, first: count - 4 }, i => {
    rendered++;
    return text(rows[hits[i]].name);
  }));
  assert.equal(rendered, 4);
  assert.equal(ui.snapshot().split("\n")[3].trim(), "海99990");
  assert.deepEqual(index.find(hits[0], "海"), { start: 0, end: 3 });
  assert.equal(index.append("海".repeat(300000)), 100000);
  assert.deepEqual(index.filter("海海"), Uint32Array.of(100000));
  assert.equal(index.filterInto("海", hits), count + 1);
});

test("startup typeahead waits for the first usable layout, including paste, focus and Escape timeout", async t => {
  const host = terminal(), ui = await screen(t);
  const { stdin, stdout } = host;
  stdout.columns = 0;
  const received = [];
  let draws = 0;
  const session = runSession(ui, await core(), {
    focus: true,
    draw(grid) { draws++; grid.text(0, 0, "ready"); },
    onEvent(e) {
      assert.equal(draws, 1);
      assert.equal(ui.width, 30);
      received.push(e.type === "focus" ? e.focused : e.text || e.code);
    },
  }, host);
  stdin.emit("data", Buffer.from("ab\x1b[O\x1b[200~検索\x1b[201~\x1b[I\r\x1b"));
  await new Promise(resolve => setTimeout(resolve, 60));
  assert.equal(draws, 0);
  assert.deepEqual(received, []);
  stdout.columns = 30;
  stdout.emit("resize");
  await tick();
  assert.deepEqual(received, ["a", "b", false, "検索", true, "enter", "escape"]);
  stdin.emit("data", Buffer.of(3));
  await session;
  assert.equal(stdin.isRaw, false);
});

test("paste follows an uninterrupted focus owner across asynchronous chunks and redraws", async t => {
  const ui = await screen(t), focus = new Focus(), other = new Focus();
  const first = ui.textArea(), second = ui.textArea(), replacement = ui.textArea();
  const tree = (editor = first) => column({}, view(editor, { id: "a" }), view(second, { id: "b" }));
  const events = [];
  const parser = decoder(await core(), event => {
    events.push(event);
    assert.ok(focus.dispatch(event));
  }, 64);
  t.after(() => parser.destroy());
  const begin = value => parser.feed(Buffer.from("\x1b[200~" + value));
  const finish = () => parser.feed(Buffer.from("\x1b[201~"));
  ui.draw(tree(), { focus });
  begin("kept");
  await tick();
  ui.draw(tree(), { focus });
  ui.draw(tree(), { focus: other }); // An independent router cannot steal or invalidate the paste.
  other.next();
  finish();
  assert.equal(first.value, "kept");

  begin("wrong editor");
  await tick();
  focus.next();
  finish();
  assert.equal(second.value, "");
  assert.deepEqual(events.at(-1), { type: "paste", text: "wrong editor", truncated: false });
  begin("returned");
  focus.focus("a");
  focus.focus("b");
  finish();
  assert.equal(second.value, "");

  focus.focus("a");
  begin("dialog");
  ui.draw(modal({ id: "dialog" }, tree()), { focus });
  ui.draw(tree(), { focus });
  finish();
  begin("replacement");
  ui.draw(tree(replacement), { focus });
  finish();
  assert.equal(first.value, "kept");
  assert.equal(replacement.value, "");
  begin("removed");
  ui.draw(text("loading"), { focus });
  ui.draw(tree(), { focus });
  finish();
  assert.equal(first.value, "kept");
  parser.feed(Buffer.from("\t\x1b[200~ok\x1b[201~"));
  assert.equal(second.value, "ok");
  focus.dispatch({ type: "paste", text: "!", truncated: false });
  assert.equal(second.value, "ok!");
});

test("startup and resize paste typeahead respects preceding Tab and subsequent focus changes", async t => {
  const host = terminal(), ui = await screen(t), focus = new Focus(), clock = frameClock(t);
  const first = ui.textArea(), second = ui.textArea();
  const send = data => host.stdin.emit("data", Buffer.from(data));
  const session = runSession(ui, await core(), {
    draw(grid) {
      grid.draw(column({}, view(first, { id: "a" }), view(second, { id: "b" })), { focus });
    },
    onEvent(e) {
      focus.dispatch(e);
      // Force startup across the 8 ms input budget, then keep the resize
      // path in one turn. A busy host can take either path in practice.
      if (e.code === "tab" && focus.id === "b") clock.advance(12);
    },
  }, host);
  send("\t\x1b[200~start\x1b[201~\x1b[200~more");
  await tick();
  assert.equal(focus.id, "b");
  assert.equal(second.value, "");
  await tick();
  assert.equal(second.value, "start");
  send("\x1b[201~");
  assert.equal(second.value, "startmore");

  host.stdout.columns = 30;
  host.stdout.emit("resize");
  send("\t\x1b[200~held");
  await tick();
  assert.equal(focus.id, "a");
  focus.next();
  send("\x1b[201~");
  assert.equal(first.value, "");
  assert.equal(second.value, "startmore");
  send("\x03");
  await session;
  clock.idle();
});

const pointer = (kind, x = 1, y = 0, button = "left") => ({ type: "mouse", kind, x, y, button });

test("release buttons preview in mono, rearm after leaving, and preserve keyboard and press actions", async t => {
  const ui = await screen(t, 12, 3), focus = new Focus(), actions = [], events = [];
  ui.setMode("mono");
  function paint() {
    ui.draw(column({},
      button("Apply", { id: "apply", activateOn: "release",
        onEvent(e) { events.push(e.kind ?? e.code); }, onActivate() { actions.push("apply"); } }),
      button("Wait", { id: "wait", disabled: true }),
      button("Other", { id: "other", onActivate() { actions.push("other"); } }),
    ), { focus });
    return utf8.decode(ui.render());
  }
  const first = paint();
  assert.match(first, /\x1b\[0;1;7m +Apply/);
  assert.match(first, /\x1b\[0;2m +Wait/);
  assert.match(first, /\x1b\[0m +Other/);
  assert.ok(focus.dispatch(pointer("press")));
  assert.equal(focus.capturedId, "apply");
  assert.equal(focus.pressedId, "apply");
  assert.match(paint(), /\x1b\[0;1;4;7m +Apply/);
  assert.ok(focus.dispatch(pointer("move", 1, 2)));
  assert.equal(focus.capturedId, "apply");
  assert.equal(focus.pressedId, undefined);
  assert.match(paint(), /\x1b\[0;1;7m +Apply/);
  assert.ok(focus.dispatch(pointer("move")));
  assert.equal(focus.pressedId, "apply");
  assert.match(paint(), /\x1b\[0;1;4;7m +Apply/);
  assert.deepEqual(actions, []);
  assert.ok(focus.dispatch(pointer("release", 2, 0, "none")));
  assert.equal(focus.capturedId, undefined);
  assert.match(paint(), /\x1b\[0;1;7m +Apply/);
  assert.deepEqual(events, ["press", "move", "move", "release"]);
  focus.dispatch(pointer("release")); // no second activation
  focus.dispatch(pointer("press"));
  focus.dispatch(pointer("release", 1, 2)); // outside, never sent to Other
  assert.deepEqual(actions, ["apply"]);
  focus.dispatch({ type: "key", code: "enter" });
  focus.dispatch({ type: "key", code: "char", text: " " });
  focus.dispatch(pointer("press", 1, 2));
  assert.deepEqual(actions, ["apply", "apply", "apply", "other"]);
  assert.throws(() => ui.draw(button("Bad", { id: "bad", activateOn: "drag" }), { focus }), /activateOn/);
});

test("release buttons disarm on interruption or stale layout even if the same ID returns", async t => {
  const ui = await screen(t, 12, 3), focus = new Focus();
  let cancels = 0;
  const apply = (props, label = "Apply") => button(label, {
    id: "a", width: 6, height: 1, activateOn: "release", onActivate: assert.fail,
    onPointerCancel() { cancels++; }, ...props,
  });
  const draw = (node = apply(), ...overlays) => ui.draw(stack({}, node,
    button("Back", { id: "b", y: 1, height: 1 }), ...overlays), { focus });
  for (const interrupt of [
    () => {
      focus.dispatch({ type: "focus", focused: false });
      assert.equal(focus.capturedId, undefined);
      focus.dispatch({ type: "focus", focused: true });
    },
    () => focus.dispatch({ type: "key", code: "escape" }),
    () => focus.dispatch({ type: "paste", text: "x", truncated: false }),
    () => focus.dispatch({ ...pointer("release"), cancelled: true }),
    () => focus.dispatch(pointer("move", 1, 0, "none")),
    () => focus.dispatch(pointer("press", 1, 0, "right")),
    () => focus.focus("b"),
    () => focus.invalidate(),
    () => draw(text("gone")),
    () => draw(apply({ height: 0 })),
    () => draw(apply({ disabled: true })),
    () => draw(apply({ id: "new" })),
    () => draw(apply({}, "Retry")),
    () => draw(apply({ activateOn: "press" })),
    () => draw(apply({ width: 5 })),
    () => draw(apply({ x: 1 })),
    () => draw(apply(), modal({ id: "dialog" }, apply())),
    () => draw(apply(), text("X", { x: 1 })),
    () => { ui.resize(13, 3); draw(); }, // fixed button still fits
  ]) {
    draw();
    focus.dispatch(pointer("press"));
    assert.equal(focus.capturedId, "a");
    const before = cancels;
    interrupt();
    assert.equal(cancels, before + 1, String(interrupt));
    assert.equal(focus.pressedId, undefined);
    assert.equal(focus.capturedId, undefined);
    draw();
    assert.ok(focus.dispatch(pointer("release")));
  }
  draw(apply(), button("X", { id: "cover", x: 3, width: 2, disabled: true }));
  focus.dispatch(pointer("press"));
  assert.equal(focus.capturedId, "a");
  focus.dispatch(pointer("release", 3)); // inside bounds but over a disabled overlay
  draw();
  focus.dispatch(pointer("press"));
  ui.resize(12, 3);
  focus.dispatch(pointer("release")); // even before the new draw
  assert.equal(focus.capturedId, undefined);
});

test("release-button handlers can consume either edge and invalidate the action synchronously", async t => {
  const ui = await screen(t), focus = new Focus();
  const draw = onEvent => ui.draw(button("Apply", {
    id: "apply", activateOn: "release", onEvent, onActivate: assert.fail,
  }), { focus });
  for (const handler of [
    e => e.kind === "press",
    e => e.kind === "release",
    e => { if (e.kind === "release") focus.invalidate(); },
    e => { if (e.kind === "release") draw(); },
    e => { if (e.kind === "press") focus.invalidate(); },
  ]) {
    draw(handler);
    focus.dispatch(pointer("press"));
    focus.dispatch(pointer("release"));
    assert.equal(focus.capturedId, undefined);
  }
});

test("a release over a reused virtual row cannot act on the new record", async t => {
  const ui = await screen(t, 12, 1), focus = new Focus(), viewport = new Viewport();
  const draw = () => ui.draw(virtualList({ id: "list", viewport, pointer: true, count: 4 },
    () => button("Apply", { id: "slot", activateOn: "release", onActivate: assert.fail })), { focus });
  draw();
  focus.dispatch(pointer("press"));
  assert.equal(focus.pressedId, "slot");
  viewport.select(1);
  draw();
  assert.equal(focus.capturedId, undefined);
  focus.dispatch(pointer("release"));
  focus.dispatch(pointer("press"));
  viewport.fit(4, 1); // even if the replacement has the same number of rows
  focus.dispatch(pointer("release"));
  assert.equal(focus.capturedId, undefined);
});

test("terminal release reports activate once and resize interrupts a real hold", async t => {
  const host = terminal(), ui = await screen(t), focus = new Focus();
  let applied = 0;
  const session = runSession(ui, await core(), {
    mouse: true,
    draw(grid) {
      grid.draw(button("Apply", { id: "a", width: 8, height: 1, activateOn: "release",
        onActivate() { applied++; } }), { focus });
    },
    onEvent(e) { focus.dispatch(e); },
  }, host);
  const send = bytes => host.stdin.emit("data", Buffer.from(bytes));
  const down = "\x1b[<0;2;1M", up = "\x1b[<0;2;1m";
  await tick();
  send(down);
  await tick();
  assert.equal(focus.pressedId, "a");
  assert.equal(applied, 0);
  host.stdout.columns++;
  host.stdout.emit("resize");
  await tick();
  send(up);
  assert.equal(applied, 0);
  send(down + up);
  assert.equal(applied, 1);
  send("\x03");
  await session;
});

test("a resized control never receives the old press or its following Enter", async t => {
  const ui = await screen(t), host = terminal(), focus = new Focus(), activated = [];
  const { stdin, stdout } = host;
  const session = runSession(ui, await core(), {
    mouse: true,
    draw(grid) {
      const id = grid.width > 15 ? "apply" : "cancel";
      grid.draw(button(id, { id, onActivate() { activated.push(id); } }), { focus });
    },
    onEvent(e) { focus.dispatch(e); },
  }, host);
  await tick();
  stdout.writableNeedDrain = true;
  stdout.columns = 12;
  stdout.emit("resize");
  stdin.emit("data", Buffer.from("\x1b[<0;3;2M\x1b[<0;3;2m\r"));
  assert.deepEqual(activated, []);
  stdout.writableNeedDrain = false;
  stdout.emit("drain");
  await tick();
  assert.equal(focus.id, "cancel");
  assert.deepEqual(activated, []);
  stdin.emit("data", Buffer.from("\x1b[<0;3;2M\x1b[<0;3;2m"));
  assert.deepEqual(activated, ["cancel"]);
  stdin.emit("data", Buffer.of(3));
  await session;
});

test("resize cancels a visible grid width preview in a fixed captured pane", async t => {
  const ui = await screen(t), host = terminal(), focus = new Focus(), received = [];
  const { stdin, stdout } = host;
  const table = ui.dataGrid({ rows: 5, widths: [5, 5] });
  const paints = [], commits = [];
  let cancels = 0;
  const control = {
    draw(screen, bounds) {
      table.draw(screen, { ...bounds, cell: String });
      paints.push(table.width(0));
    },
    handle(e) {
      const result = table.handle(e);
      if (result.type === "resized") commits.push(result.width);
      return result.type !== "ignored";
    },
    cancelPointer() { cancels++; table.cancelPointer(); },
  };
  const session = runSession(ui, await core(), {
    mouse: true,
    draw(grid) { grid.draw(view(control, { id: "data" }), { width: 13, height: 5, focus }); },
    onEvent(e) { received.push(e); focus.dispatch(e); },
  }, host);
  await tick();
  // A slow press can exhaust the input budget and paint before motion.
  // Request both frames explicitly so resize always cancels a visible drag.
  stdin.emit("data", Buffer.from("\x1b[<0;6;1M"));
  await tick();
  stdin.emit("data", Buffer.from("\x1b[<32;9;1M"));
  await tick();
  assert.deepEqual(paints, [5, 5, 8]);
  assert.equal(focus.capturedId, "data");
  assert.ok(table.state.dragging);
  stdout.columns = 30;
  stdout.emit("resize");
  stdout.emit("resize");
  assert.equal(received.length, 3);
  assert.deepEqual(received[2], { ...received[1], kind: "release", cancelled: true });
  assert.equal(cancels, 1);
  assert.equal(focus.capturedId, undefined);
  assert.equal(table.state.dragging, false);
  assert.equal(table.width(0), 5);
  await tick();
  assert.equal(paints.at(-1), 5);
  stdin.emit("data", Buffer.from("\x1b[<32;4;4M\x1b[<0;4;4m\r"));
  assert.equal(received.length, 4);
  assert.equal(received[3].code, "enter");
  assert.deepEqual(commits, []);
  stdin.emit("data", Buffer.from("\x1b[<0;6;1M\x1b[<0;8;1m"));
  await tick();
  assert.deepEqual(commits, [7]);
  stdin.emit("data", Buffer.of(3));
  await session;
});

test("a raw fixed divider rolls back on resize without a focus change or normal release", async t => {
  const ui = await screen(t), host = terminal(), split = new Split();
  const { stdin, stdout } = host;
  const widths = [], actions = [];
  const session = runSession(ui, await core(), {
    mouse: true,
    draw(grid) { widths.push(split.layout(grid.region({ width: 13, height: 4 })).first.width); },
    onEvent(e) {
      split.handle(e);
      if (e.type === "focus") actions.push("blur");
      if (e.kind === "release") actions.push(e.cancelled ? "cancel" : "commit");
    },
  }, host);
  await tick();
  stdin.emit("data", Buffer.from("\x1b[<0;7;1M\x1b[<32;9;1M"));
  await tick();
  assert.deepEqual(widths, [6, 8]);
  assert.ok(split.dragging);
  stdout.columns = 24;
  stdout.emit("resize");
  await tick();
  assert.equal(split.dragging, false);
  assert.equal(widths.at(-1), 6);
  assert.deepEqual(actions, ["cancel"]);
  stdin.emit("data", Buffer.from("\x1b[<0;9;1m\x1b[<0;7;1M\x1b[<0;10;1m"));
  await tick();
  assert.equal(widths.at(-1), 9);
  assert.deepEqual(actions, ["cancel", "commit"]);
  stdin.emit("data", Buffer.of(3));
  await session;
});

test("an old in-flight write cannot release input after a second resize", async t => {
  const host = terminal(), ui = await screen(t);
  const { stdin, stdout } = host;
  let writes = 0;
  stdout.write = bytes => {
    if (bytes instanceof Uint8Array && ++writes === 1) stdout.writableNeedDrain = true;
    return !stdout.writableNeedDrain;
  };
  const sizes = [];
  const session = runSession(ui, await core(), {
    draw(grid) { grid.text(0, 0, String(grid.width)); },
    onEvent(e) { sizes.push([ui.width, e.text]); },
  }, host);
  await tick();
  assert.equal(stdout.writableNeedDrain, true);
  stdin.emit("data", Buffer.from("a"));
  stdout.columns = 32;
  stdout.emit("resize");
  stdin.emit("data", Buffer.from("b"));
  stdout.columns = 27;
  stdout.emit("resize");
  stdout.writableNeedDrain = false;
  stdout.emit("drain");
  await tick();
  await tick();
  assert.deepEqual(sizes, [[27, "a"], [27, "b"]]);
  assert.equal(writes, 2);
  stdin.emit("data", Buffer.of(3));
  await session;
});

test("an early stop or callback error discards the rest of startup input", async t => {
  for (const throws of [false, true]) {
    const host = terminal(), ui = await screen(t), received = [];
    const session = runSession(ui, await core(), {
      draw() {},
      onEvent(e, { stop }) {
        received.push(e.text);
        if (throws) throw Error("command failed");
        stop();
      },
    }, host);
    host.stdin.emit("data", Buffer.from("abc"));
    if (throws) await assert.rejects(session, /command failed/);
    else await session;
    assert.deepEqual(received, ["a"]);
    assert.equal(host.stdin.isRaw, false);
  }
});

test("a blocked startup queue is bounded and never prevents shutdown or leaks events", async t => {
  for (const stop of ["ctrl", "signal", "abort", "overflow"]) {
    const host = terminal(), ui = await screen(t), controller = new AbortController();
    const { stdin, stdout } = host;
    stdout.writableNeedDrain = true;
    const session = runSession(ui, await core(), {
      signal: controller.signal, fps: 30, maxRedrawFps: 10, draw: assert.fail, onEvent: assert.fail,
    }, host);
    stdin.emit("data", Buffer.from(stop === "ctrl" ? "pending" : "pending\x1b"));
    if (stop === "ctrl") stdin.emit("data", Buffer.of(3));
    if (stop === "signal") host.emit("SIGTERM");
    if (stop === "abort") controller.abort();
    if (stop === "overflow") {
      stdin.emit("data", Buffer.from("x".repeat(5000)));
      await assert.rejects(session, /Too much input/);
    } else await session;
    stdout.writableNeedDrain = false;
    stdout.emit("drain");
    assert.equal(stdin.isRaw, false);
    assert.equal(host.eventNames().length + stdout.eventNames().length + stdin.eventNames().length, 0);
  }
});

test("an asynchronous frame policy rejects and restores the terminal", async t => {
  const host = terminal(), ui = await screen(t);
  await assert.rejects(runSession(ui, await core(), {
    draw() {}, fps: 30, async animating() { throw Error("unavailable"); },
  }, host), /animating must be synchronous/);
  assert.equal(host.stdin.isRaw, false);
});

test("OKLab palettes survive scratch reuse and ink follows the active color mode", async t => {
  const ui = await screen(t), pane = ui.region();
  assert.equal(ui.contrastRatio(0, 0xffffff), 21);
  assert.equal(pane.ink(0x202030), 0xffffff);
  assert.equal(ui.ink(0xffffff, 0x111111, 0xfefefe), 0x111111);
  const palette = pane.colorScale([0, 0xffffff], 3);
  assert.deepEqual(palette, Uint32Array.of(0, 0x636363, 0xffffff));
  assert.deepEqual(ui.colorScale([0x123456, 0xffffff], 1), Uint32Array.of(0x123456));
  assert.deepEqual(ui.colorScale([0x345678], 2), Uint32Array.of(0x345678, 0x345678));
  const stops = Uint32Array.of(0x12ff34, 0x632896, 0x165b82);
  const colors = ui.colorScale(stops, 5);
  assert.deepEqual(colors.filter((_, i) => i % 2 === 0), stops);
  const large = ui.colorScale(Array.from({ length: 256 }, (_, i) => i), 65536);
  assert.equal(large.length, 65536);
  assert.equal(large.at(-1), 255);
  assert.equal(palette[1], 0x636363);
  ui.setMode("indexed");
  assert.equal(pane.contrastRatio(0x111111, 0x121212), 1);
  assert.ok(ui.contrastRatio(0x111111, 0x121212, "rgb") > 1);
  assert.equal(pane.ink(0, 0x111111, 0x121212), 0x111111);
  ui.setMode("mono");
  assert.equal(pane.contrastRatio(0, 0xffffff), null);
  assert.equal(ui.ink(0, 0x123456, 0xffffff), 0x123456);
  assert.equal(pane.ink(0, 0, 0xffffff, "rgb"), 0xffffff);
  ui.setMode("rgb");
  assert.equal(ui.contrastRatio(0, 0xffffff, "mono"), null);
  assert.equal(ui.ink(0), 0xffffff);
  ui.destroy();
  assert.deepEqual(palette, Uint32Array.of(0, 0x636363, 0xffffff));
  assert.throws(() => pane.ink(0), /closed/);
});

test("wrapped rows preserve glyphs, blank lines and styles in a clipped scroll pane", async t => {
  const ui = await screen(t, 8, 6);
  const pane = ui.region({ x: 1, y: 1, width: 4, height: 4 }).region({ x: 1 });
  const code = "a   b\r\n\r👩‍💻e\u0301\n海\r";
  const style = { fg: 0xffcccc, bg: 0x202030, attrs: Attr.bold | Attr.underline };
  ui.fill(0, 0, 8, 6, "#");
  assert.equal(pane.wrappedHeight(code, pane.width, { wrap: "glyph" }), 5);
  assert.equal(ui.wrappedHeight(code, 3, { maxRows: 2 }), 2);
  assert.equal(pane.wrappedText(code, { width: 8, offset: 1, wrap: "glyph", ...style }), 4);
  assert.equal(ui.snapshot(), [
    "########", "## b####", "########", "##👩‍💻é###", "##海####", "########",
  ].join("\n"));
  assert.deepEqual(pane.cellAt(0, 2), { text: "👩‍💻", width: 2, ...style });
  assert.equal(pane.cellAt(1, 2).width, 0);
  assert.equal(pane.cellAt(0, 1).text, "#");
  assert.equal(pane.wrappedText("海\r\n", { x: 2, wrap: "glyph" }), 1);
  assert.equal(pane.cellAt(2, 0).text, "…");
  assert.equal(pane.wrappedText("hello", { y: 4 }), 0);
  assert.equal(ui.wrappedText("empty", { width: 0 }), 0);
  assert.equal(ui.wrappedText("empty", { offset: 0xffffffff }), 0);
  for (const wrap of ["glyph", "word"])
    assert.equal(ui.wrappedHeight("海\r\n", 1, { wrap }), 1);
  assert.equal(ui.wrappedHeight("", 1), 0);
  assert.equal(ui.wrappedHeight(code, 0), 0);
  assert.equal(ui.wrappedHeight(code, 3, { maxRows: 0 }), 0);
  assert.equal(ui.wrappedText(""), 0);
  ui.resize(4, 3);
  pane.clear();
  assert.equal(pane.wrappedHeight("a   b"), 2);
  assert.equal(pane.wrappedText("a   b"), 2);
  assert.equal(pane.cellAt(0, 1).text, "b");
  ui.render();
  pane.wrappedText("a   b");
  assert.equal(ui.render().length, 0);
});

test("palette and wrapping boundaries reject invalid values without narrowing", async t => {
  const ui = await screen(t);
  for (const bad of [-1, 1.5, 0x1000000, NaN]) {
    assert.throws(() => ui.colorScale([bad], 3), RangeError);
    assert.throws(() => ui.contrastRatio(0, bad), RangeError);
    assert.throws(() => ui.ink(0, bad), RangeError);
  }
  for (const fn of [
    () => ui.colorScale([], 1), () => ui.colorScale(Array(257).fill(0), 1),
    () => ui.colorScale([0], 0), () => ui.colorScale([0], 65537),
    () => ui.ink(0, 0, 1, "auto"), () => ui.contrastRatio(0, 0, 0),
    () => ui.wrappedHeight("a", 8193), () => ui.wrappedHeight("a", 1, { maxRows: -1 }),
    () => ui.wrappedText("a", { offset: 2 ** 32 }), () => ui.wrappedText("a", { width: -1 }),
    () => ui.wrappedText("a", { attrs: 64 }), () => ui.wrappedText("a", { wrap: "words" }),
  ]) assert.throws(fn, RangeError);
  const full = "π".repeat(1 << 19);
  assert.equal(ui.wrappedText(full, { width: 8, height: 1 }), 1);
  for (const fn of [() => ui.wrappedText(full + "!"), () => ui.wrappedHeight(full + "!"),
    () => ui.measure(full + "!")]) assert.throws(fn, /1 MiB/);
});
const outputText = stdout => Buffer.concat(stdout.output.map(chunk => Buffer.from(chunk))).toString();
const kittyEnv = { TERM: "xterm-kitty", KITTY_WINDOW_ID: "4" };

test("cell and mouse probes are opt-in and partial legacy modules never probe automatically", async t => {
  const wasm = await core(), old = { ...wasm, _tidal_host_poll: undefined };
  const ui = await screen(t), host = terminal();
  host.stdout.isTTY = true;
  const common = { mouse: true, draw(_, frame) { assert.ok(!("cellPixels" in frame)); frame.stop(); } };
  for (const [options, message] of [
    [{ measureCells: 1 }, /boolean/], [{ mousePixels: "on" }, /mousePixels/],
    [{ mouse: false, mousePixels: "auto" }, /requires mouse/],
    [{ measureCells: true }, /matching/], [{ mousePixels: "one-based" }, /matching/],
  ]) await assert.rejects(runSession(ui, old, { ...common, ...options }, host), message);
  assert.equal(host.stdin.isRaw, undefined);
  assert.deepEqual(host.stdout.output, []);
  for (const [env, module = wasm, mousePixels = "auto", fd = 1] of [
    [{}, old], [{}, wasm, "off"], [{}, wasm, "auto", 2],
    [{ KITTY_WINDOW_ID: "" }], [{ TERM: "xterm-256color" }], [{ SSH_CONNECTION: "remote" }],
    [{ TMUX: "session" }], [{ STY: "session" }], [{ ZELLIJ: "session" }],
  ]) {
    host.env = { ...kittyEnv, ...env };
    host.stdout.fd = fd;
    await runSession(ui, module, { ...common, mousePixels }, host);
  }
  assert.doesNotMatch(outputText(host.stdout), /16t|1016/);
  assert.deepEqual(host.eventNames(), []);
});

test("measurement alone handles a split reply, preserves paste and rechecks an unchanged grid", async t => {
  const wasm = await core(), ui = await screen(t), host = terminal();
  const { stdout, stdin } = host;
  const events = [], frames = [], clock = frameClock(t);
  const session = runSession(ui, wasm, {
    measureCells: true,
    draw(_, frame) { frames.push(frame); },
    onEvent(e) {
      events.push(e);
      wasm.memory.grow(1);
      if (e.type === "paste") clock.advance(12); // Yield before parsing the size reply.
    },
  }, host);
  await tick();
  assert.equal(frames.length, 1);
  assert.ok(!("cellPixels" in frames[0]));
  assert.match(outputText(stdout), /\x1b\[16t/);
  const payload = "\x1b[6;9;9t\x1b[?1016;2$y";
  stdin.emit("data", Buffer.from("\x1b[200~" + payload + "\x1b[201~A\x1b[6;21;"));
  assert.deepEqual(events.map(e => e.text), [payload]);
  stdin.emit("data", Buffer.from("10t海"));
  await tick();
  assert.deepEqual(events.map(e => e.text), [payload, "A", "海"]);
  await tick(); // Poll and repaint after the input continuation.
  assert.deepEqual(frames.at(-1).cellPixels, { width: 10, height: 21 });
  assert.ok(Object.isFrozen(frames.at(-1).cellPixels));
  host.emit("SIGWINCH");
  await tick();
  assert.ok(!("cellPixels" in frames.at(-1)));
  stdin.emit("data", Buffer.from("\x1b[6;23;12t"));
  await tick();
  assert.deepEqual(frames.at(-1).cellPixels, { width: 12, height: 23 });
  stdin.emit("data", Buffer.of(3));
  await session;
  clock.idle();
  assert.equal(outputText(stdout).match(/\x1b\[16t/g)?.length, 2);
  assert.doesNotMatch(outputText(stdout), /1016/);
  assert.deepEqual(host.eventNames(), []);
});

test("confirmed mouse origins preserve absolute cell and pixel positions, hover and cancellation", async t => {
  for (const [mousePixels, offset] of [["auto", 0], ["one-based", 1]]) {
    const ui = await screen(t), host = terminal(), wasm = await core();
    host.env = { ...kittyEnv, NO_COLOR: "1" };
    const { stdout, stdin } = host;
    stdout.isTTY = true;
    const events = [];
    const send = bytes => stdin.emit("data", Buffer.from(bytes));
    const session = runSession(ui, wasm, {
      mouse: true, mousePixels, hover: true,
      draw() {}, onEvent(e) { events.push(e); },
    }, host);
    await tick();
    assert.match(outputText(stdout), /\x1b\[16t/);
    send("\x1b[6;21;10t");
    await tick();
    assert.match(outputText(stdout), /\x1b\[\?1016\$p/);
    send("\x1b[?1016;2$");
    send("y");
    await tick();
    assert.match(outputText(stdout), /\x1b\[\?1016h\x1b\[\?1016\$p/);
    send("\x1b[<35;10;21M"); // Discard motion while units are ambiguous.
    send("\x1b[?1016;1$y\x1b[<35;" + offset + ";" + offset + "M");
    send("\x1b[<0;" + (offset + 19) + ";" + (offset + 42) + "M");
    assert.equal(events.length, 2);
    assert.deepEqual(events[0].pixel, { x: 0, y: 0, cellWidth: 10, cellHeight: 21 });
    assert.equal(events[0].button, "none");
    assert.equal(events[1].x, 1);
    assert.equal(events[1].y, 2);
    assert.deepEqual(events[1].pixel, { x: 19, y: 42, cellWidth: 10, cellHeight: 21 });
    stdout.columns++;
    stdout.emit("resize");
    assert.equal(events[2].cancelled, true);
    assert.ok(!("pixel" in events[2]));
    await tick();
    send("\x1b[6;20;12t");
    await tick();
    send("\x1b[<35;" + (offset + 11) + ";" + (offset + 40) + "M");
    assert.deepEqual(events.at(-1).pixel, { x: 11, y: 40, cellWidth: 12, cellHeight: 20 });
    assert.equal(events.at(-1).x, 0);
    send("\x03");
    await session;
    assert.ok(stdout.output.at(-1).startsWith("\x1b[?1016l"));
    assert.equal(host.eventNames().length + stdout.eventNames().length + stdin.eventNames().length, 0);
  }
});

test("probe writes freeze scratch, respect backpressure and discard obsolete frames", async t => {
  const wasm = await core(), ui = await screen(t), host = terminal();
  const { stdout, stdin } = host;
  let probe;
  const frames = [], keys = [];
  stdout.write = bytes => {
    if (!probe && Buffer.from(bytes).includes("\x1b[16t")) {
      probe = bytes;
      stdout.writableNeedDrain = true;
    }
    stdout.output.push(bytes);
    return !stdout.writableNeedDrain;
  };
  const session = runSession(ui, wasm, {
    measureCells: true, draw(grid, frame) { frames.push([grid.width, frame.cellPixels]); },
    onEvent(e) { keys.push(e.text); },
  }, host);
  await tick();
  stdin.emit("data", Buffer.from("\x1b[6;21;10tA"));
  wasm.memory.grow(1);
  stdout.columns = 40;
  stdout.emit("resize");
  await tick();
  assert.deepEqual(frames, []);
  assert.deepEqual(keys, []);
  assert.equal(Buffer.from(probe).toString(), "\x1b[16t");
  stdout.writableNeedDrain = false;
  stdout.emit("drain");
  await tick();
  await tick();
  assert.deepEqual(frames[0], [40, undefined]);
  assert.deepEqual(keys, ["A"]);
  stdin.emit("data", Buffer.of(3));
  await session;
});

test("missing pixel enable acknowledgement rolls back even with slow frame limits", { timeout: 3000 }, async t => {
  const host = terminal(), ui = await screen(t), events = [];
  const { stdin, stdout } = host;
  const original = stdout.write;
  const reset = new Promise(resolve => {
    stdout.write = function (bytes) {
      if (Buffer.from(bytes).includes("1016l")) resolve();
      return original.call(this, bytes);
    };
  });
  const send = bytes => stdin.emit("data", Buffer.from(bytes));
  const session = runSession(ui, await core(), {
    mouse: true, mousePixels: "zero-based", maxRedrawFps: 1,
    draw() {}, onEvent(e) { events.push(e); },
  }, host);
  await tick();
  send("\x1b[6;21;10t");
  await tick();
  send("\x1b[?1016;2$y");
  await tick();
  assert.match(outputText(stdout), /1016h/);
  send("\x1b[<0;20;30Mx");
  await reset;
  assert.match(outputText(stdout), /1016l\x1b\[\?1006h\x1b\[\?1016\$p/);
  send("\x1b[?1016;2$y\x1b[<0;3;2M\x03");
  await session;
  assert.deepEqual(events.map(e => e.text ?? [e.x, e.y]), ["x", [2, 1]]);
  assert.ok(!("pixel" in events[1]));
  assert.ok(stdout.output.at(-1).startsWith("\x1b[?1016l"));
});

test("zero-sized grids suspend measurement, stale and timed-out replies cannot restore it", async t => {
  const wasm = await core(), host = terminal(), ui = await screen(t);
  const { stdout, stdin } = host;
  const frames = [], keys = [];
  stdout.columns = stdout.rows = 0;
  let now = 0, polls = 0;
  const clock = { ...wasm, _tidal_host_poll(ptr, _, out) {
    polls++;
    return wasm._tidal_host_poll(ptr, now, out);
  } };
  const session = runSession(ui, clock, {
    mouse: true, mousePixels: "zero-based",
    draw(grid, frame) { frames.push(frame.cellPixels); },
    onEvent(event) { keys.push(event.text); },
  }, host);
  await tick();
  assert.equal(polls, 0);
  stdout.columns = 20;
  stdout.rows = 8;
  stdout.emit("resize");
  await tick();
  stdout.rows++;
  stdout.emit("resize");
  await tick();
  assert.equal(outputText(stdout).match(/\x1b\[16t/g)?.length, 1);
  stdin.emit("data", Buffer.from("\x1b[6;21;10t"));
  await tick(); // Discard the first report and query the resized screen.
  now = 1001;
  stdin.emit("data", Buffer.from("a"));
  await tick();
  stdin.emit("data", Buffer.from("\x1b[6;21;10tb"));
  await tick();
  stdin.emit("data", Buffer.of(3));
  await session;
  assert.ok(frames.length && frames.every(x => x === undefined));
  assert.equal(outputText(stdout).match(/\x1b\[16t/g)?.length, 2);
  assert.doesNotMatch(outputText(stdout), /1016/);
  assert.deepEqual(keys, ["a", "b"]);
});

test("failed pixel mode output still resets the terminal and releases input", async t => {
  const host = terminal(), ui = await screen(t), wasm = await core();
  const { stdin, stdout } = host;
  const original = stdout.write;
  stdout.write = function (bytes) {
    if (Buffer.from(bytes).includes("1016h")) throw Error("enable failed");
    return original.call(this, bytes);
  };
  const session = runSession(ui, wasm, { mouse: true, mousePixels: "zero-based", draw() {} }, host);
  await tick();
  stdin.emit("data", Buffer.from("\x1b[6;21;10t"));
  await tick();
  stdin.emit("data", Buffer.from("\x1b[?1016;2$y"));
  await assert.rejects(session, /enable failed/);
  assert.ok(stdout.output.at(-1).startsWith("\x1b[?1016l"));
  assert.equal(stdin.isRaw, false);
  assert.equal(host.eventNames().length + stdout.eventNames().length + stdin.eventNames().length, 0);
});

test("fast measurement replies avoid the estimated image on startup and resize", { timeout: 2500 }, async t => {
  const host = terminal(), ui = await screen(t), wasm = await core();
  const { stdin, stdout } = host;
  const original = stdout.write, sizes = [];
  stdout.write = function (bytes) {
    if (Buffer.from(bytes).includes("\x1b[16t"))
      setImmediate(() => stdin.emit("data", Buffer.from("\x1b[6;21;10t")));
    return original.call(this, bytes);
  };
  const module = { ...wasm, _tidal_images_begin(ctx, w, h) { sizes.push([w, h]); return 0; } };
  await runSession(ui, module, {
    images: "kitty", measureCells: true,
    draw(_, frame) {
      assert.deepEqual(frame.cellPixels, { width: 10, height: 21 });
      if (sizes.length === 1) setImmediate(() => {
        stdout.columns++;
        stdout.emit("resize");
      });
      else frame.stop();
    },
  }, host, 1);
  assert.deepEqual(sizes, [[200, 126], [210, 126]]);
});

test("only a changed measurement repaints during pixel negotiation", async t => {
  const host = terminal(), ui = await screen(t), wasm = await core();
  const { stdin, stdout } = host;
  const sizes = [];
  const session = runSession(ui, wasm, {
    mouse: true, mousePixels: "zero-based",
    draw(_, frame) { sizes.push(frame.cellPixels?.width); },
  }, host);
  await tick();
  stdin.emit("data", Buffer.from("\x1b[6;21;10t"));
  await tick();
  assert.deepEqual(sizes, [undefined, 10]);
  stdin.emit("data", Buffer.from("\x1b[?1016;2$y"));
  await tick();
  assert.ok(outputText(stdout).includes("\x1b[?1016h"));
  stdin.emit("data", Buffer.from("\x1b[?1016;1$y"));
  await tick();
  assert.deepEqual(sizes, [undefined, 10]);
  stdin.emit("data", Buffer.from("k"));
  await tick();
  assert.deepEqual(sizes, [undefined, 10, 10]);
  stdin.emit("data", Buffer.of(3));
  await session;
});

test("a slow Kitty upload yields after a complete tile for input and resumes without duplicate pixels",
    { timeout: 5000 }, async t => {
  const { ImageDeck } = await import("./attachments.js");
  const deck = await ImageDeck.create({ mode: "kitty", compression: false });
  t.after(() => deck.destroy());
  deck.putRGB("shot", 448, 112, new Uint8Array(448 * 112 * 3).fill(60));
  const ui = await screen(t, 56, 8), host = terminal();
  const { stdin, stdout } = host;
  let text = "", packets = 0, tiles = 0, beforeEcho;
  Object.assign(stdout, {
    columns: 56, rows: 8,
    write(bytes) {
      this.output.push(bytes);
      const chunk = Buffer.from(bytes).toString();
      if (chunk.includes("海")) beforeEcho = packets;
      if (tiles === 4 && (chunk.includes("海") || chunk === "\x1b[H" && beforeEcho))
        setImmediate(() => stdin.emit("end"));
      if (!chunk.includes("m=")) return true;
      packets++;
      if (chunk.includes("m=0")) tiles++;
      this.writableNeedDrain = true;
      if (packets === 1) setImmediate(() => stdin.emit("data", Buffer.from("海")));
      setTimeout(() => {
        this.writableNeedDrain = false;
        this.emit("drain");
      }, 1);
      return false;
    },
  });
  await runSession(ui, await core(), {
    overlay: deck,
    draw(grid) {
      grid.clear();
      grid.text(0, 0, text);
      deck.draw(grid.region({ x: 0, y: 1, width: 56, height: 7 }), "shot");
    },
    onEvent(e) { text += e.text; },
  }, host);
  assert.equal(tiles, 4);
  assert.equal(beforeEcho, packets / 4);
  const [before, after] = outputText(stdout).split("海");
  assert.match(before, /m=0;[^;]*?\x1b\\\x1b\[H\x1b8\x1b\[\?2026l/);
  assert.equal(after.match(/a=T,/g)?.length, 3);
  assert.equal(deck.stats.sent, 4);
  assert.equal(stdin.isRaw, false);
  assert.ok(stdout.output.at(-1).includes("\x1b[?1049l"));
});

test("Kitty attachments follow modal coverage in a live session and restore the editor cursor", async t => {
  const { ImageDeck } = await import("./attachments.js");
  const { LineEditor } = await import("./line-editor.js");
  const deck = await ImageDeck.create({ mode: "kitty", compression: false, maxVisible: 1 });
  t.after(() => deck.destroy());
  deck.putRGB("shot", 224, 64, new Uint8Array(224 * 64 * 3).fill(80));
  const ui = await screen(t, 32, 8), focus = new Focus(), host = terminal();
  Object.assign(host.stdout, { columns: 32, rows: 8 });
  const edit = new LineEditor({ value: "rename" });
  let full = true, frames = 0, redraw;
  const session = runSession(ui, await core(), {
    overlay: deck,
    draw(grid, frame) {
      redraw = frame.redraw;
      grid.draw(stack({},
        view(u => {
          const pane = u.region({ x: 2, y: 1, width: 28, height: 4 });
          deck.draw(pane, "shot");
          assert.throws(() => deck.draw(pane, "shot"), /visible/);
        }),
        modal({ id: "confirm", ...(full ? {} : { x: 8, y: 1, width: 12, height: 4 }) },
          view(edit, { id: "name" }))), { focus });
      frames++;
    },
    onEvent(e) { focus.dispatch(e); },
  }, host);
  async function wire(n) {
    for (let i = 0; i < 100 && frames < n; i++) await tick();
    assert.equal(frames, n);
    return host.stdout.output.splice(0).map(data => Buffer.from(data).toString()).join("");
  }
  try {
    assert.doesNotMatch(await wire(1), /\x1b_G/);
    full = false;
    redraw();
    const show = await wire(2);
    assert.match(show, /\x1b\[3;16H\x1b\[\?2026h\x1b7/);
    assert.match(show, /\x1b\[2;3H\x1b_Ga=p,[^;]+,c=6,r=4,/);
    assert.match(show, /\x1b\[2;21H\x1b_Ga=p,[^;]+,c=10,r=4,/);
    assert.ok(show.endsWith("\x1b8\x1b[?2026l"));
    assert.equal(deck.stats.sent, 2);
    redraw();
    assert.equal(await wire(3), "");
    host.stdin.emit("data", Buffer.from("d"));
    assert.doesNotMatch(await wire(4), /\x1b_G/);
    assert.equal(edit.value, "renamed");
    full = true;
    redraw();
    const hide = await wire(5);
    assert.equal(hide.match(/a=d,d=I/g)?.length, 2);
    assert.doesNotMatch(hide, /a=T/);
    assert.ok(hide.endsWith("\x1b8\x1b[?2026l"));
  } finally {
    host.stdin.emit("end");
    await session;
  }
  assert.equal(host.stdin.isRaw, false);
});

test("a same-size ANSI write never targets a new left click at an unseen replacement", async t => {
  const wasm = await core();
  for (const activateOn of ["press", "release"]) {
    const ui = await screen(t), host = terminal(), focus = new Focus(), actions = [], events = [];
    const { stdout, stdin } = host;
    const send = data => stdin.emit("data", Buffer.from(data));
    const down = "\x1b[<0;9;2M", up = "\x1b[<0;9;2m";
    let queued, redraw, label = "Preview";
    const session = runSession(ui, wasm, {
      mouse: true, focus: true,
      draw(grid, frame) {
        redraw = frame.redraw;
        const id = label;
        grid.draw(button(id, { id, activateOn, onActivate: () => actions.push(id) }), { focus });
      },
      onEvent(e) { events.push(e); focus.dispatch(e); },
    }, host);
    await tick();
    assert.match(Buffer.from(stdout.output.at(-1)).toString(), /Preview/);
    const write = stdout.write;
    stdout.write = bytes => {
      queued = bytes;
      stdout.writableNeedDrain = true;
      return false;
    };
    label = "DELETE";
    redraw();
    await tick();
    assert.match(Buffer.from(queued).toString(), /DELETE/);
    assert.equal(focus.id, label); // The in-memory tree has already been replaced.
    send(down + up + "\r" + down + "\x1b[<32;10;2M\r");
    assert.deepEqual(actions, []);
    assert.deepEqual(events, []);
    send("a\x1b[200~海\x1b[201~\x1b[O\x1b");
    await new Promise(resolve => setTimeout(resolve, 65));
    assert.deepEqual(events.map(e => e.code ?? e.type), ["char", "paste", "focus", "escape"]);
    send("\x1b[I"); // Regain focus while the writer is still blocked.
    send("\r");
    assert.deepEqual(actions, []);
    stdout.write = write;
    stdout.writableNeedDrain = false;
    stdout.emit("drain");
    await tick();
    send("\x1b[<32;10;2M" + up + "\r"); // No orphaned gesture after the writer recovers.
    assert.equal(events.length, 5);
    assert.deepEqual(events.at(-1), { type: "focus", focused: true });
    send("\r"); // A fresh key is intentional.
    send(down + up + "\r");
    assert.deepEqual(actions, ["DELETE", "DELETE", "DELETE"]);
    send("\x03");
    await session;
  }
});

test("same-size backpressure keeps a delivered drag, keyboard-only Enter and Ctrl+C live", async t => {
  const ui = await screen(t), host = terminal(), events = [];
  const { stdout, stdin } = host;
  const send = data => stdin.emit("data", Buffer.from(data));
  const down = "\x1b[<0;2;1M", up = "\x1b[<0;4;1m";
  const session = runSession(ui, await core(), {
    mouse: true,
    draw(grid) { grid.text(0, 0, String(events.length)); },
    onEvent(e) { events.push(e.cancelled ? "cancelled" : e.kind ?? e.code); },
  }, host);
  await tick();
  const write = stdout.write;
  stdout.write = function (bytes) {
    this.writableNeedDrain = true;
    this.write = write;
    return false;
  };
  send(down);
  await tick();
  assert.equal(stdout.writableNeedDrain, true);
  send("\x1b[<32;3;1M" + up + "a\r" + down + up + "\r");
  assert.deepEqual(events, ["press", "move", "release", "char", "enter"]);
  send("\x03");
  stdout.writableNeedDrain = false;
  stdout.emit("drain");
  await session;
  assert.equal(stdin.isRaw, false);
});

test("new clicks remain live during an overlay transfer after the ANSI frame drains", async t => {
  const ui = await screen(t), host = terminal(), focus = new Focus();
  const { stdout, stdin } = host;
  let hits = 0;
  const session = runSession(ui, await core(), {
    mouse: true,
    draw(grid) {
      grid.draw(button("Apply", { id: "apply", activateOn: "release", onActivate() { hits++; } }), { focus });
    },
    onEvent(e) { focus.dispatch(e); },
    overlay: {
      async present(write) {
        stdout.writableNeedDrain = true;
        await write(Buffer.from("image"));
      },
      async close() {},
    },
  }, host);
  await tick();
  assert.ok(stdout.writableNeedDrain);
  stdin.emit("data", Buffer.from("\x1b[<0;2;1M\x1b[<0;2;1m"));
  assert.equal(hits, 1);
  stdin.emit("data", Buffer.of(3));
  stdout.writableNeedDrain = false;
  stdout.emit("drain");
  await session;
});

// Step just the session's timeout and monotonic clock. Real setImmediate
// turns still exercise the serial renderer and the writer's drain path.
function frameClock(t) {
  let now = 0;
  const timers = new Map();
  t.mock.method(performance, "now", () => now);
  t.mock.method(globalThis, "setTimeout", (fn, delay) => {
    const id = {};
    timers.set(id, { fn, delay });
    return id;
  });
  t.mock.method(globalThis, "clearTimeout", id => { timers.delete(id); });
  return {
    idle() { assert.equal(timers.size, 0); },
    advance(ms) { now += ms; },
    fire(ms) {
      assert.equal(timers.size, 1);
      this.fireMatching(ms);
    },
    fireMatching(ms) {
      const matching = [...timers].filter(([, timer]) => timer.delay === ms);
      assert.equal(matching.length, 1);
      const [[id, timer]] = matching;
      timers.delete(id);
      now += ms;
      timer.fn();
    },
  };
}

test("slow Kitty tiles wait for a break in typing, resume once and cancel the retry on exit",
    {timeout: 5000}, async t => {
  const { ImageDeck } = await import("./attachments.js");
  const deck = await ImageDeck.create({ mode: "kitty", compression: false });
  t.after(() => deck.destroy());
  const ui = await screen(t, 14, 8), wasm = await core(), host = terminal();
  const { stdin, stdout } = host;
  const clock = frameClock(t);
  let ready, text = "", tiles = 0;
  const first = new Promise(resolve => { ready = resolve; });
  Object.assign(stdout, {
    columns: 14, rows: 8,
    write(chunk) {
      this.output.push(chunk);
      if (Buffer.from(chunk).includes("m=0;")) {
        clock.advance(220);
        if (++tiles === 1) ready();
      }
      return true;
    },
  });
  function replace(value) {
    deck.putRGB("shot", 112, 112, new Uint8Array(112 * 112 * 3).fill(value));
  }
  replace(0);
  const session = runSession(ui, wasm, {
    overlay: deck,
    draw(grid) {
      grid.clear();
      grid.text(0, 0, text);
      deck.draw(grid.region({x: 0, y: 1, width: 14, height: 7}), "shot");
    },
    onEvent(e) {
      text = e.text;
      replace(text.codePointAt(0) & 255);
    },
  }, host);
  await first;
  await tick();
  for (const key of "海港灯") {
    clock.advance(90);
    stdin.emit("data", Buffer.from(key));
    await tick();
    assert.ok(outputText(stdout).includes(key));
    assert.equal(tiles, 1);
  }
  clock.fireMatching(180); // the UTF-8 input timeout is also pending
  await tick();
  assert.equal(tiles, 2);
  const payload = Buffer.alloc(30, "灯".codePointAt(0) & 255).toString("base64");
  assert.ok(outputText(stdout).includes(payload));
  stdin.emit("data", Buffer.from("波"));
  await tick();
  host.emit("SIGTERM");
  await session;
  assert.equal(tiles, 2);
  assert.equal(stdin.isRaw, false);
  clock.idle();
});

test("one-shot requests coalesce, obey maxRedrawFps and stop at idle", async t => {
  const ui = await screen(t), wasm = await core(), host = terminal(), clock = frameClock(t);
  const times = [];
  let stale;
  const session = runSession(ui, wasm, {
    maxRedrawFps: 25,
    draw(grid, frame) {
      times.push(frame.time);
      if (stale) return;
      stale = frame.requestFrame;
      assert.ok(frame.requestFrame(125));
      assert.ok(frame.requestFrame(20));
    },
  }, host);
  await tick();
  assert.equal(stale(), false);
  clock.fire(8);
  clock.fire(32); // 40 ms minimum between draws
  await tick();
  assert.deepEqual(times, [0, 0.04]);
  clock.idle();
  host.emit("SIGTERM");
  await session;
});

test("an earlier redraw cancels its predecessor before waiting on backpressure", async t => {
  const ui = await screen(t), wasm = await core(), host = terminal(), clock = frameClock(t);
  let redraw, frames = 0;
  const session = runSession(ui, wasm, {
    draw(grid, frame) {
      redraw = frame.redraw;
      grid.text(0, 0, String(++frames));
      if (frames < 3) frame.requestFrame(20);
    },
  }, host);
  await tick();
  const { stdout } = host;
  const write = stdout.write;
  stdout.write = function (bytes) {
    this.write = write;
    this.writableNeedDrain = true;
    return write.call(this, bytes);
  };
  redraw();
  await tick();
  assert.equal(frames, 2);
  clock.idle();
  clock.advance(200);
  stdout.writableNeedDrain = false;
  stdout.emit("drain");
  await tick();
  clock.fire(1); // already late, no catch-up burst
  await tick();
  assert.equal(frames, 3);
  clock.idle();
  host.emit("SIGTERM");
  await session;
});

test("periodic data refresh and one-shot animation share one timer", async t => {
  const ui = await screen(t), wasm = await core(), host = terminal(), clock = frameClock(t);
  let n = 0;
  const session = runSession(ui, wasm, {
    fps: 10, animating: () => n === 2,
    draw(grid, frame) {
      if (++n === 1) frame.requestFrame(25);
      if (n === 2) frame.requestFrame(5);
    },
  }, host);
  await tick();
  clock.fire(40);
  await tick();
  clock.fire(100);
  await tick();
  assert.equal(n, 3);
  clock.idle();
  host.emit("SIGTERM");
  await session;
});

test("motion hints suppress one-shot requests only, explicit settings take precedence", async t => {
  const ui = await screen(t), wasm = await core(), host = terminal(), clock = frameClock(t);
  for (const [env, reducedMotion, expected] of [
    [{ TIDAL_REDUCED_MOTION: "1" }, undefined, true],
    [{ REDUCE_MOTION: "TrUE" }, undefined, true],
    [{ TIDAL_REDUCED_MOTION: "off", REDUCE_MOTION: "On" }, undefined, true],
    [{ TIDAL_REDUCED_MOTION: "yEs" }, undefined, true],
    [{ TIDAL_REDUCED_MOTION: "no", REDUCE_MOTION: "10" }, undefined, false],
    [{ TIDAL_REDUCED_MOTION: "1" }, false, false],
    [{}, true, true],
  ]) {
    host.env = env;
    const session = runSession(ui, wasm, { reducedMotion, fps: 2,
      draw(grid, frame) {
        assert.equal(frame.reducedMotion, expected);
        assert.equal(frame.requestFrame(), !expected);
      },
    }, host);
    await tick();
    clock.fire(expected ? 500 : 17);
    await tick();
    host.emit("SIGTERM");
    await session;
    clock.idle();
  }
  await assert.rejects(runSession(ui, wasm, { draw() {}, reducedMotion: 1 }, host), /boolean reducedMotion/);
  await assert.rejects(runSession(ui, wasm, { draw(grid, f) { f.requestFrame(0); } }, host), RangeError);
  assert.equal(host.stdin.isRaw, false);
});

test("on-demand frames pause on focus loss and resume on focus return", async t => {
  const ui = await screen(t), wasm = await core(), host = terminal(), requests = [];
  const session = runSession(ui, wasm, { focus: true,
    draw(grid, frame) { requests.push(frame.requestFrame(1)); },
  }, host);
  await tick();
  host.stdin.emit("data", Buffer.from("\x1b[O"));
  await tick();
  host.stdin.emit("data", Buffer.from("\x1b[I"));
  await tick();
  assert.deepEqual(requests, [true, false, true]);
  host.emit("SIGTERM");
  await session;
});

test("reset detaches the whole focus tree before callbacks and ignores an interrupted gesture", async t => {
  const ui = await screen(t, 20, 4), focus = new Focus(), calls = [];
  const painter = {
    draw() {},
    handle(e) { calls.push(e.kind); return true; },
    cancelPointer() {
      calls.push("controller");
      assert.equal(focus.capturedId, undefined);
      assert.equal(focus.modalId, undefined);
      assert.equal(focus.bounds(), undefined);
      assert.equal(focus.hit(1, 2), undefined);
      focus.reset(); // already detached, even when cleanup reenters
      throw Error("cancel failed");
    },
  };
  const dialog = () => modal({ id: "edit" },
    button("First", { id: "first" }),
    view(painter, { id: "field", onPointerCancel() { calls.push("view"); } }));
  ui.draw(dialog(), { focus });
  focus.dispatch(pointer("press", 1, 2));
  assert.equal(focus.capturedId, "field");
  ui.draw(dialog(), { focus }); // remember this scope's focused field
  const before = ui.snapshot();
  assert.throws(() => focus.reset(), /cancel failed/);
  assert.equal(ui.snapshot(), before);
  assert.equal(focus.id, undefined);
  assert.equal(focus.hasViews, false);
  ui.draw(dialog(), { focus });
  assert.equal(focus.id, "first");
  assert.ok(focus.dispatch(pointer("release", 1, 2)));
  assert.deepEqual(calls, ["press", "controller", "view"]);
  assert.equal(focus.id, "first");
});

test("reset leaves another tree's shared viewport and hit map intact", async t => {
  const ui = await screen(t, 20, 4), left = new Focus(), right = new Focus(), viewport = new Viewport();
  const tree = virtualList({ id: "files", viewport, pointer: true, count: 30 }, i => text(String(i)));
  ui.draw(tree, { focus: left, width: 10 });
  ui.draw(tree, { focus: right, x: 10, width: 10 });
  const wheel = pointer("press", 11, 1, "wheel_down");
  left.reset();
  assert.equal(left.hit(1, 1), undefined);
  assert.equal(right.hit(11, 1), "files");
  assert.equal(viewport.handle(wheel), true);
  right.reset();
  assert.equal(viewport.handle(wheel), false);
});

test("Node forwards lost-release hover and blur without a stale drag tail or second resize cancellation", async t => {
  const ui = await screen(t), host = terminal(), seen = [];
  const session = runSession(ui, await core(), {
    mouse: true, hover: true, focus: true,
    draw() {}, onEvent(e) { seen.push(e.cancelled ? "cancel" : e.kind ?? e.type); },
  }, host);
  const send = bytes => host.stdin.emit("data", Buffer.from(bytes));
  const down = "\x1b[<0;2;1M", drag = "\x1b[<32;3;1M", up = "\x1b[<0;4;1m";
  await tick();
  send(down + "\x1b[<35;3;1M" + drag + up + down + "\x1b[O\x1b[I" + up);
  assert.deepEqual(seen, ["press", "move", "press", "focus", "focus"]);
  send(down + "\x1b[<35;3;1M");
  host.stdout.columns++;
  host.stdout.emit("resize");
  await tick();
  send(down + drag + "\x1b[<3;4;1m");
  assert.deepEqual(seen.slice(5), ["press", "move", "press", "move", "release"]);
  send("\x03");
  await session;
});

test("input batches yield by callback time and count, retaining raw byte order across turns", async t => {
  const host = terminal(), ui = await screen(t), clock = frameClock(t);
  const { stdin } = host, seen = [], frames = [];
  const session = runSession(ui, await core(), {
    draw() { frames.push(seen.length); },
    onEvent(e) {
      seen.push(e.type === "focus" ? e.focused : e.text || e.code);
      if (seen.length <= 2) clock.advance(4);
    },
  }, host);
  await tick();
  const send = data => stdin.emit("data", Buffer.from(data));
  send("ab" + "x".repeat(1024) + "海\x1b[O\x1b[200~q\x03\x1b[201~\x1b[I\x1b[");
  assert.deepEqual(seen, ["a", "b"]);
  assert.equal(stdin.readableFlowing, false);
  clock.idle(); // No expiry while bytes in the same read remain.
  send("Az");
  await tick();
  assert.equal(seen.length, 1026);
  assert.deepEqual(frames, [0, 2]);
  clock.idle();
  await tick();
  assert.equal(stdin.readableFlowing, true);
  assert.equal(seen.slice(2, 1026).join(""), "x".repeat(1024));
  assert.deepEqual(seen.slice(1026), ["海", false, "q\x03", true, "up", "z"]);
  send("\x03");
  await session;
  clock.idle();
});

test("slow typeahead survives a second resize and claims the paste only after Tab", async t => {
  const host = terminal(), ui = await screen(t), clock = frameClock(t), focus = new Focus();
  const a = ui.textArea(), observed = [], pastes = [];
  const b = { draw() {}, handle(e) { if (e.type === "paste") pastes.push(e.text); } };
  const send = data => host.stdin.emit("data", Buffer.from(data));
  const session = runSession(ui, await core(), {
    interruptPaste: true,
    draw(grid) { grid.draw(column({}, view(a, { id: "a" }), view(b, { id: "b" })), { focus }); },
    onEvent(e) {
      observed.push([ui.width, e.code ?? e.type]);
      if (e.code === "char") clock.advance(510);
      else focus.dispatch(e);
    },
  }, host);
  send("xy\t\x1b[200~word");
  await tick();
  assert.deepEqual(observed, [[20, "char"]]);
  host.stdout.columns = 30;
  host.stdout.emit("resize");
  for (let i = 0; i < 5 && !host.stdin.readableFlowing; i++) await tick();
  assert.equal(focus.id, "b");
  send("\x03"); // UI work took over 500 ms. The paste transfer didn't stall.
  send("\x1b[201~");
  assert.deepEqual(observed, [[20, "char"], [30, "char"], [30, "tab"], [30, "paste"]]);
  assert.deepEqual(pastes, ["word\x03"]);
  send("\x03");
  await session;
  clock.idle();
});

test("expiry while replaying typeahead gives stdin a poll turn except for lone Escape", async t => {
  const clock = frameClock(t);
  for (const [start, rest, expected] of [
    [[0xe6], [0xb5, 0xb7], ["海"]],
    [[27, 91], [65], ["up"]],
    [[27], [65], ["escape", "A"]],
  ]) {
    const host = terminal(), ui = await screen(t), seen = [];
    const session = runSession(ui, await core(), {
      draw() {},
      onEvent(e) {
        seen.push(e.text || e.code);
        if (e.text === "x") clock.advance(8);
      },
    }, host);
    host.stdin.emit("data", Buffer.from([120, 120, 120, ...start]));
    await tick();
    assert.deepEqual(seen, ["x"]);
    clock.fire(start[0] >= 128 ? 500 : 35);
    for (let i = 0; i < 5 && !host.stdin.readableFlowing; i++) await tick();
    host.stdin.emit("data", Buffer.from(rest));
    assert.deepEqual(seen, ["x", "x", "x", ...expected]);
    host.stdin.emit("end");
    await session;
    clock.idle();
  }
});

test("a deferred click cannot activate a replacement but captured drags keep their release", async t => {
  const clock = frameClock(t), host = terminal(), ui = await screen(t), seen = [];
  const send = data => host.stdin.emit("data", Buffer.from(data));
  const down = "\x1b[<0;2;1M", up = "\x1b[<0;4;1m";
  const session = runSession(ui, await core(), {
    mouse: true,
    draw(grid) { grid.text(0, 0, String(seen.length)); },
    onEvent(e) {
      seen.push(e.kind ?? e.code);
      if (e.text === "x" || e.kind === "press") clock.advance(8);
    },
  }, host);
  await tick();
  send("x" + down + up + "\r");
  await tick();
  assert.deepEqual(seen, ["char"]);
  send("\r" + down + "\x1b[<32;3;1M" + up);
  await tick();
  assert.deepEqual(seen, ["char", "enter", "press", "move", "release"]);
  send("\x03");
  await session;
});

test("aborting or failing mid-read releases the stream and cancels pending work", async t => {
  const clock = frameClock(t);
  for (const how of ["abort", "signal", "throw"]) {
    const host = terminal(), ui = await screen(t), controller = new AbortController();
    const { stdin, stdout } = host, seen = [];
    stdin.readableFlowing = how === "signal";
    const session = runSession(ui, await core(), {
      signal: controller.signal, draw() {},
      onEvent(e) {
        seen.push(e.text);
        if (e.text === "b") throw Error("second callback");
        clock.advance(8);
      },
    }, host);
    await tick();
    stdout.writableNeedDrain = true;
    stdin.emit("data", Buffer.from("abc"));
    assert.equal(stdin.readableFlowing, false);
    if (how === "signal") host.emit("SIGTERM");
    if (how === "abort") controller.abort();
    if (how === "throw") await assert.rejects(session, /second callback/);
    else await session;
    await tick();
    assert.deepEqual(seen, how === "throw" ? ["a", "b"] : ["a"]);
    assert.equal(stdin.isRaw, false);
    assert.equal(stdin.readableFlowing, how === "signal");
    assert.equal(host.eventNames().length + stdout.eventNames().length + stdin.eventNames().length, 0);
    assert.match(stdout.output.at(-1), /\x1b\[\?1049l/);
    clock.idle();
  }
});

test("SIXEL validates exclusive fixed geometry before touching the terminal, mono bypasses graphics", async t => {
  const ui = await screen(t), host = terminal(), wasm = await core();
  const old = { ...wasm, _tidal_images_begin_exact: undefined };
  const options = { images: "sixel", sixelCell: { width: 10, height: 20 }, draw: assert.fail };
  for (const sixelCell of [undefined, {}, { width: 1, height: 0 }, { width: 257, height: 2 }, { width: 2.5, height: 5 }])
    await assert.rejects(runSession(ui, wasm, { ...options, sixelCell }, host, 1), /sixelCell/);
  for (const extra of [{ inlineRows: 1 }, { measureCells: true }, { mouse: true, mousePixels: "auto" },
    { overlay: { present: assert.fail, close: assert.fail } }])
    await assert.rejects(runSession(ui, wasm, { ...options, ...extra }, host, 1), /exclusive/);
  await assert.rejects(runSession(ui, old, options, host, 1), /matching/);
  assert.equal(host.stdin.isRaw, undefined);
  assert.equal(host.stdout.output.length, 0);
  await runSession(ui, old, { ...options, mode: "mono", draw(grid, frame) {
    assert.equal(grid.measureImage().kind, "cells");
    grid.drawRGB(1, 1, Uint8Array.of(255, 0, 0));
    frame.stop();
  } }, host, 1);
  assert.doesNotMatch(outputText(host.stdout), /\x1bP|\x1b\[16t/);
});

async function sixelSession(t) {
  await import("./sixel.js");
  const instantiate = WebAssembly.instantiate;
  let ctx, wasm;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    wasm = (await instantiate(...args)).exports;
    return { exports: { ...wasm, tidal_create(...params) { return ctx = wasm.tidal_create(...params); } } };
  });
  const ui = await screen(t), host = terminal();
  return { ui, host, stdout: host.stdout, wasm, ctx };
}

test("runSession sends exact SIXEL pane sizes, preserves the editor cursor and clears on resize and exit", async t => {
  const { ui, host, stdout, wasm, ctx } = await sixelSession(t);
  // Force the encoder to yield between SIXEL bands, even on a fast host.
  let now = 0;
  t.mock.method(performance, "now", () => now += 6);
  const sixelCell = { width: 7, height: 9 };
  const dims = [];
  let redraw, frames = 0, title = "A";
  const session = runSession(ui, { ...wasm, _tidal_images_begin_exact(ptr, w, h) {
    dims.push([w, h]);
    return wasm._tidal_images_begin_exact(ptr, w, h);
  } }, {
    images: "sixel", sixelCell,
    // This callback runs after presentation, including any asynchronous
    // SIXEL writes. Returning false keeps redraws under test control.
    fps: 60,
    animating() { frames++; return false; },
    draw(grid, frame) {
      redraw = frame.redraw;
      assert.deepEqual(frame.cellPixels, { width: 7, height: 9 });
      grid.clear();
      grid.text(0, 0, title);
      grid.setTextCursor(2, 0);
      const pane = grid.region({ x: 1, y: 1, width: grid.width - 2, height: 2 });
      assert.equal(pane.measureImage().kind, "measured");
      pane.drawRGB(1, 1, Uint8Array.of(255, 255, 255), { fit: "stretch" });
    },
  }, host, ctx);
  async function wire(n) {
    for (let i = 0; i < 200 && frames < n; i++) await tick();
    assert.equal(frames, n);
    return stdout.output.splice(0).map(data => Buffer.from(data).toString()).join("");
  }
  try {
    const first = await wire(1);
    assert.doesNotMatch(first, /\x1b_G|\x1b\[16t/);
    assert.match(first, /\x1b\[1;3H\x1b\[\?2026h\x1b7\x1b\[2;2H\x1bP0;1;0q"1;1;126;18#/);
    assert.ok(first.endsWith("\x1b8\x1b[?2026l"));
    sixelCell.width = 99;
    redraw();
    assert.equal(await wire(2), "");
    title = "B";
    redraw();
    const label = await wire(3);
    assert.match(label, /B/);
    assert.doesNotMatch(label, /\x1bP/);
    stdout.columns = 18;
    stdout.emit("resize");
    assert.match(await wire(4), /\x1bP0;1;0q"1;1;112;18#/);
    assert.deepEqual(dims, [[140, 54], [140, 54], [140, 54], [126, 54]]);
  } finally {
    host.stdin.emit("end");
    await session;
  }
  assert.match(outputText(stdout), /\x1b\[2;2H\x1b\[16X\x1b\[3;2H\x1b\[16X/);
  assert.equal(host.stdin.isRaw, false);
});

test("interrupted SIXEL streaming cancels a partial DCS and exits synchronized output on Ctrl+C", { timeout: 3000 }, async t => {
  const { ui, host, stdout, wasm, ctx } = await sixelSession(t);
  const original = stdout.write;
  stdout.write = function (data) {
    if (Buffer.from(data).includes("\x1bP")) {
      this.writableNeedDrain = true;
      setImmediate(() => host.stdin.emit("data", Buffer.of(3)));
    }
    return original.call(this, data);
  };
  await runSession(ui, wasm, {
    images: "sixel", sixelCell: { width: 8, height: 16 }, terminalOutput: "stream",
    draw(grid) { grid.drawRGB(1, 1, Uint8Array.of(0, 0, 255), { height: 3 }); },
  }, host, ctx);
  assert.equal(host.stdin.isRaw, false);
  assert.ok(stdout.output.at(-1).startsWith("\x18\x1b\\\x1b[?2026l"));
  assert.ok(stdout.output.at(-1).endsWith("\x1b[?1049l"));
});

test("an invalid UTF-8 paste cannot replace a selection or submit a changed command", async t => {
  const { LineEditor } = await import("./line-editor.js");
  const ui = await screen(t), focus = new Focus(), editor = new LineEditor({ value: "draft" });
  const submits = [], pastes = [];
  ui.draw(view(editor, { id: "command", onSubmit() { submits.push(editor.value); } }), { focus });
  editor.selectAll();
  const input = decoder(await core(), event => {
    if (event.type === "paste") pastes.push(event);
    focus.dispatch(event);
  }, 5);
  t.after(() => input.destroy());
  function paste(bytes) {
    input.feed(Buffer.from("\x1b[200~"));
    for (const byte of bytes) input.feed(Buffer.of(byte));
    input.feed(Buffer.from("\x1b[201~\r"));
  }
  for (const bytes of [[97, 255, 98], [0xc0, 0xaf], [0xe2, 0x82], Buffer.from("東京")]) {
    paste(bytes);
    assert.deepEqual(pastes.pop(), { type: "paste", text: "", truncated: true });
    assert.equal(editor.canSubmit, false);
    assert.equal(editor.selectedText, "draft");
    assert.deepEqual(submits, []);
  }
  paste(Buffer.from("a�b"));
  assert.deepEqual(pastes.pop(), { type: "paste", text: "a�b", truncated: false });
  assert.deepEqual(submits, ["a�b"]);
});

test("a redraw between keys of one read cannot retarget pastes or submit a replacement editor", async t => {
  const { LineEditor } = await import("./line-editor.js");
  const clock = frameClock(t), paste = "\x1b[200~private\x1b[201~";
  for (const mode of ["queued", "yield", "same-size", "retired", "same-owner"]) {
    const ui = await screen(t), host = terminal(), focus = new Focus(), submits = [], events = [];
    const original = new LineEditor(), replacement = new LineEditor();
    const send = data => host.stdin.emit("data", Buffer.from(data));
    let editor = original;
    function change() {
      if (mode !== "same-owner" && mode !== "retired") editor = replacement;
      if (mode === "same-size" || mode === "retired") return focus.invalidate();
      host.stdout.columns++;
      host.stdout.emit("resize");
    }
    const session = runSession(ui, await core(), {
      draw(grid) {
        grid.draw(view(editor, { id: "field", onSubmit() { submits.push(editor.value); } }), { focus });
      },
      onEvent(event) {
        if (event.text === "x") {
          if (mode === "queued") change(); // Decode before the new grid is published.
          else clock.advance(9); // Decode after the redraw, in a later turn.
          return;
        }
        events.push(event.code ?? event.type);
        focus.dispatch(event);
      },
    }, host);
    try {
      await tick();
      send("x" + paste + paste + "\r");
      if (mode !== "queued") change();
      await tick();
      await tick();
      assert.equal(replacement.value, "", mode);
      if (mode === "same-owner") {
        assert.equal(original.value, "privateprivate");
        assert.deepEqual(submits, ["privateprivate"]);
        assert.deepEqual(events, ["paste", "paste", "enter"]);
      } else {
        assert.equal(original.value, "", mode);
        assert.deepEqual(submits, [], mode);
        assert.deepEqual(events, ["paste", "paste"], mode);
        send("\r"); // A later read is independent, even before the next draw.
        assert.deepEqual(submits, [""], mode);
      }
    } finally {
      host.emit("SIGTERM");
      await session;
    }
    clock.idle();
  }
});

test("only plain Enter adjacent to a stale paste terminator is suppressed in that read", async t => {
  const { LineEditor } = await import("./line-editor.js");
  const ui = await screen(t), host = terminal(), focus = new Focus(), events = [];
  const line = new LineEditor(), area = ui.textArea();
  const send = data => host.stdin.emit("data", Buffer.from(data));
  const session = runSession(ui, await core(), {
    draw(grid) { grid.draw(column({}, view(line, { id: "a" }), view(area, { id: "b" })), { focus }); },
    onEvent(event) {
      events.push(event.shift ? "shift-" + event.code : event.code ?? event.type);
      focus.dispatch(event);
    },
  }, host);
  try {
    await tick();
    send("\x1b[200~late\x1b[201");
    line.select(0);
    send("~\r\n!\r");
    assert.equal(line.value, "!");
    assert.deepEqual(events.splice(0), ["paste", "char", "enter"]);
    send("\t\x1b[200~ok\x1b[201~\r");
    assert.equal(area.value, "ok\n");
    assert.deepEqual(events.splice(0), ["tab", "paste", "enter"]);
    send("\x1b[200~old");
    area.moveTo(0, 0);
    send("\x1b[201~\r\x1b[13;2u");
    assert.deepEqual(events, ["paste", "shift-enter"]);
    assert.ok(!area.value.includes("old"));
  } finally {
    host.emit("SIGTERM");
    await session;
  }
});

test("a deferred press cannot select or submit an identical-looking replacement", async t => {
  const { LineEditor } = await import("./line-editor.js");
  const ui = await screen(t), host = terminal(), focus = new Focus(), clock = frameClock(t), submits = [];
  const send = data => host.stdin.emit("data", Buffer.from(data));
  const click = "\x1b[<0;1;1M\x1b[<0;1;1m\r";
  let editor = new LineEditor({ value: "abc" });
  const session = runSession(ui, await core(), {
    mouse: true,
    draw(grid) {
      grid.draw(view(editor, { id: "field", onSubmit() { submits.push(editor.cursor); } }), { focus });
    },
    onEvent(event) {
      if (event.text === "x") clock.advance(9);
      else focus.dispatch(event);
    },
  }, host);
  try {
    await tick();
    const writes = host.stdout.output.length;
    send("x" + click);
    editor = new LineEditor({ value: "abc" });
    await tick();
    await tick();
    assert.equal(host.stdout.output.length, writes);
    assert.equal(editor.cursor, 3);
    assert.equal(focus.capturedId, undefined);
    assert.deepEqual(submits, []);
    send(click);
    assert.deepEqual(submits, [0]);
  } finally {
    host.emit("SIGTERM");
    await session;
  }
  clock.idle();
});

test("split left reports belong to the frame at ESC across startup, resize and replacement", async t => {
  const ui = await screen(t), host = terminal(), focus = new Focus(), actions = [], events = [];
  const down = "\x1b[<0;1;1M", up = "\x1b[<0;1;1m";
  const send = data => host.stdin.emit("data", Buffer.from(data));
  let name = "first", redraw;
  const session = runSession(ui, await core(), {
    mouse: true,
    draw(grid, frame) {
      redraw = frame.redraw;
      const id = name;
      grid.draw(button(id, { id, onActivate() { actions.push(id); } }), { focus });
    },
    onEvent(event) { events.push(event.kind || event.code); focus.dispatch(event); },
  }, host);
  try {
    for (let i = 1; i < down.length; i++) {
      send(down.slice(0, i));
      if (i > 1) {
        name = "next" + i;
        if (i % 2) {
          host.stdout.columns++;
          host.stdout.emit("resize");
        } else {
          focus.invalidate();
          redraw();
        }
      }
      await tick();
      send(down.slice(i) + up + "\r");
      assert.deepEqual(events, []);
      assert.deepEqual(actions, []);
    }
    // Same layout and same pixels across a redraw accept a split report.
    send(down.slice(0, -1));
    redraw();
    await tick();
    send("M" + up.slice(0, -1));
    send("m");
    assert.deepEqual(events, ["press", "release"]);
    assert.deepEqual(actions, [name]);
  } finally {
    host.emit("SIGTERM");
    await session;
  }
  assert.equal(host.stdin.listenerCount("data"), 0);
  assert.equal(host.stdin.isRaw, false);
});

test("split paste openers retain selection ownership and claims after queued Tab", async t => {
  const ui = await screen(t), host = terminal(), focus = new Focus(), events = [];
  const first = ui.textArea(), second = ui.textArea();
  const send = data => host.stdin.emit("data", Buffer.from(data));
  const begin = "\x1b[200~", end = "\x1b[201~";
  const session = runSession(ui, await core(), {
    draw(grid) {
      grid.draw(column({}, view(first, { id: "a" }), view(second, { id: "b" })), { focus });
    },
    onEvent(event) {
      if (event.type === "paste") events.push(event.text);
      focus.dispatch(event);
    },
  }, host);
  try {
    send("\t\x1b[200");
    await tick();
    send("~ok" + end);
    assert.equal(second.value, "ok");
    for (let i = 1; i < begin.length; i++) {
      send(begin.slice(0, i));
      if (i % 2) focus.next();
      else first.moveTo(0, 0);
      send(begin.slice(i) + "old" + end.slice(0, -1));
      assert.equal(events.length, i);
      send("~");
      assert.equal(events.length, i + 1);
      assert.equal(events.at(-1), "old");
      assert.equal(first.value, "");
      assert.equal(second.value, "ok");
      focus.focus("a");
    }
    host.stdout.columns++;
    host.stdout.emit("resize");
    send("\t\x1b[20");
    await tick();
    assert.equal(focus.id, "b");
    focus.next();
    send("0~late" + end);
    assert.equal(first.value, "");
    assert.equal(second.value, "ok");
    send(begin + "partial");
  } finally {
    host.emit("SIGTERM");
    await session;
  }
  assert.equal(first.value, "");
  assert.equal(events.length, begin.length + 1);
  assert.equal(host.stdin.listenerCount("data"), 0);
  assert.equal(host.stdin.isRaw, false);
});

test("stop in a failing callback ends dispatch but still rejects after cleanup", async t => {
  const ui = await screen(t), wasm = await core();
  for (const phase of ["draw", "typeahead", "input"]) {
    for (const async of [false, true]) {
      const host = terminal();
      let calls = 0;
      function finish({ stop }) {
        calls++;
        stop();
        if (async) return Promise.reject(new Error("background rejection"));
        throw new Error("save failed");
      }
      const session = runSession(ui, wasm, {
        draw(grid, frame) { if (phase === "draw") return finish(frame); },
        onEvent(event, controls) { return finish(controls); },
      }, host);
      const rejected = assert.rejects(session, async ? /must be synchronous/ : /save failed/);
      if (phase === "input") await tick();
      if (phase !== "draw") host.stdin.emit("data", Buffer.from("xy"));
      await rejected;
      assert.equal(calls, 1);
      assert.equal(host.stdin.isRaw, false);
      assert.equal(host.stdin.listenerCount("data"), 0);
      assert.equal(host.stdout.listenerCount("drain"), 0);
      assert.match(host.stdout.output.at(-1), /\x1b\[\?25h/);
    }
  }
});

test("blur protects confirmation within one terminal read and across queued resize replay", async t => {
  const ui = await screen(t), host = terminal(), focus = new Focus(), actions = [], events = [];
  const buttonFor = id => button(id, { id, height: 1, activateOn: "release", onActivate() { actions.push(id); } });
  const session = runSession(ui, await core(), {
    focus: true, mouse: true,
    draw(grid, frame) {
      // A retained host can receive a newer frame before queued events.
      focus._windowFocus(frame.focused);
      grid.draw(column({}, buttonFor("Cancel"), buttonFor("Delete")), { focus });
    },
    onEvent(e) { events.push(e.code ?? e.kind ?? e.type); focus.dispatch(e); },
  }, host);
  const send = bytes => host.stdin.emit("data", Buffer.from(bytes));
  try {
    await tick();
    send("\x1b[O\x1b[<0;3;2M\t\r \x1b[I\x1b[<0;3;2m\r");
    assert.equal(focus.id, "Cancel");
    assert.deepEqual(actions, ["Cancel"]);
    assert.ok(events.includes("press") && events.includes("release"));
    send("\x1b[O");
    await tick();
    host.stdout.columns++;
    host.stdout.emit("resize");
    send("\t\r\x1b[I\r");
    await tick();
    assert.deepEqual(actions, ["Cancel", "Cancel"]);
    assert.equal(focus.id, "Cancel");
    send("\t\r");
    assert.deepEqual(actions, ["Cancel", "Cancel", "Delete"]);
  } finally {
    send("\x03");
    await session;
  }
});

test("focusedInput protects raw callbacks in the same read and keeps Ctrl+C active", async t => {
  const host = terminal(), ui = await screen(t), wasm = await core(), events = [];
  await assert.rejects(runSession(ui, wasm, { focusedInput: 1, draw() {} }, host), /focusedInput/);
  const session = runSession(ui, wasm, {
    mouse: true, hover: true, focusedInput: true, draw() {},
    onEvent(e) { events.push(e.focused ?? e.button ?? e.code ?? e.text); },
  }, host);
  const send = data => host.stdin.emit("data", Buffer.from(data));
  try {
    await tick();
    send("\x1b[<0;2;1M\x1b[O\r\x1b[<2;2;1M\x1b[200~hidden\x1b[201~\x1b[I\x1b[<34;2;1M\x1b[<0;2;1m");
    assert.deepEqual(events, ["left", false, true]);
    send("\x1b[<2;2;1M\x1b[<3;2;1m\x1b[<2;2;1m\x1b[<35;2;1M\x1b[<64;2;1M\x1b[200~a\x1b[Ob\x1b[201~\r");
    assert.deepEqual(events.slice(3), ["right", "none", "none", "wheel_up", "a\x1b[Ob", "enter"]);
    send("\x1b[O");
  } finally {
    send("\x03");
    await session;
  }
  assert.equal(events.at(-1), false);
  const output = Buffer.concat(host.stdout.output.map(chunk => Buffer.from(chunk))).toString();
  assert.ok(output.includes("\x1b[?1004h") && output.includes("\x1b[?1004l"));
});

test("focusedInput filters before queuing typeahead for the first usable size", async t => {
  const host = terminal(), ui = await screen(t), events = [];
  host.stdout.columns = 0;
  const session = runSession(ui, await core(), {
    focusedInput: true, quitOnCtrlC: false, draw() {},
    onEvent(e) { events.push(e.focused ?? e.text); },
  }, host);
  try {
    await tick();
    host.stdin.emit("data", Buffer.from("a\x1b[O\x03" + "x".repeat(5000) + "\x1b[I\x03"));
    host.stdout.columns = 20;
    host.stdout.emit("resize");
    await tick();
    assert.deepEqual(events, ["a", false, true, "c"]);
  } finally {
    host.emit("SIGTERM");
    await session;
  }
});

test("explicit invalidation retires split paste input and adjacent Enter on an identical field", async t => {
  const { LineEditor } = await import("./line-editor.js");
  const ui = await screen(t), host = terminal(), focus = new Focus(), line = new LineEditor();
  const tree = () => view(line, { id: "query", onSubmit() { submitted.push(line.value); } });
  const submitted = [], send = data => host.stdin.emit("data", Buffer.from(data));
  let redraw;
  const session = runSession(ui, await core(), {
    draw(grid, frame) { redraw = frame.redraw; grid.draw(tree(), { focus }); },
    onEvent(e) { focus.dispatch(e); },
  }, host);
  try {
    await tick();
    for (const [head, tail] of [["\x1b[20", "0~old\x1b[201~"], ["\x1b[200~old", "\x1b[201~"]]) {
      send(head);
      focus.invalidate();
      redraw();
      await tick();
      send(tail + "\r\n");
      assert.equal(focus.id, "query");
      assert.equal(line.value, "");
      assert.deepEqual(submitted, []);
    }
    send("\x1b[200~fresh");
    focus.invalidate({ ui, tree }); // Same editor during a reactive update.
    redraw();
    await tick();
    send("\x1b[201~\r");
    assert.deepEqual(submitted, ["fresh"]);
  } finally {
    host.emit("SIGTERM");
    await session;
  }
});

test("explicit invalidation retires split presses with no change of pixels, bounds or ID", async t => {
  const ui = await screen(t), host = terminal(), focus = new Focus();
  const send = data => host.stdin.emit("data", Buffer.from(data));
  const down = "\x1b[<0;1;1M", up = "\x1b[<0;1;1m";
  let redraw, calls = 0;
  const session = runSession(ui, await core(), {
    mouse: true,
    draw(grid, frame) {
      redraw = frame.redraw;
      grid.draw(button("Run", { id: "run", activateOn: "release", onActivate() { calls++; } }), { focus });
    },
    onEvent(e) { focus.dispatch(e); },
  }, host);
  try {
    await tick();
    send(down);
    assert.equal(focus.pressedId, "run");
    focus.invalidate();
    assert.equal(focus.capturedId, undefined);
    redraw();
    await tick();
    send(up);
    assert.equal(calls, 0);
    for (const pending of [false, true]) {
      if (pending) focus.invalidate();
      send(down.slice(0, -1));
      if (!pending) focus.invalidate();
      redraw();
      await tick();
      send("M" + up + "\r\n");
      assert.equal(calls, 0);
      assert.equal(focus.pressedId, undefined);
    }
    send(down + up);
    assert.equal(calls, 1);
  } finally {
    host.emit("SIGTERM");
    await session;
  }
});

test("live and manual reads retire the same split clicks before and after a repaint", async t => {
  const { TestScreen } = await import("./testing.js");
  const ui = await screen(t), wasm = await core(), host = terminal(), clock = frameClock(t);
  const live = [], manual = [];
  const options = seen => ({
    width: host.stdout.columns, height: host.stdout.rows, focusedInput: true,
    draw(grid) { grid.text(0, 0, "Run"); },
    onEvent(e) { seen.push(e.code ?? e.focused ?? (e.cancelled ? "cancelled" : e.kind)); },
  });
  const s = await TestScreen.create(options(manual));
  const session = runSession(ui, wasm, { ...options(live), mouse: true }, host);
  const send = data => {
    const bytes = Buffer.from(data);
    host.stdin.emit("data", bytes);
    s.feed(bytes);
  };
  const resize = () => {
    s.resize(++host.stdout.columns, host.stdout.rows);
    host.stdout.emit("resize");
  };
  const paint = async () => { await tick(); await s.render(); };
  const expect = (...events) => {
    assert.deepEqual(live.splice(0), events);
    assert.deepEqual(manual.splice(0), events);
  };
  const down = "\x1b[<0;1;1M", up = "\x1b[<0;1;1m", blur = "\x1b[O", gain = "\x1b[I";
  try {
    await paint();
    for (const late of [false, true]) {
      send(down.slice(0, -1));
      resize();
      send("M");
      if (late) await paint();
      send(up + "\r\n");
      if (!late) send("\r"); // Another read while the new layout is pending.
      await paint();
      expect();
      send("\r");
      expect("enter");
    }
    send(gain + gain + down.slice(0, -1));
    await paint(); // Focus gain requests a full repaint even with the same cells.
    send("M" + up + "\r");
    expect(true, true);
    send(down + blur + blur + gain + gain + up);
    resize();
    await paint();
    expect("press", false, false, true, true);
    send(down + up);
    expect("press", "release");
  } finally {
    host.emit("SIGTERM");
    await session;
    await s.close();
  }
  clock.idle();
});
