// A daily wall-clock interval picker. It never changes notification settings.
import { Tidal, runApp } from "../bindings/js/index.js";
import { quietHours } from "./quiet-hours/picker.mjs";

const help = `Usage: node examples/quiet-hours.mjs [--start HH:MM] [--end HH:MM]
       [--images=auto|cells|kitty|sixel:WIDTHxHEIGHT]
       [--snapshot COLS ROWS | --svg COLS ROWS]

Print one JSON interval on Enter, or nothing on cancellation. Defaults to
22:30 through 07:15. The interval may cross midnight. SIXEL needs measured
cell dimensions in pixels. Export cells without a terminal with --snapshot
for plain text or --svg for a standalone image on stdout.

Tab selects the other field. Type four digits or drag either handle.
Paste one time or a pair such as 21:45-06:30 to replace both times.
Left/Right adjust by five minutes, Shift by one, Up/Down by an hour.
Space inverts the interval. r resets. Esc cancels an edit or exits.`;

async function main(args) {
  const options = { images: "auto" };
  let snapshot, format;
  while (args.length) {
    const arg = args.shift();
    if (arg === "--help" || arg === "-h") return console.log(help);
    if (arg === "--snapshot" || arg === "--svg") {
      if (format) throw Error(help);
      format = arg;
      const dims = [args.shift(), args.shift()];
      if (!dims.every(n => /^[0-9]+$/.test(n))) throw Error(help);
      snapshot = dims.map(Number);
      if (!snapshot.every(n => n >= 1 && n <= 8192) || snapshot[0] * snapshot[1] > 1_048_576) throw Error(help);
    } else if (arg === "--start" || arg === "--end") {
      if (!args.length) throw Error(help);
      options[arg.slice(2)] = args.shift();
    } else if (/^--images=(auto|cells|kitty|sixel:\d{1,3}x\d{1,3})$/.test(arg)) {
      options.images = arg.slice(9);
    } else throw Error(help);
  }
  let { images } = options;
  let pointer = { mousePixels: "auto" };
  if (images.startsWith("sixel:")) {
    const [width, height] = images.slice(6).split("x").map(Number);
    if (width < 1 || height < 1 || width > 256 || height > 256) throw Error(help);
    images = "sixel";
    pointer = { sixelCell: { width, height } };
  }

  const app = await quietHours(options);
  try {
    if (snapshot) {
      const ui = await Tidal.create(...snapshot);
      try {
        app.draw(ui);
        if (format === "--svg") process.stdout.write(ui.snapshotSvg({ vectorDots: true }));
        else console.log(ui.snapshot());
      } finally { ui.destroy(); }
    } else {
      const terminal = process.stdout.isTTY ? "stdio" : "stderr";
      await runApp({ ...app, terminal, images, ...pointer });
      if (app.accepted) console.log(JSON.stringify(app.accepted));
    }
  } finally { app.destroy(); }
}

main(process.argv.slice(2)).catch(error => {
  console.error("quiet-hours: " + error.message);
  process.exitCode = 1;
});
