import { test } from "node:test";
import assert from "node:assert/strict";
import { createElement as h, Fragment, useEffect, useLayoutEffect, useState } from "react";
import { Tidal, Attr, themes, ViewRecorder } from "tidal-kit";
import { bindTextInput } from "tidal-kit/browser-input";
import { TestScreen } from "tidal-kit/testing";
import { LineEditor } from "tidal-kit/line-editor";
import { SessionView } from "tidal-kit/session";
import { ImageDeck } from "tidal-kit/attachments";
import {
  createRoot, render, Box, View, Text, Row, Column, Progress, Spacer, Grid, Button, Stack, Modal,
  Spinner, VirtualList, useInput, useKey, useSize, useFrame, useReducedMotion, useApp,
} from "tidal-kit-react";

const key = code => ({ type: "key", code, text: "", alt: false, ctrl: false, shift: false });
const decoder = new TextDecoder();

async function harness(t, controls = {}) {
  const ui = await Tidal.create(40, 10);
  const root = createRoot(ui, controls);
  t.after(() => {
    try { root.unmount(); } finally { ui.destroy(); }
  });
  function snapshot() {
    ui.invalidate();
    return decoder.decode(ui.render()).replace(/\x1b\[[0-9;]*[Hm]/g, "");
  }
  return { ui, root, snapshot };
}

test("React state, keyboard updates, lifecycle cleanup and empty ANSI diffs", async t => {
  let stopped = 0, mounts = 0;
  const { ui, root, snapshot } = await harness(t, { stop: () => stopped++ });
  function App() {
    const [n, set] = useState(0);
    const { stop } = useApp();
    useEffect(() => { mounts++; return () => { mounts--; }; }, []);
    useKey(k => { if (k.code === "enter") set(n + 1); else stop(); });
    return h(Box, { paddingX: 1 }, h(Row, { height: 1 },
      h(Text, {}, "潮位 ", n), h(Spacer), h(Text, {}, "meters")),
      h(Progress, { value: n / 5, fg: 0xffccee }));
  }
  root.render(h(App));
  assert.equal(mounts, 1);
  assert.match(snapshot(), /潮位 0 +meters/);
  root.dispatch(key("enter"));
  root.dispatch(key("enter"));
  root.draw();
  assert.match(snapshot(), /潮位 2 +meters/);
  assert.equal(ui.render().length, 0);
  root.dispatch(key("escape"));
  assert.equal(stopped, 1);
  root.unmount();
  assert.equal(mounts, 0);
  assert.throws(() => root.draw(), /unmounted/);
  assert.equal(ui.measure("海"), 2);
});

test("stable keyed order and conditional siblings", async t => {
  const { root, snapshot } = await harness(t);
  const tree = keys => h(Fragment, {}, ...keys.map(k => h(Text, { key: k }, k)));
  root.render(tree(["a", "b", "c"]));
  assert.match(snapshot(), /a +b +c/);
  root.render(tree(["c", "a", "x", "b"]));
  assert.match(snapshot(), /c +a +x +b/);
  root.render(tree(["b", "a"]));
  assert.match(snapshot(), /b +a/);
  root.render(null);
  assert.equal(snapshot().trim(), "");
});

test("time and size hooks with a deterministic clock", async t => {
  const { ui, root, snapshot } = await harness(t);
  function Probe() {
    const { width } = useSize();
    return h(Row, {}, h(Spinner, { interval: 100 }), h(Text, {}, width));
  }
  root.render(h(Probe));
  assert.match(snapshot(), /⠋40/);
  ui.resize(32, 5);
  root.draw({ time: .26, delta: .26 });
  assert.match(snapshot(), /⠹32/);
  root.draw({ time: .26, delta: 0 });
  assert.equal(ui.render().length, 0);
  root.render(h(Spinner, { variant: "wave", active: false }));
  root.draw({ time: 1.5, delta: 0 });
  assert.match(snapshot(), /▁/);
});

test("million-item list creates visible children only", async t => {
  const { root, snapshot } = await harness(t);
  const seen = [];
  root.render(h(VirtualList, {
    itemCount: 1_000_000, rows: 150, start: 999_987,
    renderItem: i => { seen.push(i); return h(Text, {}, i); },
  }));
  assert.equal(seen.length, 10);
  assert.equal(seen[9], 999_996);
  assert.match(snapshot(), /999987/);
});

test("focus isolates modal events and restores previous button", async t => {
  const { root, snapshot } = await harness(t);
  const taps = [];
  function App() {
    const [dialog, set] = useState(false);
    useKey(e => taps.push(e.code));
    return h(Stack, {},
      h(Grid, { columns: 2, rowHeight: 1 },
        h(Button, { id: "a", onActivate: () => taps.push("a") }, "First"),
        h(Button, { id: "b", onActivate: () => set(true) }, "Open")),
      dialog && h(Modal, { id: "pop", height: 4, width: 16, onDismiss: () => set(false) },
        h(Button, { id: "c", onActivate: () => taps.push("c") }, "Inside")));
  }
  root.render(h(App));
  root.dispatch(key("tab"));
  root.dispatch(key("enter"));
  root.dispatch(key("enter")); // No action on a dialog that has not been painted.
  root.draw();
  assert.match(snapshot(), /Inside/);
  assert.deepEqual(taps, []);
  root.dispatch(key("left"));
  root.dispatch(key("enter"));
  root.dispatch(key("escape"));
  root.dispatch(key("enter")); // Cannot reopen through a closing dialog.
  root.draw();
  assert.doesNotMatch(snapshot(), /Inside/);
  root.dispatch(key("enter")); // Focus returned to Open.
  root.draw();
  assert.match(snapshot(), /Inside/);
  assert.deepEqual(taps, ["c"]);
  root.dispatch(key("escape"));
  const press = { type: "mouse", kind: "press", button: "left", x: 2, y: 0 };
  root.dispatch(press);
  assert.deepEqual(taps, ["c"]);
  root.draw();
  root.dispatch(press);
  assert.deepEqual(taps, ["c", "a"]);
});

test("paste is a data event and terminal controls are replaced", async t => {
  const { root, snapshot } = await harness(t);
  function App() {
    const [value, set] = useState("");
    useInput(e => { if (e.type === "paste") set(e.text); });
    return h(Column, {}, h(Text, {}, value));
  }
  root.render(h(App));
  root.dispatch({ type: "paste", text: "q\x1b]Hi\x07", truncated: false });
  root.draw();
  assert.match(snapshot(), /q�\]Hi�/);
});

test("async state commits request redraw", async t => {
  let redraw;
  const requested = new Promise(resolve => { redraw = resolve; });
  const { root, snapshot } = await harness(t, { redraw });
  let setValue;
  function App() {
    const [value, update] = useState("first");
    setValue = update;
    return h(Text, {}, value);
  }
  root.render(h(App));
  setValue("second");
  await requested;
  root.draw();
  assert.match(snapshot(), /second/);
});

test("reports uncaught component errors to the caller", async t => {
  const { root } = await harness(t);
  function Broken() { throw new Error("component failed"); }
  assert.throws(() => root.render(h(Broken)), /component failed/);
});

test("raw HTML elements are rejected", async t => {
  const { root } = await harness(t);
  assert.throws(() => root.render(h("div", {}, "Hello")), /Tidal Kit component/);
});

test("gradient uses whole glyphs, with an exact first and last color", async t => {
  const { root, ui } = await harness(t);
  root.render(h(Text, { gradient: [0xff0000, 0x0000ff] }, "海e\u0301"));
  const frame = decoder.decode(ui.render());
  assert.ok(frame.includes("38;2;255;0;0"));
  assert.ok(frame.includes("38;2;0;0;255"));
  assert.ok(frame.includes("e\u0301"));
});

test("a disabled foreground prevents click, keyboard and Tab access to Run", async t => {
  const { root, snapshot } = await harness(t);
  let ran = 0;
  root.render(h(Stack, {},
    h(Button, { id: "run", onActivate: () => ran++ }, "Run job"),
    h(Button, { id: "wait", disabled: true }, "Waiting")));
  const frame = snapshot();
  assert.match(frame, /Waiting/);
  assert.doesNotMatch(frame, /Run job/);
  root.dispatch({ type: "mouse", kind: "press", button: "left", x: 18, y: 4 });
  root.dispatch(key("enter"));
  root.dispatch(key("tab"));
  root.dispatch({ ...key("char"), text: " " });
  assert.equal(ran, 0);
});

test("View embeds SessionView and reserves one Kitty placement per real frame", async t => {
  const { ui, root, snapshot } = await harness(t);
  ui.resize(120, 18);
  const deck = await ImageDeck.create({ mode: "kitty", maxVisible: 1 });
  t.after(() => deck.destroy());
  deck.putRGB("1", 1, 1, Uint8Array.of(10, 140, 200));
  const session = new SessionView(undefined, { deck });
  session.transcript.push({ text: "embedded session", image: 1 });
  const tree = h(Column, {}, h(Text, {}, "Header"), h(View, { painter: session, id: "log" }));
  deck.begin();
  root.render(tree);
  deck.prepare(ui);
  assert.match(snapshot(), /Header.*embedded session/);
  let sent = false;
  const stats = await deck.present(async () => {
    if (sent) return;
    sent = true;
    root.dispatch(key("home"));
    assert.equal(session.following, false);
    root.dispatch(key("end")); // Painting here would fail with ImageDeck busy.
  });
  assert.ok(sent && stats.sent > 0);
  assert.ok(session.following);
  for (let i = 0; i < 2; i++) {
    deck.begin();
    root.draw();
    deck.prepare(ui);
    ui.render();
    const next = await deck.present(async () => {});
    assert.equal(next.deleted, 0);
    assert.equal(next.sent, 0);
  }
  deck.begin();
  root.render(null);
  deck.prepare(ui);
  ui.render();
  assert.ok((await deck.present(async () => {})).deleted > 0);
});

test("a pre-aborted render never mounts the React component", async () => {
  await render(h(() => assert.fail()), { signal: AbortSignal.abort(), interruptPaste: true });
});

test("View fits borrowed RGB pixels into the assigned cells and respects mono", async t => {
  const { ui, root } = await harness(t);
  const tile = Uint8Array.of(255,255,255, 0,0,0, 0,0,0, 255,255,255);
  const painter = (grid, bounds) => grid.drawRGB(2, 2, tile, { ...bounds, fit: "stretch" });
  ui.resize(4, 1);
  root.render(h(Row, {}, h(Text, {}, "A"), h(View, { painter, width: 1 }), h(Text, {}, "B")));
  assert.equal(ui.snapshot(), "A▚B ");
  ui.setMode("mono");
  root.draw();
  assert.equal(ui.snapshot(), "A=B ");
});

test("optional cell measurements follow the host and pointer pixels remain absolute", async t => {
  let last, pointer;
  const { ui, root } = await harness(t);
  function App() {
    last = useFrame();
    useInput(e => { pointer = e; });
    return h(Text, null, last.cellPixels?.width ?? "waiting");
  }
  root.render(h(App));
  assert.ok(!("cellPixels" in last));
  const cellPixels = { width: 9, height: 17 };
  root.draw({ time: 1, delta: 1, focused: false, cellPixels });
  assert.deepEqual(last, { reducedMotion: false, requestFrame: last.requestFrame, time: 1, delta: 1, focused: false, cellPixels });
  assert.match(ui.snapshot(), /^9/);
  const pixel = { x: 19, y: 24, cellWidth: 9, cellHeight: 17 };
  root.dispatch({ type: "mouse", kind: "press", button: "left", x: 2, y: 1, pixel });
  assert.deepEqual(pointer.pixel, pixel);
  root.draw();
  assert.deepEqual(last.cellPixels, cellPixels);
  ui.resize(30, 6);
  root.draw();
  assert.deepEqual(last, { reducedMotion: false, requestFrame: last.requestFrame, time: 1, delta: 1, focused: false });
  assert.match(ui.snapshot(), /^waiting/);
  root.draw({ time: 2, delta: 1, cellPixels });
  root.draw({ time: 3, delta: 1 });
  assert.deepEqual(last, { reducedMotion: false, requestFrame: last.requestFrame, time: 3, delta: 1, focused: true });
});

test("resize discards a pending hover before it reaches global listeners", async t => {
  const events = [];
  const { ui, root } = await harness(t);
  function App() {
    useInput(e => events.push(e));
    return h(Text, null, "map");
  }
  root.render(h(App));
  const hover = { type: "mouse", kind: "move", button: "none", x: 7, y: 1 };
  ui.resize(24, 5);
  root.draw(undefined, hover);
  assert.deepEqual(events, []);
  root.draw(undefined, hover);
  assert.deepEqual(events, [hover]);
});

test("a rejected useKey callback reaches the host synchronously", async t => {
  const { root } = await harness(t);
  function App() {
    useKey(async () => { throw Error("save failed"); });
    return h(Text, null, "save");
  }
  root.render(h(App));
  assert.throws(() => root.dispatch(key("enter")), /useKey callbacks must be synchronous/);
});

test("a cancelled hold uses the capture hook without activating or releasing the button", async t => {
  const seen = [];
  const options = {
    id: "drag", capturePointer: true,
    onEvent(e) { seen.push(e.kind); return true; },
    onActivate: assert.fail,
    onPointerCancel() { seen.push("cancel"); },
  };
  const { root } = await harness(t);
  function App() {
    useInput(assert.fail);
    return h(Button, options, "drag");
  }
  root.render(h(App));
  const press = { type: "mouse", kind: "press", button: "left", x: 1, y: 0 };
  root.dispatch(press);
  root.dispatch({ ...press, kind: "release", cancelled: true });
  assert.deepEqual(seen, ["press", "cancel"]);
  root.dispatch(press);
  root.dispatch({ ...press, kind: "release" });
  assert.deepEqual(seen, ["press", "cancel", "press", "release"]);
});

test("a positioned menu survives resize and restores focus after a sibling dialog", async t => {
  const { ui, root } = await harness(t);
  const actions = [];
  function App() {
    const [confirm, set] = useState(false);
    return h(Stack, {},
      h(Button, { id: "base", onActivate: assert.fail }, "Delete"),
      h(Modal, { id: "menu", x: 24, y: 4, width: 16, height: 6 },
        h(Button, { id: "publish", onActivate: assert.fail }, "Publish"),
        h(Button, { id: "exit", onActivate() { actions.push("exit"); set(true); } }, "Exit")),
      confirm && h(Modal, { id: "confirm", onDismiss: () => set(false) },
        h(Button, { id: "cancel" }, "Cancel")));
  }
  root.render(h(App));
  root.dispatch(key("tab"));
  ui.resize(20, 8);
  root.draw();
  root.dispatch({ type: "mouse", kind: "press", button: "left", x: 0, y: 0 });
  root.dispatch(key("enter"));
  root.draw();
  root.dispatch(key("escape"));
  root.draw();
  root.dispatch(key("enter"));
  assert.deepEqual(actions, ["exit", "exit"]);
});

test("a menu anchored to a live React button flips and cannot release through a dismissal", async t => {
  const { root, ui } = await harness(t);
  const events = [];
  function App() {
    const [open, set] = useState(true);
    return h(Stack, {},
      h(Button, { id: "file", x: 32, y: 9, width: 8, height: 1,
        onEvent: e => { events.push(e.kind); } }, "File"),
      open && h(Modal, { id: "menu", anchor: "file", width: 12, height: 4,
        placement: { align: "end" }, dismissOnOutsidePress: true, onDismiss: () => set(false) },
        h(Button, { id: "save" }, "Save")));
  }
  root.render(h(App));
  assert.match(ui.snapshot().split("\n")[6], /Save/);
  const press = { type: "mouse", kind: "press", button: "left", x: 34, y: 9 };
  root.dispatch(press);
  root.draw();
  assert.doesNotMatch(ui.snapshot(), /Save/);
  root.dispatch({ ...press, kind: "release" });
  assert.deepEqual(events, []);
  root.dispatch(press);
  assert.deepEqual(events, ["press"]);
});

test("unhandled keys disarm release buttons and still reach useKey", async t => {
  let requests = 0, runs = 0, taps = 0;
  const { root, ui } = await harness(t, { redraw: () => requests++ });
  function App() {
    useKey(() => taps++);
    return h(Button, { id: "run", activateOn: "release", onActivate: () => runs++ }, "Run");
  }
  root.render(h(App));
  const down = { type: "mouse", kind: "press", button: "left", x: 1, y: 0 };
  const up = { ...down, kind: "release" };
  root.dispatch(down);
  root.draw();
  assert.ok(ui.cellAt(1, 0).attrs & Attr.underline);
  const count = requests;
  root.dispatch(key("left"));
  assert.equal(taps, 1);
  assert.ok(requests > count);
  root.draw();
  assert.equal(ui.cellAt(1, 0).attrs & Attr.underline, 0);
  root.dispatch(up);
  assert.equal(runs, 0);
  root.dispatch(down);
  root.draw();
  root.dispatch(up);
  assert.equal(runs, 1);
});

test("spinner ticks preserve held release buttons, including a drag out and back", async t => {
  const { root, ui } = await harness(t);
  let calls = 0;
  root.render(h(Column, {},
    h(Button, { id: "ship", activateOn: "release", onActivate: () => calls++ }, "Publish"),
    h(Spinner)));
  const down = { type: "mouse", kind: "press", button: "left", x: 2, y: 0 };
  root.dispatch(down);
  root.draw({ time: 0.2, delta: 0.2, focused: true });
  assert.ok(ui.cellAt(2, 0).attrs & Attr.underline);
  root.dispatch({ ...down, kind: "release" });
  assert.equal(calls, 1);
  root.dispatch(down);
  root.dispatch({ ...down, kind: "move", y: 1 });
  root.draw({ time: 0.4, delta: 0.2, focused: true });
  assert.equal(ui.cellAt(2, 0).attrs & Attr.underline, 0);
  root.dispatch({ ...down, kind: "move" });
  root.draw({ time: 0.6, delta: 0.2, focused: true });
  root.dispatch({ ...down, kind: "release" });
  assert.equal(calls, 2);
});

test("frame replacement and pending external commits cancel held buttons", async t => {
  let change, notify, cancels = 0;
  const { root } = await harness(t, { redraw: () => notify?.() });
  function App() {
    const { time } = useFrame();
    const [n, set] = useState(0);
    change = set;
    return h(Stack, {},
      h(Button, { id: time === 1 ? "other" : "ship", x: time === 2 ? 1 : 0,
        width: 10, height: 1, activateOn: "release", onActivate: assert.fail,
        onPointerCancel: () => cancels++ }, time === 3 ? "Replace" : "Publish"),
      time === 4 && h(Text, { width: 4, height: 1 }, "Busy"),
      h(Text, { y: 2 }, n));
  }
  root.render(h(App));
  const down = { type: "mouse", kind: "press", button: "left", x: 2, y: 0 };
  const up = { ...down, kind: "release" };
  for (const time of [1, 2, 3, 4]) {
    root.dispatch(down);
    root.draw({ time, delta: 1 });
    root.draw({ time: 0, delta: 1 });
    root.dispatch(up);
    assert.equal(cancels, time);
  }
  root.dispatch(down);
  await new Promise(resolve => { notify = resolve; change(1); });
  assert.equal(cancels, 5);
  root.draw({ time: 5, delta: 1 });
  root.dispatch(up);
});

test("unmount rolls back a slider and ends selection before a borrowed screen is reused", async t => {
  const ui = await Tidal.create(21, 1);
  t.after(() => ui.destroy());
  const slider = ui.slider(100, 35), editor = ui.textArea({ value: "abcdef" });
  for (const painter of [slider, editor]) {
    let cancelled = 0;
    function mountView() {
      const root = createRoot(ui);
      root.render(h(View, { id: "field", painter, onPointerCancel: () => { cancelled++; } }));
      return root;
    }
    const root = mountView();
    const press = { type: "mouse", button: "left", kind: "press", x: painter === slider ? 15 : 1, y: 0 };
    root.dispatch(press);
    root.draw();
    if (painter === slider) assert.equal(slider.value, 75);
    root.unmount();
    root.unmount();
    assert.equal(cancelled, 1);
    assert.equal(slider.dragging, false);
    const next = mountView();
    next.dispatch({ ...press, kind: "release", x: 20 });
    assert.equal(slider.value, 35);
    assert.equal(editor.selectedText, "");
    next.unmount();
  }
});

test("a failed React cancellation still unmounts effects and never double cancels", async t => {
  const { root, ui } = await harness(t), seen = [];
  const painter = {
    draw() {}, handle() { return true; },
    cancelPointer() { seen.push("cancel"); throw Error("cancel failed"); },
  };
  function App() {
    useEffect(() => () => { seen.push("cleanup"); }, []);
    return h(View, { id: "preview", painter });
  }
  root.render(h(App));
  root.dispatch({ type: "mouse", button: "left", kind: "press", x: 0, y: 0 });
  assert.throws(() => root.unmount(), /cancel failed/);
  root.unmount();
  assert.deepEqual(seen, ["cancel", "cleanup"]);
  assert.equal(ui.measure("海"), 2);
});

test("manual frames schedule a finite transition without starting the automatic clock", async t => {
  let root, old;
  const accepted = [];
  function ProgressLabel() {
    const frame = useFrame("manual");
    useLayoutEffect(() => {
      if (old) assert.equal(old(), false);
      old = frame.requestFrame;
      if (frame.time < 0.1) accepted.push(frame.requestFrame(20));
    }, [frame]);
    return h(Text, {}, String(frame.time));
  }
  const screen = await TestScreen.create({
    draw(ui, frame) {
      if (!root) {
        root = createRoot(ui, frame);
        root.render(h(ProgressLabel), frame);
      } else root.draw(frame);
      assert.equal(root.clockActive, false);
      assert.equal(old(), false); // even while the outer frame is still live
    },
  });
  t.after(async () => { root?.unmount(); await screen.close(); });
  assert.equal((await screen.render()).requestedFps, 20);
  assert.equal((await screen.render(.05)).requestedFps, 20);
  assert.equal((await screen.render(.05)).requestedFps, 0);
  assert.deepEqual(accepted, [true, true]);
  assert.equal(screen.pending, false);
});

test("reduced motion leaves decorative spinners asleep without freezing data ticks", async t => {
  const { ui, root } = await harness(t);
  const settings = { time: .2, delta: .1, reducedMotion: true, requestFrame: assert.fail };
  function Data({ mode }) {
    const frame = useFrame(mode);
    assert.equal(frame.reducedMotion, useReducedMotion());
    if (frame.reducedMotion) assert.equal(frame.requestFrame(), false);
    return h(Text, {}, String(frame.time));
  }
  const panel = mode => h(Column, {}, h(Spinner), h(Data, { mode }));
  root.render(panel("manual"), settings);
  assert.equal(root.clockActive, false);
  assert.match(ui.snapshot(), /^⠋ +\n0\.2/);
  root.draw({ ...settings, time: .5 });
  assert.match(ui.snapshot(), /^⠋ +\n0\.5/);
  root.render(panel(true));
  assert.equal(root.clockActive, true);
  root.draw({ ...settings, time: .8 });
  assert.match(ui.snapshot(), /^⠋ +\n0\.8/);
  root.render(panel("manual"));
  assert.equal(root.clockActive, false);
  root.draw({ time: .2, delta: .1 });
  assert.equal(root.clockActive, true);
  assert.match(ui.snapshot(), /^⠹/);
  root.draw(settings);
  assert.equal(root.clockActive, false);
});

test("a late React update wakes an idle host and the last automatic subscriber releases it", async t => {
  let update, wake;
  const { root } = await harness(t, { redraw: () => wake?.() });
  function App() {
    const [count, set] = useState(0);
    update = set;
    return h(Column, {}, Array.from({ length: count }, (_, key) => h(Spinner, { key })));
  }
  root.render(h(App));
  assert.equal(root.clockActive, false);
  for (const n of [2, 1, 0, 1]) {
    await new Promise(resolve => { wake = resolve; update(n); });
    root.draw({ time: n, delta: 0 });
    assert.equal(root.clockActive, n > 0);
  }
  root.unmount();
  assert.equal(root.clockActive, false);
});

test("custom React clocks cannot outlive an interrupted paint or run on blur", async t => {
  const { root } = await harness(t);
  let saved;
  function App() {
    const frame = useFrame("manual");
    return h(View, { painter() {
      saved = frame.requestFrame;
      if (!frame.focused) assert.equal(saved(), false);
      else throw Error("paint failed");
    } });
  }
  const input = { time: 0, delta: 0, requestFrame: assert.fail };
  root.render(h(App), { ...input, focused: false });
  assert.throws(() => root.draw(input), /paint failed/);
  assert.equal(saved(), false);
  root.unmount();
  assert.equal(saved(), false);
});

test("a manual subscriber mounted asynchronously can request its first continuation", async t => {
  let open, wake;
  const { root, ui } = await harness(t, { redraw: () => wake?.() });
  const asks = [];
  function Preview() {
    const frame = useFrame("manual");
    useLayoutEffect(() => { frame.requestFrame(15); }, [frame]);
    return h(Text, {}, String(frame.time));
  }
  function App() {
    const [visible, set] = useState(false);
    open = () => set(true);
    return visible ? h(Preview) : null;
  }
  root.render(h(App));
  await new Promise(resolve => { wake = resolve; open(); });
  root.draw({ time: 1, delta: 1, requestFrame(fps) { asks.push(fps); return true; } });
  assert.equal(root.clockActive, false);
  assert.match(ui.snapshot(), /^1/);
  assert.deepEqual(asks, [15]);
});

const letter = text => ({ ...key("char"), text });

test("a background update and per-edit rerenders preserve a whole command before the next draw", async t => {
  let change, notify;
  const { root, ui } = await harness(t, { redraw: () => notify?.() });
  const update = next => new Promise(resolve => { notify = resolve; change(next); });
  const line = new LineEditor();
  const edits = [], sent = [];
  let paints = 0;
  function Command() {
    useInput(assert.fail);
    const [status, set] = useState("idle");
    change = set;
    const [query, setQuery] = useState("");
    return h(Column, {},
      h(Text, {}, status + query),
      h(View, { painter: line, id: "query", height: 1,
        onEdit() { edits.push(line.value); setQuery(line.value); },
        onSubmit() { sent.push([status, query, line.value]); } }),
      h(View, { painter() { paints++; } }));
  }
  root.render(h(Command));
  ui.render();
  await update("ready");
  for (const ch of "git ") root.dispatch(letter(ch));
  root.dispatch({ type: "paste", text: "海x", truncated: false });
  root.dispatch(key("left"));
  root.dispatch(key("delete"));
  root.dispatch(key("enter"));
  assert.deepEqual(edits, ["g", "gi", "git", "git ", "git 海x", "git 海"]);
  assert.deepEqual(sent, [["ready", "git 海", "git 海"]]);
  assert.equal(paints, 1);
  assert.equal(ui.render().length, 0);
  root.draw();
  assert.equal(paints, 2);
  root.dispatch(letter("!"));
  root.dispatch({ type: "paste", text: "partial", truncated: true });
  root.dispatch(key("left"));
  root.dispatch(key("enter"));
  assert.equal(line.value, "git 海!");
  assert.equal(sent.length, 1);
  assert.equal(edits.length, 7);
  root.dispatch(key("delete"));
  root.dispatch(key("enter"));
  assert.equal(edits.length, 8);
  assert.deepEqual(sent[1], ["ready", "git 海", "git 海"]);
});

test("multiline edits continue in a stable modal and Enter inserts a newline", async t => {
  const { root, ui } = await harness(t);
  const body = ui.textArea();
  const changes = [];
  function Compose() {
    const [rows, set] = useState(1);
    return h(Stack, {}, h(Modal, { id: "compose", width: 26, height: 6 },
      h(Column, {}, h(Text, {}, rows), h(View, { id: "body", painter: body, onSubmit: assert.fail,
        onEdit() { changes.push(body.value); set(body.state.lineCount); } }))));
  }
  root.render(h(Compose));
  root.dispatch(letter("a"));
  root.dispatch(key("enter"));
  root.dispatch({ type: "paste", text: "海", truncated: false });
  root.dispatch(key("enter"));
  root.dispatch(letter("b"));
  assert.deepEqual(changes, ["a", "a\n", "a\n海", "a\n海\n", "a\n海\nb"]);
  root.draw();
  assert.equal(body.state.row, 2);
});

test("switching jobs with the same name retires the previous field until repaint", async t => {
  const line = new LineEditor({ value: "draft" });
  const saved = [];
  let selectJob, notify;
  const { root } = await harness(t, { redraw: () => notify?.() });
  function Review() {
    const [job, setJob] = useState({ id: 1, name: "draft" });
    selectJob = setJob;
    useLayoutEffect(() => { line.value = job.name; }, [line, job.id, job.name]);
    return h(Stack, {}, h(Modal, { id: "review", width: 24, height: 5 },
      h(View, { id: "name", painter: line, height: 1, onSubmit: () => saved.push([job.id, line.value]) })));
  }
  root.render(h(Review));
  await new Promise(resolve => { notify = resolve; selectJob({ id: 2, name: "draft" }); });
  root.dispatch(letter("x"));
  root.dispatch(key("enter"));
  assert.equal(line.value, "draft");
  assert.deepEqual(saved, []);
  root.draw();
  root.dispatch(letter("!"));
  root.dispatch(key("enter"));
  assert.deepEqual(saved, [[2, "draft!"]]);
});

test("pending input cannot cross identities, disabled fields, dialogs or a stale pointer press", async t => {
  let change, notify;
  const { root } = await harness(t, { redraw: () => notify?.() });
  const update = next => new Promise(resolve => { notify = resolve; change(next); });
  const line = new LineEditor(), other = new LineEditor();
  const actions = [];
  function field(mode) {
    return {
      id: mode === "id" ? "other" : "query", disabled: mode === "disabled", height: 1,
      onEdit: () => actions.push("edit"), onSubmit: () => actions.push("submit"),
    };
  }
  function App() {
    const [mode, set] = useState("idle");
    change = set;
    useInput(assert.fail);
    return h(Stack, {},
      h(View, { ...field(mode), painter: mode === "instance" ? other : line }),
      h(Text, { y: 2 }, mode),
      mode === "modal" && h(Modal, { id: "dialog", width: 18, height: 4 },
        h(Button, { id: "ok", onActivate: assert.fail }, "Confirm")));
  }
  root.render(h(App));
  for (const mode of ["id", "instance", "disabled", "modal", "reset", "click", "tab", "escape"]) {
    await update(mode);
    if (mode === "reset") line.value = "";
    if (mode === "tab" || mode === "escape") root.dispatch(key(mode));
    if (mode === "click") root.dispatch({ type: "mouse", kind: "press", button: "left", x: 0, y: 0 });
    root.dispatch(letter("x"));
    root.dispatch(key("enter"));
    assert.deepEqual(actions, [], mode);
    assert.equal(line.value, "", mode);
    assert.equal(other.value, "", mode);
    root.draw();
    await update("idle");
    root.draw();
  }
  // A mutable controller can load a new command without a reactive update.
  line.value = "new target";
  root.dispatch(key("enter"));
  assert.deepEqual(actions, []);
  root.draw();
  root.dispatch(letter("y"));
  root.dispatch(key("enter"));
  assert.deepEqual(actions, ["edit", "submit"]);
});

test("a squeezed React button keeps focus and cannot submit a disabled form or its neighbor", async t => {
  const { ui, root } = await harness(t);
  const query = new LineEditor({ value: "locked" });
  let saves = 0;
  function Form() {
    useKey(assert.fail);
    return h(Column, { theme: themes.highContrastLight },
      h(Button, { id: "save", onActivate() { saves++; } }, "保存"),
      h(Button, { id: "cancel", onActivate: assert.fail }, "Cancel"),
      h(View, { id: "name", painter: query, height: 1, disabled: true }));
  }
  root.render(h(Form));
  assert.ok(ui.cellAt(0, 2).attrs & Attr.italic);
  ui.resize(1, 3);
  root.draw();
  assert.ok(ui.cellAt(0, 0).attrs & Attr.reverse);
  root.dispatch(key("enter"));
  root.dispatch({ ...key("char"), text: " " });
  assert.equal(saves, 0);
  ui.resize(12, 3);
  root.draw();
  root.dispatch(key("enter"));
  assert.equal(saves, 1);
});

test("hover, blur and an unfocused host frame each cancel once before a late release", async t => {
  const events = [];
  const options = {
    id: "save", activateOn: "release", onActivate() { events.push("save"); },
    onPointerCancel() { events.push("cancel"); },
  };
  const other = { id: "other", onEvent(e) { events.push(e.kind); } };
  const { root } = await harness(t);
  root.render(h(Column, {}, h(Button, options, "Save"), h(Button, other, "Other")));
  const press = { type: "mouse", kind: "press", button: "left", x: 1, y: 0 };
  const release = { ...press, kind: "release", button: "none" };
  root.dispatch(press);
  root.dispatch({ ...press, kind: "move", button: "none", y: 1 });
  root.dispatch(release);
  assert.deepEqual(events, ["cancel", "move"]);
  for (const sendBlur of [true, false]) {
    root.dispatch(press);
    if (sendBlur) root.dispatch({ type: "focus", focused: false });
    root.draw({ time: 1, delta: 0, focused: false });
    root.draw({ time: 2, delta: 1, focused: false });
    root.draw({ time: 3, delta: 1, focused: true });
    root.dispatch(release);
  }
  root.dispatch(press);
  root.dispatch(release);
  assert.deepEqual(events, ["cancel", "move", "cancel", "cancel", "save"]);
});

test("IME edits update the current form synchronously and cannot follow a replacement editor", async t => {
  let session, changes = 0, redraws = 0;
  const fields = [];
  const { root, ui } = await harness(t);
  function Compose() {
    session = useApp();
    useInput(assert.fail);
    const [draft, setDraft] = useState(null);
    const [edits, setEdits] = useState(0);
    useLayoutEffect(() => {
      const field = session.ui.textArea();
      fields.push(field);
      setDraft(field);
      return () => field.destroy();
    }, []);
    return h(Column, {}, h(Text, {}, "edits ", edits),
      draft && h(View, { id: "draft", painter: draft, onEdit: () => setEdits(++changes) }));
  }
  root.render(h(Compose, { key: "a" }));
  assert.equal(session.ui, ui);
  assert.equal(session.focus, root.focus);
  assert.equal(root.focus.id, "draft");
  const input = Object.assign(new EventTarget(), { localName: "textarea", value: "" });
  const emit = (type, data = "") => input.dispatchEvent(Object.assign(new Event(type), { data }));
  const detach = bindTextInput(input, root.focus, () => { root.draw(); redraws++; });
  t.after(detach);
  emit("compositionstart");
  emit("compositionend", "海");
  assert.equal(fields[0].value, "海");
  assert.equal(changes, 1);
  assert.equal(redraws, 1);
  assert.match(ui.snapshot(), /海/);
  assert.match(ui.snapshot(), /edits 1/);
  emit("compositionstart");
  root.render(h(Compose, { key: "b" }));
  assert.throws(() => fields[0].value, /closed/);
  emit("compositionend", "誤");
  assert.equal(fields[1].value, "");
  assert.equal(changes, 1);
  emit("compositionstart");
  emit("compositionend", "波");
  assert.equal(fields[1].value, "波");
  assert.equal(changes, 2);
  const savedDispatch = root.focus.dispatch;
  assert.equal(savedDispatch(key("left")), true);
  emit("compositionstart");
  root.unmount();
  const before = redraws;
  emit("compositionend", "遅");
  assert.equal(redraws, before);
  assert.equal(root.focus.dispatch(key("enter")), false);
  assert.equal(savedDispatch(key("left")), false);
  assert.equal(root.focus.id, undefined);
  assert.equal(changes, 2);
  assert.equal(ui.measure("海"), 2);
});

test("direct focus and cancelled pointer capture repaint an otherwise idle button tree", async t => {
  const options = { id: "save", activateOn: "release", onActivate: assert.fail };
  const { ui, root } = await harness(t);
  let unhandled = 0;
  function Actions() {
    useInput(() => { unhandled++; });
    return h(Column, {}, h(Button, { id: "first" }, "First"), h(Button, options, "Save"));
  }
  root.render(h(Actions));
  ui.render();
  assert.ok(root.focus.focus("save"));
  root.draw();
  assert.ok(ui.render().length > 0);
  const { x, y } = root.focus.bounds();
  root.focus.invalidate();
  assert.equal(root.focus.hit(x, y), undefined);
  root.draw();
  assert.equal(root.focus.hit(x, y), "save");
  assert.equal(root.focus.dispatch({ type: "mouse", kind: "press", button: "left", x, y }), true);
  root.draw();
  assert.equal(root.focus.pressedId, "save");
  assert.ok(ui.render().length > 0);
  assert.ok(root.focus.cancelPointer());
  root.draw();
  assert.ok(ui.render().length > 0);
  assert.equal(root.focus.dispatch(key("escape")), false);
  assert.equal(unhandled, 0);
  root.dispatch(key("escape"));
  assert.equal(unhandled, 1);
});

test("React system changes preserve the editor and semantic gradient attributes", async t => {
  const { ui, root } = await harness(t);
  const line = new LineEditor({ value: "Ada" });
  const form = system => h(Box, { system, title: "Profile" },
    h(Text, { part: "title", gradient: [0x00ff00, 0xff0000] }, "Name"),
    h(View, { painter: line, height: 1, id: "name" }));
  root.render(form({ styles: { title: { add: Attr.italic } } }));
  const bounds = root.focus.bounds("name");
  assert.equal(ui.cellAt(1, 1).fg, 0x00ff00);
  assert.ok(ui.cellAt(1, 1).attrs & Attr.italic);
  root.dispatch({ ...key("char"), text: "!" });
  const paper = ui.designSystem({ theme: ui.themePreset("paper") });
  root.render(form(paper));
  assert.equal(ui.cellAt(3, 0).fg, paper.style("title").fg);
  assert.equal(root.focus.id, "name");
  assert.deepEqual(root.focus.bounds(), bounds);
  assert.equal(line.value, "Ada!");
});

test("a borrowed screen that resizes away and back restores hits before the next key", async t => {
  const { ui, root } = await harness(t);
  let saves = 0;
  root.render(h(Button, { id: "save", onActivate() { saves++; } }, "Save"));
  ui.resize(39, 10);
  ui.resize(40, 10);
  assert.equal(root.focus.hit(0, 0), undefined);
  root.draw();
  assert.equal(root.focus.hit(0, 0), "save");
  assert.equal(ui.cellAt(18, 5).text, "S");
  root.dispatch(key("enter"));
  assert.equal(saves, 1);
});

test("an unhandled shortcut schedules a repaint when it cancels a slider preview", async t => {
  let paints = 0;
  const { ui, root } = await harness(t, { redraw() { paints++; } });
  const slider = ui.slider(10, 3);
  root.render(h(View, { id: "volume", painter: slider }));
  root.dispatch({ type: "mouse", kind: "press", button: "left", x: 39, y: 0 });
  root.draw();
  assert.equal(slider.value, 10);
  const before = paints;
  assert.equal(root.focus.dispatch({ ...key("char"), alt: true, text: "s" }), false);
  assert.equal(slider.value, 3);
  assert.ok(paints > before);
});

test("blur through events or frames cannot move confirmation to a different button", async t => {
  const actions = [];
  const cancel = { id: "cancel", height: 1, onActivate() { actions.push("cancel"); } };
  const remove = { id: "delete", height: 1, activateOn: "release", onActivate() { actions.push("delete"); } };
  const { ui, root } = await harness(t);
  root.render(h(Column, {}, h(Button, cancel, "Cancel"), h(Button, remove, "Delete")));
  const press = { type: "mouse", kind: "press", button: "left", x: 1, y: 1 };
  const dispatch = root.focus.dispatch;
  for (const event of [true, false]) {
    if (event) root.dispatch({ type: "focus", focused: false });
    else root.draw({ focused: false });
    root.draw();
    assert.equal(ui.cellAt(1, 0).attrs & Attr.reverse, 0);
    root.dispatch(press);
    dispatch(key("tab"));
    dispatch(key("enter"));
    assert.equal(root.focus.id, "cancel");
    assert.equal(root.focus.capturedId, undefined);
    if (event) root.dispatch({ type: "focus", focused: true });
    else root.draw({ focused: true });
    root.draw();
    assert.ok(ui.cellAt(1, 0).attrs & Attr.reverse);
    dispatch({ ...press, kind: "release" });
    root.dispatch(key("enter"));
  }
  assert.deepEqual(actions, ["cancel", "cancel"]);
  dispatch(press);
  dispatch({ ...press, kind: "release" });
  assert.deepEqual(actions, ["cancel", "cancel", "delete"]);
});

test("a scoped system reaches a React picker without replacing its query or focus", async t => {
  const { ui, root } = await harness(t);
  const picker = ui.picker(["sea", "field"]);
  const tree = fg => h(Column, { system: { styles: { marker: { fg } } } },
    h(View, { id: "search", painter: picker }));
  root.render(tree(0x77aabb));
  assert.equal(ui.cellAt(0, 1).fg, 0x77aabb);
  root.dispatch({ ...key("char"), text: "s" });
  root.render(tree(0x88ccdd));
  assert.equal(ui.cellAt(0, 1).fg, 0x88ccdd);
  assert.equal(picker.query, "s");
  assert.equal(root.focus.id, "search");
});

test("the recorder follows real paints, hover targets and clipped keyboard focus", async t => {
  const recorder = new ViewRecorder(), events = [];
  function onEvent(e) { events.push(e.kind); }
  const { ui, root } = await harness(t, { recorder });
  root.render(h(Column, {},
    h(Button, { id: "first" }, "First"),
    h(Button, { id: "second", onEvent }, "private caption")));
  const first = recorder.stats.generation;
  assert.ok(first > 0);
  root.draw();
  assert.equal(recorder.stats.generation, first);
  const i = recorder.find("second");
  assert.equal(recorder.hit(1, 1), i);
  assert.equal(root.focus.hit(1, 1), "second");
  root.dispatch({ type: "mouse", kind: "move", button: "none", x: 1, y: 1 });
  assert.deepEqual(events, ["move"]);
  assert.equal(root.focus.id, "first");
  root.dispatch(key("tab"));
  root.draw();
  assert.ok(recorder.records[i].focused);
  assert.ok(!JSON.stringify(recorder.records).includes("private caption"));
  ui.resize(32, 1);
  root.draw();
  assert.ok(recorder.records[i].focusSuspended);
  assert.equal(recorder.hit(1, 1), undefined);
  ui.resize(32, 2);
  root.draw();
  assert.ok(recorder.records[i].focused);
});
