import test from "node:test";
import assert from "node:assert/strict";
import { Tidal, Split, text, view } from "tidal-kit";
import { TestScreen } from "tidal-kit/testing";

const key = (code, mods = {}) => ({ type: "key", code, ...mods });
const mouse = (kind, x, y, button = "left") => ({ type: "mouse", kind, button, x, y });
const options = { minFirst: 8, minSecond: 12, initialPercent: 40, narrow: "second" };

test("split remembers a preferred size across narrow layouts, drags and resets", async t => {
  const ui = await Tidal.create(50, 12);
  t.after(() => ui.destroy());
  const split = new Split();
  const area = ui.region({ x: 5, y: 2, width: 41 });
  const layout = () => split.layout(area, options);
  assert.equal(split.handle(key("right"), true), false);
  const { first, divider, second } = layout();
  assert.deepEqual([first.width, divider.x, divider.y, divider.width, second.width], [16, 21, 2, 1, 24]);
  assert.equal(split.handle(key("right")), false);
  assert.equal(split.handle(key("right", { ctrl: true }), true), false);
  assert.equal(split.handle(key("right", { shift: true }), true), true);
  assert.equal(split.position, 5250);
  assert.equal(layout().first.width, 21);
  for (const event of [key("escape"), { type: "focus", focused: false }, { type: "paste", text: "x" }]) {
    assert.ok(split.handle(mouse("press", 26, 5)));
    assert.ok(split.handle(mouse("move", 100, 5)));
    assert.ok(split.dragging);
    assert.equal(split.position, 7000);
    assert.equal(layout().first.width, 28);
    assert.equal(split.handle(event), event.code === "escape");
    assert.equal(split.dragging, false);
    assert.equal(layout().first.width, 21);
  }
  split.handle(mouse("press", 26, 5));
  split.handle(mouse("move", 0, 5));
  ui.resize(25, 12);
  assert.equal(layout().second.width, 20);
  assert.equal(split.dragging, false);
  assert.equal(split.handle(key("home"), true), false);
  ui.resize(50, 12);
  assert.equal(layout().first.width, 21);
  split.handle(key("enter"), true);
  assert.equal(split.position, 0);
  assert.equal(layout().first.width, 16);
  split.position = 5250;
  assert.equal(split.handle(mouse("press", 21, 5)), false);
  assert.equal(layout().first.width, 21);
  assert.ok(split.handle(mouse("press", 26, 5, "middle")));
  assert.equal(split.position, 0);
});

test("nested regions clip each pane and dispatch absolute mouse coordinates", async t => {
  const columns = new Split(), rows = new Split();
  const screen = await TestScreen.create({
    width: 13, height: 5,
    draw(ui) {
      ui.draw(view((root, bounds) => {
        const { first, divider, second } = columns.layout(root.region(bounds));
        const parts = rows.layout(second, { axis: "rows" });
        first.draw(text("ABCDE海"));
        divider.fill(0, 0, 1, divider.height, "│");
        parts.first.text(0, 0, "Top");
        parts.divider.fill(0, 0, 100, 1, "─");
        parts.second.text(0, 0, "Base");
      }), { x: 2, width: 11 });
    },
    onEvent(event) { if (!rows.handle(event, true)) columns.handle(event); },
  });
  t.after(() => screen.close());
  const frame = await screen.render();
  assert.equal(frame.rows[0], "  ABCDE│Top  ");
  assert.equal(frame.rows[2], "       │─────");
  assert.equal((await screen.render()).ansi.length, 0);
  screen.dispatch(mouse("press", 10, 2));
  screen.dispatch(mouse("release", 30, 30, "none"));
  assert.equal(rows.dragging, false);
  assert.equal((await screen.render()).rows[3], "       │─────");
  screen.press("home");
  assert.equal((await screen.render()).rows[1], "       │─────");
  screen.press("down");
  assert.equal((await screen.render()).rows[2], "       │─────");
  assert.equal(columns.position, 0);
});

test("invalid layout and scratch growth preserve state, an old screen cannot retain a drag", async t => {
  const a = await Tidal.create(9, 3), b = await Tidal.create(9, 3);
  t.after(() => { a.destroy(); b.destroy(); });
  const split = new Split();
  split.layout(a);
  a.measure("字".repeat(50000));
  split.handle(mouse("press", 4, 0));
  split.handle(mouse("move", 7, 0));
  for (const opt of [{ axis: "x" }, { narrow: 1 }, { initialPercent: 0 }, { minFirst: 0 }, { minSecond: 1.5 }])
    assert.throws(() => split.layout(a, opt), RangeError);
  assert.throws(() => { split.position = 10000; }, RangeError);
  assert.throws(() => split.handle(mouse("move", -1, 0)), RangeError);
  assert.equal(split.position, 8750);
  assert.equal(split.dragging, true);
  a.destroy();
  assert.equal(split.handle(key("right"), true), false);
  assert.throws(() => split.layout(a), /open screen/);
  assert.equal(split.layout(b).first.width, 4);
  assert.equal(split.dragging, false);
  split.handle(mouse("press", 4, 0));
  split.handle(mouse("move", 7, 0));
  split.cancelPointer();
  assert.equal(split.position, 0);
  assert.equal(split.layout(b.region({ width: 0 })).divider.width, 0);
  assert.equal(split.handle(key("right"), true), false);
});
