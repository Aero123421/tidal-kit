// Node 22.18+ strips types. Older Node versions use an installed tsc.
import { spawnSync } from "node:child_process";
import { runApp } from "tidal-kit";

if (!process.features.typescript) {
  const result = spawnSync("tsc", {
    cwd: new URL(".", import.meta.url), stdio: "inherit", shell: process.platform === "win32",
  });
  if (result.error || result.status !== 0) {
    console.error("Could not build main.mts. Check the errors above and install TypeScript 5.5+ (tsc on PATH), or use Node 22.18+ with type stripping.");
    process.exit(1);
  }
}
const { createPicker } = await import(process.features.typescript ? "./main.mts" : "./dist/main.mjs");
let choice;
const app = createPicker(value => { choice = value; });

if (process.argv.includes("--check")) {
  const { default: assert } = await import("node:assert/strict");
  const { TestScreen } = await import("tidal-kit/testing");
  const screen = await TestScreen.create({ ...app, width: 40, height: 10 });
  try {
    assert.match((await screen.render()).text, /Lagoon/);
    screen.resize(20, 3);
    assert.match((await screen.render()).text, /minimum/);
    screen.press("enter");
    assert.equal(screen.stopped, false);
    screen.resize(40, 10);
    await screen.render();
    screen.paste("too long", true);
    screen.press("left");
    screen.press("enter");
    assert.equal(screen.stopped, false);
    assert.match((await screen.render()).text, /Input rejected/);
    screen.paste("x");
    screen.press("backspace");
    await screen.render();
    screen.paste("blue");
    screen.dispatch({ type: "mouse", button: "left", kind: "press", x: 6, y: 2 });
    screen.press("enter");
    assert.equal(screen.stopped, false);
    assert.equal(choice, undefined);
    screen.press("down");
    screen.resize(26, 5);
    const frame = await screen.render();
    assert.match(frame.text, /Ice blue/);
    assert.doesNotMatch(frame.text, /Lagoon/);
    assert.equal((await screen.render()).ansi.length, 0);
    screen.press("enter");
    assert.ok(screen.stopped);
    assert.equal(choice, "#96e4ff");
  } finally { await screen.close(); }
  const keys = await TestScreen.create({ ...createPicker(value => { choice = value; }), width: 40, height: 10 });
  try {
    await keys.render();
    keys.paste("blue");
    keys.press("enter");
    assert.equal(choice, "#709aff");
  } finally { await keys.close(); }
} else {
  await runApp(app);
  if (choice) console.log(choice);
}
