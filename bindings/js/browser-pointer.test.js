import test from "node:test";
import assert from "node:assert/strict";
import { Tidal, Focus, button, view } from "tidal-kit";
import { bindCanvasPointer, bindTextInput } from "tidal-kit/browser-input";
import { CanvasRenderer } from "tidal-kit/canvas";

// Real Wasm layout, rendering and capture with a scaled, padded DOM stand-in.
// Content is (20,20)..(100,52), 8x2 cells at two backing pixels per CSS pixel.
class Canvas extends EventTarget {
  localName = "canvas";
  width = 160;
  height = 64;
  ownerDocument = { defaultView: Object.assign(new EventTarget(), { getComputedStyle: el => el.css }) };
  css = { width: "40px", height: "16px", paddingLeft: "3px", borderLeftWidth: "2px",
    paddingRight: "5px", paddingTop: "5px", paddingBottom: "5px" };
  box = { left: 10, top: 10, width: 100, height: 52 };
  getBoundingClientRect() { return this.box; }
  getAttribute(key) { return key === "aria-disabled" && this.disabled ? "true" : null; }
  setPointerCapture(id) { this.held = id; }
  hasPointerCapture(id) { return this.held === id; }
  releasePointerCapture(id) { if (this.hasPointerCapture(id)) this.held = undefined; }
  emit(type, clientX = 35, props = {}) {
    const e = Object.assign(new Event(type, { cancelable: true }), {
      pointerId: 5, isPrimary: true, button: 0, buttons: type === "pointerup" ? 0 : 1,
      clientX, clientY: 28, ...props,
    });
    this.dispatchEvent(e);
    return e.defaultPrevented;
  }
}

async function setup(t, options) {
  const canvas = new Canvas(), focus = new Focus();
  const ui = await Tidal.create(8, 3);
  const screen = new CanvasRenderer({ canvas, fillText() {}, fillRect() {}, save() {},
    restore() {}, setTransform() {} });
  const events = [];
  let cancellations = 0;
  const control = view(() => {}, { id: "track", focusable: true, capturePointer: true,
    onEvent(e) { events.push(e); return true; }, onPointerCancel() { cancellations++; } });
  const paint = (tree = control) => {
    ui.draw(tree, { focus });
    return screen.present(ui, { rows: 2 });
  };
  const detach = bindCanvasPointer(canvas, screen, focus, paint, options);
  t.after(() => { detach(); ui.destroy(); });
  return { ui, canvas, focus, screen, paint, detach, events, cancellations: () => cancellations };
}

test("canvas pointer maps CSS, visible rows, subcells, modifiers, hover and wheel steps", async t => {
  const { canvas, paint, events, focus } = await setup(t, { hover: true });
  assert.equal(canvas.emit("pointerdown"), false);
  paint();
  assert.equal(canvas.emit("pointerdown", 19.9), false);
  assert.equal(canvas.emit("pointerdown", 100), false);
  assert.equal(canvas.emit("pointerdown", 20, { button: 2 }), false);
  assert.equal(canvas.emit("pointerdown", 20, { isPrimary: false }), false);
  assert.equal(canvas.emit("pointerdown", 35.25, { shiftKey: true, metaKey: true }), true);
  assert.equal(focus.capturedId, "track");
  assert.equal(canvas.held, 5);
  assert.deepEqual(events, [{ type: "mouse", kind: "press", button: "left", x: 1, y: 0,
    ctrl: true, alt: false, shift: true, pixel: { x: 30, y: 16, cellWidth: 20, cellHeight: 32 } }]);
  assert.equal(canvas.emit("pointermove", 95, { pointerId: 6 }), false);
  assert.equal(canvas.emit("pointerup", 95, { pointerId: 6 }), false);
  assert.equal(canvas.emit("pointermove", 150), true);
  assert.equal(events.at(-1).pixel.x, 159);
  assert.equal(canvas.emit("pointerup", 95, { clientY: 51.5 }), true);
  assert.equal(events.at(-1).y, 1);
  assert.equal(events.at(-1).pixel.y, 63);
  assert.equal(canvas.held, undefined);
  assert.equal(focus.capturedId, undefined);
  canvas.css = { ...canvas.css, boxSizing: "border-box", width: "50px", height: "26px" };
  assert.equal(canvas.emit("pointermove", 20, { buttons: 0 }), true);
  assert.equal(events.at(-1).x, 0);
  assert.equal(events.at(-1).button, "none");
  for (const [deltaX, deltaY, button] of [[1, -2, "wheel_up"], [0, 8, "wheel_down"],
    [-5, 1, "wheel_left"], [1, 0, "wheel_right"]]) {
    assert.equal(canvas.emit("wheel", 25, { deltaX, deltaY }), true);
    assert.equal(events.at(-1).button, button);
  }
  assert.equal(canvas.emit("wheel", 25, { ctrlKey: true, deltaY: 2 }), false);
});

test("lost captures, interrupted streams and out-of-bounds releases never commit", async t => {
  const { canvas, focus, screen, paint, events, cancellations } = await setup(t);
  let n = 0;
  for (const interrupt of [
    () => canvas.emit("lostpointercapture"),
    () => canvas.emit("pointercancel"),
    () => canvas.emit("pointermove", 35, { buttons: 0 }),
    () => canvas.emit("pointerup", -1),
    () => canvas.emit("contextlost"),
    () => canvas.ownerDocument.defaultView.dispatchEvent(new Event("blur")),
    () => { canvas.disabled = true; },
    () => { canvas.box.width += 1; },
    () => { canvas.width++; },
    () => { screen.invalidate(); paint(); },
    () => focus.invalidate(),
    () => focus.reset(),
  ]) {
    canvas.disabled = false;
    paint();
    canvas.emit("pointerdown");
    interrupt();
    canvas.emit("pointerup");
    assert.equal(canvas.held, undefined);
    assert.equal(focus.capturedId, undefined);
    assert.equal(cancellations(), ++n);
    assert.equal(events.length, n);
    assert.equal(events.at(-1).kind, "press");
  }
  paint();
  canvas.setPointerCapture = () => { throw Error("gone"); };
  canvas.emit("pointerdown");
  assert.equal(focus.capturedId, undefined);
  assert.equal(cancellations(), n + 1);
});

test("bindings reject mismatched canvases, stale and unpresented trees, including identical diffs", async t => {
  const { canvas, focus, screen, paint, detach, ui, events } = await setup(t);
  const another = await setup(t);
  assert.throws(() => bindCanvasPointer(canvas, screen, focus, paint), /dedicated/);
  assert.throws(() => bindCanvasPointer(new Canvas(), screen, focus, paint), /own canvas/);
  assert.throws(() => bindCanvasPointer(new Canvas(), screen, focus, paint, { hover: 1 }), /hover/);
  paint();
  another.paint();
  screen.present(another.ui);
  assert.equal(canvas.emit("pointerdown"), false);
  paint();
  let activations = 0;
  const samePixels = button("", { id: "next", activateOn: "release", onActivate() { activations++; } });
  ui.draw(samePixels, { focus });
  assert.equal(canvas.emit("pointerdown"), false);
  screen.present(ui);
  ui.draw(samePixels, { focus });
  assert.equal(canvas.emit("pointerdown"), false);
  assert.equal(screen.present(ui), 0);
  detach();
  const again = bindCanvasPointer(canvas, screen, focus, () => paint(samePixels));
  t.after(again);
  detach();
  canvas.emit("pointerdown");
  canvas.emit("pointerup", 101);
  assert.equal(activations, 0);
  canvas.emit("pointerdown");
  canvas.emit("pointerup");
  assert.equal(activations, 1);
  paint();
  canvas.emit("pointerdown");
  again();
  assert.equal(focus.capturedId, undefined);
  assert.equal(canvas.held, undefined);
  assert.equal(canvas.emit("pointerup"), false);
  assert.equal(events.length, 1);
  const final = bindCanvasPointer(canvas, screen, focus, paint);
  t.after(final);
  ui.destroy();
  assert.equal(canvas.emit("pointerdown"), false);
});

test("a canvas selection supersedes IME composition before the next keyboard edit", async t => {
  const { canvas, ui, screen, focus, detach } = await setup(t);
  detach();
  const note = ui.textArea({ value: "      " });
  const entry = Object.assign(new EventTarget(), { localName: "textarea", value: "" });
  const paint = () => {
    ui.draw(view(note, { id: "note" }), { focus });
    screen.present(ui, { rows: 2 });
  };
  paint();
  t.after(bindTextInput(entry, focus, paint));
  t.after(bindCanvasPointer(canvas, screen, focus, paint));
  entry.dispatchEvent(new Event("compositionstart"));
  canvas.emit("pointerdown", 30);
  canvas.emit("pointermove", 50);
  canvas.emit("pointerup", 60);
  assert.equal(note.selectedText, "   ");
  entry.dispatchEvent(Object.assign(new Event("compositionend"), { data: "京" }));
  assert.equal(note.value, "      ");
  entry.dispatchEvent(Object.assign(new Event("keydown"), { key: "Delete" }));
  assert.equal(note.value, "   ");
});

test("a press handler can detach its own binding before DOM capture starts", async t => {
  const { canvas, focus, paint, detach } = await setup(t);
  let cancelled = 0;
  paint(view(() => {}, {
    id: "closing", capturePointer: true, focusable: true,
    onEvent() { detach(); return true; },
    onPointerCancel() { cancelled++; },
  }));
  canvas.emit("pointerdown");
  assert.equal(focus.capturedId, undefined);
  assert.equal(canvas.held, undefined);
  assert.equal(cancelled, 1);
  assert.equal(canvas.emit("pointerup"), false);
});
