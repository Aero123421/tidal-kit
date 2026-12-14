import test from "node:test";
import assert from "node:assert/strict";
import { Attr, Focus, Tidal, Viewport, box, button, column, grid, modal, row, runApp, stack, text, view, virtualList } from "tidal-kit";
import { LineEditor } from "tidal-kit/line-editor";
import { SessionView } from "tidal-kit/session";

const key = (code, text = "") => ({ type: "key", code, text });
const press = (x, y, button = "left") => ({ type: "mouse", kind: "press", x, y, button });
const snapshot = ui => {
  ui.invalidate();
  return Buffer.from(ui.render()).toString().replace(/\x1b\[[\d;?]*[a-zA-Z]/g, "");
};
async function setup(t, width = 36, height = 8) {
  const ui = await Tidal.create(width, height);
  t.after(() => ui.destroy());
  const focus = new Focus();
  return { ui, focus, draw: tree => ui.draw(tree, { focus }) };
}

test("a disabled foreground blocks the button behind it for all input", async t => {
  const { ui, focus, draw } = await setup(t);
  const controls = [];
  const action = id => button(id, { id, onEvent: () => { controls.push(id); }, onActivate: () => controls.push(id) });
  const base = action("Run job");
  draw(base);
  assert.equal(focus.id, "Run job");
  draw(stack({}, base, button("Waiting", { id: "waiting", disabled: true })));
  const result = snapshot(ui);
  assert.match(result, /Waiting/);
  assert.doesNotMatch(result, /Run job/);
  assert.equal(focus.id, undefined);
  assert.equal(focus.focus("Run job"), false);
  assert.equal(focus.next(), false);
  assert.equal(focus.dispatch(press(18, 4)), true);
  assert.equal(focus.dispatch(press(18, 4, "wheel_up")), true);
  focus.dispatch(key("enter"));
  focus.dispatch(key("char", " "));
  draw(stack({}, base, column({ disabled: true }, action("Child"))));
  focus.dispatch(key("enter"));
  focus.dispatch(press(18, 0));
  assert.deepEqual(controls, []);
});

test("paint order accounts for partial overlap, multiple covers and transparent groups", async t => {
  const { focus, draw } = await setup(t);
  const fired = [];
  const action = id => button(id, { id, onActivate: () => fired.push(id) });
  const left = button("Left", { id: "l", width: 18, disabled: true });
  const right = box({ x: 18, width: 18 }, text("Panel"));
  draw(stack({}, action("Base"), left, column({})));
  focus.dispatch(press(17, 3));
  focus.dispatch(press(18, 3));
  assert.deepEqual(fired, ["Base"]);
  draw(stack({}, action("Base"), left, right));
  assert.equal(focus.id, undefined);
  focus.dispatch(key("enter"));
  draw(stack({}, action("Base"), action("Front")));
  assert.equal(focus.id, "Front");
  focus.dispatch(key("tab"));
  focus.dispatch(key("enter"));
  focus.dispatch(press(12, 4));
  assert.deepEqual(fired, ["Base", "Front", "Front"]);
});

test("a passive label covers its glyphs, and visible children belong to their interactive parent", async t => {
  const { focus, draw } = await setup(t);
  let n = 0;
  draw(stack({}, column({ id: "p", focusable: true, onActivate: () => n++ }, text("parent")),
    text("XX", { align: "center" })));
  focus.dispatch(press(2, 0));
  focus.dispatch(press(17, 0));
  focus.dispatch(press(18, 0));
  focus.dispatch(press(17, 1));
  assert.equal(n, 2);
});

test("view gets absolute clipped bounds, styles and focus only during paint", async t => {
  const { focus, ui } = await setup(t);
  const painted = [];
  const painter = (screen, b) => {
    painted.push(b);
    assert.equal(screen, ui);
    screen.text(b.x, b.y, "hello", { ...b.style, maxWidth: b.width });
  };
  const tree = box({ paddingX: 1, theme: { accent: 0x123456 } },
    view(painter, { id: "hello", focusable: true, fg: 0x654321 }),
    button("Next", { id: "next" }));
  const options = { focus, x: 25, y: 2, width: 999 };
  const geom = ui.inspect(tree, options);
  assert.deepEqual(geom[1], { kind: "view", id: "hello", depth: 1, x: 27, y: 3, width: 7, height: 3 });
  assert.equal(painted.length, 0);
  assert.equal(focus.hasViews, false);
  ui.draw(tree, options);
  assert.equal(painted.length, 1);
  const b = painted[0];
  assert.deepEqual([b.x, b.y, b.width, b.height, b.focused, b.disabled], [27, 3, 7, 3, true, false]);
  assert.equal(b.theme.accent, 0x123456);
  assert.equal(b.style.fg, 0x654321);
  assert.match(snapshot(ui), /hello/);
  focus.dispatch(key("tab"));
  ui.draw(tree, options);
  assert.equal(painted[1].focused, false);
  ui.draw(tree, { ...options, width: 0 });
  assert.equal(focus.hasViews, false);
  assert.equal(painted.length, 2);
});

test("a view erases its pane and shields it from input to underlying controls", async t => {
  const { ui, focus, draw } = await setup(t);
  let attempts = 0;
  const base = button("hidden", { id: "base", onActivate: () => attempts++ });
  draw(stack({}, base, view(() => {})));
  assert.equal(snapshot(ui).trim(), "");
  assert.equal(focus.id, undefined);
  focus.dispatch(key("enter"));
  focus.dispatch(press(0, 0));
  assert.equal(attempts, 0);
});

test("controller methods keep their receiver, onEvent runs first, and invalidation drops stale input", async t => {
  const { focus, draw } = await setup(t);
  const received = [];
  const painter = {
    draw(_, b) { assert.equal(this, painter); assert.ok(b.focused); },
    handle(e) { assert.equal(this, painter); received.push(e); return true; },
  };
  const tree = view(painter, { id: "controller", onEvent: e => e.code === "up" });
  draw(tree);
  focus.dispatch(key("up"));
  focus.dispatch(press(2, 5));
  focus.invalidate();
  focus.dispatch(key("down"));
  draw(tree);
  focus.dispatch(key("down"));
  assert.deepEqual(received, [press(2, 5), key("down")]);
  draw(view(painter, { id: "controller", height: 0 }));
  assert.equal(focus.id, undefined);
});

test("a real SessionView shares a tree, respects modal scope and receives pointer coordinates", async t => {
  const { ui, focus, draw } = await setup(t, 70, 16);
  const session = new SessionView();
  session.transcript.push({ text: "first" });
  session.transcript.push({ text: "last" });
  const panel = column({}, text("outside"), view(session, { id: "log" }));
  draw(panel);
  assert.match(snapshot(ui), /outside.*first.*last/);
  focus.dispatch(press(6, 3));
  assert.equal(session.index, 0);
  draw(stack({}, panel, modal({ id: "busy" }, button("Wait", { id: "wait", disabled: true }))));
  assert.equal(focus.id, undefined);
  assert.equal(focus.dispatch(key("end")), true);
  assert.equal(focus.dispatch(press(6, 6)), true);
  assert.equal(session.index, 0);
  draw(panel);
  assert.equal(focus.id, "log");
  assert.equal(focus.dispatch(key("end")), true);
  assert.equal(session.index, 1);
});

test("invalid views fail synchronously and failed paint cannot leave a live control", async t => {
  const { focus, draw } = await setup(t);
  assert.throws(() => view({}), /painter/);
  assert.throws(() => draw(view({ draw() {}, handle() {} })), /unique/);
  assert.throws(() => draw(view(async () => {}, { id: "bad", focusable: true })), /synchronous/);
  assert.equal(focus.id, undefined);
  assert.throws(() => draw(view(() => { throw new Error("paint"); })), /paint/);
  assert.equal(focus.hasViews, false);
});

test("a synchronous redraw inside onEvent cancels the original activation", async t => {
  const { focus, draw } = await setup(t);
  let ran = false;
  draw(button("Before", {
    id: "old",
    onEvent() { draw(modal({ id: "confirm" })); },
    onActivate() { ran = true; },
  }));
  assert.equal(focus.dispatch(key("enter")), true);
  assert.equal(focus.modalId, "confirm");
  assert.equal(ran, false);
});

test("a pre-aborted app does not require a TTY or a valid Wasm payload", async () => {
  await runApp({ signal: AbortSignal.abort(), wasm: new Uint8Array(1), draw: () => assert.fail() });
});

const move = (x, y, button = "left") => ({ ...press(x, y, button), kind: "move" });
const release = (x, y, button = "left") => ({ ...press(x, y, button), kind: "release" });

test("a wrapped LineEditor receives off-row release and cannot extend selection from a second control", async t => {
  const { focus, draw } = await setup(t, 14, 2);
  const edit = new LineEditor({ value: "abcdef" }), events = [];
  const controller = {
    draw(ui, bounds) { edit.draw(ui, bounds); },
    handle(event) { events.push(event.kind); return edit.handle(event); },
  };
  let clicks = 0;
  const paint = () => draw(column({},
    view(controller, { id: "title", height: 1 }),
    button("Next", { id: "next", onActivate: () => clicks++ })));
  paint();
  focus.dispatch(press(1, 0));
  assert.equal(focus.capturedId, "title");
  focus.dispatch(move(4, 0));
  assert.equal(edit.selectedText, "bcd");
  paint();
  focus.dispatch(move(5, 1));
  focus.dispatch(release(5, 1));
  assert.deepEqual(events, ["press", "move", "move", "release"]);
  assert.equal(edit.selectedText, "bcdef");
  assert.equal(focus.capturedId, undefined);
  focus.dispatch(press(2, 1));
  focus.dispatch(move(4, 0));
  focus.dispatch(release(4, 0));
  assert.equal(edit.selectedText, "bcdef");
  assert.equal(focus.id, "next");
  assert.equal(clicks, 1);
});

test("left capture follows the visible ID across redraws while other buttons hit-test normally", async t => {
  const { focus, draw } = await setup(t, 12, 2);
  const seen = [];
  const target = (id, capturePointer) => text(id, {
    id, focusable: true, capturePointer, onEvent(e) { seen.push([id, e.kind, e.button]); },
  });
  draw(column({}, target("A", true), target("B")));
  focus.dispatch(press(0, 0));
  focus.invalidate();
  draw(column({}, target("B"), target("A", true)));
  focus.dispatch(press(1, 0, "wheel_down"));
  focus.dispatch(release(1, 0, "right"));
  assert.equal(focus.capturedId, "A");
  assert.ok(focus.dispatch(move(1, 0)));
  assert.ok(focus.dispatch(release(99, 99, "none")));
  assert.equal(focus.capturedId, undefined);
  assert.deepEqual(seen, [
    ["A", "press", "left"], ["B", "press", "wheel_down"],
    ["B", "release", "right"], ["A", "move", "left"], ["A", "release", "none"],
  ]);
});

test("capture cancels on blur, focus change, invalid release, removal, occlusion or modal changes", async t => {
  const { ui, focus, draw } = await setup(t, 10, 3);
  const edit = new LineEditor({ value: "abcdef" });
  let cancelled = 0;
  const field = () => view(edit, { id: "field", height: 1, onPointerCancel() { cancelled++; } });
  const paint = () => draw(column({}, field(), button("Other", { id: "other" })));
  const cases = [
    () => {
      focus.dispatch({ type: "focus", focused: false });
      assert.equal(focus.capturedId, undefined);
      focus.dispatch({ type: "focus", focused: true });
    },
    () => focus.dispatch(key("tab")),
    () => focus.focus("other"),
    () => { focus.invalidate(); focus.dispatch(release(4, 2)); },
    () => draw(text("gone")),
    () => draw(column({ disabled: true }, field())),
    () => draw(stack({}, field(), box({}))),
    () => draw(stack({}, field(), modal({ id: "prompt" }, field()))),
    () => ui.draw(field(), { focus, width: 0 }),
    () => draw(view(new LineEditor(), { id: "field" })),
  ];
  for (const cancel of cases) {
    paint();
    focus.dispatch(press(1, 0));
    focus.dispatch(move(3, 0));
    assert.equal(focus.capturedId, "field");
    const before = cancelled;
    cancel();
    assert.equal(cancelled, before + 1);
    assert.equal(focus.capturedId, undefined);
    paint();
    focus.dispatch(move(5, 0));
    focus.dispatch(release(5, 0));
    assert.equal(edit.selectedText, "bc");
    assert.equal(edit.handle(move(5, 0)), false);
  }
});

test("capture opt-out and consumed presses preserve custom pointer handling", async t => {
  const { focus, draw } = await setup(t);
  const controller = { draw() {}, handle() { return true; } };
  for (const options of [{ capturePointer: false }, { onEvent: () => true }]) {
    draw(view(controller, { id: "custom", ...options }));
    focus.dispatch(press(0, 0));
    assert.equal(focus.capturedId, undefined);
  }
  assert.throws(() => draw(view(controller, { id: "custom", capturePointer: 1 })), /boolean/);
});

test("last-draw bounds and hit testing stay absolute for small embedded trees", async t => {
  const { focus, ui } = await setup(t, 250, 60);
  let paints = 0, hits = 0;
  const tree = column({ width: 12, height: 2 },
    view(() => { paints++; }, { id: "preview", height: 1, focusable: true }),
    button("Save", { id: "save", onActivate() { hits++; } }));
  assert.equal(focus.bounds(), undefined);
  ui.draw(tree, { x: 244, y: 58, focus });
  assert.deepEqual(focus.bounds(), { x: 244, y: 58, width: 6, height: 1 });
  const save = focus.bounds("save");
  assert.deepEqual(save, { x: 244, y: 59, width: 6, height: 1 });
  assert.equal(focus.bounds("gone"), undefined);
  assert.equal(paints, 1);
  assert.equal(focus.dispatch(press(243, 59)), false);
  assert.equal(focus.dispatch(press(250, 58)), false);
  assert.equal(focus.dispatch(press(244, 60)), false);
  assert.equal(focus.dispatch(press(save.x + save.width - 1, save.y)), true);
  assert.equal(hits, 1);
  save.x = 0;
  assert.equal(focus.bounds().x, 244);
  ui.draw(tree, { x: 5, y: 1, width: 6, focus });
  assert.equal(focus.dispatch(press(244, 59)), false);
  assert.equal(focus.dispatch(press(5, 2)), true);
  assert.equal(hits, 2);
  ui.draw(stack({}, tree, modal({ id: "front" })), { focus });
  assert.equal(focus.bounds("save"), undefined);
  ui.draw(tree, { height: 0, focus });
  assert.equal(focus.bounds(), undefined);
});

test("async control callbacks fail synchronously without activating a fallback or leaking rejections", async t => {
  const { focus, draw } = await setup(t);
  const bad = async () => { await Promise.resolve(); throw Error("operation failed"); };
  const enter = key("enter");
  draw(button("save", { id: "save", onActivate: bad }));
  assert.throws(() => focus.dispatch(enter), /onActivate must be synchronous/);
  draw(button("save", { id: "save", onEvent: bad, onActivate: assert.fail }));
  assert.throws(() => focus.dispatch(enter), /onEvent must be synchronous/);
  draw(modal({ id: "pop", onDismiss: bad }, text("message")));
  assert.throws(() => focus.dispatch(key("escape")), /onDismiss must be synchronous/);
  draw(view({ draw() {}, handle: bad }, { id: "field", onActivate: assert.fail }));
  assert.throws(() => focus.dispatch(press(1, 1)), /handle must be synchronous/);
  assert.equal(focus.capturedId, undefined);
  draw(button("drag", { id: "drag", capturePointer: true, onPointerCancel: bad }));
  focus.dispatch(press(2, 1));
  assert.throws(() => focus.dispatch({ type: "focus", focused: false }), /onPointerCancel must be synchronous/);
  assert.equal(focus.capturedId, undefined);
  assert.throws(() => draw(virtualList({ count: 1 }, bad)), /virtualList item must be synchronous/);
  assert.throws(() => draw(view(bad)), /view painter must be synchronous/);
  await new Promise(resolve => setImmediate(resolve));
});

test("a positioned modal stays in a shrinking stack, including a one-cell viewport", async t => {
  const { ui, focus, draw } = await setup(t, 44, 10);
  const events = [];
  const tree = stack({},
    button("Delete", { id: "base", onActivate: assert.fail }),
    text("ordinary", { x: 30, y: 7 }),
    modal({ id: "menu", x: 28, y: 5, width: 16, height: 5, onDismiss: () => events.push("dismiss") },
      button("Back", { id: "back", onActivate: () => events.push("back") })));
  draw(tree);
  assert.equal(focus.bounds().x, 29);
  ui.resize(24, 6);
  draw(tree);
  assert.equal(focus.modalId, "menu");
  assert.equal(focus.bounds().x, 9);
  assert.equal(focus.bounds().y, 2);
  assert.equal(ui.inspect(tree).some(rec => rec.kind === "text"), false);
  assert.equal(focus.dispatch(press(0, 0)), true);
  focus.dispatch(key("enter"));
  ui.resize(1, 1);
  draw(tree);
  assert.equal(focus.id, undefined);
  assert.equal(focus.modalId, "menu");
  assert.equal(focus.dispatch(key("enter")), true);
  assert.equal(focus.dispatch(press(0, 0)), true);
  focus.dispatch(key("escape"));
  assert.deepEqual(events, ["back", "dismiss"]);
});

test("stacked sibling and nested dialogs restore each open scope, then forget closed ones", async t => {
  const { ui, focus, draw } = await setup(t, 54, 13);
  const action = id => button(id, { id });
  const base = column({}, action("A"), action("B"));
  const menu = (...children) => modal({ id: "menu", width: 36, height: 10 },
    action("publish"), action("exit"), ...children);
  const confirm = modal({ id: "close", width: 22, height: 5 }, action("accept"), action("cancel"));
  const show = (...layers) => draw(stack({}, base, ...layers));
  show();
  assert.ok(focus.focus("B"));
  show(menu());
  assert.ok(focus.focus("exit"));
  show(menu(), confirm);
  assert.equal(focus.id, "accept");
  assert.ok(focus.focus("cancel"));
  ui.resize(1, 1);
  show(menu(), confirm);
  ui.resize(54, 13);
  show(menu(), confirm);
  assert.equal(focus.id, "cancel");
  show(menu());
  assert.equal(focus.id, "exit");
  show(menu(confirm));
  assert.equal(focus.id, "accept");
  show(menu());
  assert.equal(focus.id, "exit");
  show();
  assert.equal(focus.id, "B");
  show(menu());
  assert.equal(focus.id, "publish");
});

test("Escape rolls a capture back before dismissal and guards input until repaint", async t => {
  const { focus, draw } = await setup(t);
  const calls = [];
  const control = {
    draw() {},
    handle(e) { calls.push(e.kind ?? e.code); return true; },
    cancelPointer() { calls.push("cancel"); },
  };
  draw(modal({ id: "edit", onDismiss() { calls.push("dismiss"); } }, view(control, { id: "slider" })));
  focus.dispatch(press(3, 1));
  focus.dispatch(key("escape"));
  assert.equal(focus.capturedId, undefined);
  focus.dispatch(release(4, 2));
  focus.dispatch(key("enter"));
  focus.dispatch(key("escape"));
  assert.deepEqual(calls, ["press", "cancel", "dismiss"]);
  draw(button("Back", { id: "base", onActivate() { calls.push("back"); } }));
  focus.dispatch(key("enter"));
  assert.equal(calls.at(-1), "back");
});

test("temporary loss of every target restores the last base focus without retaining old actions", async t => {
  const { ui, draw, focus } = await setup(t);
  const seen = [];
  const base = callback => column({},
    button("Delete", { id: "delete", onActivate: assert.fail }),
    button("Cancel", { id: "cancel", onActivate: callback }));
  draw(base(assert.fail));
  assert.ok(focus.focus("cancel"));
  ui.draw(base(assert.fail), { height: 0, focus });
  assert.equal(focus.id, undefined);
  assert.equal(focus.bounds("cancel"), undefined);
  assert.equal(focus.dispatch(key("enter")), false);
  draw(base(() => seen.push("new")));
  assert.equal(focus.id, "cancel");
  focus.dispatch(key("enter"));
  assert.deepEqual(seen, ["new"]);
});

test("Escape cancels a session search before dismissing its dialog", async t => {
  const { focus, draw } = await setup(t, 80, 20);
  const log = new SessionView();
  let dismissed = 0;
  const dialog = modal({ id: "review", onDismiss() { dismissed++; } }, view(log, { id: "log" }));
  draw(dialog);
  focus.dispatch(key("char", "/"));
  focus.dispatch({ type: "paste", text: "draft" });
  draw(dialog);
  assert.equal(log.editing, "find");
  assert.ok(focus.dispatch(key("escape")));
  assert.equal(log.editing, "");
  assert.equal(dismissed, 0);
  draw(dialog);
  assert.ok(focus.dispatch(key("escape")));
  assert.equal(dismissed, 1);
});

test("a controller ignoring Escape never traps the dialog, even on immediate redraw", async t => {
  const { focus, draw } = await setup(t);
  const events = [];
  const control = { draw() {}, handle(e) { events.push(e.code); } };
  draw(modal({ id: "help", onDismiss() {
    draw(button("Back", { id: "base", onActivate() { events.push("back"); } }));
  } }, view(control, { id: "details" })));
  focus.dispatch(key("escape"));
  assert.equal(focus.id, "base");
  focus.dispatch(key("enter"));
  assert.deepEqual(events, ["escape", "back"]);
});

test("placePopup uses absolute cell geometry without touching the screen", async t => {
  const { ui } = await setup(t, 30, 15);
  const bounds = ui.region({ x: 2, y: 3, width: 22, height: 10 });
  const anchor = { x: 20, y: 11, width: 3, height: 1 }, size = { width: 9, height: 4 };
  ui.render();
  assert.deepEqual(ui.placePopup(bounds, anchor, size),
    { area: { x: 15, y: 7, width: 9, height: 4 }, side: "above" });
  assert.equal(ui.placePopup(bounds, anchor, { ...size, policy: "fixed", gap: 1 }), null);
  assert.deepEqual(ui.placePopup(bounds, { x: 3, y: 6, width: 3, height: 3 },
    { width: 9, height: 5, gap: 1, align: "center", policy: "around" }),
    { area: { x: 7, y: 5, width: 9, height: 5 }, side: "right" });
  assert.deepEqual(ui.placePopup(bounds, { x: 1, y: 3, width: 3 }, { ...size, align: "end" }),
    { area: { x: 2, y: 4, ...size }, side: "below" });
  assert.equal(ui.placePopup(bounds, { x: 0, y: 0 }, size), null);
  assert.equal(ui.placePopup(bounds, anchor, { ...size, height: 0 }), null);
  assert.equal(ui.render().length, 0);
  for (const invalid of [{ x: -1 }, { y: 0.5 }, { x: 8192 }, { width: 8192 }, { height: null }])
    assert.throws(() => ui.placePopup(bounds, { ...anchor, ...invalid }, size), RangeError);
  for (const invalid of [{ width: -1 }, { height: 8193 }, { gap: 1.5 }, { side: "north" },
    { align: "left" }, { policy: "priority" }])
    assert.throws(() => ui.placePopup(bounds, anchor, { ...size, ...invalid }), RangeError);
});

test("hit follows visible cells, ignoring capture and refusing stale or blocked controls", async t => {
  const { ui, focus } = await setup(t);
  let callbacks = 0;
  const tree = stack({},
    button("Back", { id: "back", capturePointer: true, onActivate() { callbacks++; } }),
    text("XX", { x: 3, y: 1 }),
    button("Off", { id: "off", x: 6, width: 3, disabled: true }),
    button("Top", { id: "top", x: 9, width: 3 }));
  ui.region({ x: 2, y: 2, width: 12, height: 2 }).draw(tree, { focus });
  focus.dispatch(press(3, 2));
  assert.equal(focus.hit(3, 2), "back");
  assert.equal(focus.hit(11, 3), "top");
  for (const [x, y] of [[0, 0], [5, 3], [8, 2], [14, 2], [3.5, 3], [3, -1]])
    assert.equal(focus.hit(x, y), undefined);
  assert.equal(focus.capturedId, "back");
  assert.equal(focus.id, "back");
  assert.equal(callbacks, 1);
  focus.invalidate();
  assert.equal(focus.hit(3, 2), undefined);
});

test("nested stack resolves the current trigger once in absolute coordinates, also during inspect", async t => {
  const { ui, focus } = await setup(t, 40, 16);
  const pane = ui.region({ x: 3, y: 2, width: 27, height: 13 }).region({ x: 2, y: 1 });
  let paints = 0;
  const menu = modal({ id: "menu", anchor: "tools", width: 10, height: 4, placement: { gap: 1 } },
    button("Edit", { id: "edit" }));
  const tree = y => stack({ padding: 1 }, stack({ x: 2, y: 1, width: 18, height: 9 },
    view(() => { paints++; }, { id: "tools", focusable: true, x: 13, y, width: 5, height: 1 }),
    menu));
  const top = tree(0);
  const rect = pane.inspect(top).find(r => r.id === "menu");
  assert.deepEqual([rect.x, rect.y, rect.width, rect.height], [16, 7, 10, 4]);
  assert.equal(paints, 0);
  pane.draw(top);
  const plain = ui.snapshot();
  pane.draw(top, { focus });
  assert.equal(ui.snapshot(), plain);
  assert.equal(focus.hit(17, 8), "edit");
  assert.equal(focus.hit(21, 5), undefined);
  pane.draw(tree(8), { focus });
  assert.deepEqual(focus.bounds(), { x: 17, y: 9, width: 8, height: 1 });
  assert.equal(paints, 3);
});

test("unavailable anchors hide the menu, cancel capture and keep input off the base layer", async t => {
  const { focus, draw, ui } = await setup(t, 30, 10);
  let cancels = 0, closes = 0;
  const trigger = button("Tools", { id: "tools", width: 6, height: 1 });
  const menu = modal({ id: "menu", anchor: "tools", width: 12, height: 5,
    onDismiss() { closes++; } },
    button("Edit", { id: "edit", capturePointer: true, onPointerCancel() { cancels++; } }));
  const show = (...layers) => draw(stack({}, button("Delete", { id: "base", onActivate: assert.fail }),
    ...layers, menu));
  show(trigger, text("part"));
  focus.dispatch(press(2, 2));
  assert.equal(focus.capturedId, "edit");
  for (const layers of [[], [button("Tools", { id: "tools", disabled: true })],
    [trigger, text("123"), text("456", { x: 3 })], [button("Tools", { id: "tools" })]]) {
    show(...layers);
    assert.equal(focus.modalId, "menu");
    assert.equal(focus.id, undefined);
    assert.equal(focus.hit(0, 0), undefined);
    assert.doesNotMatch(ui.snapshot(), /Edit/);
    assert.equal(focus.dispatch(press(0, 0)), true);
    assert.equal(focus.dispatch(key("enter")), true);
  }
  assert.equal(cancels, 1);
  focus.dispatch(key("escape"));
  assert.equal(closes, 1);
  show(trigger);
  assert.equal(focus.id, "edit");
});

test("outside dismissal consumes the press through release even when the parent redraws immediately", async t => {
  const { focus, draw } = await setup(t, 40, 12);
  const events = [];
  const base = button("Base", { id: "base", onEvent(e) { events.push(e.kind); } });
  const parent = modal({ id: "parent", x: 1, y: 1, width: 18, height: 6 },
    button("More", { id: "more", onEvent(e) { events.push(e.kind); } }));
  const show = () => draw(stack({}, base, parent));
  show();
  const child = modal({ id: "child", anchor: "more", width: 10, height: 5,
    placement: { side: "right" }, dismissOnOutsidePress: true,
    onDismiss() { events.push("close"); show(); } }, button("Edit", { id: "edit" }));
  draw(stack({}, base, parent, child));
  assert.equal(focus.id, "edit");
  focus.dispatch(press(18, 2)); // border
  focus.dispatch(press(2, 2, "wheel_down"));
  focus.dispatch(press(2, 2, "right"));
  assert.deepEqual(events, []);
  assert.ok(focus.dispatch(press(2, 2)));
  assert.equal(focus.id, "more");
  assert.ok(focus.dispatch(move(2, 2)));
  assert.ok(focus.dispatch(release(2, 2)));
  assert.deepEqual(events, ["close"]);
  focus.dispatch(press(2, 2));
  assert.deepEqual(events, ["close", "press"]);
});

test("an ID anchor needs a visible cell inside its own stack, absolute points work in nested stacks", async t => {
  const { ui, focus, draw } = await setup(t, 30, 12);
  const controls = anchor => stack({},
    button("Toolbar", { id: "tools", height: 1 }),
    text("covered", { x: 5 }),
    stack({ x: 5, width: 7, height: 6 },
      modal({ id: "m", width: 7, height: 4, anchor }, button("Go", { id: "go" }))));
  draw(controls("tools"));
  assert.equal(focus.modalId, "m");
  assert.equal(focus.id, undefined);
  assert.ok(!ui.inspect(controls("tools")).some(r => r.id === "go"));
  draw(controls({ x: 10, y: 1 }));
  assert.deepEqual(focus.bounds(), { x: 6, y: 3, width: 5, height: 1 });
  assert.equal(focus.hit(6, 3), "go");
});

test("shrinking a dialog's pane never hands the base layer a press or Enter", async t => {
  const { ui, focus, draw } = await setup(t, 18, 7);
  const remove = button("Delete", { id: "delete", height: 1, onActivate: assert.fail });
  let cancelled = 0;
  const confirm = modal({ id: "confirm" },
    button("Yes", { id: "yes", onActivate: assert.fail }),
    button("Cancel", { id: "cancel", capturePointer: true, onPointerCancel() { cancelled++; } }));
  const tree = column({}, remove, stack({ flex: 1 }, confirm));
  draw(tree);
  const { x, y } = focus.bounds("cancel");
  focus.dispatch(press(x, y));
  assert.equal(focus.capturedId, "cancel");
  ui.resize(18, 1);
  draw(tree);
  assert.equal(cancelled, 1);
  assert.equal(focus.capturedId, undefined);
  for (const bounds of [{}, { width: 0 }, { height: 0 }, { x: 18 }]) {
    ui.draw(tree, { focus, ...bounds });
    assert.equal(focus.modalId, "confirm");
    assert.equal(focus.id, undefined);
    assert.equal(focus.hit(0, 0), undefined);
    assert.equal(focus.focus("delete"), false);
    for (const e of [release(0, 0), press(0, 0), { ...release(0, 0), cancelled: true },
      press(0, 0, "wheel_down"), key("tab"), key("enter"), key("char", " "), { type: "paste", text: "x" }])
      assert.equal(focus.dispatch(e), true);
  }
  ui.resize(18, 7);
  draw(tree);
  assert.equal(focus.id, "cancel");
  draw(remove);
  assert.equal(focus.id, "delete");
});

test("clipped branches isolate dialogs in tree order without creating hidden rows or views", async t => {
  const { focus, draw } = await setup(t, 18, 7);
  const remove = button("Delete", { id: "delete", onActivate: assert.fail });
  let dismissed = 0;
  const dialog = opts => modal({ id: "front", onDismiss() { dismissed++; }, ...opts },
    view(assert.fail), virtualList({ count: 1e6 }, assert.fail));
  for (const branch of [
    dialog({ width: 0 }), dialog({ height: 0 }), stack({ x: 18 }, dialog()),
    box({ padding: 10 }, dialog()), grid({ rowHeight: 7 }, text("fill"), dialog()),
    row({ wrap: true, lineSize: 7 }, text("fill", { width: 18 }), dialog({ width: 10 })),
    modal({ id: "outer", width: 1 }, dialog()),
    modal({ id: "outer", anchor: "missing" }, dialog()),
  ]) {
    draw(stack({}, remove, branch, remove));
    assert.equal(focus.modalId, "front");
    assert.equal(focus.id, undefined);
    assert.equal(focus.hasViews, false);
    assert.ok(focus.dispatch(press(0, 0)));
    assert.ok(focus.dispatch(key("enter")));
    const before = dismissed;
    assert.ok(focus.dispatch(key("escape")));
    assert.equal(dismissed, before + 1);
  }
  draw(stack({}, remove, column({ disabled: true, height: 0 }, dialog())));
  const before = dismissed;
  assert.ok(focus.dispatch(key("escape")));
  assert.equal(dismissed, before);
});

test("a covered or collapsed nested modal preserves focus independently of sibling scopes", async t => {
  const { ui, focus, draw } = await setup(t, 32, 12);
  const base = column({}, button("A", { id: "a" }), button("B", { id: "b" }));
  const outer = (...items) => modal({ id: "outer" }, button("Next", { id: "next" }),
    button("Back", { id: "back" }), stack({}, ...items));
  const inner = modal({ id: "inner" }, button("OK", { id: "ok" }), button("Cancel", { id: "cancel" }));
  draw(base);
  assert.ok(focus.focus("b"));
  draw(stack({}, base, outer()));
  assert.ok(focus.focus("back"));
  draw(stack({}, base, outer(inner)));
  assert.ok(focus.focus("cancel"));
  draw(stack({}, base, outer(inner), view(() => {}, { id: "cover", focusable: true, onActivate: assert.fail })));
  assert.equal(focus.id, undefined);
  assert.equal(focus.modalId, "inner");
  assert.ok(focus.dispatch(key("enter")));
  ui.region({ height: 0 }).draw(stack({}, base, outer(inner)), { focus });
  assert.equal(focus.modalId, "inner");
  const sibling = modal({ id: "sibling" }, button("Done", { id: "done" }));
  draw(stack({}, base, column({ width: 0 }, outer(inner)), sibling));
  assert.equal(focus.id, "done");
  draw(stack({}, base, outer(inner)));
  assert.equal(focus.id, "cancel");
  draw(stack({}, base, outer()));
  assert.equal(focus.id, "back");
  draw(base);
  assert.equal(focus.id, "b");
});

test("fitted widths match painting and a clipped glyph cannot cover a control", async t => {
  const { ui, focus, draw } = await setup(t, 12, 2);
  const pane = ui.region({ x: 2, width: 2 });
  assert.equal(pane.fittedWidth("a海"), 1);
  assert.equal(ui.fittedWidth("a海"), 3);
  for (const s of ["海B", "e\u0301界", "A👩‍💻B", "\n\tx", ""]) {
    for (let w = 0; w < 6; w++)
      assert.equal(ui.fittedWidth(s, w), ui.text(0, 0, s, { maxWidth: w }));
  }
  assert.throws(() => ui.fittedWidth("x", -1), RangeError);
  draw(stack({}, button("Start", { id: "start", width: 5, height: 1 }), text("A海", { width: 2 })));
  assert.ok(ui.snapshot().startsWith("Atart"));
  assert.equal(focus.hit(0, 0), undefined);
  assert.equal(focus.hit(1, 0), "start");
});

test("an action stays inert while clipping or layers conceal its entire caption", async t => {
  const { ui, focus, draw } = await setup(t, 3, 3);
  let calls = 0;
  const action = (label, opts) => button(label, { id: "delete", onActivate: () => calls++, ...opts });
  const dialog = modal({ id: "confirm" }, action("削除"));
  draw(dialog);
  assert.equal(ui.snapshot().split("\n")[1], "│ │");
  assert.equal(focus.modalId, "confirm");
  assert.equal(focus.id, "delete");
  assert.equal(focus.hit(1, 1), undefined);
  for (const event of [press(1, 1), key("enter"), key("char", " ")])
    assert.equal(focus.dispatch(event), true);
  assert.equal(calls, 0);
  draw(modal({ id: "confirm" }, action(" 削除 ")));
  assert.equal(focus.id, "delete");
  ui.resize(20, 6);
  draw(dialog);
  focus.dispatch(key("enter"));
  assert.equal(calls, 1);

  const trigger = action("Delete", { height: 1, activateOn: "release" });
  const status = text("Saving", { x: 7 });
  draw(stack({}, trigger));
  focus.dispatch(press(0, 0));
  draw(stack({}, trigger, status));
  assert.equal(focus.capturedId, undefined);
  assert.equal(focus.hit(0, 0), undefined);
  for (const event of [{ ...press(0, 0), kind: "release" }, key("enter"), key("char", " ")])
    focus.dispatch(event);
  assert.equal(calls, 1);
  draw(stack({}, trigger, status, modal({ id: "menu", anchor: "delete", width: 10, height: 4 },
    button("Next", { id: "next" }))));
  assert.equal(focus.id, undefined);
  assert.equal(focus.modalId, "menu");
  for (const x of [9, 10]) {
    draw(stack({}, action("海", { height: 1 }), text("X", { x })));
    assert.equal(focus.id, "delete");
  }
  draw(stack({}, action("海B", { height: 1 }), text("X", { x: 9 })));
  assert.equal(focus.id, "delete"); // B survives
  focus.dispatch(press(0, 0));
  assert.equal(calls, 2);
});

test("automatic editor anchors disappear only when an overlay repaints the caret", async t => {
  const { ui, focus, draw } = await setup(t, 18, 3);
  for (const field of [new LineEditor({ value: "abcd" }), ui.textArea({ value: "abcd" })]) {
    const input = view(field, { id: "q", height: 1 });
    draw(stack({}, input, text("海", { x: 4, width: 1 })));
    assert.deepEqual(ui.textCursor, { x: 4, y: 0 });
    draw(stack({}, input, text("cover", { x: 4 })));
    assert.equal(focus.id, "q");
    assert.equal(ui.textCursor, null);
    draw(stack({}, input, box({ x: 4 })));
    assert.equal(ui.textCursor, null);
    draw(input);
    ui.progress(4, 0, 3, 0.5);
    assert.equal(ui.textCursor, null);
  }
  const wide = new LineEditor({ value: "海" });
  wide.select(0);
  draw(stack({}, view(wide, { id: "q" }), text("x", { x: 1 })));
  assert.equal(ui.textCursor, null);
  ui.setTextCursor(2, 1);
  ui.text(2, 1, "manual");
  assert.deepEqual(ui.textCursor, { x: 2, y: 1 });
});

test("older modules still fit common wide and combined labels", async t => {
  const instantiate = WebAssembly.instantiate;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports: api } = await instantiate(...args);
    return { exports: { ...api, tidal_fitted_width: undefined } };
  });
  const { ui } = await setup(t);
  assert.equal(ui.fittedWidth("abcd", 2), 2);
  assert.equal(ui.fittedWidth("A海", 2), 1);
  assert.equal(ui.fittedWidth("e\u0301海", 2), 1);
});

test("an unreadable button retains focus across resize without confirming its neighbor", async t => {
  const { ui, focus, draw } = await setup(t, 12, 2);
  const calls = [];
  for (const activateOn of ["press", "release"]) {
    const buttons = column({}, button("削除", {
      id: "remove", activateOn, onActivate() { calls.push("delete"); },
      onEvent(event) { if (event.alt) calls.push("shortcut"); },
    }), button("Cancel", { id: "cancel", onActivate: assert.fail }));
    draw(buttons);
    if (activateOn === "release") focus.dispatch(press(0, 0));
    ui.resize(1, 2);
    draw(buttons);
    assert.equal(focus.id, "remove");
    assert.equal(focus.capturedId, undefined);
    assert.equal(focus.hit(0, 0), undefined);
    assert.equal(focus.hit(0, 1), "cancel");
    focus.dispatch(release(0, 1));
    for (const event of [key("enter"), key("char", " "), { ...key("char", "d"), alt: true }])
      focus.dispatch(event);
    focus.dispatch(key("tab"));
    assert.equal(focus.id, "cancel");
    focus.dispatch(press(0, 0));
    focus.dispatch(release(0, 1));
    assert.equal(focus.id, "remove");
    assert.ok(focus.dispatch(key("enter")));
    assert.deepEqual(calls, []);
    ui.resize(2, 2);
    draw(buttons);
    assert.equal(ui.cellAt(0, 0).text, "削");
    for (const event of [key("enter"), key("char", " ")]) {
      focus.dispatch({ ...event, shift: true });
      assert.ok(focus.dispatch(event));
    }
    focus.dispatch({ ...key("char", "d"), alt: true });
    assert.deepEqual(calls.splice(0), ["delete", "delete", "shortcut"]);
  }
});

test("whitespace and clipped wide halves never identify a button, but an empty target is supported", async t => {
  const { focus, draw } = await setup(t, 6, 1);
  const block = label => button(label, { id: "hold", onActivate: assert.fail });
  for (const node of [block("   "), block("\u3000"), block("\u00a0"),
    stack({}, block("海　山"), text("xx"), text("xx", { x: 4 }))]) {
    draw(node);
    assert.equal(focus.hit(2, 0), undefined);
    assert.equal(focus.dispatch(key("enter")), true);
    focus.dispatch(press(2, 0));
  }
  let clicks = 0;
  draw(button("", { id: "tile", onActivate() { clicks++; } }));
  focus.dispatch(press(2, 0));
  assert.equal(clicks, 1);
});

test("clipping a preferred dialog action suspends confirmation until it returns or navigation is explicit", async t => {
  const { ui, focus, draw } = await setup(t, 16, 4);
  const fired = [];
  const action = id => button(id, { id, height: 1, onActivate: () => fired.push(id) });
  const tree = () => stack({}, modal({ id: "confirm" }, action("Delete"), action("Cancel")));
  draw(tree());
  focus.focus("Cancel");
  ui.resize(16, 3);
  draw(tree());
  assert.equal(focus.id, undefined);
  assert.equal(focus.bounds("Cancel"), undefined);
  assert.equal(focus.hit(2, 1), "Delete");
  assert.equal(focus.modalId, "confirm");
  assert.ok(focus.dispatch(key("enter")));
  draw(tree());
  assert.ok(focus.dispatch(key("char", " ")));
  assert.deepEqual(fired, []);
  ui.resize(16, 4);
  draw(tree());
  assert.equal(focus.id, "Cancel");
  focus.dispatch(key("enter"));
  assert.deepEqual(fired, ["Cancel"]);
  for (const choose of [() => focus.dispatch(key("tab")), () => focus.focus("Delete"), () => focus.dispatch(press(2, 1))]) {
    focus.focus("Cancel");
    ui.resize(16, 3);
    draw(tree());
    assert.equal(focus.id, undefined);
    assert.ok(choose());
    ui.resize(16, 4);
    draw(tree());
    assert.equal(focus.id, "Delete");
  }
  assert.deepEqual(fired, ["Cancel", "Delete"]);
});

test("clipped base focus distinguishes enabled descendants from disabled or unmounted ones", async t => {
  const { focus, draw } = await setup(t);
  const controls = (width, disabled = false, removed = false) => column({}, button("A", { id: "a" }),
    button("B", { id: "b" }), column({ width, disabled }, ...(removed ? [] : [button("C", { id: "c" })])));
  for (const choose of [
    () => { focus.dispatch({ ...key("tab"), shift: true }); return "b"; },
    () => { draw(controls(0, true)); return "a"; },
    () => { draw(controls(0, false, true)); return "a"; },
  ]) {
    draw(controls(10));
    assert.ok(focus.focus("c"));
    draw(controls(0));
    assert.equal(focus.id, undefined);
    assert.ok(focus.dispatch(key("enter")));
    const next = choose();
    assert.equal(focus.id, next);
    draw(controls(10));
    assert.equal(focus.id, next);
  }
});

test("pointer-only actions keep keyboard ownership through redraw and never join Tab order", async t => {
  const { ui, focus, draw } = await setup(t, 18, 4);
  const line = new LineEditor(), actions = [];
  const paint = () => draw(column({},
    button("F1 Keys", { id: "keys", pointerOnly: true, onActivate: () => actions.push("keys") }),
    view(line, { id: "query", height: 1, onSubmit: () => actions.push(line.value) }),
    button("F2 Help", { id: "help", pointerOnly: true, activateOn: "release", onActivate: () => actions.push("help") }),
    button("Quit", { id: "quit" })));
  paint();
  assert.equal(focus.id, "query");
  assert.equal(focus.focus("keys"), false);
  assert.equal(focus.focus("help"), false);
  assert.equal(focus.hit(3, 2), "help");
  focus.dispatch(key("char", "A"));
  assert.ok(focus.dispatch(press(1, 0)));
  assert.deepEqual(actions, ["keys"]);
  paint();
  focus.dispatch(press(1, 2));
  paint();
  assert.equal(focus.id, "query");
  assert.equal(focus.pressedId, "help");
  assert.ok(ui.cellAt(1, 2).attrs & Attr.underline);
  focus.dispatch(release(1, 2));
  paint();
  focus.dispatch(key("char", " "));
  focus.dispatch({ type: "paste", text: "東京", truncated: false });
  focus.dispatch(key("enter"));
  assert.deepEqual(actions, ["keys", "help", "A 東京"]);
  focus.dispatch(key("tab"));
  assert.equal(focus.id, "quit");
  focus.dispatch(key("tab"));
  assert.equal(focus.id, "query");
});

test("pointer-only custom release actions support no keyboard target, drag out, hover recovery and modal switches", async t => {
  const { focus, draw } = await setup(t, 12, 2);
  const events = [];
  const action = () => view((ui, b) => {
    assert.equal(b.focused, false);
    ui.text(b.x, b.y, "F2");
  }, {
    id: "help", pointerOnly: true, height: 1, activateOn: "release",
    onActivate: () => events.push("help"), onPointerCancel: () => events.push("cancel"),
  });
  const paint = () => draw(column({}, action(), view(() => {}, {
    id: "hover", pointerOnly: true, onEvent(e) { events.push(e.kind); },
  })));
  paint();
  assert.equal(focus.id, undefined);
  assert.equal(focus.next(), false);
  assert.equal(focus.focus("help"), false);
  assert.equal(focus.dispatch(key("enter")), false);
  assert.equal(focus.dispatch(key("char", " ")), false);
  focus.dispatch(press(0, 0));
  paint();
  focus.dispatch(release(0, 1));
  assert.deepEqual(events, []);
  focus.dispatch(press(0, 0));
  paint();
  assert.equal(focus.pressedId, "help");
  focus.dispatch(release(0, 0, "none"));
  assert.deepEqual(events, ["help"]);
  focus.dispatch(press(0, 0));
  focus.dispatch(move(2, 1, "none"));
  assert.equal(focus.capturedId, undefined);
  assert.ok(focus.dispatch(release(2, 1)));
  focus.dispatch(press(0, 0));
  draw(stack({}, action(), modal({ id: "helpDialog" }, action())));
  paint();
  focus.dispatch(release(0, 0));
  assert.deepEqual(events, ["help", "cancel", "move", "cancel"]);
  assert.throws(() => draw(button("bad", { id: "bad", pointerOnly: 1 })), /pointerOnly/);
});

test("changing keyboard owner or gesture identity retires the pointer-only hold", async t => {
  const { ui, focus, draw } = await setup(t, 12, 3);
  const primary = new LineEditor();
  let cancelled = 0;
  const paint = (line = primary, overrides) => draw(column({},
    view(line, { id: "query", height: 1 }), button("Next", { id: "next", height: 1 }),
    button("Help", { id: "help", width: 6, pointerOnly: true, activateOn: "release",
      onActivate: assert.fail, onPointerCancel() { cancelled++; }, ...overrides })));
  for (const cancel of [
    () => focus.focus("next"),
    () => paint(new LineEditor()),
    () => { primary.value = "replacement"; focus.dispatch(release(2, 2)); },
    () => paint(primary, { width: 5 }),
    () => paint(primary, { disabled: true }),
    () => paint(primary, { pointerOnly: false }),
    () => { ui.resize(ui.width + 1, 3); paint(); },
    () => focus.dispatch(key("char", "a")),
  ]) {
    paint();
    focus.focus("query");
    focus.dispatch(press(2, 2));
    assert.equal(focus.capturedId, "help");
    const before = cancelled;
    cancel();
    assert.equal(cancelled, before + 1);
    paint();
    focus.dispatch(release(2, 2));
  }
  for (const kind of ["press", "release"]) {
    paint(primary, { onEvent(e) {
      if (e.kind === kind) { focus.focus("next"); focus.focus("query"); }
    } });
    focus.dispatch(press(1, 2));
    focus.dispatch(release(1, 2));
    assert.equal(focus.capturedId, undefined);
  }
});

test("pointer-only controller drag can capture without taking focus and recover from a lost release", async t => {
  const { focus, draw } = await setup(t, 16, 2);
  const events = [];
  const controller = {
    draw() {}, handle(e) { events.push(e.kind); return true; },
    cancelPointer() { events.push("cancel"); },
  };
  const paint = () => draw(column({}, button("Run", { id: "run", onActivate: assert.fail }),
    view(controller, { id: "drag", pointerOnly: true })));
  paint();
  focus.dispatch(press(3, 1));
  paint();
  assert.equal(focus.capturedId, "drag");
  assert.equal(focus.id, "run");
  focus.dispatch(move(3, 0));
  focus.dispatch(move(3, 1, "none"));
  assert.equal(focus.capturedId, undefined);
  focus.dispatch(release(2, 1));
  assert.deepEqual(events, ["press", "move", "cancel", "move"]);
});

test("a lost release cancels the old capture once, hit-tests hover and suppresses a late release", async t => {
  const { focus, draw } = await setup(t, 12, 2);
  const calls = [];
  const tree = column({},
    text("Drag", { id: "a", focusable: true, capturePointer: true,
      onEvent(e) { calls.push("a:" + e.kind); }, onPointerCancel() { calls.push("cancel"); } }),
    button("Other", { id: "b", onEvent(e) { calls.push("b:" + e.kind); } }));
  draw(tree);
  focus.dispatch(press(1, 0));
  focus.dispatch(move(1, 1));
  focus.dispatch(move(1, 1, "none"));
  assert.equal(focus.capturedId, undefined);
  assert.equal(focus.id, "a");
  assert.equal(focus.cancelPointer(), false);
  draw(tree);
  assert.ok(focus.dispatch(release(1, 1, "none")));
  assert.deepEqual(calls, ["a:press", "a:move", "cancel", "b:move"]);
  focus.dispatch(press(1, 0));
  assert.equal(focus.cancelPointer(), true);
  assert.equal(focus.cancelPointer(), false);
  assert.ok(focus.dispatch(release(1, 1)));
  assert.deepEqual(calls.slice(4), ["a:press", "cancel"]);
});

test("directional focus uses strict alignment, squared edge distance, cross centers and tree order", async t => {
  const { focus, draw } = await setup(t, 30, 15);
  const cell = (id, x, y, width = 1, height = 1) => button("*", { id, x, y, width, height });
  const src = cell("src", 6, 5, 4, 4);
  draw(stack({}, src, cell("straddles", 9, 5, 3), cell("corner", 10, 9),
    cell("aligned", 29, 8), cell("left", 5, 5), cell("up", 8, 4), cell("down", 6, 9)));
  assert.equal(focus.dispatch(key("right")), false);
  for (const [code, id] of [["right", "aligned"], ["left", "left"], ["up", "up"], ["down", "down"]])
    assert.equal(focus.neighbor(code), id);
  assert.equal(focus.id, "src");
  for (const code of ["home", "tab", "enter", "char"]) {
    assert.equal(focus.neighbor(code), undefined);
    assert.equal(focus.moveFocus(code), false);
  }
  // 0² + 5² versus 3² + 3².
  draw(stack({}, src, cell("far", 10, 14), cell("near", 13, 12)));
  assert.equal(focus.neighbor("right"), "near");
  draw(stack({}, src, cell("edge", 10, 5), cell("first", 10, 7), cell("second", 10, 6)));
  assert.equal(focus.moveFocus("right"), true);
  assert.equal(focus.id, "first");
  assert.equal(focus.moveFocus("right"), false);
  assert.equal(focus.moveFocus("left"), true);
  assert.equal(focus.id, "src");
});

test("directional focus follows the clipped modal ring, skipping unreadable or hidden controls", async t => {
  const { ui, focus } = await setup(t, 40, 12);
  const cell = (id, x, extra) => button(id, { id, x, width: 1, ...extra });
  const owner = cell("owner", 0, { activateOn: "release", onActivate: assert.fail });
  ui.region({ x: 2, y: 1, width: 24, height: 6 }).draw(stack({},
    cell("base", 2), modal({ id: "m" }, stack({},
      owner, cell("disabled", 1, { disabled: true }), cell("pointer", 2, { pointerOnly: true }),
      cell("hidden", 3), cell("cover", 3, { disabled: true }), cell("海", 4),
      cell("empty", 5, { width: 0 }), cell("clipped", 22), cell("ok", 20, { width: 7 })))), { focus });
  assert.equal(focus.bounds("ok").width, 2);
  const { x, y } = focus.bounds("owner");
  focus.dispatch(press(x, y));
  assert.equal(focus.neighbor("right"), "ok");
  assert.equal(focus.capturedId, "owner");
  assert.equal(focus.moveFocus("right"), true);
  assert.equal(focus.capturedId, undefined);
  focus.dispatch(release(x, y));
  assert.equal(focus.neighbor("left"), "owner");
  assert.ok(focus.focus("海"));
  assert.equal(focus.moveFocus("left"), false);
});

test("directional focus waits for a complete current frame and live editor and row identities", async t => {
  const { ui, focus, draw } = await setup(t);
  const none = () => {
    assert.equal(focus.neighbor("down"), undefined);
    assert.equal(focus.moveFocus("down"), false);
  };
  const a = button("A", { id: "a", height: 1 }), b = button("B", { id: "b", height: 1 });
  const tree = column({}, a, b, view(none));
  none();
  draw(tree);
  assert.equal(focus.neighbor("down"), "b");
  focus.invalidate();
  none();
  draw(tree);
  ui.resize(24, 4);
  none();
  draw(tree);
  assert.equal(focus.neighbor("down"), "b");
  const field = new LineEditor();
  draw(column({}, a, view(field, { id: "edit" })));
  assert.equal(focus.neighbor("down"), "edit");
  field.value = "new document";
  none();
  const viewport = new Viewport();
  draw(column({}, a, virtualList({ id: "list", count: 10, viewport, pointer: true, flex: 1 },
    i => button("Row", { id: String(i) }))));
  assert.equal(focus.neighbor("down"), "0");
  viewport.select(9);
  none();
  draw(tree);
  ui.destroy();
  none();
});

test("resize or close retires ordinary actions and hits, even across borrowed hosts", async t => {
  const { ui, focus, draw } = await setup(t, 20, 4);
  const other = await Tidal.create(20, 4);
  t.after(() => other.destroy());
  let actions = 0;
  const tree = column({}, button("Save", { id: "save", height: 2, onActivate: assert.fail }),
    button("Delete", { id: "delete", height: 2, onActivate() { actions++; } }));
  draw(tree);
  focus.focus("delete");
  assert.equal(focus.hit(9, 3), "delete");
  function stale() {
    assert.equal(focus.hit(9, 3), undefined);
    assert.equal(focus.bounds(), undefined);
    assert.equal(focus.next(), false);
    assert.equal(focus.focus("save"), false);
    for (const event of [press(9, 3), key("enter"), key("char", " "), key("tab")])
      assert.equal(focus.dispatch(event), true);
    assert.equal(actions, 0);
  }
  ui.resize(1, 1);
  stale();
  ui.resize(20, 4);
  stale();
  draw(tree);
  assert.equal(focus.id, "delete");
  ui.destroy();
  stale();
  other.region().draw(tree, { focus });
  assert.equal(focus.hit(9, 3), "delete");
  focus.dispatch(key("enter"));
  assert.equal(actions, 1);
});

test("stale drags cancel once on dispatch or rebind and a resizing handler cannot activate", async t => {
  const { ui, focus, draw } = await setup(t, 10, 3);
  const other = await Tidal.create(10, 3);
  t.after(() => other.destroy());
  let cancels = 0;
  const tree = button("Move", { id: "move", capturePointer: true,
    onEvent(e) { assert.notEqual(e.kind, "release"); },
    onPointerCancel() { cancels++; } });
  draw(tree);
  focus.dispatch(press(1, 1));
  ui.resize(11, 3);
  focus.dispatch(move(2, 1));
  draw(tree);
  focus.dispatch(release(2, 1));
  assert.equal(cancels, 1);
  focus.dispatch(press(1, 1));
  ui.resize(10, 3);
  draw(tree);
  focus.dispatch(release(1, 1));
  assert.equal(cancels, 2);
  focus.dispatch(press(1, 1));
  other.draw(tree, { focus });
  focus.dispatch(release(1, 1));
  assert.equal(cancels, 3);
  draw(button("Delete", { id: "delete", onEvent() { ui.resize(1, 1); }, onActivate: assert.fail }));
  assert.ok(focus.dispatch(key("enter")));
});

test("buttonCaption distinguishes fitted glyphs from padding and clipped wide characters", async t => {
  const { ui, focus, draw } = await setup(t, 8, 2);
  const caption = () => focus.buttonCaption("action");
  assert.equal(caption(), "hidden");
  const fired = [];
  for (const [label, width, expected] of [
    ["削除", 1, "hidden"], ["削除", 2, "partial"], ["削除", 3, "partial"], ["削除", 4, "full"],
    ["　海", 3, "hidden"], ["e\u0301", 1, "full"], ["👩‍💻", 1, "hidden"], ["👩‍💻", 2, "full"],
    ["A海", 2, "partial"], ["A ", 1, "partial"], ["\u3000\u00a0", 3, "hidden"], ["", 4, "hidden"],
  ]) {
    draw(button(label, { id: "action", width, onActivate() { fired.push(caption()); } }));
    assert.equal(caption(), expected, label);
    focus.dispatch(key("enter"));
    assert.deepEqual(fired.splice(0), expected === "hidden" && label !== "" ? [] : [expected]);
  }
  const action = button("削除", { id: "action", pointerOnly: true });
  const cover = (x, width = 1) => button("", { id: "mask", disabled: true, x, width });
  // At height two, JS paints on the second row. Both pad columns are outside the caption.
  draw(stack({}, action, cover(0, 2), text("cover")));
  assert.equal(caption(), "full");
  assert.equal(focus.buttonCaption("mask"), "hidden");
  draw(stack({}, action, cover(2)));
  assert.equal(caption(), "partial");
  draw(stack({}, action, cover(3, 2)));
  assert.equal(caption(), "hidden"); // Only half of each glyph remains.
  draw(stack({}, action, cover(2, 4)));
  assert.equal(caption(), "hidden");
  draw(stack({}, button(" A ", { id: "action" }), cover(2)));
  assert.equal(caption(), "partial"); // A space in the label itself is covered.
  draw(stack({}, button("A", { id: "action" }), text("…", { x: 3, y: 1 })));
  assert.equal(ui.cellAt(3, 1).text, "…");
  assert.equal(caption(), "hidden");
  draw(view(() => {}, { id: "action", focusable: true }));
  assert.equal(caption(), "hidden");
  assert.equal(focus.hit(1, 1), "action");
});

test("buttonCaption follows the painted modal scope and rejects stale owners without replay", async t => {
  const { ui, focus, draw } = await setup(t, 20, 4);
  const save = button("Save", { id: "save" });
  const caption = () => focus.buttonCaption("save");
  draw(stack({}, save, modal({ id: "confirm" }, button("OK", { id: "ok" }))));
  assert.equal(caption(), "hidden");
  assert.equal(focus.buttonCaption("ok"), "full");
  draw(column({}, save, view(() => assert.equal(caption(), "hidden"))));
  assert.equal(caption(), "full");
  focus.invalidate();
  assert.equal(caption(), "hidden");
  draw(save);
  save.value = "Changed";
  assert.equal(caption(), "hidden");
  draw(save);
  save.options.disabled = true;
  assert.equal(caption(), "hidden");
  save.options.disabled = false;
  const viewport = new Viewport();
  let rows = 0;
  draw(virtualList({ id: "rows", viewport, pointer: true, count: 1000 }, i => {
    rows++;
    return button("Item", { id: String(i) });
  }));
  assert.equal(focus.buttonCaption("0"), "full");
  assert.equal(focus.buttonCaption("999"), "hidden");
  viewport.select(999);
  assert.equal(focus.buttonCaption("0"), "hidden");
  assert.equal(rows, 4);
  draw(save);
  ui.resize(18, 4);
  ui.resize(20, 4);
  assert.equal(caption(), "hidden");
  draw(save);
  assert.equal(caption(), "full");
  ui.destroy();
  assert.equal(caption(), "hidden");
});

test("sparse overlays release only a covered editor anchor, including a wide continuation", async t => {
  const { ui, draw } = await setup(t, 24, 4);
  ui.text(2, 0, "X");
  const overlay = ui.captureLayer({ width: 3, height: 1 });
  const doc = ui.document("X", 1);
  const first = { x: 0, y: 0 };
  for (const editor of [new LineEditor({ value: "海" }), ui.textArea({ value: "海" })]) {
    if (editor instanceof LineEditor) editor.select(0);
    else editor.moveTo(0, 0);
    const field = view(editor, { id: "field" });
    draw(field);
    assert.deepEqual(ui.textCursor, first);
    ui.drawLayer(overlay, { skipSpaces: true });
    ui.line(8, 0, 0, 11);
    ui.restyle({ bg: 0x013861 });
    assert.deepEqual(ui.textCursor, first);
    for (const paint of [
      () => ui.line(2, 0, 2, 1),
      () => ui.wrappedText("X", { x: 1 }),
      () => ui.drawLayer(overlay, { sourceX: 1, skipSpaces: true }),
      () => doc.draw(ui),
      () => ui.drawRGB(1, 1, Uint8Array.of(255, 255, 255), { width: 1, height: 1 }),
    ]) {
      draw(field);
      assert.deepEqual(ui.textCursor, first);
      paint();
      assert.equal(ui.textCursor, null);
    }
  }
  ui.setTextCursor(0, 0);
  ui.line(0, 0, 4, 2);
  ui.drawLayer(overlay);
  assert.deepEqual(ui.textCursor, first);
});

test("older Wasm keeps rectangular cover detection for one-line fields", async t => {
  const instantiate = WebAssembly.instantiate;
  t.mock.method(WebAssembly, "instantiate", async (...args) => {
    const { exports } = await instantiate(...args);
    return { exports: { ...exports, _tidal_set_editor_cursor: undefined } };
  });
  const { ui, draw } = await setup(t);
  const field = new LineEditor({ value: "海" });
  field.select(0);
  draw(view(field, { id: "field" }));
  ui.text(2, 0, "A");
  assert.deepEqual(ui.textCursor, { x: 0, y: 0 });
  ui.text(1, 0, "B");
  assert.equal(ui.textCursor, null);
});

test("blur blocks fresh presses, paste, wheel selection and outside dismissal across draws", async t => {
  const { focus, draw } = await setup(t);
  const viewport = new Viewport(), calls = [];
  const layers = modal({ id: "confirm", width: 28, height: 7, dismissOnOutsidePress: true, onDismiss: assert.fail },
    button("Cancel", { id: "cancel", height: 1, onActivate() { calls.push("cancel"); } }),
    button("Delete", { id: "delete", height: 1, onActivate: assert.fail,
      onEvent(e) { if (e.type !== "focus") assert.fail(e.type); } }),
    virtualList({ id: "choices", count: 20, viewport, focusable: true }, i => text(String(i))));
  draw(layers);
  const remove = focus.bounds("delete"), choices = focus.bounds("choices");
  focus.dispatch({ type: "focus", focused: false });
  draw(layers);
  for (const event of [press(remove.x, remove.y), move(remove.x, remove.y), release(remove.x, remove.y),
    key("tab"), key("enter"), key("char", " "), { type: "paste", text: "x", truncated: false },
    press(choices.x, choices.y, "wheel_down"), press(0, 0)]) assert.ok(focus.dispatch(event));
  assert.equal(focus.dispatch({ ...key("char", "c"), ctrl: true }), false);
  assert.equal(focus.dispatch(key("escape")), false);
  assert.equal(focus.id, "cancel");
  assert.equal(viewport.selected, 0);
  focus.dispatch({ type: "focus", focused: true });
  focus.dispatch(key("enter"));
  assert.deepEqual(calls, ["cancel"]);
  focus.dispatch(press(choices.x, choices.y, "wheel_down"));
  assert.ok(viewport.selected > 0);
});

test("a synchronous blur inside onEvent prevents activation and rearming", async t => {
  const { focus, draw } = await setup(t);
  for (const activateOn of ["press", "release"]) {
    draw(button("Save", { id: "save", activateOn, onActivate: assert.fail, onEvent(e) {
      if (e.type !== "focus") focus.dispatch({ type: "focus", focused: false });
    } }));
    focus.dispatch(press(1, 0));
    assert.equal(focus.pressedId, undefined);
    focus.dispatch({ type: "focus", focused: true });
    focus.dispatch(key("enter"));
    focus.dispatch({ type: "focus", focused: true });
  }
});

test("blur preserves passive input and unowned wheel events but never arms a background button", async t => {
  const { focus, draw } = await setup(t);
  draw(text("Passive"));
  focus.dispatch({ type: "focus", focused: false });
  assert.equal(focus.dispatch(press(0, 0)), false);
  assert.equal(focus.dispatch(key("char", "q")), false);
  const calls = [];
  draw(column({}, button("Cancel", { id: "cancel", height: 1, onActivate() { calls.push("cancel"); } }),
    button("Delete", { id: "delete", height: 1, onActivate() { calls.push("delete"); } })));
  assert.equal(focus.dispatch(press(0, 4, "wheel_down")), false);
  assert.ok(focus.dispatch(press(0, 1)));
  assert.equal(focus.id, "cancel");
  assert.deepEqual(calls, []);
  focus.dispatch({ type: "focus", focused: true });
  focus.dispatch(key("enter"));
  focus.dispatch(press(0, 1));
  assert.deepEqual(calls, ["cancel", "delete"]);
});
