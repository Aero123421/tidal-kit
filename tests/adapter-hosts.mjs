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

test("packed drafts wait for user focus, expose committed text independently and detach cleanly", async () => {
  const ui = await Tidal.create(32, 4);
  const canvas = new Canvas();
  let active;
  class Input extends EventTarget {
    localName = "textarea";
    value = "";
    focus(options) {
      this.options = options;
      if (active === this) return;
      active?.blur();
      active = this;
      this.dispatchEvent(new Event("focus"));
    }
    blur() {
      if (active !== this) return;
      active = undefined;
      this.dispatchEvent(new Event("blur"));
    }
  }
  const input = new Input(), search = new Input();
  const review = () => Object.assign(new Input(), { readOnly: true, value: "old draft" });
  const compose = (data, target = active) => {
    target.dispatchEvent(new Event("compositionstart"));
    target.dispatchEvent(Object.assign(new Event("compositionend"), { data }));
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
    const leftText = review(), rightText = review();
    search.value = "customers";
    search.focus();
    const leftOff = reactDraft(ui, canvas, input, leftText), rightOff = solidDraft(other, right, second, rightText);
    assert.equal(active, search);
    assert.equal(search.value, "customers");
    for (const [target, expected, mirror, text] of [[canvas, input, leftText, "海"], [right, second, rightText, "星"]]) {
      // An unhandled press outside the bitmap keeps the previous DOM owner.
      const previous = active;
      assert.equal(target.pointer("pointerdown", -1), false);
      assert.equal(active, previous);
      assert.equal(target.pointer("pointerdown"), true);
      target.pointer("pointerup");
      step();
      assert.equal(active, expected);
      assert.deepEqual(expected.options, { preventScroll: true });
      expected.dispatchEvent(new Event("compositionstart"));
      expected.value = "preedit";
      assert.equal(mirror.value, "");
      expected.dispatchEvent(Object.assign(new Event("compositionend"), { data: text }));
      step();
      assert.equal(expected.value, "");
      assert.equal(mirror.value, text);
    }
    assert.equal(ui.snapshot().trim(), "海");
    assert.equal(other.snapshot().trim(), "星");
    assert.equal(leftText.value, "海");
    leftOff();
    assert.equal(active, second);
    second.dispatchEvent(new Event("compositionstart"));
    second.value = "unfinished";
    rightOff();
    assert.equal(active, undefined);
    assert.equal(second.value, "");
    assert.equal(rightText.value, "星");

    for (const attach of [reactDraft, solidDraft]) {
      // A failed second binding must release the already attached keyboard.
      const invalid = new Canvas();
      invalid.setPointerCapture = undefined;
      assert.throws(() => attach(ui, invalid, input), /dedicated HTML canvas/);
      assert.equal(getEventListeners(input, "compositionend").length, 0);
      assert.throws(() => attach(ui, canvas, input, search), /read-only/);
      search.focus();
      const detach = attach(ui, canvas, input);
      assert.equal(ui.snapshot().trim(), "");
      assert.equal(active, search);
      input.focus(); // Tab to the entry, without a canvas press.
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
      assert.equal(active, undefined);
      compose("遅", input);
      assert.equal(frame, undefined);
      const off = attach(ui, canvas, input);
      input.focus();
      detach(); // An old cleanup cannot blur a remounted editor.
      assert.equal(active, input);
      off();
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
