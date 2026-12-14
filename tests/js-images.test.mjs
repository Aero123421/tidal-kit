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
