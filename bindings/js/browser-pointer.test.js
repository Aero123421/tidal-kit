import test from "node:test";
import assert from "node:assert/strict";
import { Tidal, Focus, button, modal, stack, view } from "tidal-kit";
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
  if (!globalThis.Path2D) {
    globalThis.Path2D = class { rect() {} };
    t.after(() => { delete globalThis.Path2D; });
  }
  const canvas = new Canvas(), focus = new Focus();
  const ui = await Tidal.create(8, 3);
  const screen = new CanvasRenderer({ canvas, fillText() {}, fillRect() {}, save() {},
    restore() {}, translate() {}, clip() {}, setTransform() {} });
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

test("page scrolling passes through a fitting editor but a wrapped draft keeps the wheel", async t => {
  const { ui, canvas, focus, screen, paint, detach } = await setup(t);
  detach();
  const area = ui.textArea({ wrap: "word" });
  let draws = 0, events = 0, claim = false;
  const draw = () => {
    draws++;
    paint(view(area, { id: "note", width: 4, height: 2, onEvent() { events++; return claim; } }));
  };
  t.after(bindCanvasPointer(canvas, screen, focus, draw));
  const down = props => canvas.emit("wheel", 25, { deltaX: 0, deltaY: 60, ...props });
  draw();
  assert.equal(down(), false);
  assert.equal(events, 1);
  assert.equal(draws, 1);
  claim = true;
  assert.equal(down(), true);
  assert.equal(events, 2);
  assert.equal(draws, 2);
  claim = false;
  assert.equal(focus.dispatch({ type: "mouse", kind: "press", button: "wheel_down", x: 0, y: 0 }), true);
  area.value = "海海海"; // Exactly two rows at this width.
  draw();
  assert.equal(down(), false);
  area.value += "海水";
  area.moveTo(0, 0);
  draw();
  const before = events;
  assert.equal(down({ ctrlKey: true }), false);
  assert.equal(down({ metaKey: true }), false);
  canvas.dispatchEvent(Object.assign(new Event("wheel"), { deltaY: 60, clientX: 25, clientY: 28 }));
  assert.equal(events, before);
  assert.equal(down(), true);
  assert.equal(events, before + 1);
  assert.equal(ui.cellAt(0, 1).text, "水");
  assert.equal(down(), true); // Keep scrolling local even at the boundary.
  assert.equal(down({ deltaY: -60 }), true);
  assert.equal(ui.cellAt(0, 1).text, "海");
  assert.equal(down({ deltaX: 90 }), false);
});

test("a passive modal or disabled blocker never routes wheel to a covered handler", async t => {
  const { canvas, paint } = await setup(t);
  const below = view(() => {}, { id: "below", focusable: true, onEvent: assert.fail });
  for (const above of [view(() => {}, { id: "busy", disabled: true, focusable: true }),
    modal({ id: "dialog", width: 8, height: 3 })]) {
    paint(stack({}, below, above));
    assert.equal(canvas.emit("wheel", 25, { deltaY: 60 }), false);
  }
});

test("a page wheel can disarm a button without leaving capture or pressed ink", async t => {
  const { canvas, paint, focus, screen, detach } = await setup(t);
  detach();
  const control = button("Go", { id: "go", activateOn: "release", onActivate: assert.fail });
  let draws = 0;
  const draw = () => { draws++; paint(control); };
  draw();
  t.after(bindCanvasPointer(canvas, screen, focus, draw));
  assert.equal(canvas.emit("pointerdown"), true);
  assert.equal(focus.pressedId, "go");
  assert.equal(canvas.emit("wheel", 35, { deltaY: 1 }), false);
  assert.equal(focus.pressedId, undefined);
  assert.equal(canvas.held, undefined);
  assert.equal(draws, 3);
  assert.equal(canvas.emit("pointerup"), false);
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

test("hover redraws only transitions, leaves unhandled moves alone and preserves capture on leave", async t => {
  const { canvas, screen, ui, detach } = await setup(t);
  detach();
  const focus = new Focus({ buttonHover: true });
  let redraws = 0, commits = 0;
  const tree = stack({},
    button("A", { id: "a", width: 4 }),
    button("B", { id: "b", width: 4, x: 4, activateOn: "release", onActivate() { commits++; } }));
  const draw = () => {
    redraws++;
    ui.draw(tree, { focus });
    screen.present(ui, { rows: 2 });
  };
  draw();
  t.after(bindCanvasPointer(canvas, screen, focus, draw, { hover: true }));
  const move = x => canvas.emit("pointermove", x, { buttons: 0 });
  assert.equal(move(35), false);
  assert.equal(redraws, 1);
  assert.equal(move(65), false);
  assert.equal(redraws, 2);
  assert.equal(move(85), false);
  assert.equal(redraws, 2);
  canvas.emit("pointerleave");
  assert.equal(redraws, 3);
  canvas.emit("pointerleave");
  assert.equal(redraws, 3);
  move(85);
  move(105); // CSS padding outside the backing grid
  assert.equal(redraws, 5);
  move(85);
  canvas.ownerDocument.defaultView.dispatchEvent(new Event("blur"));
  assert.equal(redraws, 7);
  assert.equal(canvas.emit("pointerdown", 85), true);
  canvas.emit("pointerleave");
  assert.equal(canvas.held, 5);
  assert.equal(focus.pressedId, "b");
  assert.equal(canvas.emit("pointerup", 85), true);
  assert.equal(commits, 1);
  assert.equal(focus.id, "b");
  assert.equal(redraws, 9);
});

test("modal and disabled targets can block motion without repainting", async t => {
  const { canvas, screen, ui, detach } = await setup(t);
  detach();
  const focus = new Focus({ buttonHover: true });
  let redraws = 0;
  const draw = () => {
    redraws++;
    ui.draw(modal({ id: "menu" }, stack({},
      button("A", { id: "a", width: 2 }),
      button("B", { id: "b", x: 2, width: 2 }),
      button("C", { id: "c", x: 4, width: 2, disabled: true }))), { focus });
    screen.present(ui, { rows: 2 });
  };
  draw();
  t.after(bindCanvasPointer(canvas, screen, focus, draw, { hover: true }));
  const move = x => canvas.emit("pointermove", x, { buttons: 0, clientY: 44 });
  for (const x of [35, 45, 55, 65, 75, 85]) assert.equal(move(x), true);
  assert.equal(redraws, 3);
});
