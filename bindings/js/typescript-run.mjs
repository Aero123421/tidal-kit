// Node 22.18+ strips types. Older Node versions use an installed tsc.
import { spawnSync } from "node:child_process";
import { createRequire } from "node:module";
import { runApp } from "tidal-kit";

if (!process.features.typescript) {
  // Direct launches do not inherit npm's node_modules/.bin PATH. Resolve
  // from the generated project even when launched from another directory.
  let compiler;
  try { compiler = createRequire(import.meta.url).resolve("typescript/bin/tsc"); }
  catch (error) { if (error.code !== "MODULE_NOT_FOUND") throw error; }
  const result = spawnSync(compiler ? process.execPath : "tsc", compiler ? [compiler] : [], {
    cwd: new URL(".", import.meta.url), shell: !compiler && process.platform === "win32",
    stdio: ["ignore", 2, 2], // Keep compiler diagnostics out of redirected color output.
  });
  if (result.error || result.status !== 0) {
    console.error("Could not build main.mts. Check the errors above and install TypeScript 5.5+ (local dependency or tsc on PATH), or use Node 22.18+ with type stripping.");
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
    const page = await screen.render();
    assert.match(page.rows[0], /PICK A COLOR/);
    assert.match(page.rows[2], /^› +Lagoon +#51e3c2$/);
    assert.match(page.rows[7], /Iris +#c0a1ff$/);
    screen.resize(24, 4);
    await screen.render();
    screen.press("down");
    const compact = await screen.render();
    assert.match(compact.rows[2], /^› +Deep blue +#709aff$/);
    assert.match(compact.rows[3], /Enter pick +Esc/);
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
    assert.match(frame.rows[1], /^Filter +blue/);
    assert.match(frame.rows[3], /^› +Ice blue +#96e4ff$/);
    assert.doesNotMatch(frame.text, /Lagoon/);
    assert.equal((await screen.render()).ansi.length, 0);
    screen.press("enter");
    assert.ok(screen.stopped);
    assert.equal(choice, "#96e4ff");
  } finally { await screen.close(); }
  const keys = await TestScreen.create({ ...createPicker(value => { choice = value; }), width: 40, height: 10 });
  try {
    await keys.render();
    keys.dispatch({ type: "focus", focused: false });
    keys.paste("coral");
    keys.press("enter");
    keys.press("escape");
    assert.equal(keys.stopped, false);
    keys.dispatch({ type: "focus", focused: true });
    keys.paste("blue");
    keys.press("enter");
    assert.equal(choice, "#709aff");
  } finally { await keys.close(); }
  const pointer = await TestScreen.create({ ...createPicker(value => { choice = value; }), width: 40, height: 10 });
  try {
    await pointer.render();
    pointer.dispatch({ type: "mouse", kind: "press", button: "left", x: 10, y: 5 });
    assert.match((await pointer.render()).rows[5], /^› +Coral +#ff8866$/);
    pointer.dispatch({ type: "mouse", kind: "press", button: "wheel_up", x: 1, y: 0 });
    pointer.press("enter");
    assert.equal(choice, "#ff8866");
  } finally { await pointer.close(); }
} else {
  await runApp({ ...app, terminal: process.stdout.isTTY ? "stdio" : "stderr" });
  if (choice) console.log(choice);
}
