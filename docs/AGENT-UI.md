# Build a code review session in Node.js

Use Tidal Kit to follow a coding agent’s progress, inspect a patch and annotate a screenshot. The agent runs in your application. It decides which tools may run, which events to show and where to save notes. The examples below run locally with Node.js 20+ and need no model credentials.

To send explicit allow or deny decisions back to a producer, use the [streaming approval example](APPROVALS.md).

## Try the viewer

From a checkout or the full SDK, run the [sample session](../examples/session.mjs) in a terminal.

```sh
node examples/session.mjs --cells
```

Use **↑ / ↓** to pause following and select a record. Press **Enter** to expand a tool result, **/** to search, **n / p** to move between matches and **End** to resume following. **Z** enlarges the image pane. **:** opens a local note. Press **Esc** to cancel editing and **q** to exit.

For an existing ESM project, copy `tidal-kit-2.0.0.tgz` from `dist/npm/` in the [2.0.0 SDK ZIP](https://github.com/Aero123421/tidal-kit/releases/tag/v2.0.0). A source checkout can produce the same package format with `npm pack --ignore-scripts` from `bindings/js`. In your project, install the tarball and render a single ANSI frame without opening a terminal.

```sh
npm install --offline --ignore-scripts --no-audit --no-fund ./tidal-kit-2.0.0.tgz
npx --no-install tidal session --snapshot
```

## Connect an existing producer

If your agent already writes a log, append one UTF-8 JSON object per line to `run.jsonl`. End each line with LF. Write `desktop.png` completely before appending its record.

```jsonl
{"id":"test","agent":"Tests","kind":"tool","title":"Layout","text":"Running","state":"running"}
{"agent":"Editor","kind":"diff","title":"panel.css","text":"@@ -1 +1 @@\n-gap: 8px;\n+gap: 12px;"}
{"id":"test","delta":"\n4 passed","state":"done"}
{"agent":"Browser","text":"Check the space between controls.","image":1}
```

```sh
npx --no-install tidal session --events run.jsonl --cells desktop.png
```

A stable `id` updates one entry even when other tools report in between. Use `delta` to append or `text` to replace. Keep the final `state` on that ID. Image numbers select one of up to 12 paths supplied by the host. The [CLI reader](../bindings/js/session-starter.js) ignores log-supplied image keys.

For review history, retain the originals and include `imageSHA256` to verify each capture. When another capture still holds the same verified PNG, the worker checks the new bytes and can [reuse the thumbnail](SESSION-PERFORMANCE.md#repeated-screenshots) without merging history entries. A digest cannot restore overwritten bytes. Use `--live-images` only for monitoring because older entries then show the latest slot and skip digest verification. See [preview sizing](SESSION-PERFORMANCE.md) for slow links.

### Start another run

**Use a new log for each run.** If a viewer must keep watching the same path, write the new file separately and rename it over the old one. On a detected restart, `tidal session` clears the transcript and capture references and reads complete lines from the last 4 MiB. The separate `tidal review` viewer keeps earlier activity in its rolling list.

The v2.0.0 reader detects file replacement by inode or a size below its read position. Truncating and refilling the same file between polls can leave an old result visible. In this checkout the reader also compares up to 1 KiB just before that position, even when the size is unchanged. If those bytes differ, it restarts. Earlier edits that leave the checked bytes unchanged can still go unnoticed.

Session takes up to 64 KiB of new data per poll. It waits for LF before accepting a record, including when a UTF-8 character or CRLF spans two polls. When a long partial line finishes, the reader verifies the rest of its saved prefix before joining the pieces. Session skips invalid records and lines over 128 KiB and shows the skipped count.

## Stream events inside your CLI

Save this as `agent.mjs` and run `node agent.mjs`. The timer simulates a test runner. Replace `produce` with your cancellable event source. The UI stays open after the result arrives so you can inspect it.

```js
import { setTimeout as delay } from "node:timers/promises";
import { runApp } from "tidal-kit";
import { SessionView, Transcript } from "tidal-kit/session";

const log = new Transcript();
const view = new SessionView(log, {
  title: "Patch review",
  onSubmit(text) { log.push({ agent: "You", kind: "note", text }); },
});
const controller = new AbortController();
let redraw = () => {};
function update(record) {
  log.push(record);
  redraw();
}

async function produce(signal) {
  update({ id: "tests", agent: "Tests", kind: "tool", title: "Layout",
           state: "running", text: "Checking spacing" });
  await delay(800, undefined, { signal });
  update({ id: "tests", delta: "\n4 passed", state: "done" });
}

const work = produce(controller.signal).catch(error => {
  if (error.name !== "AbortError")
    update({ id: "tests", state: "error", text: "Test runner failed" });
});
try {
  await runApp({
    signal: controller.signal, maxRedrawFps: 30,
    draw(ui, frame) {
      redraw = frame.redraw;
      view.draw(ui);
    },
    onEvent(event, { stop }) {
      if (view.handle(event)) return;
      if (event.type === "key" && event.text === "q") stop();
    },
  });
} finally {
  controller.abort();
  await work;
}
```

Keep `draw` and `onEvent` synchronous. Call `redraw()` after external updates. Dispatch to the editor first so a typed **q** stays in the note. An external shutdown can call `controller.abort()` to stop both the session and any producer that honors the signal. On **q** or Ctrl+C the `finally` block cancels outstanding work. Close your own subscriptions and child processes there too.

## Attach notes to the exact screenshot

From the installed project, generate the review starter in a new directory. Use the same `desktop.png` as above.

```sh
npx --no-install tidal init notebook --embed
cd notebook
npm install --offline --ignore-scripts --no-audit --no-fund
npm test
npm start -- ../desktop.png
```

[review.js](../bindings/js/embed-app.js) reserves a capture, loads the PNG and passes its identity to the transcript. Type **:** and a note, then press **Enter**. The [host](../bindings/js/embed-main.js) prints up to 512 notes as JSON lines after exit. Replace `onNote` before collecting sensitive content. The [headless test](../bindings/js/embed-check.js) checks the capture digest, typing, resizing and an unchanged frame.

## Before shipping

- **Keep a durable event log.** [Transcript](../bindings/js/session.d.ts) defaults to 4,096 entries, 4 MiB of UTF-8 data including metadata and 64 KiB per body. Older entries can be evicted. Long streams can lose their prefix. Check `evicted` and `omittedBytes`.
- **Support plain output.** Branch before `runApp` when input or output is redirected. Offer a line-oriented text or JSON mode for screen readers and scripts. `NO_COLOR=1` removes color but retains cursor movement. Test keyboard-only use at 34 × 9 cells and above. The side preview hides below 100 columns. Include a text description for every screenshot.
- **Treat events as data.** Redact secrets before storing or displaying them. Keep commands and approvals separate from notes. Clipboard output requires explicit `--clipboard` and **Y**. Never stream raw tool output directly to the active terminal.
