import test from "node:test";
import { strict as assert } from "node:assert";
import { execFileSync } from "node:child_process";
import { fileURLToPath } from "node:url";
import { join } from "node:path";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";

const cli = fileURLToPath(new URL("./cli.js", import.meta.url));
const run = (...args) => execFileSync(process.execPath, [cli, ...args], {
  encoding: "utf8", stdio: ["ignore", "pipe", "pipe"],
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

test("CLI init produces an offline starter and refuses an existing path", () => {
  const scratch = mkdtempSync(join(tmpdir(), "tidal-init-"));
  try {
    const project = join(scratch, "my app");
    run("init", project);
    const main = readFileSync(join(project, "main.js"), "utf8");
    assert.match(main, /await start\(\)/);
    assert.throws(() => run("init", project), /EEXIST/);
    assert.equal(readFileSync(join(project, "main.js"), "utf8"), main);
    assert.ok(readFileSync(join(project, "vendor", "tidal-kit", "tidal.wasm")).byteLength > 0);
  } finally { rmSync(scratch, { recursive: true }); }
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
  } finally { rmSync(scratch, { recursive:true, force:true }); }
});

test("TypeScript init vendors the SDK and the runner explains a missing compiler", () => {
  const scratch = mkdtempSync(join(tmpdir(), "tidal-ts-"));
  try {
    const cwd = join(scratch, "typed app");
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

    // Use the vendored files without invoking npm or reaching the registry.
    mkdirSync(join(cwd, "node_modules"));
    symlinkSync(join(cwd, "vendor", "tidal-kit"), join(cwd, "node_modules", "tidal-kit"), "junction");
    const check = (...flags) => execFileSync(process.execPath, [...flags, "run.mjs", "--check"], {
      cwd, env: { ...process.env, PATH: scratch }, stdio: "pipe", encoding: "utf8",
    });
    if (process.features.typescript) check();
    const disable = process.features.typescript ? ["--no-experimental-strip-types"] : [];
    assert.throws(() => check(...disable), err => err.status === 1 && err.stderr.includes("tsc on PATH"));

    const local = join(scratch, "linked");
    run("init", local, "--typescript", "--local", join(cwd, "vendor", "tidal-kit"));
    const linked = JSON.parse(readFileSync(join(local, "package.json"), "utf8"));
    assert.equal(linked.dependencies["tidal-kit"], "file:../typed app/vendor/tidal-kit");
  } finally { rmSync(scratch, { recursive: true, force: true }); }
});
