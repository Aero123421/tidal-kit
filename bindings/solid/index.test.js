import { test } from "node:test";
import assert from "node:assert/strict";
import { Tidal, Attr, themes, ViewRecorder } from "tidal-kit";
import { bindTextInput } from "tidal-kit/browser-input";
import { TestScreen } from "tidal-kit/testing";
import { LineEditor } from "tidal-kit/line-editor";
import { SessionView } from "tidal-kit/session";
import { ImageDeck } from "tidal-kit/attachments";
import {
  batch, button, column, createEffect, createMemo, createSignal, modal, mount, onCleanup,
  render, row, stack, text, view, virtualList,
} from "tidal-kit-solid";

const key = code => ({ type: "key", code, text: "", alt: false, ctrl: false, shift: false });

async function surface(t) {
  const ui = await Tidal.create(48, 9);
  const snapshot = () => {
    ui.invalidate();
    return new TextDecoder().decode(ui.render()).replace(/\x1b\[[0-9;]*[Hm]/g, "");
  };
  let root;
  t.after(() => {
    try { root?.dispose(); } finally { ui.destroy(); }
  });
  return { ui, snapshot, attach: (view, controls) => root = mount(ui, view, controls) };
}

test("external signals coalesce, effects run and unmount releases listeners", async t => {
  const { ui, snapshot, attach } = await surface(t);
  let redraws = 0, calls = 0;
  const values = [], cleanups = [];
  const [count, set] = createSignal(1);
  const root = attach(({ onInput }) => {
    const double = createMemo(() => count() * 2);
    createEffect(() => {
      const n = double();
      values.push(n);
      onCleanup(() => cleanups.push(n));
    });
    onInput(() => set(n => n + 1));
    return () => { calls++; return text("潮位 " + double()); };
  }, { redraw: () => redraws++ });
  assert.match(snapshot(), /潮位 2/);
  await Promise.resolve();
  batch(() => { set(2); set(3); });
  set(4);
  assert.equal(redraws, 1);
  root.draw();
  assert.match(snapshot(), /潮位 8/);
  root.draw();
  assert.equal(ui.render().length, 0);
  assert.equal(calls, 2);
  root.dispatch(key("up"));
  root.draw();
  assert.match(snapshot(), /潮位 10/);
  root.dispose();
  root.dispose();
  set(6);
  assert.equal(redraws, 2);
  assert.deepEqual(values, [2, 6, 8, 10]);
  assert.deepEqual(cleanups, values);
  assert.throws(() => root.dispatch(key("up")), /disposed/);
  assert.equal(ui.measure("潮"), 2);
});

test("dependency changes, size and frame are reactive", async t => {
  const { ui, snapshot, attach } = await surface(t);
  const [enabled, toggle] = createSignal(false);
  const [count, set] = createSignal(1);
  let updates = 0;
  const root = attach(({ size, frame }) => () =>
    text(`${size().width} / ${enabled() ? count() + frame().time : "off"}`),
  { redraw: () => updates++ });
  set(10);
  root.draw({ time: 2, delta: 2 });
  assert.equal(updates, 0);
  assert.match(snapshot(), /48 \/ off/);
  toggle(true);
  ui.resize(26, 5);
  root.draw();
  assert.match(snapshot(), /26 \/ 12/);
  root.draw({ time: 3, delta: 1 });
  assert.match(snapshot(), /26 \/ 13/);
  toggle(false);
  root.draw();
  set(5);
  assert.equal(updates, 2);
});

test("buttons, mouse, modal isolation and dismissal before the next frame", async t => {
  const { attach, snapshot } = await surface(t);
  const events = [];
  const root = attach(({ onInput }) => {
    const [open, show] = createSignal(false);
    onInput(e => events.push(e.code));
    return () => stack({},
      row({}, button("A", { id: "a", onActivate: () => events.push("a") }),
        button("Open", { id: "b", onActivate: () => show(true) })),
      ...(open() ? [modal({ id: "pop", width: 18, height: 4, onDismiss: () => show(false) },
        button("Inside", { id: "c", onActivate: () => events.push("c") }))] : []));
  });
  root.dispatch(key("tab"));
  root.dispatch(key("enter"));
  root.dispatch(key("enter"));
  root.dispatch(key("left"));
  root.draw();
  assert.match(snapshot(), /Inside/);
  assert.deepEqual(events, []); // No activation before the first modal paint.
  root.dispatch(key("enter"));
  root.dispatch(key("escape"));
  const press = { type: "mouse", kind: "press", button: "left", x: 0, y: 0 };
  root.dispatch(press);
  assert.deepEqual(events, ["c"]); // No click through the closing modal.
  root.draw();
  assert.doesNotMatch(snapshot(), /Inside/);
  root.dispatch(key("right"));
  root.dispatch(press);
  assert.deepEqual(events, ["c", "right", "a"]);
});

test("virtual rows track lazy reads and pasted text stays data", async t => {
  const { attach, snapshot } = await surface(t);
  let calls = 0, redraws = 0;
  const root = attach(({ onInput }) => {
    const [prefix, set] = createSignal("row");
    onInput(e => { if (e.type === "paste") set(e.text); });
    return () => virtualList({ first: 999990, count: 1_000_000 }, i => {
      calls++;
      return text(prefix() + i);
    });
  }, { redraw: () => redraws++ });
  assert.equal(calls, 9);
  assert.match(snapshot(), /row999998/);
  root.dispatch({ type: "paste", text: "q\x1b]X\x07", truncated: false });
  assert.equal(redraws, 1);
  root.draw();
  assert.match(snapshot(), /q�\]X�999990/);
});

test("setup and initial draw failures dispose the owner", async t => {
  const { ui } = await surface(t);
  let released = 0;
  for (const broken of [true, false]) {
    assert.throws(() => mount(ui, () => {
      onCleanup(() => { released++; });
      if (broken) throw new Error("bad setup");
      return () => { throw new Error("bad view"); };
    }), /bad/);
  }
  assert.equal(released, 2);
});

test("disabled foreground and pending replacement block activation", async t => {
  const { attach, snapshot } = await surface(t);
  let ran = 0;
  const [waiting, set] = createSignal(false);
  const root = attach(() => () => stack({},
    button("Run job", { id: "run", onActivate: () => ran++ }),
    ...(waiting() ? [button("Waiting", { id: "wait", disabled: true })] : [])));
  set(true);
  root.dispatch(key("enter"));
  root.draw();
  const frame = snapshot();
  assert.match(frame, /Waiting/);
  assert.doesNotMatch(frame, /Run job/);
  root.dispatch({ type: "mouse", kind: "press", button: "left", x: 18, y: 4 });
  root.dispatch(key("enter"));
  root.dispatch(key("tab"));
  root.dispatch({ ...key("char"), text: " " });
  assert.equal(ran, 0);
});

test("view tracks painter reads and keeps SessionView placements across idle frames", async t => {
  const { ui, attach, snapshot } = await surface(t);
  ui.resize(120, 18);
  const deck = await ImageDeck.create({ mode: "kitty", maxVisible: 1 });
  t.after(() => deck.destroy());
  deck.putRGB("1", 1, 1, Uint8Array.of(20, 50, 100));
  const session = new SessionView(undefined, { deck });
  session.transcript.push({ text: "embedded session", image: 1 });
  const [title, set] = createSignal("Header");
  let redraws = 0;
  const first = view((screen, b) => screen.text(b.x, b.y, title(), { maxWidth: b.width }), { height: 1 });
  deck.begin();
  const root = attach(() => () => stack({}, first, view(session, { id: "log", y: 1 })),
    { redraw: () => redraws++ });
  deck.prepare(ui);
  assert.match(snapshot(), /Header.*embedded session/);
  assert.ok((await deck.present(async () => {})).sent > 0);
  set("Updated");
  assert.equal(redraws, 1);
  for (let i = 0; i < 2; i++) {
    deck.begin();
    root.draw();
    deck.prepare(ui);
    assert.match(snapshot(), /Updated.*embedded session/);
    const next = await deck.present(async () => {});
    assert.equal(next.deleted, 0);
    assert.equal(next.sent, 0);
  }
  root.dispatch(key("home"));
  assert.equal(session.following, false);
  root.dispatch(key("end"));
  assert.equal(session.following, true);
});

test("a pre-aborted render skips Solid setup", async () => {
  await render(() => assert.fail(), { signal: AbortSignal.abort(), interruptPaste: true });
});

test("view redraws RGB bytes when the image signal changes", async t => {
  const { ui, attach } = await surface(t);
  ui.resize(3, 1);
  const [rgb, setRGB] = createSignal(Uint8Array.of(255,255,255, 0,0,0, 0,0,0, 255,255,255));
  const image = view((grid, bounds) => grid.drawRGB(2, 2, rgb(), { ...bounds, fit: "stretch" }));
  let redraws = 0;
  const root = attach(() => () => row({}, text("A"), image, text("B")), {
    redraw: () => { redraws++; },
  });
  assert.equal(ui.snapshot(), "A▚B");
  setRGB(new Uint8Array(12));
  assert.equal(redraws, 1);
  root.draw();
  assert.equal(ui.snapshot(), "A B");
});

test("optional cell measurements follow the host and pointer pixels remain absolute", async t => {
  let last, pointer;
  const { ui, attach } = await surface(t);
  const root = attach(({ frame, onInput }) => {
    onInput(e => { pointer = e; });
    return () => {
      last = frame();
      return text(String(last.cellPixels?.width ?? "waiting"));
    };
  });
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
  const { ui, attach } = await surface(t);
  const root = attach(({ onInput }) => {
    onInput(e => events.push(e));
    return () => text("map");
  });
  const hover = { type: "mouse", kind: "move", button: "none", x: 7, y: 1 };
  ui.resize(24, 5);
  root.draw(undefined, hover);
  assert.deepEqual(events, []);
  root.draw(undefined, hover);
  assert.deepEqual(events, [hover]);
});

test("a rejected onInput callback reaches the host synchronously", async t => {
  const { attach } = await surface(t);
  const root = attach(({ onInput }) => {
    onInput(async () => { throw Error("save failed"); });
    return () => text("save");
  });
  assert.throws(() => root.dispatch(key("enter")), /onInput callbacks must be synchronous/);
});

test("rejected setup and view promises cannot bypass disposal", async t => {
  const { attach } = await surface(t);
  let closed = 0;
  const error = async () => { throw Error("load failed"); };
  for (const setup of [error, () => error]) {
    assert.throws(() => attach(() => {
      onCleanup(() => closed++);
      return setup();
    }), /must be synchronous/);
  }
  assert.equal(closed, 2);
});

test("a cancelled hold uses the capture hook without activating or releasing the button", async t => {
  const seen = [];
  const options = {
    id: "drag", capturePointer: true,
    onEvent(e) { seen.push(e.kind); return true; },
    onActivate: assert.fail,
    onPointerCancel() { seen.push("cancel"); },
  };
  const { attach } = await surface(t);
  const root = attach(({ onInput }) => {
    onInput(assert.fail);
    return () => button("drag", options);
  });
  const press = { type: "mouse", kind: "press", button: "left", x: 1, y: 0 };
  root.dispatch(press);
  root.dispatch({ ...press, kind: "release", cancelled: true });
  assert.deepEqual(seen, ["press", "cancel"]);
  root.dispatch(press);
  root.dispatch({ ...press, kind: "release" });
  assert.deepEqual(seen, ["press", "cancel", "press", "release"]);
});

test("a positioned menu survives resize and restores focus after a sibling dialog", async t => {
  const { ui, attach } = await surface(t);
  const actions = [];
  const root = attach(() => {
    const [confirm, set] = createSignal(false);
    return () => stack({},
      button("Delete", { id: "base", onActivate: assert.fail }),
      modal({ id: "menu", x: 24, y: 3, width: 16, height: 6 },
        button("Publish", { id: "publish", onActivate: assert.fail }),
        button("Exit", { id: "exit", onActivate() { actions.push("exit"); set(true); } })),
      ...(confirm() ? [modal({ id: "confirm", onDismiss: () => set(false) },
        button("Cancel", { id: "cancel" }))] : []));
  });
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

test("Solid menus use the current trigger position and block the base when the trigger disappears", async t => {
  const { attach } = await surface(t);
  const [x, move] = createSignal(1);
  let focus, dismissals = 0;
  const root = attach(session => {
    focus = session.focus;
    return () => stack({},
      button("Delete", { id: "base", onActivate: assert.fail }),
      button("File", { id: "file", x: x(), width: 8, height: 1 }),
      modal({ id: "menu", anchor: "file", width: 12, height: 4,
        dismissOnOutsidePress: true, onDismiss() { dismissals++; } },
        button("Save", { id: "save" })));
  });
  assert.equal(focus.hit(2, 2), "save");
  move(9);
  root.draw();
  assert.equal(focus.hit(2, 2), undefined);
  assert.equal(focus.hit(10, 2), "save");
  move(60);
  root.draw();
  assert.equal(focus.id, undefined);
  root.dispatch(key("enter"));
  root.dispatch({ type: "mouse", kind: "press", button: "left", x: 0, y: 0 });
  assert.equal(dismissals, 1);
});

test("unhandled keys disarm release buttons and still reach onInput", async t => {
  let requests = 0, runs = 0, taps = 0;
  const { attach, ui } = await surface(t);
  const root = attach(({ onInput }) => {
    onInput(e => { if (e.type === "key") taps++; });
    return () => button("Run", { id: "run", activateOn: "release", onActivate: () => runs++ });
  }, { redraw: () => requests++ });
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

test("clock ticks preserve held release buttons, including a drag out and back", async t => {
  const { attach, ui } = await surface(t);
  let calls = 0;
  const root = attach(({ frame }) => () => column({},
    button("Publish", { id: "ship", activateOn: "release", onActivate: () => calls++ }),
    text(String(frame().time))));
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

test("frame replacement and pending external signals cancel held buttons", async t => {
  const { attach } = await surface(t);
  const [n, change] = createSignal(0);
  let cancels = 0;
  const root = attach(({ frame }) => () => {
    const { time } = frame();
    return stack({},
      button(time === 3 ? "Replace" : "Publish", { id: time === 1 ? "other" : "ship",
        x: time === 2 ? 1 : 0, width: 10, height: 1, activateOn: "release",
        onActivate: assert.fail, onPointerCancel: () => cancels++ }),
      ...(time === 4 ? [text("Busy", { width: 4, height: 1 })] : []),
      text(String(n()), { y: 2 }));
  });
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
  change(1);
  assert.equal(cancels, 5);
  root.draw({ time: 5, delta: 1 });
  root.dispatch(up);
});

test("dispose rolls back a slider and ends selection before a borrowed screen is reused", async t => {
  const ui = await Tidal.create(21, 1);
  t.after(() => ui.destroy());
  const slider = ui.slider(100, 35), editor = ui.textArea({ value: "abcdef" });
  for (const painter of [slider, editor]) {
    let cancelled = 0;
    const mountView = () => mount(ui, () => () =>
      view(painter, { id: "field", onPointerCancel: () => { cancelled++; } }));
    const root = mountView();
    const press = { type: "mouse", button: "left", kind: "press", x: painter === slider ? 15 : 1, y: 0 };
    root.dispatch(press);
    root.draw();
    if (painter === slider) assert.equal(slider.value, 75);
    root.dispose();
    root.dispose();
    assert.equal(cancelled, 1);
    assert.equal(slider.dragging, false);
    const next = mountView();
    next.dispatch({ ...press, kind: "release", x: 20 });
    assert.equal(slider.value, 35);
    assert.equal(editor.selectedText, "");
    next.dispose();
  }
});

test("a failed Solid cancellation still disposes effects and never double cancels", async t => {
  const { attach, ui } = await surface(t), seen = [];
  let router;
  const root = attach(({ focus }) => {
    router = focus;
    onCleanup(() => { seen.push("cleanup"); });
    return () => button("Preview", {
      id: "preview", activateOn: "release", onActivate: assert.fail,
      onPointerCancel() { seen.push("cancel"); throw Error("cancel failed"); },
    });
  });
  root.dispatch({ type: "mouse", button: "left", kind: "press", x: 0, y: 0 });
  assert.equal(router.pressedId, "preview");
  assert.throws(() => root.dispose(), /cancel failed/);
  root.dispose();
  assert.deepEqual(seen, ["cancel", "cleanup"]);
  assert.equal(router.hit(0, 0), undefined);
  assert.equal(ui.measure("海"), 2);
});

test("manual Solid frames schedule a finite transition from the initial mount", async t => {
  let root, old;
  const accepted = [];
  const setup = ({ frame }) => () => {
    const current = frame();
    if (old) assert.equal(old(), false);
    old = current.requestFrame;
    if (current.time < 0.1) accepted.push(current.requestFrame(20));
    return text(String(current.time));
  };
  const screen = await TestScreen.create({
    draw(ui, frame) {
      if (!root) root = mount(ui, setup, frame, frame);
      else root.draw(frame);
      assert.equal(old(), false); // even while the outer frame is still live
    },
  });
  t.after(async () => { root?.dispose(); await screen.close(); });
  assert.equal((await screen.render()).requestedFps, 20);
  assert.equal((await screen.render(.05)).requestedFps, 20);
  assert.equal((await screen.render(.05)).requestedFps, 0);
  assert.deepEqual(accepted, [true, true]);
  assert.equal(screen.pending, false);
});

test("Solid honors reduced motion and blur while data ticks keep advancing", async t => {
  const { attach, ui } = await surface(t);
  const accepted = [], rates = [];
  const root = attach(({ frame }) => () => {
    accepted.push(frame().requestFrame());
    return text((frame().reducedMotion ? "still " : "live ") + frame().time);
  });
  const input = { time: .2, delta: .1, requestFrame(fps) { rates.push(fps); return true; } };
  root.draw({ ...input, reducedMotion: true });
  assert.match(ui.snapshot(), /^still 0\.2/);
  root.draw({ ...input, time: .5, reducedMotion: true });
  assert.match(ui.snapshot(), /^still 0\.5/);
  root.draw({ ...input, focused: false });
  root.draw(input);
  assert.deepEqual(accepted, [false, false, false, false, true]);
  assert.deepEqual(rates, [60]);
});

test("custom Solid clocks expire after a failed mount or interrupted paint", async t => {
  const { ui, attach } = await surface(t);
  const input = { time: 1, delta: 1, requestFrame: assert.fail };
  let saved;
  const setup = ({ frame }) => () => {
    saved = frame().requestFrame;
    if (frame().time) throw Error("paint failed");
    return text("ready");
  };
  assert.throws(() => mount(ui, session => {
    onCleanup(() => { assert.equal(saved(), false); });
    return setup(session);
  }, {}, input), /paint failed/);
  assert.equal(saved(), false);
  const root = attach(setup);
  assert.throws(() => root.draw(input), /paint failed/);
  assert.equal(saved(), false);
  root.dispose();
  assert.equal(saved(), false);
});

const letter = text => ({ ...key("char"), text });

test("a background update and per-edit rerenders preserve a whole command before the next draw", async t => {
  const { attach, ui } = await surface(t);
  const [status, update] = createSignal("idle");
  const line = new LineEditor();
  const edits = [], sent = [];
  let paints = 0;
  const root = attach(({ onInput }) => {
    onInput(assert.fail);
    const [query, setQuery] = createSignal("");
    return () => {
      const state = status(), filter = query();
      return column({},
        text(state + filter),
        view(line, { id: "query", height: 1,
          onEdit() { edits.push(line.value); setQuery(line.value); },
          onSubmit() { sent.push([state, filter, line.value]); } }),
        view(() => { paints++; }));
    };
  });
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
  const { attach, ui } = await surface(t);
  const body = ui.textArea();
  const changes = [];
  const root = attach(() => {
    const [rows, set] = createSignal(1);
    return () => stack({}, modal({ id: "compose", width: 26, height: 6 },
      column({}, text(String(rows())), view(body, { id: "body", onSubmit: assert.fail,
        onEdit() { changes.push(body.value); set(body.state.lineCount); } }))));
  });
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
  const { attach } = await surface(t);
  const [jobId, setJobId] = createSignal(1);
  function selectJob(job) {
    line.value = job.name;
    setJobId(job.id);
  }
  const root = attach(() => () => {
    const id = jobId();
    return stack({}, modal({ id: "review", width: 24, height: 5 },
      view(line, { id: "name", height: 1, onSubmit: () => saved.push([id, line.value]) })));
  });
  selectJob({ id: 2, name: "draft" });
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
  const { attach } = await surface(t);
  const [status, update] = createSignal("idle");
  const line = new LineEditor(), other = new LineEditor();
  const actions = [];
  function field(mode) {
    return {
      id: mode === "id" ? "other" : "query", disabled: mode === "disabled", height: 1,
      onEdit: () => actions.push("edit"), onSubmit: () => actions.push("submit"),
    };
  }
  const root = attach(({ onInput }) => {
    onInput(assert.fail);
    return () => stack({},
      view(status() === "instance" ? other : line, field(status())),
      text(status(), { y: 2 }),
      ...(status() === "modal" ? [modal({ id: "dialog", width: 18, height: 4 },
        button("Confirm", { id: "ok", onActivate: assert.fail }))] : []));
  });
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

test("a squeezed Solid button cancels release and restores its own action after resize", async t => {
  const { ui, attach } = await surface(t);
  const query = new LineEditor({ value: "locked" });
  let saves = 0;
  const root = attach(({ onInput }) => {
    onInput(assert.fail);
    return () => column({ theme: themes.highContrastDark },
      button("保存", { id: "save", activateOn: "release", onActivate() { saves++; } }),
      button("Cancel", { id: "cancel", onActivate: assert.fail }),
      view(query, { id: "name", height: 1, disabled: true }));
  });
  assert.ok(ui.cellAt(0, 2).attrs & Attr.italic);
  const press = { type: "mouse", kind: "press", button: "left", x: 0, y: 0 };
  root.dispatch(press);
  ui.resize(1, 3);
  root.draw();
  assert.ok(ui.cellAt(0, 0).attrs & Attr.reverse);
  root.dispatch({ ...press, kind: "release" });
  root.dispatch(key("enter"));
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
  const { attach } = await surface(t);
  const root = attach(() => () => column({}, button("Save", options), button("Other", other)));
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
  const { ui, attach } = await surface(t);
  const [index, select] = createSignal(0);
  const root = attach(app => {
    session = app;
    app.onInput(assert.fail);
    fields.push(app.ui.textArea(), app.ui.textArea());
    onCleanup(() => fields.forEach(field => field.destroy()));
    const [edits, setEdits] = createSignal(0);
    return () => column({}, text("edits " + edits()),
      view(fields[index()], { id: "draft", onEdit: () => setEdits(++changes) }));
  });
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
  select(1);
  root.draw();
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
  root.dispose();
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
  const { ui, attach } = await surface(t);
  let unhandled = 0;
  const root = attach(({ onInput }) => {
    onInput(() => { unhandled++; });
    return () => column({}, button("First", { id: "first" }), button("Save", options));
  });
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

test("Solid signals replace a scoped system without replacing the editor", async t => {
  const { ui, attach } = await surface(t);
  const line = new LineEditor({ value: "Ada" });
  const [system, replace] = createSignal({ styles: { title: { fg: 0x123456 } } });
  const root = attach(() => () => column({ system: system() },
    text("Name", { part: "title" }), view(line, { id: "name", height: 1 })));
  const bounds = root.focus.bounds("name");
  assert.equal(ui.cellAt(0, 0).fg, 0x123456);
  root.dispatch({ ...key("char"), text: "!" });
  const paper = ui.designSystem({ theme: ui.themePreset("paper") });
  replace(paper);
  root.draw();
  assert.equal(ui.cellAt(0, 0).fg, paper.style("title").fg);
  assert.equal(root.focus.id, "name");
  assert.deepEqual(root.focus.bounds(), bounds);
  assert.equal(line.value, "Ada!");
});

test("a borrowed screen that resizes away and back restores hits before the next key", async t => {
  const { ui, attach } = await surface(t);
  let saves = 0;
  const root = attach(() => () => button("Save", { id: "save", onActivate() { saves++; } }));
  root.draw();
  ui.resize(47, 9);
  ui.resize(48, 9);
  assert.equal(root.focus.hit(0, 0), undefined);
  root.draw();
  assert.equal(root.focus.hit(0, 0), "save");
  assert.equal(ui.cellAt(22, 4).text, "S");
  root.dispatch(key("enter"));
  assert.equal(saves, 1);
});

test("an unhandled shortcut schedules a repaint when it cancels a slider preview", async t => {
  let paints = 0;
  const { ui, attach } = await surface(t);
  const slider = ui.slider(10, 3);
  const root = attach(() => () => view(slider, { id: "volume" }), { redraw() { paints++; } });
  root.draw();
  root.dispatch({ type: "mouse", kind: "press", button: "left", x: 47, y: 0 });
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
  const { ui, attach } = await surface(t);
  const root = attach(() => () => column({}, button("Cancel", cancel), button("Delete", remove)));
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

test("a Solid picker repaints scoped system parts without replacing its checks or focus", async t => {
  const { ui, attach } = await surface(t);
  const picker = ui.picker(["sea", "field"], { multiple: true });
  const [ink, change] = createSignal(0x77aabb);
  const root = attach(() => () => column({ system: { styles: { marker: { fg: ink() } } } },
    view(picker, { id: "search" })));
  assert.equal(ui.cellAt(0, 1).fg, 0x77aabb);
  root.dispatch(key("f2"));
  change(0x88ccdd);
  root.draw();
  assert.equal(ui.cellAt(0, 1).fg, 0x88ccdd);
  assert.deepEqual(picker.checked, [0]);
  assert.equal(root.focus.id, "search");
});

test("the recorder follows real paints, hover targets and clipped keyboard focus", async t => {
  const recorder = new ViewRecorder(), events = [];
  function onEvent(e) { events.push(e.kind); }
  const { ui, attach } = await surface(t);
  const root = attach(() => () => column({},
    button("First", { id: "first" }),
    button("private caption", { id: "second", onEvent })), { recorder });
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
