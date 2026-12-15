import { test } from "node:test";
import assert from "node:assert/strict";
import { EventEmitter } from "node:events";
import { Tidal } from "tidal-kit";
import { createElement as h, useLayoutEffect, useRef, useState } from "react";
import { Button, Modal, Stack, View, createRoot, useApp } from "tidal-kit-react";

function ProgressLine({ feed }) {
  const done = useRef(0);
  const { redraw } = useApp();
  useLayoutEffect(() => {
    function update(n) { done.current = n; redraw(); }
    feed.on("progress", update);
    return () => { feed.off("progress", update); };
  }, [feed, redraw]);
  return h(View, { height: 1, painter(ui, { x, y, width }) {
    ui.text(x, y, String(done.current), { maxWidth: width });
  } });
}

test("progress can repaint behind a dialog without losing input or trusting a replacement", async t => {
  const ui = await Tidal.create(40, 10);
  const feed = new EventEmitter(), events = [];
  let replace, notify, requests = 0;
  const controls = { redraw() { requests++; notify?.(); } };
  const dialog = job => ({ id: "review", width: 16, height: 5,
    onDismiss() { events.push("dismiss " + job); replace(null); } });
  const action = job => ({ id: "stop", onActivate() { events.push("stop " + job); } });
  function App() {
    const [job, setJob] = useState(1);
    replace = setJob;
    return h(Stack, {},
      h(ProgressLine, { feed }),
      h(Button, { id: "open", y: 1, height: 1, onActivate: assert.fail }, "Open"),
      job ? h(Modal, dialog(job), h(Button, action(job), "Stop")) : null);
  }
  const root = createRoot(ui, controls);
  t.after(() => {
    try {
      root.unmount();
      assert.equal(feed.listenerCount("progress"), 0);
    } finally { ui.destroy(); }
  });
  root.render(h(App));
  const enter = { type: "key", code: "enter" };
  const escape = { type: "key", code: "escape" };
  const click = { type: "mouse", kind: "press", button: "left", x: 15, y: 3 };
  assert.equal(root.focus.hit(click.x, click.y), "stop");
  const before = requests;
  feed.emit("progress", 1);
  feed.emit("progress", 2);
  assert.ok(requests > before);
  root.dispatch(enter);
  root.draw();
  assert.equal(ui.cellAt(0, 0).text, "2");
  assert.deepEqual(events, ["stop 1"]);

  // Identical layout and IDs now refer to a different job.
  await new Promise(resolve => { notify = resolve; replace(2); });
  feed.emit("progress", 3);
  for (const event of [escape, enter, click]) root.dispatch(event);
  root.draw();
  assert.deepEqual(events, ["stop 1"]);
  assert.equal(ui.cellAt(0, 0).text, "3");

  feed.emit("progress", 4);
  root.dispatch(escape);
  root.dispatch(enter);
  root.draw();
  assert.deepEqual(events, ["stop 1", "dismiss 2"]);
  assert.equal(ui.cellAt(0, 0).text, "4");
  assert.equal(root.focus.id, "open");
});
