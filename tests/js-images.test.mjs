import assert from "node:assert/strict";
import { EventEmitter } from "node:events";
import test from "node:test";
import { runApp } from "../bindings/js/index.js";
import { Gradient, PixelSurface } from "../bindings/js/pixels.js";

function terminal(t, write) {
  const stdin = Object.assign(new EventEmitter(), {
    isTTY: true, readable: true,
    setRawMode(value) { this.isRaw = value; },
    resume() { this.readableFlowing = true; },
    pause() { this.readableFlowing = false; },
  });
  const stdout = Object.assign(new EventEmitter(), {
    isTTY: true, writable: true, rows: 8, columns: 24,
    write(bytes) { return write(Buffer.from(bytes).toString(), stdin, stdout); },
  });
  t.mock.getter(process, "stdin", () => stdin);
  t.mock.getter(process, "stdout", () => stdout);
  return { stdin, stdout };
}

test("Ctrl+C during a stalled Kitty upload leaves synchronized output before terminal reset", { timeout: 3000 }, async t => {
  const output = [];
  const { stdin, stdout } = terminal(t, (chunk, input, stream) => {
    output.push(chunk);
    if (chunk.includes("\x1b_G")) {
      stream.writableNeedDrain = true;
      setImmediate(() => input.emit("data", Buffer.of(3)));
      return false;
    }
    return true;
  });
  const pixels = await PixelSurface.create(1, 1);
  t.after(() => pixels.destroy());
  const gradient = new Gradient({
    from: [0, 0], to: [128, 64], stops: [{ offset: 0, color: 0x253c65 }, { offset: 1, color: 0xd1cbfe }],
  });
  await runApp({
    terminalOutput: "stream", mode: "rgb", images: "kitty", mouse: true,
    draw(ui) {
      const pane = ui.region({ x: 2, y: 1, width: 16, height: 4 });
      const { rasterWidth: w, rasterHeight: h } = pane.measureImage();
      pixels.resize(w, h);
      pixels.paintRect(0, 0, w, h, { gradient }).drawTo(pane, { fit: "stretch" });
    },
  });
  assert.ok(output.includes("\x1b[?2026h\x1b7"));
  assert.ok(output.at(-1).startsWith("\x18\x1b\\\x1b[?2026l"));
  assert.ok(output.at(-1).endsWith("\x1b[?1049l"));
  assert.equal(stdin.isRaw, false);
  assert.equal(stdin.listenerCount("data"), 0);
  assert.equal(stdout.listenerCount("drain"), 0);
});

test("a slow draw cannot turn a split mouse or paste report into Escape and literal keys", { timeout: 3000 }, async t => {
  const { stdin } = terminal(t, () => true);
  const send = data => stdin.emit("data", Buffer.from(data));
  // After a blocking draw an overdue timer can run before libuv polls
  // stdin, even when the rest of the report arrived during that draw.
  const schedule = setTimeout;
  let expire;
  t.mock.method(globalThis, "setTimeout", (fn, delay, ...args) => {
    if (delay !== 35) return schedule(fn, delay, ...args);
    const timer = schedule(fn, 1000, ...args);
    expire = () => { clearTimeout(timer); fn(...args); };
    return timer;
  });
  const events = [];
  let frame = 0;
  await runApp({
    terminalOutput: "stream", mouse: true,
    draw() {
      frame++;
      setImmediate(() => {
        if (frame === 1) return send("x\x1b");
        expire();
        if (frame === 2) send("[<0;4;5M\x1b[<0;4;5m\x1b");
        if (frame === 3) send("[200~hello\x1b[201~\x1b");
        if (frame === 4) send("OB\x1b");
        if (frame === 5) send("k\x1b");
      });
    },
    onEvent(event, { stop }) {
      events.push(event.kind || event.text || event.code);
      if (frame === 6 && event.code === "escape") stop();
    },
  });
  assert.deepEqual(events, ["x", "press", "release", "hello", "down", "escape", "k", "escape"]);
});
