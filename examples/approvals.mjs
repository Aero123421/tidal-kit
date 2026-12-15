import { closeSync, createReadStream, fstatSync, openSync } from "node:fs";
import { Socket } from "node:net";
import { spawnSync } from "node:child_process";
import { Tidal, runApp } from "../bindings/js/index.js";
import { Review } from "./approvals/review.mjs";
import { readEvents } from "./approvals/events.mjs";

const help = `Usage: node examples/approvals.mjs [--events FILE|-] [--snapshot COLS ROWS]
Without --events, read the bundled sample. Use - to stream JSONL on stdin.
Interactive mode needs a terminal on stderr and redirected stdout for decisions.
Left/right switch requests. A allows, D denies. Enter confirms, Esc cancels.
Tab switches to session history. Q quits without deciding remaining requests.`;

// runApp owns stdin. In a pipeline, give it the controlling terminal and
// pass the original byte stream unchanged on descriptor 3.
function withKeyboard() {
  let tty;
  try {
    tty = openSync("/dev/tty", "r");
    const child = spawnSync(process.execPath, [process.argv[1], "--pipe"], {stdio:[tty, 1, 2, 0]});
    if (child.error) throw child.error;
    process.exitCode = child.status ?? 1;
  } finally {
    if (tty != null) closeSync(tty);
  }
}

async function main(args) {
  if (args.includes("--help")) return console.log(help);
  let file = new URL("./approvals/sample.jsonl", import.meta.url), size;
  const pipe = args.length === 1 && args[0] === "--pipe";
  if (pipe) args.shift();
  if (args[0] === "--events") {
    args.shift();
    file = args.shift();
    if (!file) throw Error(help);
  }
  if (args[0] === "--snapshot") {
    args.shift();
    size = [Number(args.shift()), Number(args.shift())];
    if (!size.every(n => Number.isInteger(n) && n > 0 && n <= 8192) ||
        size[0]*size[1] > 1048576) throw Error(help);
  }
  if (args.length) throw Error(help);
  if (!size && (!process.stderr.isTTY || process.stdout.isTTY)) throw Error(help);
  if (file === "-" && process.stdin.isTTY) throw Error("Pipe events to stdin");
  if (file === "-" && !size) return withKeyboard();

  function openInput() {
    if (!pipe) return file === "-" ? process.stdin : createReadStream(file);
    if (fstatSync(3).isFile()) return createReadStream(null, {fd:3});
    // A blocked file read would keep the process alive after Q on an open pipe.
    return new Socket({fd:3, readable:true, writable:false});
  }
  const review = new Review();
  if (size) {
    await readEvents(openInput(), review);
    const ui = await Tidal.create(...size);
    try { review.draw(ui); console.log(ui.snapshot()); }
    finally { ui.destroy(); }
    return;
  }

  let redraw = () => {}, failure, input;
  const controller = new AbortController();
  function fail(error) {
    failure ??= error;
    controller.abort();
  }
  process.stdout.on("error", () => {
    // The final write can fail even after terminal teardown.
    process.exitCode = 1;
    fail(Error("Decision output closed"));
  });
  try {
    await runApp({
      terminal:"stderr", focus:true, focusedInput:true, interruptPaste:true, maxRedrawFps:30, signal:controller.signal,
      draw(ui, frame) {
        redraw = frame.redraw;
        if (!input) {
          input = openInput();
          readEvents(input, review, () => redraw()).catch(error => {
            if (input) fail(error);
          });
        }
        review.draw(ui);
      },
      onEvent(event, {stop}) {
        const result = review.handle(event, stop);
        if (result) process.stdout.write(JSON.stringify(result) + "\n");
      },
    });
  } finally {
    input?.destroy();
    input = undefined;
  }
  if (failure) throw failure;
  if (!review.ended || review.pending.length) process.exitCode = 2;
}

main(process.argv.slice(2)).catch(error => {
  console.error("approvals: " + (error.code ?? error.message));
  process.exitCode = 1;
});
