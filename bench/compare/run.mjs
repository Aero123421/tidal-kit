// Optional, isolated comparator. See docs/COMPARISON.md before installing.
import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { cpus, release, availableParallelism } from "node:os";
import { resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { columns, rows, frameCount } from "./fixture.mjs";

const args = process.argv.slice(2);
const check = args[0] === "--check";
if (check) args.shift();
if (args.length > 1) throw new Error("Usage: node run.mjs [--check] [trusted Tidal root]");
const local = path => new URL(path, import.meta.url);
const root = args.length ? resolve(args[0]) : fileURLToPath(local("../../"));
const json = path => JSON.parse(readFileSync(path, "utf8"));
const hash = path => createHash("sha256").update(readFileSync(path)).digest("hex");
const spec = json(local("package.json"));
const opentui = json(new URL("package.json", import.meta.resolve("@opentui/core"))).version;
assert.equal(opentui, spec.dependencies["@opentui/core"]);
assert.equal(process.versions.node, spec.engines.node);
const names = ["scroll/paint", "scroll/capture", "update/paint", "update/capture"];
const pairs = check ? 1 : 8, warmup = check ? 0 : 6, measured = check ? 1 : 12;
const engines = ["tidal", "opentui"];
const trials = [], digests = {};
for (let i = 0; i < pairs; i++) {
  // Both engines see the same case order in each pair. Each case goes first
  // twice across eight pairs, once with each engine leading.
  const rotation = Math.floor(i / 2);
  const order = [...names.slice(rotation), ...names.slice(0, rotation)];
  for (const engine of i % 2 ? engines.toReversed() : engines) {
    const trial = JSON.parse(execFileSync(process.execPath, [
      "--experimental-ffi", fileURLToPath(local("trial.mjs")), engine, root,
      JSON.stringify(order), String(warmup), String(measured),
    ], { encoding: "utf8", timeout: 60_000, stdio: ["ignore", "pipe", "inherit"] }));
    for (const name of names) {
      const workload = name.split("/")[0];
      const result = trial.results[name];
      digests[workload] ??= result.sha256;
      assert.equal(result.sha256, digests[workload]);
      delete result.sha256;
      result.wallUs = +result.wallUs.toFixed(4);
      result.cpuUs = +result.cpuUs.toFixed(4);
    }
    trials.push(trial);
  }
}
if (check) {
  console.log("Matched all expected text grids. SHA-256 by workload", digests);
  process.exit(0);
}

function stats(values) {
  const sorted = values.toSorted((a, b) => a - b);
  const mid = sorted.length / 2;
  return { min: sorted[0], median: +((sorted[mid - 1] + sorted[mid]) / 2).toFixed(4),
    max: sorted.at(-1) };
}
const summary = {};
for (const name of names) {
  summary[name] = {};
  for (const engine of engines) {
    const results = trials.filter(t => t.engine === engine).map(t => t.results[name]);
    const wallUs = stats(results.map(r => r.wallUs));
    const cpuUs = stats(results.map(r => r.cpuUs));
    summary[name][engine] = { wallUs, cpuUs };
    console.error(name, engine, wallUs.median, "us/frame median", [wallUs.min, wallUs.max]);
  }
}
console.log(JSON.stringify({
  task: "Immediate-mode JS cell buffers, mean microseconds per frame within each trial",
  platform: { os: process.platform, release: release(), arch: process.arch,
    cpu: cpus()[0].model, availableParallelism: availableParallelism(), node: process.version,
    v8: process.versions.v8, flags: ["--experimental-ffi"] },
  versions: { tidal: json(root + "/bindings/js/package.json").version, opentui },
  sha256: { wasm: hash(root + "/bindings/js/tidal.wasm"), js: hash(root + "/bindings/js/index.js"),
    lock: hash(local("package-lock.json")), runner: hash(local("run.mjs")),
    trial: hash(local("trial.mjs")), fixture: hash(local("fixture.mjs")), textGrids: digests },
  settings: { columns, rows, framesPerPass: frameCount, pairs, warmupPasses: warmup, measuredPasses: measured },
  summary, trials,
}, null, 2));
