import test from "node:test";
import assert from "node:assert/strict";
import { Focus, Tidal, box, button, column, modal, runApp, stack, text, view } from "tidal-kit";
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
