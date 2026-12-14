// Run both published browser examples and both Node renderers from installed packages.
import assert from "node:assert/strict";
import { EventEmitter, getEventListeners } from "node:events";
import test from "node:test";
import { createElement, useLayoutEffect } from "react";
import { Tidal } from "tidal-kit";
import { render as react, useApp, View } from "tidal-kit-react";
import { render as solid, onCleanup, view } from "tidal-kit-solid";
import { attachDraft as reactDraft } from "./react-draft.js";
import { attachDraft as solidDraft } from "./solid-draft.js";

class Canvas extends EventTarget {
  localName = "canvas";
  width = 320;
  height = 64;
  ownerDocument = { defaultView: Object.assign(new EventTarget(), { getComputedStyle: () => ({}) }) };
  getContext() {
    return { canvas: this, save() {}, restore() {}, setTransform() {}, translate() {}, clip() {}, fillText() {}, fillRect() {} };
  }
  getBoundingClientRect() { return { left: 0, top: 0, width: this.width, height: this.height }; }
  getAttribute() { return null; }
  setPointerCapture(id) { this.held = id; }
  hasPointerCapture(id) { return this.held === id; }
  releasePointerCapture() { this.held = undefined; }
  pointer(type, clientX = 1) {
    const event = Object.assign(new Event(type, { cancelable: true }), {
      pointerId: 4, clientX, clientY: 3, isPrimary: true, button: 0, buttons: type === "pointerdown" ? 1 : 0,
    });
    this.dispatchEvent(event);
    return event.defaultPrevented;
  }
}

test("packed drafts restore DOM focus independently, detach and reuse the same canvas", async () => {
  const ui = await Tidal.create(32, 4);
  const canvas = new Canvas();
  let active;
  class Input extends EventTarget {
    localName = "textarea";
    value = "";
    focus() {
      if (active === this) return;
      active?.dispatchEvent(new Event("blur"));
      active = this;
      this.dispatchEvent(new Event("focus"));
    }
  }
  const input = new Input();
  const compose = data => {
    active.dispatchEvent(new Event("compositionstart"));
    active.dispatchEvent(Object.assign(new Event("compositionend"), { data }));
  };
  let frame;
  globalThis.Path2D = class { rect() {} };
  globalThis.requestAnimationFrame = fn => { assert.equal(frame, undefined); frame = fn; return 0; };
  globalThis.cancelAnimationFrame = id => { assert.equal(id, 0); frame = undefined; };
  function step() {
    const run = frame;
    frame = undefined;
    run();
  }
  const other = await Tidal.create(32, 4);
  try {
    const right = new Canvas(), second = new Input();
    const leftOff = reactDraft(ui, canvas, input), rightOff = solidDraft(other, right, second);
    assert.equal(active, second);
    for (const [target, expected, text] of [[canvas, input, "海"], [right, second, "星"]]) {
      // An unhandled press outside the bitmap keeps the previous DOM owner.
      const previous = active;
      assert.equal(target.pointer("pointerdown", -1), false);
      assert.equal(active, previous);
      assert.equal(target.pointer("pointerdown"), true);
      target.pointer("pointerup");
      step();
      assert.equal(active, expected);
      compose(text);
      step();
    }
    assert.equal(ui.snapshot().trim(), "海");
    assert.equal(other.snapshot().trim(), "星");
    leftOff();
    rightOff();

    for (const attach of [reactDraft, solidDraft]) {
      // A failed second binding must release the already attached keyboard.
      const invalid = new Canvas();
      invalid.setPointerCapture = undefined;
      assert.throws(() => attach(ui, invalid, input), /dedicated HTML canvas/);
      assert.equal(getEventListeners(input, "compositionend").length, 0);
      const detach = attach(ui, canvas, input);
      assert.equal(ui.snapshot().trim(), "");
      compose("海");
      step();
      assert.equal(ui.snapshot().trim(), "海");
      assert.equal(canvas.pointer("pointerdown"), true);
      assert.equal(canvas.held, 4);
      detach();
      detach();
      assert.equal(getEventListeners(canvas, "pointerdown").length, 0);
      assert.equal(canvas.held, undefined);
      assert.equal(canvas.pointer("pointerdown"), false);
      compose("遅");
      assert.equal(frame, undefined);
    }
  } finally {
    ui.destroy();
    other.destroy();
    delete globalThis.Path2D;
    delete globalThis.requestAnimationFrame;
    delete globalThis.cancelAnimationFrame;
  }
});

for (const framework of ["React", "Solid"]) {
  test(framework + " cleanup can read a live editor after both successful and failed frames", async t => {
    for (const fail of [null, "draw", "cleanup"]) {
      const stdin = Object.assign(new EventEmitter(), {
        isTTY: true, readable: true, setRawMode(value) { this.isRaw = value; }, pause() {}, resume() {},
      });
      const stderr = Object.assign(new EventEmitter(), {
        isTTY: true, writable: true, columns: 30, rows: 5, write() { return true; },
      });
      t.mock.getter(process, "stdin", () => stdin);
      t.mock.getter(process, "stderr", () => stderr);
      const events = [];
      let surface;
      const options = {
        terminal: "stderr", terminalOutput: "stream",
        onDispose(ui) { events.push(ui.measure("海"), stdin.isRaw); },
      };
      function openEditor(ui) {
        surface = ui;
        const field = ui.textArea({ value: "海" });
        return () => {
          events.push(field.value);
          field.destroy();
          if (fail) throw Error("cleanup failed");
        };
      }
      function paint(stop) {
        stop();
        if (fail === "draw") throw Error("paint failed");
      }
      function App() {
        const { ui, stop } = useApp();
        useLayoutEffect(() => openEditor(ui), [ui]);
        return createElement(View, { painter: () => paint(stop) });
      }
      try {
        const run = framework === "React" ? react(createElement(App), options) : solid(({ ui, stop }) => {
          onCleanup(openEditor(ui));
          return () => view(() => paint(stop));
        }, options);
        if (fail) await assert.rejects(run, fail === "draw" ? /paint failed/ : /cleanup failed/);
        else await run;
      } finally { t.mock.restoreAll(); }
      assert.deepEqual(events, ["海", 2, false]);
      assert.equal(surface.sizeRevision, undefined);
    }
  });
}
