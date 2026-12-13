#!/usr/bin/env node
import { fileURLToPath } from "node:url";
import { mkdir, readFile, stat, writeFile, copyFile } from "node:fs/promises";
import { constants } from "node:fs";
import { resolve, relative, join, dirname, extname, sep } from "node:path";
import { spawn } from "node:child_process";
import { Tidal } from "./index.js";
import { dashboard } from "./starter.js";

const root = dirname(fileURLToPath(import.meta.url));
const pkg = JSON.parse(await readFile(join(root, "package.json"), "utf8"));
const initUsage = "tidal init PROJECT [--typescript | --pixels | --agent | --session | --embed] [--local PATH]";
const usage = `tidal-kit ${pkg.version}
  tidal doctor                         Check Node, TTY, Wasm and text width
  ${initUsage}   Create an offline starter
  tidal inspect [COLS ROWS]             Inspect the starter geometry as JSON
  tidal bench                           Time in-memory Wasm rendering
  tidal dev [FILE]                      Restart a trusted JS app on file changes
  tidal review [--cells|--kitty|--sixel WxH] [--compare] [--html OUTPUT.html] [--events LOG.jsonl] [IMAGE.png ...]
  tidal session [--events LOG.jsonl] [--live-images] [--preview-max WxH] [--max-fps N] [--dark|--light] [--clipboard] [--cells|--kitty|--sixel WxH] [IMAGE.png ...]
  tidal demo                            Run the interactive signal lab
  tidal --version`;

function integer(value, fallback) {
  if (value === undefined) return fallback;
  if (!/^[1-9][0-9]*$/.test(value)) throw new TypeError("Expected positive integers");
  return Number(value);
}
async function init(args) {
  const pixels = args[1] === "--pixels";
  const agent = args[1] === "--agent", session = args[1] === "--session";
  const embed = args[1] === "--embed";
  const typescript = args[1] === "--typescript";
  if (pixels || agent || session || embed || typescript) args = [args[0], ...args.slice(2)];
  if (!args[0] || args[0].startsWith("--") ||
      !(args.length === 1 || args.length === 3 && args[1] === "--local" && args[2]))
    throw new Error("Usage: " + initUsage);
  const target = resolve(args[0]);
  let dependency = "file:./vendor/tidal-kit";
  if (args[2]) {
    const source = resolve(args[2]);
    const info = await stat(source);
    if (info.isDirectory()) {
      const json = JSON.parse(await readFile(join(source, "package.json"), "utf8"));
      if (json.name !== pkg.name) throw new Error("Expected a local tidal-kit package");
    } else if (!info.isFile() || extname(source) !== ".tgz")
      throw new Error("Expected a local package directory or .tgz");
    dependency = "file:" + relative(target, source).split(sep).join("/");
  }
  // Nothing in an existing project is replaced. No install or app execution.
  await mkdir(target);
  if (!args[2]) {
    const vendor = join(target, "vendor", pkg.name);
    await mkdir(join(target, "vendor"));
    await mkdir(vendor);
    for (const f of [...new Set(["package.json", "LICENSE", ...pkg.files])])
      await copyFile(join(root, f), join(vendor, f), constants.COPYFILE_EXCL);
  }
  const project = {
    name: "tidal-app", private: true, type: "module",
    scripts: { start: "node main.js", dev: "tidal dev main.js", test: "node main.js --snapshot" },
    dependencies: { [pkg.name]: dependency },
  };
  if (agent || session || embed) await copyFile(join(root, "sources.js"), join(target, "sources.js"), constants.COPYFILE_EXCL);
  if (session) await copyFile(join(root, "session-sample.js"), join(target, "session-sample.js"), constants.COPYFILE_EXCL);
  if (agent) await copyFile(join(root, "review-view.js"), join(target, "review-view.js"), constants.COPYFILE_EXCL);
  if (typescript) {
    project.scripts = {
      start: "node run.mjs", test: "node run.mjs --check",
      typecheck: "tsc --noEmit", build: "tsc",
    };
    const config = {
      compilerOptions: {
        target: "ES2022", module: "NodeNext", lib: ["ES2022"], types: [],
        strict: true, exactOptionalPropertyTypes: true, noUncheckedIndexedAccess: true,
        verbatimModuleSyntax: true, noEmitOnError: true, outDir: "dist",
      },
      include: ["main.mts"],
    };
    await writeFile(join(target, "tsconfig.json"), JSON.stringify(config, null, 2) + "\n", { flag: "wx" });
    await copyFile(join(root, "typescript-starter.mts"), join(target, "main.mts"), constants.COPYFILE_EXCL);
    await copyFile(join(root, "typescript-run.mjs"), join(target, "run.mjs"), constants.COPYFILE_EXCL);
  } else if (embed) {
    project.scripts.test = "node --test review.test.js";
    for (const [src, dest] of [["embed-main.js","main.js"], ["embed-app.js","review.js"], ["embed-check.js","review.test.js"]])
      await copyFile(join(root, src), join(target, dest), constants.COPYFILE_EXCL);
  } else {
    const starter = await readFile(join(root, session ? "session-starter.js" : agent ? "agent-starter.js" : pixels ? "pixel-starter.js" : "starter.js"), "utf8");
    await writeFile(join(target, "main.js"), starter + "\nawait start();\n", { flag: "wx" });
  }
  await writeFile(join(target, "package.json"), JSON.stringify(project, null, 2) + "\n", { flag: "wx" });
  if (typescript) console.log("Edit main.mts. Use Node 22.18+ or TypeScript 5.5+ (tsc on PATH).");
  console.log("Created a new project. In its directory run:\n  npm install --offline --ignore-scripts --no-audit --no-fund\n  npm test\n  npm start");
}

async function dev(file = "main.js") {
  const entry = resolve(file);
  if (!(await stat(entry)).isFile()) throw new Error("Expected an application file");
  const task = spawn(process.execPath, ["--watch", "--watch-preserve-output", "--", entry], { stdio: "inherit" });
  const stop = () => task.kill("SIGTERM");
  for (const s of ["SIGINT", "SIGTERM", "SIGHUP"]) process.on(s, stop);
  try {
    const code = await new Promise((ok, fail) => {
      task.once("exit", n => ok(n ?? 1));
      task.once("error", fail);
    });
    process.exitCode = code;
  } finally {
    for (const s of ["SIGINT", "SIGTERM", "SIGHUP"]) process.off(s, stop);
  }
}

function bench(ui) {
  const sample = (change, n) => {
    const runs = [];
    let bytes = 0;
    for (let trial = 0; trial < 10; trial++) {
      bytes = 0;
      const start = performance.now();
      for (let i = 0; i < n; i++) {
        change(i);
        bytes += ui.render().byteLength;
      }
      if (trial) runs.push(1000 * (performance.now() - start) / n);
    }
    return { medianMicroseconds: +runs.sort((a, b) => a - b)[4].toFixed(3), bytesPerFrame: bytes / n };
  };
  ui.clear(); ui.render();
  return {
    workload: "Node + Wasm 120x40 RGB, 9 batches after warm-up, no terminal I/O",
    idle: sample(() => {}, 20000),
    oneCell: sample(i => ui.text(0, 0, i % 2 ? "A" : "B"), 5000),
    full: sample(i => ui.fill(0, 0, 120, 40, i % 2 ? "A" : "B"), 100),
  };
}

async function main([command, ...args]) {
  switch (command) {
    case undefined: case "-h": case "--help": console.log(usage); return;
    case "version": case "-v": case "--version": console.log(pkg.version); return;
    case "init": return init(args);
    case "session": return (await import("./session-starter.js")).start(args);
    case "review": return (await import("./agent-starter.js")).start(args);
    case "demo": return import("./demo.js");
    case "dev": return dev(args[0]);
    case "inspect": case "doctor": case "bench": break;
    default: throw new Error(usage);
  }
  const w = integer(args[0], 120), h = integer(args[1], 40);
  if (command !== "inspect" && args.length || args.length > 2) throw new Error(usage);
  const ui = await Tidal.create(w, h);
  try {
    const { stdin, stdout } = process;
    let pixels = false;
    if (command === "doctor") {
      const { PixelSurface } = await import("./pixels.js");
      const sample = await PixelSurface.create(1, 1);
      try { pixels = sample.clear(0xff0000).rgb()[0] === 255; }
      finally { sample.destroy(); }
    }
    const response = command === "doctor" ? {
      version: pkg.version, node: process.version, platform: process.platform, arch: process.arch,
      interactive: !!(stdin.isTTY && stdout.isTTY), columns: stdout.columns ?? null, rows: stdout.rows ?? null,
      colorDepth: stdout.getColorDepth?.() ?? null, wasm: true, pixels, japaneseWidth: ui.measure("大阪"),
      unchangedFrame: (ui.render(), ui.render().length),
    } : command === "bench" ? bench(ui) : ui.inspect(dashboard(w, h));
    console.log(JSON.stringify(response, null, 2));
  } finally { ui.destroy(); }
}

try { await main(process.argv.slice(2)); }
catch (err) {
  console.error("tidal: " + String(err.message ?? err).replace(/[\x00-\x09\x0b-\x1f\x7f-\x9f]/g, "�"));
  process.exitCode = 1;
}
