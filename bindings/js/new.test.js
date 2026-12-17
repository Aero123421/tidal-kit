import test from "node:test";
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { existsSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const cli = fileURLToPath(new URL("./cli.js", import.meta.url));

function workspace(t) {
  const cwd = mkdtempSync(join(tmpdir(), "tidal new "));
  t.after(() => rmSync(cwd, { recursive: true, force: true }));
  const run = (...args) => execFileSync(process.execPath, [cli, ...args], {
    cwd, encoding: "utf8", stdio: "pipe",
    env: { ...process.env, npm_config_cache: join(cwd, ".cache") },
  });
  return { cwd, run };
}

test("new installs only inside the generated project, offline", t => {
  const { cwd, run } = workspace(t);
  const parent = JSON.stringify({ private: true, workspaces: ["app*"], dependencies: { absent: "file:missing" } });
  writeFileSync(join(cwd, "package.json"), parent);
  for (const [language, template, source] of [
    ["js", "dashboard", "starter.js"], ["js", "agent", "agent-starter.js"],
    ["js", "pixels", "pixel-starter.js"], ["js", "session", "session-starter.js"],
    ["js", "embed", "embed-main.js"], ["ts", "palette", "typescript-starter.mts"],
  ]) {
    const name = "app & " + template;
    const args = ["new", language, name];
    if (!["dashboard", "palette"].includes(template)) args.push("--template", template);
    assert.ok(run(...args).includes(language + "/" + template));
    const app = join(cwd, name);
    const entry = language === "ts" ? "main.mts" : "main.js";
    assert.ok(readFileSync(join(app, entry), "utf8").startsWith(readFileSync(new URL(source, import.meta.url), "utf8")));
    assert.ok(existsSync(join(app, "node_modules/tidal-kit/tidal.wasm")));
    assert.throws(() => run(...args), /already exists/);
  }
  assert.equal(readFileSync(join(cwd, "package.json"), "utf8"), parent);
  for (const name of ["package-lock.json", "node_modules"]) assert.ok(!existsSync(join(cwd, name)));
});

test("new validates before writing and distinguishes SDK commands", t => {
  const { cwd, run } = workspace(t);
  assert.match(run("new", "--help"), /dashboard.*pixels.*agent.*session.*embed.*palette/s);
  for (const args of [["js", "app", "--template", "palette"], ["ts", "app", "--template=agent"],
    ["js", "app", "--pixels"], ["js", "app", "extra"], ["rust", "app"]])
    assert.throws(() => run("new", ...args), /Usage|template|Unknown option/);
  assert.ok(!existsSync(join(cwd, "app")));
  for (const command of ["test", "run", "build", "package", "inspect"])
    assert.throws(() => run(command, "app"), /full SDK/);
  assert.throws(() => run("dev", "."), /full SDK/);
});

test("missing npm leaves a complete starter with offline recovery instructions", t => {
  const { cwd } = workspace(t);
  for (const [language, template] of [["js", "dashboard"], ["ts", "palette"]]) {
    assert.throws(() => execFileSync(process.execPath, [cli, "new", language, language, "--template", template],
      { cwd, env: { PATH: cwd, SystemRoot: process.env.SystemRoot }, stdio: "pipe" }), /offline install failed.*\n +npm install --offline/);
    assert.ok(existsSync(join(cwd, language, "vendor/tidal-kit/tidal.wasm")));
  }
});
