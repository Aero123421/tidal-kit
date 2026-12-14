// Called by check.py with the code shown in the playground, before any edits.
import assert from "node:assert/strict";
import { TestScreen } from "../bindings/js/testing.js";

export async function checkSample(app) {
  assert.ok(app.mouse && app.focus);
  const screen = await TestScreen.create({ ...app, width: 42, height: 18, reducedMotion: true });
  try {
    const first = await screen.render();
    function target(label) {
      const y = first.rows.findIndex(row => row.includes(label));
      assert.ok(y >= 0, label);
      return { x: first.rows[y].indexOf(label), y };
    }
    const play = target("Play"), step = target("Step"), reset = target("Reset");
    const mouse = (kind, point) => screen.dispatch({ type: "mouse", button: "left", kind, ...point });
    function click(point) {
      mouse("press", point);
      mouse("release", point);
    }

    assert.equal(app.animating(), false);
    assert.equal((await screen.render(2)).text, first.text);
    screen.press("right");
    const advanced = (await screen.render()).text;
    assert.notEqual(advanced, first.text);
    click(reset);
    assert.equal((await screen.render()).text, first.text);
    mouse("press", step);
    await screen.render();
    mouse("release", { ...step, button: "none" });
    assert.equal((await screen.render()).text, advanced);
    screen.press("0");
    assert.equal((await screen.render()).text, first.text);

    mouse("release", step);
    for (const cancel of [
      () => mouse("move", { x: 0, y: 0 }),
      () => mouse("release", { ...step, button: "right" }),
      () => mouse("release", { ...step, cancelled: true }),
      () => screen.paste(" q0"),
      () => screen.dispatch({ type: "focus", focused: false }),
    ]) {
      mouse("press", step);
      cancel();
      mouse("release", step);
      assert.equal((await screen.render()).text, first.text);
    }
    click(step);
    assert.equal((await screen.render()).text, first.text);
    screen.dispatch({ type: "focus", focused: true });
    mouse("press", step);
    screen.resize(10, 5);
    await screen.render();
    click(step);
    screen.resize(42, 18);
    await screen.render();
    mouse("release", step);
    assert.equal((await screen.render()).text, first.text);

    click(play);
    assert.equal(app.animating(), true);
    assert.match((await screen.render(.2)).text, /Pause/);
    screen.press(" ");
    assert.equal(app.animating(), false);
    screen.press("Q");
    assert.ok(screen.stopped);
  } finally {
    await screen.close();
  }
}
