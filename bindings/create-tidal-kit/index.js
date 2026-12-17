#!/usr/bin/env node
import { spawnSync } from "node:child_process";
import { createRequire } from "node:module";
import { dirname, resolve } from "node:path";
import { createInterface } from "node:readline/promises";
import { parseArgs } from "node:util";

const usage = `npm create tidal-kit@latest [my-app] -- [--lang js|ts] [--template NAME] [--yes]
  js   dashboard (file viewer), pixels, agent, session, embed
  ts   palette (color picker)
Without flags, choose a starter in the terminal. --yes accepts defaults.`;

async function main() {
  const { positionals, values } = parseArgs({
    allowPositionals: true,
    options: {
      lang: { type: "string" }, template: { type: "string" },
      yes: { type: "boolean", short: "y" }, help: { type: "boolean", short: "h" },
    },
  });
  if (values.help) return console.log(usage);
  if (positionals.length > 1 || positionals[0] === "" || values.template === "") throw new Error(usage);
  let [directory] = positionals;
  let { lang, template } = values;
  if (lang !== undefined && !["js", "ts"].includes(lang)) throw new Error(usage);
  if (template !== undefined) lang ??= template === "palette" ? "ts" : "js";

  if (process.stdin.isTTY && process.stdout.isTTY && !values.yes && (!directory || !lang)) {
    const input = createInterface({ input: process.stdin, output: process.stdout });
    const cancel = new AbortController();
    input.on("SIGINT", () => cancel.abort());
    input.on("close", () => cancel.abort());
    const ask = async prompt => (await input.question(prompt, { signal: cancel.signal })).trim();
    try {
      directory ??= (await ask("Project directory (my-app): ")) || "my-app";
      if (!lang) {
        do {
          lang = (await ask("Language: js (JavaScript) or ts (TypeScript) [js]: ")).toLowerCase() || "js";
        } while (lang !== "js" && lang !== "ts");
        if (lang === "js") {
          console.log("dashboard  File viewer\npixels     Animated rings\nagent      Screenshot review\nsession    Log replay\nembed      Screenshot notes");
          template = (await ask("Template [dashboard]: ")) || "dashboard";
        }
      }
    } finally {
      input.close();
    }
  }
  if (values.yes) directory ??= "my-app";
  if (!directory) throw new Error("Specify a project directory.\n" + usage);

  // Resolve our pinned dependency even when another tidal is on PATH.
  const require = createRequire(import.meta.url);
  const manifest = require.resolve("tidal-kit/package.json");
  const cli = resolve(dirname(manifest), require(manifest).bin.tidal);
  const args = [cli, "new", lang ?? "js", resolve(directory)];
  if (template) args.push("--template", template);
  const result = spawnSync(process.execPath, args, { stdio: "inherit" });
  if (result.error) throw result.error;
  process.exitCode = result.status ?? 1;
}

try { await main(); }
catch (error) {
  if (error.name === "AbortError") process.exitCode = 130;
  else {
    console.error("create-tidal-kit: " + error.message);
    process.exitCode = 1;
  }
}
