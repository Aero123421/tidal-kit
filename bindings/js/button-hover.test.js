import test from "node:test";
import assert from "node:assert/strict";
import { Attr, Focus, Tidal, button, column, modal, row, stack, text, themes, view, virtualList } from "tidal-kit";
import { LineEditor } from "tidal-kit/line-editor";
import { TestScreen } from "tidal-kit/testing";

const move = (x, y = 0) => ({ type: "mouse", button: "none", kind: "move", x, y });
const press = { ...move(9), kind: "press", button: "left" };
const actions = (label = "保存", opts = {}) => row({ gap: 1 },
  button("Back", { id: "back", width: 8 }),
  button(label, { id: "save", width: 8, activateOn: "release", ...opts }),
  button("Delete", { id: "delete", width: 8, disabled: true }));

async function setup(t) {
  const ui = await Tidal.create(26, 3), focus = new Focus({ buttonHover: true });
  t.after(() => ui.destroy());
  const draw = (tree = actions(), opts = {}) => ui.draw(tree, { focus, ...opts });
  return { ui, focus, draw };
}

test("button hover is opt-in and changes only caption cells, including wide continuations", async t => {
  const { ui, focus, draw } = await setup(t);
  const plain = new Focus();
  assert.throws(() => new Focus({ buttonHover: 1 }), /buttonHover/);
  draw(actions(), { focus: plain });
  assert.equal(plain.dispatch(move(9)), false);
  assert.equal(plain.hoverRevision, 0);
  for (const opts of [{}, { system: {} }, { system: { theme: themes.highContrastDark } }]) {
    for (const mode of ["rgb", "mono"]) {
      ui.setMode(mode);
      const paint = () => draw(actions(), opts);
      paint();
      ui.render();
      const cells = () => Array.from({ length: 78 }, (_, i) => ui.cellAt(i % 26, Math.floor(i / 26)));
      const expected = cells(), start = focus.hoverRevision;
      assert.equal(focus.dispatch(move(1)), false);
      assert.equal(focus.hoverRevision, start);
      assert.equal(focus.dispatch(move(9)), false);
      assert.equal(focus.id, "back");
      assert.equal(focus.hoverRevision, start + 1);
      paint();
      for (let i = 11; i < 15; i++) expected[26 + i].attrs |= Attr.underline;
      assert.deepEqual(cells(), expected);
      assert.ok(ui.render().length);
      assert.equal(focus.dispatch(move(12, 1)), false);
      assert.equal(focus.hoverRevision, start + 1);
      paint();
      assert.equal(ui.render().length, 0);
      assert.equal(focus.dispatch(move(17)), false);
      assert.equal(focus.hoverRevision, start + 2);
      paint();
      assert.ok(ui.render().length);
      assert.equal(focus.dispatch(move(18)), true);
      assert.equal(focus.hoverRevision, start + 2);
    }
  }
});

test("explicit button styles can remove the cue", async t => {
  const { ui, focus, draw } = await setup(t);
  draw();
  focus.dispatch(move(11));
  draw(actions(), { system: { styles: { button: { remove: Attr.underline, add: Attr.italic } } } });
  assert.equal(ui.cellAt(11, 1).attrs, Attr.italic);
  for (const opts of [{}, { system: {} }]) {
    draw(actions("保存", { attrs: Attr.strike }), opts);
    assert.equal(ui.cellAt(11, 1).attrs, Attr.strike);
  }
});

test("a changed label, cell owner, scope, resize or interrupted hold needs new motion", async t => {
  const { ui, focus, draw } = await setup(t);
  const covered = stack({}, actions(), text("!", { x: 9, y: 0, width: 1, height: 1 }));
  for (const replace of [
    () => draw(actions("Save")),
    () => draw(actions("保存", { id: "other" })),
    () => draw(actions("保存", { disabled: true })),
    () => draw(covered),
    () => draw(stack({}, actions(), modal({ id: "menu" }))),
    () => { ui.resize(27, 3); ui.resize(26, 3); },
    () => focus.invalidate(),
    () => focus.reset(),
    () => focus.dispatch({ ...press, button: "wheel_down" }),
    () => focus.dispatch({ type: "paste", text: "a" }),
    () => { focus.dispatch({ type: "focus", focused: false }); focus.dispatch({ type: "focus", focused: true }); },
  ]) {
    draw();
    focus.dispatch(move(9));
    draw();
    assert.equal(ui.cellAt(11, 1).attrs, Attr.underline);
    replace();
    draw();
    assert.equal(ui.cellAt(11, 1).attrs, 0, String(replace));
    assert.equal(focus.clearHover(), false);
  }
  focus.dispatch(move(9));
  assert.equal(focus.dispatch(press), true);
  draw();
  assert.equal(focus.pressedId, "save");
  assert.equal(focus.clearHover(), false);
  assert.equal(ui.cellAt(9, 0).attrs, Attr.bold | Attr.reverse | Attr.underline);
  draw(actions("保存", { disabled: true }));
  assert.equal(focus.pressedId, undefined);
  draw();
  assert.equal(ui.cellAt(11, 1).attrs, 0);
});

test("typing and Tab clear pointer-only hover without changing editor routing", async t => {
  const { ui, focus, draw } = await setup(t);
  const editor = new LineEditor();
  const tree = column({}, view(editor, { id: "field", height: 1 }),
    button("Go", { id: "go", pointerOnly: true, height: 1 }), button("Back", { id: "back" }));
  draw(tree);
  for (const code of ["char", "escape", "tab"]) {
    assert.equal(focus.dispatch(move(0, 1)), false);
    draw(tree);
    assert.equal(focus.id, "field");
    assert.equal(ui.cellAt(12, 1).attrs, Attr.underline);
    const revision = focus.hoverRevision;
    assert.equal(focus.dispatch({ type: "key", code, text: code === "char" ? "a" : "" }), code !== "escape");
    assert.equal(focus.hoverRevision, revision + 1);
    draw(tree);
    assert.equal(ui.cellAt(12, 1).attrs, 0);
  }
  assert.equal(editor.value, "a");
  assert.equal(focus.id, "back");
});

test("recycled virtual rows and clipped captions never inherit a cue", async t => {
  const { focus, draw } = await setup(t);
  const page = first => virtualList({ count: 4, first, height: 1 }, () => actions());
  draw(page(0));
  focus.dispatch(move(9));
  draw(page(0));
  const revision = focus.hoverRevision;
  draw(page(1));
  assert.equal(focus.hoverRevision, revision + 1);
  draw(actions("保存", { width: 1 }));
  assert.equal(focus.dispatch(move(9)), true);
  assert.equal(focus.clearHover(), false);
});

test("terminal motion reports change the ANSI diff only on hover transitions", async t => {
  const focus = new Focus({ buttonHover: true });
  const screen = await TestScreen.create({ width: 26, height: 3, mode: "mono",
    draw(ui) { ui.draw(actions(), { focus }); },
    onEvent(event) { focus.dispatch(event); },
  });
  t.after(() => screen.close());
  await screen.render();
  const motion = async col => {
    screen.feed(Buffer.from(`\x1b[<35;${col};2M`));
    return (await screen.render()).ansi.length;
  };
  assert.equal(await motion(1), 0); // focused
  assert.ok(await motion(10));
  assert.equal(await motion(14), 0);
  assert.ok(await motion(18)); // gap
  assert.equal(await motion(19), 0); // disabled
});
