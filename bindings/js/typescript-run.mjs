// Node 22.18+ strips types. Older Node versions use an installed tsc.
import { existsSync } from "node:fs";
import { spawnSync } from "node:child_process";
import { createRequire } from "node:module";
import { runApp } from "tidal-kit";
import { isMain, previewArgs } from "./starter-preview.js";

if (isMain(import.meta)) await start();

async function start() {
  // The SDK ships compiled JavaScript. Prefer source whenever editing a project.
  const bundled = !existsSync(new URL("./main.mts", import.meta.url))
    && existsSync(new URL("./main.mjs", import.meta.url));
  if (!bundled && !process.features.typescript) {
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
  const entry = bundled ? "./main.mjs" : process.features.typescript ? "./main.mts" : "./dist/main.mjs";
  const { createPicker } = await import(entry);
  let choice;
  const app = createPicker(value => { choice = value; });

  const { preview, width, height } = previewArgs(process.argv.slice(2), 40, 10);
  if (preview) {
    const { TestScreen } = await import("tidal-kit/testing");
    const screen = await TestScreen.create({ ...app, width, height });
    try { process.stdout.write((await screen.render()).text); }
    finally { await screen.close(); }
  } else if (process.argv.includes("--check")) {
    const { default: assert } = await import("node:assert/strict");
    const { TestScreen } = await import("tidal-kit/testing");
    const screen = await TestScreen.create({ ...app, width: 40, height: 10 });
    try {
      const page = await screen.render();
      assert.match(page.rows[0], /^Pick a color +1\/6$/);
      assert.match(page.rows[2], /^› +Lagoon +#51e3c2$/);
      assert.match(page.rows[7], /Iris +#c0a1ff$/);
      assert.match(page.rows[8], /^Enter Pick  ↑↓ Move +Esc Cancel$/);
      screen.resize(24, 4);
      await screen.render();
      screen.press("down");
      const compact = await screen.render();
      assert.match(compact.rows[2], /^› +Deep blue +#709aff$/);
      assert.match(compact.rows[3], /^Enter Pick +Esc Cancel$/);
      screen.paste("blue");
      assert.match((await screen.render()).rows[0], /1\/2$/);
      screen.press("down");
      assert.match((await screen.render()).rows[0], /2\/2$/);
      for (const modifiers of [{ shift: true }, { alt: true }, { ctrl: true }])
        screen.press("enter", modifiers);
      assert.equal(screen.stopped, false);
      screen.press("x");
      const noMatch = await screen.render();
      assert.match(noMatch.rows[0], /0\/0$/);
      assert.match(noMatch.rows[2], /^No matching colors/);
      assert.match(noMatch.rows[3], /^Edit filter +Esc Cancel$/);
      assert.doesNotMatch(noMatch.text, /Enter|#[0-9a-f]{6}/);
      screen.press("enter");
      assert.equal(screen.stopped, false);
      screen.resize(20, 3);
      assert.match((await screen.render()).text, /^Esc Cancel  24×4 min/);
      screen.press("enter");
      assert.equal(screen.stopped, false);
      screen.resize(40, 10);
      assert.match((await screen.render()).rows[1], /^Filter +bluex/);
      screen.press("a", { ctrl: true });
      screen.press("backspace");
      await screen.render();
      screen.paste("too long", true);
      screen.press("left");
      screen.press("enter");
      assert.equal(screen.stopped, false);
      const rejected = await screen.render();
      assert.match(rejected.rows[2], /^! Input rejected/);
      assert.doesNotMatch(rejected.text, /Enter|\/6/);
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
    const pointer = await TestScreen.create({ ...createPicker(value => { choice = value; }, "paper"),
      width: 80, height: 24, mode: "mono" });
    try {
      await pointer.render();
      pointer.dispatch({ type: "mouse", kind: "press", button: "left", x: 30, y: 12 });
      const page = await pointer.render();
      assert.match(page.rows[7], /^ {20}Pick a color +4\/6 {20}$/);
      assert.match(page.rows[12], /^ {20}› +Coral +#ff8866 {20}$/);
      pointer.dispatch({ type: "mouse", kind: "press", button: "wheel_up", x: 1, y: 0 });
      pointer.press("enter");
      assert.equal(choice, "#ff8866");
    } finally { await pointer.close(); }
  } else {
    await runApp({ ...app, terminal: process.stdout.isTTY ? "stdio" : "stderr" });
    if (choice) console.log(choice);
  }
}
