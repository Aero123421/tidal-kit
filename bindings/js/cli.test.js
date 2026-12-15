import test from "node:test";
import { strict as assert } from "node:assert";
import { execFileSync, spawnSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { join } from "node:path";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, renameSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";

const cli = fileURLToPath(new URL("./cli.js", import.meta.url));
const run = (...args) => execFileSync(process.execPath, [cli, ...args], {
  encoding: "utf8", stdio: ["ignore", "pipe", "pipe"],
});

// Exercise generated programs without npm or a registry.
function linkVendor(cwd) {
  mkdirSync(join(cwd, "node_modules"));
  symlinkSync(join(cwd, "vendor", "tidal-kit"), join(cwd, "node_modules", "tidal-kit"), "junction");
}

test("command help is headless and rejects mixed or unknown options", () => {
  const overview = run("help");
  assert.equal(overview, run("--help"));
  assert.equal(overview, run("-h"));
  for (const name of ["review", "session"]) {
    const usage = run(name, "--help");
    assert.match(usage, /--snapshot/);
    assert.ok(overview.includes(usage.split("\n")[0]));
    assert.equal(run("help", name), usage);
  }
  assert.match(run("init", "--help"), /--typescript/);
  assert.match(run("dev", "-h"), /tidal dev/);
  assert.match(run("demo", "--help"), /tidal demo/);
  for (const args of [
    ["help", "missing"], ["help", "session", "extra"], ["missing", "--help"],
    ["review", "--bad", "--help"], ["session", "--events", "--help"],
    ["demo", "--help", "--bad"], ["dev", "file.js", "--bad"], ["--version", "extra"],
  ]) {
    assert.throws(() => run(...args), error => error.status === 1 && !error.stdout, args.join(" "));
  }
});

test("session redraw ceilings validate before opening a terminal and preserve snapshots", () => {
  const expected = run("session", "--snapshot");
  assert.ok(expected.trim().length > 0);
  for (const hz of ["1", "120", "240"]) {
    assert.equal(run("session", "--max-fps", hz, "--snapshot"), expected);
  }
  for (const args of [[], ["0"], ["-5"], ["2.5"], ["241"], ["1e2"], ["60Hz"]]) {
    assert.throws(() => run("session", "--max-fps", ...args),
      err => err.status === 1 && !err.stdout && err.stderr.includes("--max-fps N"));
  }
});

test("CLI doctor and inspect work headlessly", () => {
  const info = JSON.parse(run("doctor"));
  assert.equal(info.pixels, true);
  assert.equal(info.japaneseWidth, 4);
  assert.equal(info.unchangedFrame, 0);
  assert.equal(info.interactive, false);
  const trace = JSON.parse(run("inspect", "60", "20"));
  assert.ok(trace.some(n => n.kind === "virtual"));
  assert.ok(trace.every(n => n.x + n.width <= 60 && n.y + n.height <= 20));
});

test("generated image and session guides take the reader through a tested edit", () => {
  const scratch = mkdtempSync(join(tmpdir(), "tidal-edits-"));
  try {
    for (const [name, file, before, after] of [
      ["pixels", "main.js", "0x86ecfd", "0xeab968"],
      ["agent", "main.js", "Sample sheet", "Print proof"],
      ["session", "session-sample.js", "src/Gallery.css", "src/Print.css"],
      ["embed", "review.test.js", "位置を確認", "Check margin"],
    ]) {
      const project = join(scratch, name);
      run("init", project, "--" + name);
      linkVendor(project);
      const read = path => readFileSync(join(project, path), "utf8");
      const guide = read("README.md");
      for (const term of [file, before, after]) assert.ok(guide.includes(term), term);
      for (const [, link] of guide.matchAll(/\]\(([^)]+)\)/g))
        assert.ok(existsSync(join(project, link)), link);
      // The generated project runs its own test runner, outside this parent suite.
      const env = { ...process.env };
      delete env.NODE_TEST_CONTEXT;
      const node = (...args) => execFileSync(process.execPath, args, { cwd: project, stdio: "pipe", env });
      const original = name === "pixels" ? node("main.js", "--frame") : undefined;
      const source = read(file);
      assert.ok(source.includes(before));
      writeFileSync(join(project, file), source.replaceAll(before, after));
      if (name === "embed") {
        assert.match(node("--test", "--test-reporter=tap", file).toString(), /ok 1 - adding a note/);
      } else if (name === "pixels") {
        const frame = node("main.js", "--frame");
        assert.ok(frame.subarray(0, 15).equals(Buffer.from("P6\n640 360\n255\n")));
        assert.equal(frame.length, 15 + 640 * 360 * 3);
        assert.ok(!frame.equals(original));
        assert.ok(JSON.parse(node("main.js", "--snapshot")).bytes > 0);
      } else {
        const snapshot = node("main.js", "--snapshot").toString();
        assert.ok(snapshot.includes(after), name);
        assert.ok(!snapshot.includes(before), name);
      }
    }
  } finally { rmSync(scratch, { recursive: true }); }
});

test("CLI init produces an offline starter and refuses an existing path", () => {
  const scratch = mkdtempSync(join(tmpdir(), "tidal-init-"));
  try {
    const project = join(scratch, "my app 東京");
    run("init", project);
    const main = readFileSync(join(project, "main.js"), "utf8");
    assert.match(main, /await start\(\)/);
    assert.throws(() => run("init", project), /EEXIST/);
    assert.equal(readFileSync(join(project, "main.js"), "utf8"), main);
    assert.ok(readFileSync(join(project, "vendor", "tidal-kit", "tidal.wasm")).byteLength > 0);
    assert.match(readFileSync(join(project, "README.md"), "utf8"), /npm install --offline/);
    assert.match(readFileSync(join(project, ".gitignore"), "utf8"), /node_modules/);
    const manifest = JSON.parse(readFileSync(join(project, "package.json"), "utf8"));
    assert.equal(manifest.scripts.test, "node main.js --check && node --test viewer.test.js");
    linkVendor(project);
    const launch = flag => execFileSync(process.execPath, ["main.js", flag], {
      cwd: project, stdio: "pipe", encoding: "utf8",
    });
    const stats = JSON.parse(launch("--snapshot"));
    assert.deepEqual(Object.keys(stats).sort(), ["bytes", "visible"]);
    assert.ok(stats.bytes > 0);
    assert.equal(stats.visible, 21);
    launch("--check");
    // A nested node --test would otherwise skip its files as recursive.
    const replay = () => assert.match(execFileSync(process.execPath, ["--test", "viewer.test.js"], {
      cwd: project, stdio: "pipe", encoding: "utf8", env: { ...process.env, NODE_TEST_CONTEXT: undefined },
    }), /End reaches the final four bytes/);
    assert.match(readFileSync(join(project, "README.md"), "utf8"), /node --test viewer.test.js/);
    replay();
    const example = join(project, "viewer.test.js");
    writeFileSync(example, readFileSync(example, "utf8").replace("1024", "512").replace("000003fc", "000001fc"));
    replay();
    if (process.platform !== "win32") {
      const alias = join(scratch, "viewer link.js");
      symlinkSync(join(project, "main.js"), alias);
      assert.equal(execFileSync(process.execPath, [alias, "--preview"], {
        cwd: scratch, stdio: "pipe", encoding: "utf8",
      }), launch("--preview"));
    }

    // A cleared frame can still emit bytes. Test the actual generated check.
    writeFileSync(join(project, "main.js"), main.replace("return stack(", 'return text(""); return stack('));
    assert.throws(() => launch("--check"), /AssertionError/);
  } finally { rmSync(scratch, { recursive: true }); }
});

test("offline checkout keeps both Wasm modules despite repository ignore rules", t => {
  if (spawnSync("git", ["--version"]).status !== 0) return t.skip("needs Git");
  const scratch = mkdtempSync(join(tmpdir(), "tidal-checkout-"));
  t.after(() => rmSync(scratch, { recursive: true, force: true }));
  const repo = join(scratch, "new repo");
  mkdirSync(repo);
  const git = (...args) => execFileSync("git", args, { cwd: repo, stdio: "pipe" });
  git("init", "-q");
  writeFileSync(join(repo, ".gitignore"), "*.wasm\nvendor/\n");
  run("init", join(repo, "app"));
  const file = name => join("app", "vendor", "tidal-kit", name);
  writeFileSync(join(repo, file("other.wasm")), "ignored");
  git("add", ".");
  git("checkout-index", "--all", "--prefix=../clean/");
  const checkout = join(scratch, "clean");
  for (const name of ["tidal.wasm", "pixel.wasm"])
    assert.deepEqual(readFileSync(join(checkout, file(name))), readFileSync(join(repo, file(name))));
  assert.equal(existsSync(join(checkout, file("other.wasm"))), false);
  const cwd = join(checkout, "app");
  linkVendor(cwd);
  execFileSync(process.execPath, ["main.js", "--check"], { cwd, stdio: "pipe" });
});

test("init checks installed and local Wasm before writing, without importing local JS", t => {
  const scratch = mkdtempSync(join(tmpdir(), "tidal-wasm-"));
  t.after(() => rmSync(scratch, { recursive: true, force: true }));
  const copy = join(scratch, "copy");
  run("init", copy);
  const sdk = join(copy, "vendor", "tidal-kit"), project = join(scratch, "new");
  writeFileSync(join(sdk, "index.js"), "throw Error('Do not import')");
  run("init", join(scratch, "linked"), "--local", sdk);
  for (const [name, other] of [["tidal.wasm", "pixel.wasm"], ["pixel.wasm", "tidal.wasm"]]) {
    const path = join(sdk, name), original = readFileSync(path);
    for (const bad of [readFileSync(join(sdk, other)), original.subarray(0, 8), original.subarray(0, -1)]) {
      writeFileSync(path, bad);
      for (const args of [[cli, "init", project, "--local", sdk], [join(sdk, "cli.js"), "init", project],
        [join(sdk, "cli.js"), "doctor"]]) {
        assert.throws(() => execFileSync(process.execPath, args, { stdio: "pipe" }),
          err => err.status === 1 && err.stderr.includes(name) && err.stderr.includes("WebAssembly"));
        assert.equal(existsSync(project), false);
      }
    }
    writeFileSync(path, original);
  }

  // Rename one export without changing the module layout or validity.
  const path = join(sdk, "tidal.wasm"), original = readFileSync(path), installed = join(sdk, "cli.js");
  for (const fn of ["tidal_workspace_row", "tidal_hint_bar", "tidal_theme_preset"]) {
    const bytes = Buffer.from(original);
    assert.ok(bytes.indexOf(fn) >= 0);
    bytes.write("X", bytes.indexOf(fn));
    writeFileSync(path, bytes);
    const commands = [[cli, "init", project, "--typescript", "--local", sdk], [installed, "init", project, "--typescript"]];
    if (fn === "tidal_workspace_row") {
      run("init", join(scratch, "dashboard"), "--local", sdk);
    } else {
      commands.push([cli, "init", project, "--local", sdk], [installed, "init", project], [installed, "doctor"]);
    }
    for (const args of commands) {
      assert.throws(() => execFileSync(process.execPath, args, { stdio: "pipe" }),
        err => err.status === 1 && err.stderr.includes(fn) && err.stderr.includes("matching tidal-kit"));
      assert.equal(existsSync(project), false);
    }
  }
  for (const name of ["agent", "session", "pixels", "embed"])
    run("init", join(scratch, name), "--" + name, "--local", sdk);
  const missingHints = Buffer.from(original);
  missingHints.write("X", missingHints.indexOf("tidal_hints"));
  writeFileSync(path, missingHints);
  assert.throws(() => run("init", project, "--pixels", "--local", sdk), /tidal_hints/);
  assert.equal(existsSync(project), false);
});

test("init checks an npm archive before creating a project, even with spaces in the path", t => {
  if (spawnSync("tar", ["--version"]).error?.code === "ENOENT") return t.skip("No system tar");
  const scratch = mkdtempSync(join(tmpdir(), "tidal archive "));
  t.after(() => rmSync(scratch, { recursive: true, force: true }));
  const copy = join(scratch, "copy"), sdk = join(scratch, "package");
  const archive = join(scratch, "local package.tgz"), project = join(scratch, "project");
  run("init", copy);
  renameSync(join(copy, "vendor", "tidal-kit"), sdk);
  writeFileSync(join(sdk, "index.js"), "throw Error('Do not import')");
  const pack = () => execFileSync("tar", ["-czf", archive, "package"], { cwd: scratch });
  pack();
  run("init", join(scratch, "palette"), "--typescript", "--local", archive);
  const core = join(sdk, "tidal.wasm"), bytes = readFileSync(core);
  const offset = bytes.indexOf("tidal_theme_preset");
  assert.ok(offset >= 0);
  bytes.write("X", offset);
  writeFileSync(core, bytes);
  pack();
  assert.throws(() => run("init", project, "--local", archive), /tidal_theme_preset/);
  assert.equal(existsSync(project), false);
  run("init", join(scratch, "pixels"), "--pixels", "--local", archive);
  writeFileSync(archive, "not an npm archive");
  assert.throws(() => run("init", project, "--local", archive), /npm archive/);
  assert.equal(existsSync(project), false);
});

test("init catches missing dependencies before writing and never replaces an existing path", () => {
  const scratch = mkdtempSync(join(tmpdir(), "tidal-preflight-"));
  try {
    const project = join(scratch, "fresh app"), source = join(scratch, "local 源");
    const rejects = (args, message) => {
      assert.throws(() => run("init", project, ...args),
        err => err.status === 1 && !err.stdout && message.test(err.stderr));
      assert.equal(existsSync(project), false);
    };
    rejects(["--local", source], /--local.*package directory/);
    mkdirSync(source);
    rejects(["--local", source], /package\.json/);
    writeFileSync(join(source, "package.json"), JSON.stringify({ name: "tidal-kit" }));
    rejects(["--typescript", "--local", source], /index\.js/);

    // Invoke a deliberately incomplete installed copy of the CLI.
    const copy = join(scratch, "installed");
    run("init", copy);
    const sdk = join(copy, "vendor", "tidal-kit");
    rmSync(join(sdk, "tidal.wasm"));
    rejects(["--local", sdk], /tidal\.wasm/);
    assert.throws(() => execFileSync(process.execPath, [join(sdk, "cli.js"), "init", project],
      { stdio: "pipe" }), /tidal\.wasm.*Reinstall/);
    assert.equal(existsSync(project), false);

    assert.throws(() => run("init", join(project, "child")), /parent directory/);
    writeFileSync(project, "keep");
    assert.throws(() => run("init", project), /already exists/);
    assert.equal(readFileSync(project, "utf8"), "keep");
  } finally { rmSync(scratch, { recursive: true, force: true }); }
});

test("offline review preserves original PNGs, excludes logs and refuses to overwrite", () => {
  const scratch = mkdtempSync(join(tmpdir(), "tidal-review-"));
  try {
    const image = join(scratch, "plan & check.png"), log = join(scratch, "data.jsonl");
    const png = "iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAYAAAD0In+KAAAAEUlEQVR4nGPgFlP8z8nJyQAABw0BXVapxQQAAAAASUVORK5CYII=";
    writeFileSync(image, Buffer.from(png, "base64"));
    writeFileSync(log, JSON.stringify({agent:"QA", text:"demo-log-marker"}));
    const out = join(scratch, "preview.html");
    run("review", "--html", out, "--events", log, image);
    const page = readFileSync(out, "utf8");
    assert.ok(page.includes("data:image/png;base64," + png));
    assert.ok(page.includes('data-w="2" data-h="1"'));
    assert.ok(page.includes("plan &amp; check.png"));
    assert.ok(!page.includes("demo-log-marker") && !page.includes(scratch));
    assert.throws(() => run("review", "--html", out, image), /EEXIST/);
    assert.equal(readFileSync(out, "utf8"), page);
    assert.throws(() => run("review", "--html", join(scratch, "bad.html"), log), /PNG/);
    writeFileSync(join(scratch, "--help"), Buffer.from(png, "base64"));
    for (const name of ["review", "session"]) {
      const frame = execFileSync(process.execPath, [cli, name, "--snapshot", "--", "--help"],
        { cwd: scratch, encoding: "utf8", stdio: "pipe" });
      assert.match(frame, /\x1b\[/);
      assert.match(frame, /--help/);
    }
  } finally { rmSync(scratch, { recursive:true, force:true }); }
});

test("TypeScript init vendors the SDK and the runner explains a missing compiler", () => {
  const scratch = mkdtempSync(join(tmpdir(), "tidal-ts-"));
  try {
    const cwd = join(scratch, "typed app 水");
    assert.match(run("--help"), /--typescript/);
    assert.throws(() => run("init", cwd, "--typescript", "--pixels"), /Usage/);
    assert.match(run("init", cwd, "--typescript"), /main\.mts/);
    const json = file => JSON.parse(readFileSync(join(cwd, file), "utf8"));
    assert.deepEqual(json("package.json").dependencies, { "tidal-kit": "file:./vendor/tidal-kit" });
    assert.equal(json("tsconfig.json").compilerOptions.strict, true);
    const main = readFileSync(join(cwd, "main.mts"), "utf8");
    assert.match(main, /: AppOptions/);
    assert.throws(() => run("init", cwd, "--typescript"), /EEXIST/);
    assert.equal(readFileSync(join(cwd, "main.mts"), "utf8"), main);

    assert.match(readFileSync(join(cwd, "README.md"), "utf8"), /main\.mts/);
    linkVendor(cwd);
    const check = (...flags) => execFileSync(process.execPath, [...flags, "run.mjs", "--check"], {
      cwd, env: { ...process.env, PATH: scratch }, stdio: "pipe", encoding: "utf8",
    });
    if (process.features.typescript) check();
    const disable = process.features.typescript ? ["--no-experimental-strip-types"] : [];
    assert.throws(() => check(...disable), err => err.status === 1 && err.stderr.includes("tsc on PATH"));

    // Direct "node run.mjs" lacks the PATH that npm scripts inject.
    // Simulate a local compiler with an error written to stdout.
    const bin = join(cwd, "node_modules", "typescript", "bin");
    mkdirSync(bin, { recursive: true });
    writeFileSync(join(bin, "tsc"), 'console.log("diagnostic from local tsc"); process.exitCode = 2;');
    assert.throws(() => check(...disable),
      err => err.status === 1 && !err.stdout && err.stderr.includes("diagnostic from local tsc"));

    const local = join(scratch, "linked");
    run("init", local, "--typescript", "--local", join(cwd, "vendor", "tidal-kit"));
    const linked = JSON.parse(readFileSync(join(local, "package.json"), "utf8"));
    assert.equal(linked.dependencies["tidal-kit"], "file:../typed app 水/vendor/tidal-kit");
  } finally { rmSync(scratch, { recursive: true, force: true }); }
});

test("the pipeline guide rejects hidden and stale results, including after a rejected paste", () => {
  const recipe = name => readFileSync(new URL(name, import.meta.url), "utf8")
    .split("```js\n").find(block => block.startsWith("import { readFileSync }")).split("\n```")[0];
  const source = recipe("README.md");
  assert.equal(source, recipe("README.ja.md"));
  // Keep the actual file reader, filter and console output. Substitute only
  // the terminal host so edits and clicks can share one exact input batch.
  async function drive(app) {
    const { TestScreen } = await import("tidal-kit/testing");
    const { strict: check } = await import("node:assert");
    const screen = await TestScreen.create({ ...app, width: 24, height: 1 });
    const pick = () => screen.dispatch({ type: "mouse", kind: "press", button: "left", x: 1, y: 1 });
    try {
      await screen.render();
      screen.press("enter");
      check.equal(screen.stopped, false);
      screen.resize(24, 2);
      check.match((await screen.render()).rows[1], /Lagoon/);
      screen.dispatch({ type: "focus", focused: false });
      screen.press("escape");
      screen.press("enter");
      check.equal(screen.stopped, false);
      screen.dispatch({ type: "focus", focused: true });
      screen.paste("partial", true);
      screen.press("left");
      screen.press("enter");
      check.equal(screen.stopped, false);
      check.match((await screen.render()).rows[1], /Input rejected/);
      screen.paste("blue");
      pick();
      screen.press("enter");
      check.equal(screen.stopped, false);
      check.match((await screen.render()).rows[1], /Deep blue/);
      screen.press("x");
      check.match((await screen.render()).rows[1], /No matches/);
      screen.press("backspace");
      pick();
      screen.press("down");
      screen.press("enter");
      check.equal(screen.stopped, false);
      check.match((await screen.render()).rows[1], /Ice blue/);
      screen.resize(24, 1);
      await screen.render();
      screen.press("enter");
      check.equal(screen.stopped, false);
      screen.resize(24, 3);
      await screen.render();
      screen.press("backspace");
      screen.press("down");
      screen.press("enter");
      check.equal(screen.stopped, true);
    } finally { await screen.close(); }
  }
  const program = drive.toString() + "\n" + source.replace("await runApp(", "await drive(");
  const scratch = mkdtempSync(join(tmpdir(), "tidal-pick-"));
  try {
    const file = join(scratch, "items.txt");
    writeFileSync(file, "Lagoon\nDeep blue\nIce blue\n");
    assert.equal(execFileSync(process.execPath, ["--input-type=module", "-e", program, "pick.mjs", file],
      { cwd: new URL(".", import.meta.url), encoding: "utf8", stdio: "pipe" }), "Ice blue\n");
  } finally { rmSync(scratch, { recursive: true, force: true }); }
});

test("generated apps import safely and draw previews at the requested size", async t => {
  const { Tidal } = await import("./index.js");
  const ui = await Tidal.create(1, 1);
  t.after(() => ui.destroy());
  for (const [name, width, height] of [
    ["dashboard", 80, 24], ["pixels", 96, 30], ["agent", 110, 32],
    ["session", 140, 36], ["embed", 112, 22], ["typescript", 40, 10],
  ]) {
    const temp = mkdtempSync(join(tmpdir(), "tidal-preview-"));
    try {
      const cwd = join(temp, name);
      run("init", cwd, ...(name === "dashboard" ? [] : ["--" + name]));
      linkVendor(cwd);
      const entry = name === "typescript" ? "run.mjs" : "main.js";
      // Test the generated entry, including the runner on Node without a compiler.
      const load = [...(name === "typescript" && process.features.typescript ? ["--no-experimental-strip-types"] : []),
        "--input-type=module", "-e", `await import("./${entry}"); console.log("imported");`];
      assert.equal(execFileSync(process.execPath, load, { cwd, stdio: "pipe", encoding: "utf8",
        env: { ...process.env, PATH: temp } }).trim(), "imported");
      if (name === "typescript" && !process.features.typescript) continue;
      const preview = (...args) => execFileSync(process.execPath, [entry, "--preview", ...args.map(String)],
        { cwd, encoding: "utf8", stdio: "pipe" });
      assert.equal(preview(), preview(width, height), name);
      for (const [w, h] of [[1, 1], [31, 8], [256, 128]]) {
        const frame = preview(w, h);
        assert.ok(!frame.includes("\x1b"), name);
        const rows = frame.split("\n");
        assert.equal(rows.length, h, name);
        for (const row of rows) assert.equal(ui.measure(row), w, name);
      }
      if (name === "dashboard") assert.match(preview(80, 24, "package.json"), /package\.json/);
      if (name === "session") assert.equal(preview(80, 24, "--dark", "--preview-max", "400x240").split("\n").length, 24);
      assert.throws(() => preview(40), err => err.status === 1 && !err.stdout && /--preview/.test(err.stderr));
      assert.throws(() => preview(257, 1), err => err.status === 1 && !err.stdout && /--preview/.test(err.stderr));
    } finally { rmSync(temp, { recursive: true, force: true }); }
  }
});
