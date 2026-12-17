// Exercise npm's actual initializer lookup and dependency resolution without publication.
import test from "node:test";
import assert from "node:assert/strict";
import { execFile } from "node:child_process";
import { createHash } from "node:crypto";
import { createServer } from "node:http";
import { mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";

const run = promisify(execFile);
// In an extracted SDK, serve the exact normalized tarballs without repacking.
const archives = process.env.TIDAL_TEST_ARCHIVES === "1"
  ? fileURLToPath(new URL("../dist/npm/", import.meta.url)) : null;
const bindings = fileURLToPath(new URL("../bindings/", import.meta.url));

test("npm create tidal-kit@latest installs the pinned CLI and creates standalone projects", async t => {
  const root = await mkdtemp(join(tmpdir(), "tidal create "));
  t.after(() => rm(root, { recursive: true, force: true }));
  const routes = new Map();
  const server = createServer((request, response) => {
    const data = routes.get(request.url);
    if (!data) return response.writeHead(404).end();
    response.setHeader("content-type", Buffer.isBuffer(data) ? "application/octet-stream" : "application/json");
    response.end(data);
  });
  await new Promise((ok, fail) => server.once("error", fail).listen(0, "127.0.0.1", ok));
  t.after(() => server.close());
  const registry = `http://127.0.0.1:${server.address().port}`;
  const env = { ...process.env, npm_config_registry: registry, npm_config_pack_destination: root,
    npm_config_cache: join(root, "cache"),
    npm_config_offline: "false", npm_config_yes: "true", npm_config_audit: "false",
    npm_config_fund: "false", npm_config_fetch_retries: "0", npm_config_update_notifier: "false" };
  const npm = (cwd, ...args) => run("npm", args, { env, cwd, shell: process.platform === "win32", timeout: 60000 });

  for (const folder of ["js", "create-tidal-kit"]) {
    const path = join(bindings, folder);
    const pkg = JSON.parse(await readFile(join(path, "package.json")));
    const { name, version } = pkg;
    if (name === "create-tidal-kit") assert.equal(pkg.dependencies["tidal-kit"], version);
    if (!archives) await npm(path, "pack", "--ignore-scripts");
    const archive = `${name}-${version}.tgz`;
    const bytes = await readFile(join(archives ?? root, archive));
    if (archives) {
      const { stdout } = await run("tar", ["-xOf", archive, "package/package.json"], { cwd: archives });
      assert.deepEqual(JSON.parse(stdout), pkg, `SDK manifest mismatch in ${archive}`);
    }
    const url = `/${name}/-/${archive}`;
    routes.set(url, bytes);
    pkg.dist = { tarball: registry + url, integrity: "sha512-" + createHash("sha512").update(bytes).digest("base64") };
    routes.set("/" + name, JSON.stringify({ name, "dist-tags": { latest: version }, versions: { [version]: pkg } }));
  }

  const create = (...args) => npm(root, "create", "tidal-kit@latest", ...args);
  await assert.rejects(create(), /Specify a project directory/);
  await create("viewer");
  const viewer = join(root, "viewer");
  await npm(viewer, "test");
  await writeFile(join(viewer, "main.js"), "custom");
  await assert.rejects(create("viewer"), /already exists/);
  assert.equal(await readFile(join(viewer, "main.js"), "utf8"), "custom");
  await create("picker", "--", "--lang", "ts");
  const picker = join(root, "picker");
  await readFile(join(picker, "main.mts"));
  if (process.features.typescript) await npm(picker, "test");
  await create("notes", "--", "--lang", "js", "--template", "embed");
  await npm(join(root, "notes"), "test");
  await assert.rejects(create("invalid", "--", "--lang", "ts", "--template", "embed"), /Choose a ts template/);
  for (const path of ["invalid", "package.json", "package-lock.json", "node_modules"])
    await assert.rejects(readFile(join(root, path)), { code: "ENOENT" });
});
