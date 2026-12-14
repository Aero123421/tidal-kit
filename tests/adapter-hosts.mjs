// Run both published browser examples and both Node renderers from installed packages.
import assert from "node:assert/strict";
import { EventEmitter } from "node:events";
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
  press() {
    const event = Object.assign(new Event("pointerdown", { cancelable: true }), {
      pointerId: 4, clientX: 1, clientY: 3, isPrimary: true, button: 0, buttons: 1,
    });
    this.dispatchEvent(event);
    return event.defaultPrevented;
  }
}

test("one canvas and input can switch between the two shipped draft examples", async () => {
  const ui = await Tidal.create(32, 4);
  const canvas = new Canvas();
  const input = Object.assign(new EventTarget(), { localName: "textarea", value: "", focus() {} });
  const compose = data => {
    input.dispatchEvent(new Event("compositionstart"));
    input.dispatchEvent(Object.assign(new Event("compositionend"), { data }));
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
  try {
    for (const attach of [reactDraft, solidDraft]) {
      const detach = attach(ui, canvas, input);
      assert.equal(ui.snapshot().trim(), "");
      compose("海");
      step();
      assert.equal(ui.snapshot().trim(), "海");
      assert.equal(canvas.press(), true);
      assert.equal(canvas.held, 4);
      step();
      detach();
      assert.equal(canvas.held, undefined);
      assert.equal(canvas.press(), false);
      compose("遅");
      assert.equal(frame, undefined);
    }
  } finally {
    ui.destroy();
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
