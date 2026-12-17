// Emit only the starter entry. Never copy an existing dist/ tree into an app.
import { spawnSync } from "node:child_process";
import { copyFileSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import * as Module from "node:module";
import { resolve } from "node:path";

const output = process.argv[2];
if (process.features.typescript && Module.stripTypeScriptTypes) {
  const js = Module.stripTypeScriptTypes(readFileSync("main.mts", "utf8"));
  writeFileSync(output, js, { flag: "wx" });
} else {
  const require = Module.createRequire(resolve("package.json"));
  let tsc;
  try { tsc = require.resolve("typescript/bin/tsc"); }
  catch (error) { if (error.code !== "MODULE_NOT_FOUND") throw error; }
  // Only the generated relative directory name reaches tsc.cmd on Windows.
  // An existing dist/main.mjs must never stand in for a failed or skipped emit.
  const dir = mkdtempSync(".tidal-ts-");
  try {
    const result = spawnSync(tsc ? process.execPath : "tsc",
      [...(tsc ? [tsc] : []), "--outDir", dir, "--noEmit", "false", "--noEmitOnError"], {
        shell: !tsc && process.platform === "win32", stdio: ["ignore", 2, 2],
      });
    if (result.error || result.status !== 0) {
      throw Error("Build main.mts with Node 22.18+ or install TypeScript 5.5+ in the project or on PATH.");
    }
    copyFileSync(resolve(dir, "main.mjs"), output);
  } finally {
    rmSync(dir, { recursive: true, force: true });
  }
}
