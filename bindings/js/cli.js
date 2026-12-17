#!/usr/bin/env node
import { parseArgs } from "node:util";
import { fileURLToPath } from "node:url";
import { mkdir, open, readFile, rmdir, stat, unlink } from "node:fs/promises";
import { resolve, relative, join, dirname, extname, sep } from "node:path";
import { spawn, spawnSync } from "node:child_process";

const root = dirname(fileURLToPath(import.meta.url));
const pkg = JSON.parse(await readFile(join(root, "package.json"), "utf8"));
const initUsage = "tidal init PROJECT [--typescript | --pixels | --agent | --session | --embed] [--local PATH]";
const templates = { js: ["dashboard", "pixels", "agent", "session", "embed"], ts: ["palette"] };
const newUsage = "tidal new js PROJECT [--template NAME]\n  tidal new ts PROJECT [--template palette]";
const sdkHint = "For project test, run, build, package, dev or inspect, use ./tidal from the full SDK or source root (Windows: py -3 tidal).";
const commands = {
  new: newUsage + "\n    Create a starter and install offline",
  doctor: "tidal doctor                         Check Node, TTY, Wasm and text width",
  init: initUsage + "   Create an offline starter",
  inspect: "tidal inspect [COLS ROWS]            Inspect the starter geometry as JSON",
  bench: "tidal bench                          Time in-memory Wasm rendering",
  dev: "tidal dev [FILE]                     Restart a trusted JS app on file changes",
  review: "tidal review [--cells|--kitty|--sixel WxH] [--preview-max WxH] [--max-fps N] [--compare] [--snapshot|--html OUTPUT.html] [--events LOG.jsonl] [--] [IMAGE.png ...]",
  session: "tidal session [--snapshot] [--events LOG.jsonl] [--live-images] [--preview-max WxH] [--max-fps N] [--dark|--light] [--clipboard] [--cells|--kitty|--sixel WxH] [--] [IMAGE.png ...]",
  demo: "tidal demo                           Run the interactive signal lab",
  help: "tidal help [COMMAND]                 Also available as tidal COMMAND --help",
  version: "tidal --version",
};
const usage = `tidal-kit ${pkg.version} (npm CLI)\n  ${Object.values(commands).join("\n  ")}\n${sdkHint}`;

function help(command) {
  if (command === undefined) return console.log(usage);
  if (!Object.hasOwn(commands, command)) throw new Error(usage);
  console.log(commands[command]);
  if (command === "new") {
    for (const [language, names] of Object.entries(templates))
      console.log(`  ${language}: ${names.join(", ")} (default: ${names[0]})`);
    console.log("Use Node.js 20+ and npm. TypeScript needs Node 22.18+ with type stripping or tsc 5.5+.");
  }
  if (["new", "dev", "inspect"].includes(command)) console.log(sdkHint);
  if (command === "session" || command === "review")
    console.log("--snapshot writes one ANSI frame without a terminal. Use -- before filenames that begin with a dash.");
}

function integer(value, fallback) {
  if (value === undefined) return fallback;
  if (!/^[1-9][0-9]*$/.test(value)) throw new TypeError("Expected positive integers for tidal inspect [COLS ROWS]. " + sdkHint);
  return Number(value);
}

const installArgs = ["install", "--offline", "--ignore-scripts", "--no-audit", "--no-fund", "--prefix", ".", "--workspaces=false"];
const install = "npm " + installArgs.join(" ");

// Keep these starter requirements in sync with tools/doctor.py.
// The palette uses designSystem(), which requires the full supportsWorkspace set.
const dashboardExports = ["theme_preset", "hint_bar"];
const paletteExports = [...dashboardExports, "system_style", "system_spacing",
  "workspace_split", "workspace_panel", "workspace_heading", "workspace_row"];

// Check the exact bytes we are about to copy. Never instantiate a module
// from --local, where even its start function is outside the CLI's control.
function checkWasm(name, bytes, starterExports, path = join(root, name)) {
  const pixels = name === "pixel.wasm";
  if (!pixels && name !== "tidal.wasm") return;
  let module;
  try { module = new WebAssembly.Module(bytes); }
  catch { throw new Error(`Invalid WebAssembly file ${path}. Restore the matching package.`); }
  const entries = new Map(WebAssembly.Module.exports(module).map(({ name, kind }) => [name, kind]));
  const prefix = pixels ? "tidal_pixels_" : "tidal_";
  const required = ["version", "create", "destroy", "clear",
    ...(pixels ? ["data", "input"] : ["alloc", "free", "text", "width", "render", ...starterExports])];
  const missing = required.find(fn => entries.get(prefix + fn) !== "function");
  if (missing)
    throw new Error(`Incompatible WebAssembly file ${path}. Missing function ${prefix + missing}. Reinstall the matching tidal-kit package.`);
  if (WebAssembly.Module.imports(module).length || entries.get("memory") !== "memory")
    throw new Error(`Incompatible WebAssembly file ${path}. Restore the matching package.`);
  return module;
}

async function asset(name) {
  const path = join(root, name);
  const bytes = await readFile(path).catch(err => {
    throw new Error(`Cannot read ${path} (${err.code}). Reinstall the complete tidal-kit package.`);
  });
  if (!bytes.length) throw new Error(`Empty ${path}. Reinstall the complete tidal-kit package.`);
  return bytes;
}

// npm pack puts all members under package/. Only read the inventory, the
// manifest and Wasm bytes. Never unpack the archive into the user's tree.
function packageArchive(source) {
  function tar(name) {
    const args = name ? ["-xzOf", source, name] : ["-tzf", source];
    const result = spawnSync("tar", args, { timeout: 10000, maxBuffer: 8 << 20, windowsHide: true });
    if (!name && result.error?.code === "ENOENT") return null;
    if (result.status !== 0)
      throw new Error(`Cannot read ${name ?? "npm archive"} from ${source}. Point --local at a complete tidal-kit package.`);
    return result.stdout;
  }
  const listing = tar();
  if (!listing) return null;
  const names = new Set(listing.toString().split(/\r?\n/));
  const root = names.has("./package/package.json") ? "./package/" : "package/";
  return { has: name => names.has(root + name), read: name => tar(root + name) };
}

async function localDependency(source, target, required, starterExports) {
  const info = await stat(source).catch(err => {
    throw new Error(`Cannot access --local ${source} (${err.code}). Choose a package directory or .tgz.`);
  });
  if (!info.isDirectory() && (!info.isFile() || !info.size || extname(source) !== ".tgz"))
    throw new Error("Expected a local package directory or nonempty .tgz");
  const dependency = "file:" + relative(target, source).split(sep).join("/");
  const archive = info.isFile() ? packageArchive(source) : null;
  if (info.isFile() && !archive) {
    console.warn("tar is unavailable. Check the package with npm test after installing, or pass an unpacked directory to --local.");
    return dependency;
  }
  const read = name => archive ? archive.read(name) : readFile(join(source, name));
  let local;
  try { local = JSON.parse(await read("package.json")); }
  catch { throw new Error(`Expected a readable package.json in ${source}.`); }
  if (local?.name !== pkg.name) throw new Error(`Expected a local tidal-kit package in ${source}.`);
  // Check declared runtime files without importing or executing local code.
  const localFiles = new Set(Array.isArray(local.files) ? local.files : []);
  const declared = pkg.files.filter(f => /\.(js|wasm|d\.ts)$/.test(f) && localFiles.has(f));
  for (const file of new Set(["index.js", "app.js", "tidal.wasm", ...required, ...declared])) {
    const path = archive ? `${file} in ${source}` : join(source, file);
    const found = archive ? archive.has(file) : await stat(path).then(entry => entry.isFile() && entry.size, () => false);
    if (!found)
      throw new Error(`Missing or empty ${path}. Point --local at a complete tidal-kit package.`);
    if (file.endsWith(".wasm")) checkWasm(file, await read(file), starterExports, path);
  }
  return dependency;
}

// Read the whole starter before creating the destination. If a write fails,
// remove only entries we created exclusively, never a pre-existing tree.
async function createProject(target, files, vendored) {
  try { await mkdir(target); }
  catch (err) {
    if (err.code === "EEXIST") throw new Error(`EEXIST: ${target} already exists. Choose a new directory.`);
    if (err.code === "ENOENT") throw new Error(`Create the parent directory first: ${dirname(target)}`);
    throw err;
  }
  const undo = [() => rmdir(target)];
  try {
    if (vendored) {
      for (const dir of [join(target, "vendor"), join(target, "vendor", pkg.name)]) {
        await mkdir(dir);
        undo.push(() => rmdir(dir));
      }
    }
    for (const [name, data] of files) {
      const path = join(target, name);
      const handle = await open(path, "wx", name.endsWith("cli.js") ? 0o755 : 0o666);
      undo.push(() => unlink(path));
      try { await handle.writeFile(data); }
      finally { await handle.close(); }
    }
  } catch (err) {
    for (const remove of undo.reverse()) await remove().catch(() => {});
    throw err;
  }
}

async function newProject(args) {
  const { positionals, values } = parseArgs({ args, allowPositionals: true,
    options: { template: { type: "string" } } });
  const [language, directory] = positionals;
  if (positionals.length !== 2 || !directory || !Object.hasOwn(templates, language))
    throw new Error(`Usage: ${newUsage}\nFor other languages use ./tidal new from the full SDK or source root.`);
  const choices = templates[language];
  const template = values.template ?? choices[0];
  if (!choices.includes(template))
    throw new Error(`Choose a ${language} template from ${choices.join(", ")}.`);
  const target = resolve(directory);
  const options = template === "dashboard" ? [] : [language === "ts" ? "--typescript" : "--" + template];
  await init([target, ...options], true);

  // Windows npm.cmd needs a shell. Only the fixed command enters it, never the path.
  const settings = { cwd: target, stdio: ["ignore", "ignore", "inherit"] };
  const result = process.platform === "win32"
    ? spawnSync(install, { ...settings, shell: true })
    : spawnSync("npm", installArgs, settings);
  if (result.status !== 0)
    throw new Error(`Created ${target}, but offline install failed (${result.error?.code ?? result.signal ?? result.status}). Check npm on PATH and retry in that directory:\n  ${install}`);
  if (language === "ts" && !process.features.typescript)
    console.log("Use TypeScript 5.5+ (local dependency or tsc on PATH) or Node 22.18+ with type stripping.");
  console.log(`Created ${language}/${template} in ${target}\nEdit ${language === "ts" ? "main.mts" : "main.js"}. In that directory run:\n  npm test\n  npm start`);
}

async function init(args, installing = false) {
  const pixels = args[1] === "--pixels";
  const agent = args[1] === "--agent", session = args[1] === "--session";
  const embed = args[1] === "--embed";
  const typescript = args[1] === "--typescript";
  if (pixels || agent || session || embed || typescript) args = [args[0], ...args.slice(2)];
  if (!args[0] || args[0].startsWith("-") ||
      !(args.length === 1 || args.length === 3 && args[1] === "--local" && args[2]))
    throw new Error("Usage: " + initUsage);
  const target = resolve(args[0]);
  const dashboard = !pixels && !agent && !session && !embed && !typescript;
  const files = new Map();
  const starterExports = typescript ? paletteExports : dashboard ? dashboardExports : pixels ? ["hints"] : [];
  const required = dashboard || typescript ? ["testing.js"] : ["pixel.wasm", "pixels.js"];
  if (typescript) required.push("line-editor.js", "index.d.ts", "line-editor.d.ts", "batch.d.ts");
  if (agent || session || embed) required.push("attachments.js");
  if (session || embed) required.push("session.js", "line-editor.js", "captures.js", "transcript.js", "session-wrap.js");
  if (embed) required.push("testing.js");
  const dependency = args[2]
    ? await localDependency(resolve(args[2]), target, required, starterExports)
    : "file:./vendor/tidal-kit";
  if (!args[2]) {
    if (pkg.name !== "tidal-kit" || !Array.isArray(pkg.files) ||
        pkg.files.some(name => typeof name !== "string" || /[\\/]/.test(name) || !name || name === ".."))
      throw new Error("Invalid package.json. Reinstall the complete tidal-kit package.");
    for (const name of ["index.js", "app.js", "tidal.wasm", "pixel.wasm", "cli.js", "starter-preview.js", "abi.js", "input.js", "batch.js",
      "data-grid.js", "diff-view.js", "text-area.js", "picker.js", "tty-output.js", "fit-kitty.js", ...required]) {
      if (!pkg.files.includes(name))
        throw new Error(`Missing ${name} in package.json. Reinstall the complete tidal-kit package.`);
    }
    for (const file of new Set(["package.json", "LICENSE", ...pkg.files])) {
      const bytes = await asset(file);
      if (file.endsWith(".wasm")) checkWasm(file, bytes, starterExports);
      files.set(join("vendor", pkg.name, file), bytes);
    }
  }
  const project = {
    name: "tidal-app", private: true, type: "module",
    scripts: { start: "node main.js", dev: "tidal dev main.js", test: "node main.js --snapshot" },
    dependencies: { [pkg.name]: dependency },
  };
  if (dashboard) {
    project.scripts.test = "node main.js --check && node --test";
    files.set("viewer.test.js", String.raw`import test from "node:test";
import assert from "node:assert/strict";
import { TestScreen } from "tidal-kit/testing";
import { createViewer } from "./main.js";

test("End reaches the final four bytes after closing help and resizing", async t => {
  const data = Buffer.alloc(1024);
  const app = createViewer(data.length, (at, n) => data.subarray(at, at + n));
  const screen = await TestScreen.create({ ...app, width: 80, height: 24 });
  t.after(() => screen.close());
  await screen.render();
  screen.feed(Buffer.from("?"));
  assert.match((await screen.render()).text, /File navigation/);

  screen.feed(Buffer.from("\x1b"));
  screen.timeout(); // A lone Escape closes help.
  await screen.render();
  screen.resize(24, 6);
  await screen.render();
  screen.feed(Buffer.from("\x1b[F")); // End
  assert.match((await screen.render()).text, /› 000003fc/);
});
`);
  }
  files.set("starter-preview.js", await asset("starter-preview.js"));
  if (agent || session || embed) files.set("sources.js", await asset("sources.js"));
  if (session) files.set("session-sample.js", await asset("session-sample.js"));
  if (agent) files.set("review-view.js", await asset("review-view.js"));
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
    files.set("tsconfig.json", JSON.stringify(config, null, 2) + "\n");
    files.set("main.mts", await asset("typescript-starter.mts"));
    files.set("run.mjs", await asset("typescript-run.mjs"));
  } else if (embed) {
    project.scripts.test = "node --test";
    for (const [src, dest] of [["embed-main.js","main.js"], ["embed-app.js","review.js"], ["embed-check.js","review.test.js"]])
      files.set(dest, await asset(src));
  } else {
    const file = session ? "session-starter.js" : agent ? "agent-starter.js" : pixels ? "pixel-starter.js" : "starter.js";
    files.set("main.js", (await asset(file)).toString("utf8") + "\nif (isMain(import.meta)) await start();\n");
  }
  // Record the generated helper modules so a build never has to guess from
  // nearby file names. User assets stay opt-in through tidal package --include.
  project.tidal = {
    files: [...files.keys()].filter(name => !/[\\/]/.test(name)
      && name.endsWith(".js") && !name.endsWith(".test.js") && name !== "main.js"),
  };
  files.set("package.json", JSON.stringify(project, null, 2) + "\n");
  files.set(".gitignore", "node_modules/\ndist/\n" + (args[2] ? "" :
    "!/vendor/\n!/vendor/tidal-kit/\n!/vendor/tidal-kit/tidal.wasm\n!/vendor/tidal-kit/pixel.wasm\n"));
  let guide;
  if (pixels) guide = `# Halo

Press **1**, **2** or **3** to change the rings. **Space** pauses or resumes
the animation. **Q** quits. The animation starts paused when reduced motion is on.

In [main.js](main.js), replace the first color in \`tones\`, \`0x86ecfd\`, with
\`0xeab968\`. Run \`npm test\` to check the 640 × 360 frame, then \`npm start\` to see
the gold rings. Run \`node main.js --frame > halo.ppm\` to save the first frame
without opening a terminal.`;
  if (agent) guide = `# Screenshot review

Start with the sample, or open two PNGs with
\`node main.js before.png after.png\`. Use the left and right arrows to switch
images. At 72 columns or more, **C** compares them side by side. **Z** zooms
and **Q** quits.

In [main.js](main.js), change \`Sample sheet\` to \`Print proof\`. Run \`npm test\`
to see the new filename in the header. Passing a PNG uses its filename instead.`;
  if (session) guide = `# Session replay

Press **/** to find text, **Enter** on a tool entry to fold it, and **End**
to follow new entries. **Q** exits when the search field is closed.

In [session-sample.js](session-sample.js), change \`src/Gallery.css\` to
\`src/Print.css\`. Run \`npm test\` and look for the new path above the patch.
To replay a local log instead, run \`node main.js --events run.jsonl\` with
one JSON object per line, such as \`{"agent":"Tests","text":"3 passed"}\`.`;
  if (embed) guide = `# Screenshot notes

Run \`node main.js proof.png\` with a local PNG. Press **:** to write a note,
**Enter** to keep it and **q** to finish. The app prints up to 512 recent
notes as JSON lines. A note attached to a screenshot carries its SHA-256.

In [review.test.js](review.test.js), replace both occurrences of
\`位置を確認\` with \`Check margin\`. Keep the final \`q\` in the expected text.
Run \`npm test\` to verify that a newer image does not take the note.
[review.js](review.js) tracks the target. Replace \`onNote\` in
[main.js](main.js) to store the result in your app.`;
  if (typescript) guide = `# Color picker

Edit main.mts to change the palette. Type to filter, use the arrows, then Enter to print a color or Esc to cancel. Update the sample checks in run.mjs when changing the colors.

Try blue at 24 columns by 4 rows. Press Down to switch from 1/2 to 2/2. Enter prints #96e4ff. For a light theme, pass "paper" as the second argument to createPicker in run.mjs.

Use Node 22.18+ with type stripping or install TypeScript 5.5+ in this project or on PATH. With tsc available, run npm run typecheck or npm run build.`;
  if (dashboard) guide = `# File viewer

The viewer opens main.js by default. Pass a local file with node main.js FILE. Use the arrows, wheel or a click to select a row, ? for help and q to quit.

The viewer reads visible rows on demand from regular files up to 4 GiB. At 24 columns by 6 rows, press Home and then Down. Widen the terminal to 80 columns, then return to 24. The same byte is back at the start of the selected row. For a light background add preset: "paper" beside name: basename(path) in main.js.

Run node main.js --snapshot for JSON render statistics. The checkViewer test uses an in-memory source so it can check a million rows without a large file.

## Test keyboard input

Run \`npm test\` to check both the million-row data source and keyboard behavior.
Run \`node --test viewer.test.js\` for the keyboard test alone.
[viewer.test.js](viewer.test.js) imports \`createViewer\` from [main.js](main.js), opens
help, sends Escape, resizes the screen and sends End. At four bytes per row,
the last row of the 1,024-byte sample starts at hexadecimal offset \`000003fc\`.
Try changing the sample to 512 bytes and the expected offset to \`000001fc\`.`;
  files.set("README.md", `${guide}

## Run offline

Use Node.js 20+ and npm. Run these commands from this directory.

~~~sh
${install}
npm test
npm start
~~~

Tests run without a terminal. Start the app in an interactive terminal.
${args[2] ? "Keep the local dependency referenced by package.json available." : "Keep vendor/tidal-kit with the project for offline installs."}
`);
  await createProject(target, files, !args[2]);
  if (installing) return;
  if (typescript) console.log("Edit main.mts. Use Node 22.18+ or TypeScript 5.5+ (local dependency or tsc on PATH).");
  console.log(`Created a new project. In its directory run:\n  ${install}\n  npm test\n  npm start`);
}

async function dev(file = "main.js") {
  const entry = resolve(file);
  if (!(await stat(entry)).isFile()) throw new Error("Expected an application file. " + sdkHint);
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
  // Only a standalone help request bypasses validation. Keep arguments
  // after an option terminator literal, including a file named --help.
  if (args.length === 1 && (args[0] === "--help" || args[0] === "-h")) return help(command);
  if ((command === "init" || command === "dev") && args[0] === "--") {
    if (args.length !== 2 || !args[1]) throw new Error("Usage: " + commands[command]);
    args = [resolve(args[1])];
  }
  switch (command) {
    case undefined: case "help": case "-h": case "--help":
      if (args.length > 1) throw new Error(usage);
      return help(args[0]);
    case "version": case "-v": case "--version":
      if (args.length) throw new Error(usage);
      return console.log(pkg.version);
    case "new": return newProject(args);
    case "init": return init(args);
    case "test": case "run": case "build": case "package":
      throw new Error(`This is the npm CLI. ${sdkHint}\nInside a generated app use npm test or npm start.`);
    case "session": return (await import("./session-starter.js")).start(args);
    case "review": return (await import("./agent-starter.js")).start(args);
    case "demo":
      if (args.length) throw new Error("Usage: tidal demo");
      return import("./demo.js");
    case "dev":
      if (args.length > 1 || args[0]?.startsWith("-")) throw new Error("Usage: tidal dev [FILE]");
      return dev(args[0]);
    case "inspect": case "doctor": case "bench": break;
    default: throw new Error(usage);
  }
  const w = integer(args[0], 120), h = integer(args[1], 40);
  if (command !== "inspect" && args.length || args.length > 2) throw new Error(usage);
  const [core, pixel] = command === "doctor"
    ? await Promise.all(["tidal.wasm", "pixel.wasm"].map(async name => checkWasm(name, await asset(name), dashboardExports)))
    : [];
  const { Tidal } = await import("./index.js");
  const ui = await Tidal.create(w, h, core);
  try {
    const { stdin, stdout } = process;
    let pixels = false;
    if (command === "doctor") {
      const { PixelSurface } = await import("./pixels.js");
      const sample = await PixelSurface.create(1, 1, pixel);
      try { pixels = sample.clear(0xff0000).rgb()[0] === 255; }
      finally { sample.destroy(); }
    }
    function geometry(createViewer, bytes) {
      const app = createViewer(bytes.length, (at, n) => bytes.subarray(at, at + n));
      return ui.inspect(app.tree(w, h, ui));
    }
    const response = command === "doctor" ? {
      version: pkg.version, node: process.version, platform: process.platform, arch: process.arch,
      interactive: !!(stdin.isTTY && stdout.isTTY), columns: stdout.columns ?? null, rows: stdout.rows ?? null,
      colorDepth: stdout.getColorDepth?.() ?? null, wasm: true, pixels, japaneseWidth: ui.measure("大阪"),
      unchangedFrame: (ui.render(), ui.render().length),
    } : command === "bench" ? bench(ui) : geometry((await import("./starter.js")).createViewer, await asset("starter.js"));
    console.log(JSON.stringify(response, null, 2));
  } finally { ui.destroy(); }
}

try { await main(process.argv.slice(2)); }
catch (err) {
  console.error("tidal: " + String(err.message ?? err).replace(/[\x00-\x09\x0b-\x1f\x7f-\x9f]/g, "�"));
  process.exitCode = 1;
}
