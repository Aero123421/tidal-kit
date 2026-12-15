// Search the SDK shipped beside this file. No server, package install or build.
import { loadManual } from "./manual/index.mjs";

const usage = `Usage: node tools/help.mjs [mode] [--] [words...]
  --list                Print matching headings with file and line number
  --json                Print the same locations as a JSON array
  --print               Print the best matching Markdown section
  --pick                Read on stderr, press p to send a section to stdout
  --snapshot COLS ROWS  Show the interface as plain text without a terminal

Try en js flow or ja ./tidal dev --fit. Use en or ja to filter by guide language.
To open one section, use just its path.md:headingLine from --list or path.md#fragment.
With a terminal, browse with ↑ ↓, scroll with PgUp/Dn or j k, / to search.
Tab selects links. Enter follows. Left goes back. n/N move between matches.
p prints the section and exits. q quits. Without a terminal, default to --list.`;

async function main(args) {
  if (args[0] === "--help" || args[0] === "-h") return console.log(usage);
  let mode = process.stdout.isTTY && process.stdin.isTTY ? "browse" : "--list";
  if (["--list", "--json", "--print", "--pick", "--snapshot"].includes(args[0])) mode = args.shift();
  const size = mode === "--snapshot" ? [Number(args.shift()), Number(args.shift())] : [];
  if (!size.every(n => Number.isInteger(n) && n > 0 && n <= 8192)) throw Error(usage);
  if (args[0] === "--") args.shift();
  else if (args[0]?.startsWith("-")) throw Error(usage);
  const query = args.join(" ").trim();
  if (Buffer.byteLength(query) > 512 || /[\x00-\x1f\x7f-\x9f]/.test(query))
    throw Error("Use a single line of at most 512 UTF-8 bytes.");

  const manual = loadManual();
  if (!manual.entries.length) throw Error("No guides found. Restore the SDK documentation.");
  if (mode === "--list" || mode === "--json" || mode === "--print") {
    const results = manual.search(query);
    if (!results.length) process.exitCode = 1;
    if (mode === "--json") {
      console.log(JSON.stringify(results.map(({ file, line, title, lang }) => ({ file, line, title, lang }))));
    } else if (results.length) {
      if (mode === "--print") console.log(results[0].text.trimEnd());
      else console.log(results.map(e => e.file + ":" + e.line + "\t" + e.title).join("\n"));
    }
    return;
  }

  const { Tidal, runApp } = await import("../bindings/js/index.js");
  const { reader } = await import("./manual/reader.mjs");
  const app = reader(manual, query);
  if (mode === "--snapshot") {
    const ui = await Tidal.create(...size);
    try {
      app.draw(ui);
      console.log(ui.snapshot());
    } finally { ui.destroy(); }
    return;
  }
  await runApp({ ...app, terminal: mode === "--pick" ? "stderr" : "stdio" });
  if (app.picked) console.log(app.picked.text.trimEnd());
}

process.stdout.on("error", error => {
  if (error.code !== "EPIPE") throw error;
});
main(process.argv.slice(2)).catch(error => {
  console.error("help: " + error.message);
  process.exitCode = 2;
});
