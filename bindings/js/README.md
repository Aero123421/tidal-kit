# Tidal Kit for JavaScript and TypeScript

English · [日本語](README.ja.md) · [Find an example](#find-an-example) · [API types](index.d.ts) · [MIT](LICENSE)

Build a terminal interface in Node.js 20+ with ES modules. Tidal Kit lays out text and controls in terminal cells. Its Zig renderer runs in WebAssembly and emits ANSI updates for changed cells. The core package includes the Wasm binaries and has no runtime npm dependencies.

Use the archive from `dist/npm/` in the [2.0.0 SDK ZIP](https://github.com/Aero123421/tidal-kit/releases/tag/v2.0.0). A source checkout with both Wasm files can produce the archive with `npm pack --ignore-scripts` in `bindings/js`.

## Try it in a project

Copy `tidal-kit-2.0.0.tgz` into your app directory, then run these commands.

```sh
npm install --offline --ignore-scripts --no-audit --no-fund ./tidal-kit-2.0.0.tgz
npx --no-install tidal doctor
npx --no-install tidal demo
```

`doctor` prints JSON with the terminal capabilities, Wasm status, Japanese character width and unchanged-frame size. It works in CI. The demo needs an interactive terminal. Pick a waveform with **1**, **2** or **3**, pause with **Space** and exit with **q**.

To start a separate app with the current checkout or an archive packed from it, run the following from the directory where you installed Tidal Kit. Node.js 20+ and npm are sufficient.

```sh
npx --no-install tidal new js viewer
cd viewer
npm test
npm start
```

Press **?** for help and **q** to exit. Edit `main.js` and run `npm run dev` to restart on changes. For TypeScript, use [`tidal new ts palette`](#build-a-typescript-color-picker).

Save this as `counter.mjs` and run `node counter.mjs`. Press **Enter** to increment the count.

```js
import { box, runApp, text } from "tidal-kit";

let count = 0;
await runApp({
  draw(ui) {
    ui.draw(box({ paddingX: 2, gap: 1 },
      text("Count " + count, { fg: 0x69e1e5 }),
      text("Enter to add one   q to quit")));
  },
  onEvent(event, { stop }) {
    if (event.type !== "key") return;
    if (event.code === "enter") count++;
    if (event.text === "q") stop();
  },
});
```

`runApp` owns the terminal until its promise settles. Start it before `readline` or another input consumer. Use byte-mode stdin and an interactive TTY for both selected streams. The default is stdin and stdout. Print results after `await runApp(...)` so they appear on the restored screen.

## Find an example

- **Start an app** with a [JavaScript starter](#choose-a-cli-starter) or [TypeScript color picker](#build-a-typescript-color-picker).
- **Build a CLI** with a [text prompt](#add-a-prompt-to-a-typescript-cli), [multiline editor](#edit-a-multiline-note) or [picker that pipes results to stdout](#keep-stdout-clean-for-pipelines).
- **Handle input** with [keyboard and mouse events](#rendering-and-input), [arrow-key navigation](#let-users-drag-away-to-cancel-a-click) or [nested dialogs](#return-to-the-same-button-after-help).
- **Test a layout** with [headless input and resize checks](#test-input-and-resizing-without-a-terminal), [narrow panes](#keep-the-editor-visible-on-narrow-screens) or an [SVG snapshot](#save-a-frame-as-svg).
- **Draw a screen** with [a list and preview](#split-a-list-and-preview), [themes](#switch-themes), [charts](#plot-irregular-measurements) or [RGB images](#draw-rgb-images-in-a-layout).

The counter and generated picker work with **v2.0.0**. For newer features such as `focusedInput`, `hintBar` and `hintGuide`, install the **current checkout** from your app directory. Replace the path below with your local source path. This keeps the JavaScript, types and Wasm together.

```sh
npm install --offline --ignore-scripts /path/to/tidal-kit/bindings/js
```

## Build a TypeScript color picker

With the SDK installed locally, generate a project and run its headless test. Initialization copies local files without downloading tools.

```sh
npx --no-install tidal new ts palette
cd palette
npm test
npm start
```

Type **blue** to filter the palette. Press **↓** and **Enter** to choose Ice blue. Clicking a swatch also selects its row and keeps the filter focused. The app restores the terminal and prints `#96e4ff`. **Esc** cancels. Try `node run.mjs > color.txt` to save just the result. Edit the colors and interaction in `main.mts`. The entry point `run.mjs` runs the same app interactively or through `TestScreen` for filtering, resize, selection and idle-frame checks.

To try the latest layout, [install the current checkout](#find-an-example) **before** running `tidal new`. The generator copies the starter into the new project. Narrow the picker to 24 columns by 4 rows. With **blue** in the filter, **↓** changes the position from `1/2` to `2/2`. Add **x** and the prompt changes to **Edit filter**. Enter has no effect until there is a match. For a light background, pass `"paper"` as the second argument to `createPicker` in `run.mjs`. Only the swatch uses the chosen color, so the name and hex value stay readable even for white and black.

Node 22.18+ and 24 can run this source with native type stripping. On Node 20 or with type stripping disabled, the runner invokes **TypeScript 5.5+** from your project's tools or `PATH` before running `dist/main.mjs`. Have `tsc` available on those hosts before working offline. To add a local compiler with a populated npm cache, use `npm install --offline --save-dev --ignore-scripts typescript@5.9.3`.

With the compiler installed, run `npm run typecheck` for strict validation without output or `npm run build` to emit JavaScript. The starter uses the SDK's own declarations and requires no additional type packages.

## Add a prompt to a TypeScript CLI

This prompt uses [the checkout package](#find-an-example) for `focusedInput`. Save the following as `query.mts`. **Enter** accepts the value and **Esc** cancels. The `--check` branch drives the same editor without a TTY. It pastes three Japanese characters, deletes one and checks both the visible row and the submitted value.

```ts
import assert from "node:assert/strict";
import { runApp, type AppOptions } from "tidal-kit";
import { LineEditor } from "tidal-kit/line-editor";
import { TestScreen } from "tidal-kit/testing";

const line = new LineEditor();
const useStderr = process.argv.includes("--stderr");
let result: string | undefined;
const app: AppOptions = {
  terminal: useStderr ? "stderr" : "stdio",
  focusedInput: true,
  draw(ui) {
    ui.clear();
    line.draw(ui, { placeholder: "Enter a search term" });
    if (!line.canSubmit) ui.text(0, 1, "Input rejected · edit or Esc");
  },
  onEvent(event, { stop }) {
    if (event.type === "key" && event.code === "enter") {
      if (!line.canSubmit) return;
      result = line.value;
      stop();
    } else if (event.type === "key" && event.code === "escape") {
      stop();
    } else {
      line.handle(event);
    }
  },
};

if (process.argv.includes("--check")) {
  const screen = await TestScreen.create({ ...app, width: 24, height: 3 });
  try {
    await screen.render();
    screen.dispatch({ type: "focus", focused: false });
    screen.press("enter");
    assert.equal(screen.stopped, false);
    screen.dispatch({ type: "focus", focused: true });
    screen.paste("検索語");
    screen.paste("partial", true);
    screen.press("end");
    screen.press("enter");
    assert.equal(screen.stopped, false);
    assert.equal(result, undefined);
    screen.press("backspace");
    assert.equal((await screen.render()).rows[0]?.trimEnd(), "検索");
    assert.equal(screen.cellAt(0, 0)?.text, "検");
    assert.equal(screen.cellAt(1, 0)?.width, 0);
    assert.deepEqual(screen.textCursor, { x: 4, y: 0 });
    screen.press("enter");
    assert.equal(result, "検索");
    assert.ok(screen.stopped);
  } finally {
    await screen.close();
  }
} else if (process.stdin.isTTY && (useStderr ? process.stderr : process.stdout).isTTY && !process.stdin.readableEncoding) {
  await runApp(app);
  if (result !== undefined) console.log(result);
} else {
  console.error("An interactive terminal is required. Use --check for a headless test.");
  process.exitCode = 2;
}
```

Install the development tools from your npm cache or registry. The last two commands open the interactive editor. The second saves only the submitted value.

```sh
npm install --save-dev --ignore-scripts typescript@5.9.3 @types/node@22.20.8
npx --no-install tsc query.mts --strict --module NodeNext --target ES2022 --lib ES2022 --types node
node query.mjs --check
node query.mjs
node query.mjs --stderr > result.txt
```

Replace the final error branch with your existing noninteractive behavior for pipes and redirection. [LineEditor](line-editor.d.ts) defaults to 8,192 UTF-8 bytes. It edits grapheme clusters, normalizes pasted line breaks to spaces and exposes rejected edits through `lastError`. [TestScreen](testing.d.ts) uses a manual clock. Await each render before the next operation.

Check `line.canSubmit` before accepting Enter. A rejected edit or truncated paste keeps it false across cursor movement and selection changes. A successful edit, undo, redo or assignment to `value` enables submission again.

### Test input and resizing without a terminal

In the [prompt test](#add-a-prompt-to-a-typescript-cli), insert `screen.resize(12, 2)` just after `screen.press("backspace")`. Recompile `query.mts` and run `node query.mjs --check` again. The next `await screen.render()` should still show `検索` with the caret at `x: 4`. To test a list that changes layout with the terminal width, see `run.mjs` in the [generated picker](#build-a-typescript-color-picker).

With the current checkout, use `press`, `paste` or `dispatch` for decoded events. To test the same VT decoder as `runApp`, call `screen.feed(bytes)` once per terminal read. Each call accepts a `Uint8Array` or Node `Buffer` and delivers complete events synchronously.

```js
await screen.render(); // Establish focus and mouse targets.
screen.feed(Buffer.from("\x1b["));
screen.feed(Buffer.from("D")); // Left arrow across two reads
screen.feed(Uint8Array.of(27));
screen.timeout(); // Resolve a lone Escape without advancing frame time.
```

No timer runs. Render again after resizing before clicking. A discarded left press blocks Enter until that render. Its late release also blocks Enter in the same read. Inline prompts ignore mouse input. Bracketed paste uses `maxPasteBytes` (default 65,536, range 0–1,048,576). Direct `paste(text, truncated)` supplies its own truncation flag.

## Show progress without reading stdin

Save this as `progress.mjs` and run `node progress.mjs`. Progress goes to stderr, leaving stdout free for data. `ui.renderLive()` returns an independent `Uint8Array`. It never writes to a stream or changes terminal modes.

```js
import { once } from "node:events";
import { setTimeout as pause } from "node:timers/promises";
import { Tidal } from "tidal-kit";

const out = process.stderr;
const plain = !out.isTTY || process.env.TERM === "dumb" ||
  !(out.columns >= 21 && out.rows >= 2);
const ui = await Tidal.create(20, 2);
async function send(action, text = "") {
  const bytes = ui.renderLive(action, { plain, text });
  if (bytes.length && !out.write(bytes)) await once(out, "drain");
}
try {
  for (let step = 1; step <= 3; step++) {
    ui.text(0, 0, `Build ${step}/3`);
    ui.progress(0, 1, ui.width, step / 3);
    await send(step === 3 ? "finish" : "update");
    if (step === 1) await send("log", "Checked inputs");
    if (step < 3) await pause(150);
  }
} finally {
  ui.destroy();
}
```

On a VT terminal, start on a fresh line and reserve the area below it. Keep the grid within the terminal height and leave at least one column free for wrapping. Serialize every write to the same stream. After a partial write, start a fresh line and call `ui.invalidate()` before repainting.

- `"update"` (default) draws only changes. `"log"` adds a line above the current block and repaints it. Only logs accept nonempty `text` (up to 1 MiB of UTF-8). Embedded controls and newlines are sanitized.
- `"finish"` leaves the final grid in history and advances to a fresh line. `"clear"` erases an active block. Send one of these before switching renderers.
- For pipes or terminals without VT support, pass `plain: true`. Only logs and the final grid produce output, with LF after each line and trailing spaces trimmed from grid rows. Plain calls leave the live terminal diff untouched. With a custom Wasm build, check `ui.supportsLive` first.

## Edit a multiline note

For `draft.submission()`, [install the current checkout](#find-an-example). Save this as `note.mjs`. Run `node note.mjs > note.txt` in a POSIX shell with stdin and stderr attached to a terminal. Enter starts a line, Shift+arrows selects text, Ctrl+Z undoes and Ctrl+Y redoes. Ctrl+D writes the note to stdout after the terminal is restored. Esc exits without printing a note. Shell redirection opens the file before the program runs, so use a new file.

```js
import { runApp } from "tidal-kit";

let draft, result;
await runApp({
  terminal: "stderr", mouse: true, focusedInput: true,
  draw(ui, frame) {
    draft ??= ui.textArea({ maxBytes: 65536, wrap: "word" });
    ui.clear();
    const y = ui.height > 1 ? 1 : 0;
    if (y) ui.text(0, 0, !draft.canSubmit ? "Input rejected · edit or Esc" : "Ctrl+D save · Esc cancel");
    const height = draft.heightForWidth(ui.width, ui.height - y);
    draft.draw(ui, { y, height, focused: frame.focused });
  },
  onEvent(event, { stop }) {
    if (event.type === "key" && event.code === "escape") return stop();
    if (event.type === "key" && event.ctrl && event.text === "d") {
      const text = draft.submission();
      if (text !== null) {
        result = text;
        stop();
      }
      return;
    }
    draft.handle(event);
  },
});
if (result !== undefined) process.stdout.write(result);
```

Create the editor once on its own screen. The screen releases it on shutdown. Call `draft.destroy()` earlier when removing an editor permanently. To put it in a focusable layout, use `view(draft, { id: "body" })` and route events through `focus.dispatch(event)`. Tab then moves focus. In direct use, Tab inserts a tab. Mouse events use absolute screen cells even when drawing in a region.

The note grows up to the available height. `draft.heightForWidth(width, maxRows)` counts editable rows at a width of 0–8,192 cells without changing the viewport. Omit the cap for the full count. A zero width or cap returns zero. At positive widths an empty note needs one row, and an exactly full final row needs another row for the caret.

Set `draft.wrap` to `"word"` to prefer breaks after ASCII spaces and tabs, `"prose"` for mixed East Asian and Latin text, or `"glyph"` to break at grapheme boundaries. All three preserve whitespace, tabs and original line endings. Tabs restart every four cells on each visual row. An oversized cluster appears as `…`. The default `null` scrolls horizontally. The mode persists across `value` assignments. Switching modes preserves selection, history and revision and ends a drag. Redraw before using the mouse. Up, Down and Page keys follow the displayed rows. Home, End, `state` and `moveTo` use logical lines.

- Arrows, Shift selection, Backspace and Delete operate on whole Unicode 17 extended grapheme clusters. For example, one Backspace removes `क्षि` or a letter with five combining marks. CRLF also moves and deletes as one unit.
- `draft.state` reports zero-based `row` and terminal-cell `column`, plus `lineCount`. The half-open `selectionStart` and `selectionEnd` count UTF-8 bytes. Read `draft.selectedText` to get the selected string.
- `draft.find("café")` selects the next literal match, wrapping once. Use `{ backward: true, ignoreCase: true, wrap: false }` to search toward the start with Unicode simple case folding. A hit selects whole grapheme clusters, including CRLF, cancels a pending drag or terminal paste and returns `true`. A miss or empty query returns `false` without moving. Invalid Unicode or more than 512 UTF-8 bytes throws.
- For an external search result use `draft.selectBytes(hit.start, hit.end)`. Nonempty ranges expand to whole grapheme clusters. Reverse the offsets to move the caret to the start. An invalid offset throws and keeps the previous selection. Apply the match to the same revision you searched.
- `draft.moveTo(row, column)` clamps to the document. Pass `true` as the third argument to extend a selection. Inside a tab or a cluster spanning multiple cells, the caret stops at the left edge. Redraw to show it.
- Setting `draft.value` resets history and puts the cursor at the end. `draft.insert(text)` replaces a selection or inserts at the cursor. Both throw on invalid input. Use plain text with tabs, LF or CRLF. The UTF-8 limit defaults to 65,536 bytes and can be set from 1 to 1,048,576.
- `handle` returns `"ignored"`, `"moved"`, `"edited"` or `"rejected"`. Forward a paste as one event. Bare carriage returns become line breaks. Truncated, oversized or invalid pastes leave the note and selection intact.

Call `draft.submission()` in the Save handler, including when using `view(draft, …)`. It returns `null` immediately after rejected input, even before the next redraw. An empty string is valid. For autosaving drafts, `draft.value` remains available at any time.

JavaScript receives whole pastes, so `draft.submissionState` is either `"ready"` or `"rejected"`. After rejection, `draft.canSubmit` stays false across navigation and Tab until a successful edit, undo, redo or assignment to `value`. If the user explicitly chooses to keep the existing text, call `draft.acknowledgeRejection()`. It returns `true` only when it clears a rejection and never edits or saves the note.

Use `draft.modified` for an unsaved indicator. Undo and redo restore the original `bigint` revision. Each token belongs to one editor. Assigning `value` starts a clean document and invalidates older tokens.

If you reuse a draft for a different task while a terminal paste is arriving, call `draft.cancelPaste()` before switching. It ignores that unfinished paste, preserving text, selection and undo history. The next paste works normally.

For asynchronous saves, serialize writes and capture `const { revision, value } = draft` together after checking `draft.canSubmit`. Only after the write succeeds, call `draft.markSaved(revision)` on the same live editor. It returns `false` for an invalid token. If editing continued, newer changes remain unsaved. Use `draft.markSaved()` only when saving the current revision synchronously.

## Pick a file below the previous command

Save this as `choose.mjs`. In a directory with CSV files run `node choose.mjs *.csv`. Type to filter and use the arrow keys and Enter to select. The program prints the filename as a JSON string on stdout. Esc cancels without printing. Frames and terminal cleanup go to stderr.

```js
import { runApp } from "tidal-kit";

const files = process.argv.slice(2);
let picker, choice;
if (files.length) await runApp({
  terminal: "stderr",
  focusedInput: true,
  inlineRows: process.platform === "win32" ? 0 : 4,
  draw(ui) {
    picker ??= ui.picker(files);
    picker.draw(ui);
  },
  onEvent(event, { stop }) {
    const result = picker.handle(event);
    if (result.type === "cancelled") stop();
    if (result.type === "chosen") {
      choice = files[result.index];
      stop();
    }
  },
});
if (choice !== undefined) console.log(JSON.stringify(choice));
```

On Linux and macOS, start on a fresh line and reserve the space below. `inlineRows` takes 1 to 8192 rows, capped at the terminal height. Exit clears from the first prompt line to the bottom of the display. Mouse tracking and overlays are unavailable. `images: "auto"` uses cells. On Windows use the full screen with `0`, the default.

If your host manages the terminal, disable line wrapping and call `ui.renderInline()` on the first line of the prompt. Write each frame completely before the next one. The cursor returns to that line after each frame. Send logs elsewhere and restore terminal modes on exit. If a write stops partway through, restore the starting line and call `ui.invalidate()` before retrying.

## Keep stdout clean for pipelines

Set `terminal: "stderr"` to read keys from stdin and send frames and terminal restoration to stderr. Both must be interactive TTYs. Save this example as `pick.mjs`. It reads a UTF-8 list, skipping empty lines. Type to filter, then choose with ↑↓ and Enter. Esc cancels without printing a result.

```js
import { readFileSync } from "node:fs";
import { column, FilterIndex, Focus, runApp, text, view, virtualList, Viewport } from "tidal-kit";
import { LineEditor } from "tidal-kit/line-editor";

const source = process.argv[2] === "--pipe" ? 3 : process.argv[2];
if (!source) throw new Error("Pass a file path or --pipe");
const lines = readFileSync(source, "utf8").split(/\r?\n/).filter(Boolean);
const list = new Viewport(), query = new LineEditor({ maxBytes: 512 });
const index = await FilterIndex.create(lines);
const hits = new Uint32Array(index.length);
const focus = new Focus();
let count, result;
function refresh() {
  count = index.filterInto(query.value, hits);
  list.fit(count, list.rows);
  list.select(0);
}

try {
  refresh();
  if (lines.length) await runApp({
    terminal: "stderr", mouse: true, focusedInput: true,
    draw(ui) {
      const rows = query.canSubmit ? count : 0;
      ui.draw(column({},
        view(query, { id: "query", height: 1, onEdit: refresh }),
        virtualList({ id: "results", pointer: true, count: rows, viewport: list }, (i, active) =>
          text((active ? "› " : "  ") + lines[hits[i]], { fg: active ? 0x51e3c2 : 0xbbc7da })),
      ), { focus });
      if (!rows && ui.height > 1) ui.text(0, 1, query.canSubmit ? "No matches" : "Input rejected");
    },
    onEvent(event, { stop }) {
      if (event.type === "key" && event.code === "escape") return stop();
      if (focus.dispatch(event) || event.type !== "key") return;
      if (event.code === "enter") {
        const i = list.activationIndex;
        if (query.canSubmit && i !== null) {
          result = lines[hits[i]];
          stop();
        }
      } else list.handle(event);
    },
  });
} finally { index.destroy(); }
if (result !== undefined) console.log(result);
```

```sh
printf 'Lagoon\nIce blue\nCoral\n' > colors.txt
node pick.mjs colors.txt > choice.txt
cat colors.txt | node pick.mjs --pipe 3<&0 </dev/tty | wc -c
```

Run the last command in a foreground POSIX shell with a controlling terminal. Order matters. `3<&0` saves the incoming pipe on descriptor 3, then `</dev/tty` makes stdin interactive. On Windows use the file argument in a console where Node reports stdin and stderr as TTYs. The Node binding never opens a controlling terminal on its own.

Keep logs off the selected terminal while drawing and keep stderr separate from stdout. With stderr, `images: "auto"` stays in cells. Only force `"kitty"` or `"sixel"` after verifying support on the selected terminal.

On Linux, `runApp` tries a separate nonblocking descriptor for either TTY output. If a reader stalls, shutdown restores keyboard mode but the last screen reset might never reach the terminal.

For a wrapped Node `Writable`, use `terminalOutput: "stream"` and forward the callback in `write(chunk, callback)`. `runApp` waits for the terminal reset before handing the stream back. It rejects on write failure or if the reset callback takes longer than 350 ms. After a successful return, your CLI can keep using the stream. Synchronous writes can still block on some platforms.

Node gives timers, redraws and shutdown requests a turn after about 8 ms of input callbacks or 1,024 events, including typeahead held during resize. A callback and the decoder's recovery for one byte finish together. Move expensive computation to a worker thread if a single synchronous callback takes too long.

### Suspend a standalone Linux CLI

Pass `jobControl: true` to `runApp` only in a foreground, full-screen command that owns its terminal. The default leaves job control to the host. An external `SIGTSTP` cancels a delivered left drag, restores the screen and keyboard, then stops just this process. Ctrl+Z remains an application key. Use the shell's `fg` to return. A background `SIGCONT` leaves the UI paused and checks foreground ownership every 100 ms. Timers in your own code can still run. `SIGTERM`, `AbortSignal` and a saved `stop()` can end the resumed process in the background. While the OS has the process stopped, callbacks must wait for continuation.

On return, Tidal discards pending input, including incomplete pastes and keys typed before re-entry, then repaints the current model. Wait for the screen before typing. The first resumed frame has zero `delta`. Keep application state outside `draw`. A blocked write or callback can delay suspension. A direct `SIGSTOP` or forced termination gives the application no chance to restore the terminal. Use `SIGTSTP` for cooperative suspension.

This option requires the Linux main thread, readable `/proc/self/stat`, reopenable `/proc/self/fd`, Node's TTY resize hook and ordinary cooked stdin on the same controlling terminal as stdout or the selected stderr. Leave `terminalOutput`, `inlineRows`, `images`, `measureCells` and `mousePixels` at their defaults. Do not wrap the streams, share input with readline, install job signal listeners, change process groups yourself or use overlays. Unsupported configurations reject before raw mode. The option never changes the foreground group.

### Search changing lists

`FilterIndex` copies each label once into its own Wasm memory. Keep your records in JavaScript. The picker above refreshes matches in `onEdit`, so a burst of typing followed by Enter uses the latest query. Click a row to select it without leaving the filter. Enter needs room for at least one result below the query. A click on old rows blocks Enter until the next draw. If your virtual rows contain buttons, call `focus.invalidate()` when replacing the data so the old callbacks cannot run before repaint.

- `index.filter(query)` returns an independent `Uint32Array` of matching row numbers in input order. `filterInto(query, hits)` returns the total count, writes only as many matches as fit and leaves the unused suffix untouched. An empty query matches every row.
- For an append-only stream, save `const first = index.length` before adding labels. With the same query, `index.filter(query, first)` returns just the new matches in original row numbers. If `hits` has room for every row, extend the result with `count += index.filterInto(query, hits.subarray(count), first)`. Recompute from zero when the query or earlier records change.
- For live data, start with `await FilterIndex.create()` and declare `hits` with `let`. Each `index.append(record.name)` returns its zero-based row. After a batch, grow `hits` if needed, call `refresh()` and request a redraw. To replace or reorder records, `index.clear()` and append the new labels in order. Clearing reuses capacity. `destroy()` drops the instance and its storage.
- `ui.find("海Kſ", "ks")` returns `{ start: 3, end: 8 }`. `index.find(row, query)` searches an already packed label. A miss returns `null`. Offsets are UTF-8 bytes, end exclusive. Use a byte slice for highlighting. JavaScript string indices count UTF-16 units.
- Search uses Unicode 17.0.0 simple case folding, without normalization or expansions. `σ` matches `ς`, but `ß` does not match `ss`. Pass strings or UTF-8 `Uint8Array` values. Invalid label bytes never match. Queries must be valid UTF-8 up to 512 bytes. Each index holds at most 1,048,576 rows and 64 MiB of labels. Appending can grow memory and move the offsets table. Packed labels stay in place. Scans are synchronous, so reuse results while navigating.

## Choose one or more records

Create the picker once per screen. It copies the labels and returns zero-based indices into the original list, so duplicate names are safe. This example checks the second record, filters the list and adds both matching records.

The example works with v2.0.0. For F3 review and the confirmation getters below, [install the current checkout](#find-an-example).

```js
import { Tidal } from "tidal-kit";

const ui = await Tidal.create(40, 6);
const ports = ui.picker(["北港", "South", "北港"], { multiple: true });
ports.setChecked(1);
ports.handle({ type: "paste", text: "北", truncated: false });
ports.handle({ type: "key", code: "char", text: "t", ctrl: true, alt: false, shift: false });
ports.draw(ui);
const result = ports.handle({ type: "key", code: "enter", text: "", ctrl: false, alt: false, shift: false });
if (result.type === "confirmed") console.log(result.indices); // [0, 1, 2]
ui.destroy();
```

- Without `multiple`, Enter returns `{ type: "chosen", index }`. In multiple mode, F2 or a click toggles a row, Shift+arrows extends the range and Ctrl+T toggles all matches. Space types a space. Enter includes hidden checks in source order, or checks the highlighted row if nothing is checked.
- To review hidden checks before submitting, call `ports.setReviewEnabled(true)` once after creating a multiple picker. With at least one check, **F3** opens the checked rows in source order. **F2** removes or restores a check in place. Enter cannot confirm an empty review. **Esc** or **F3** keeps the edits and restores the search, caret and scroll position. Redraw after each switch before accepting Enter or clicks. `ports.reviewing` tells you which screen is open. Older Wasm returns `false` and throws if you try to enable review.
- Read `ports.confirmation` to see what plain Enter would do without changing the selection. `ports.canConfirm` is true for `"current"` (highlighted row) and `"checked"` (existing checks, even with no matches). Focus, disabled state and application validation still apply.
- Redraw on `"stale"` after a resize or an outdated click. Make room for the picker on `"tooSmall"` or the selected label on `"unreadable"`. Edit the query on `"noMatches"` or `"rejected"`. `"pendingPaste"` lasts until the paste ends.
- With `ui.draw(view(ports, { id: "ports" }), { focus, recorder })`, the painted picker's `ViewRecord.confirmation` holds the state at draw time. It contains no labels or search text. If `ports.supportsConfirmation` is false on older Wasm, the record omits this field and both getters throw. You can still use `handle`.
- For a form, use `view(ports, { id: "ports", onActivate() { save(ports.checked); } })` with `Focus`. Read `ports.selected` in single mode. Tab moves focus. Escape leaves review first, then bubbles to the dialog from search. In a multiple picker’s search view, sending Tab or Shift+Tab directly to `handle` toggles the current row and moves forward or back.
- Redraw after input. Commit only on `chosen`, `confirmed` or `onActivate`. A rejected edit or truncated paste blocks Enter until recovery. `reset()` clears the query and checks. Call `destroy()` when replacing a picker. The screen releases any remaining pickers.
- Allow up to 131,072 labels and 16 MiB of UTF-8 including one separator byte per label. Labels cannot contain NUL. The query fits 1,024 UTF-8 bytes.

## Split a list and preview

**Current checkout.** The v2.0.0 package lacks the workspace API. [Install the checkout](#find-an-example) and save this as `jobs.mjs` or `jobs.mts` for strict TypeScript. Run `node jobs.mjs` to print three snapshots without entering interactive mode.

```js
import { Tidal } from "tidal-kit";

const current = { label: "Deploy", meta: "42 s", status: "Waiting for approval" };
const jobs = [{ label: "Build", meta: "18 s" }, current];
const ui = await Tidal.create(79, 4);
try {
  const system = ui.designSystem({ theme: ui.themePreset("paper") });
  function draw(width = ui.width, listFocused = true) {
    ui.resize(width, 4);
    ui.clear(system.theme.bg);
    const { list, detail } = system.split({ x: 0, y: 0, width, height: ui.height });
    const rows = ui.region(ui.workspacePanel(list, "Jobs", system));
    jobs.forEach((job, y) => {
      const selected = job === current;
      const focused = selected && listFocused;
      rows.workspaceRow({ y, height: 1 }, { ...job, selected, focused }, system);
    });
    if (detail) {
      const body = ui.workspacePanel(detail, current.label, system);
      ui.workspaceHeading(body, { title: current.status, meta: current.meta }, system);
    }
    console.log(ui.snapshot());
  }
  draw();
  draw(80, false);
  draw(16);
} finally {
  ui.destroy();
}
```

At 79 columns the job list fills the screen. At 80, `draw(80, false)` shows the list after focus moves to the preview. Deploy stays selected. At 16, `workspaceRow` drops the duration to leave room for the label. Plain text snapshots omit the focus styling.

Reuse the same `DesignSystem` and call `split` on each resize. `workspacePanel` returns its inner bounds in absolute screen coordinates. Pass them to `ui.region` on the root screen so row zero starts just inside the border.

## Attach a comment to a diff row

Use the JS module and Wasm from this checkout together. Save this example as `review.mjs` and run `node review.mjs`. The two sides share a screen row. The selected addition belongs to line 12 of `b/config.zig`. A comment on the deletion would use `oldLine` (10).

```js
import { Tidal } from "tidal-kit";

const patch = "--- a/config.zig\n+++ b/config.zig\n@@ -10 +12 @@\n-limit = 3;\n+limit = 5;\n";
const ui = await Tidal.create(84, 6);
try {
  const diff = ui.diffView(patch);
  diff.setSplit(true);
  if (!diff.find("limit = 5")) throw new Error("Missing change");
  diff.draw(ui, { theme: "dusk" });
  console.log(ui.snapshot());

  const row = diff.selectedRow;
  if (row?.kind === "added") {
    console.log(JSON.stringify({ path: row.path, line: row.newLine }));
  }
} finally {
  ui.destroy();
}
```

`selectedRow` returns a frozen copy, or `null` for an empty patch. Use `diff.row(index)` to inspect a row without moving. The unified index and hunk index start at 0. Original line numbers start at 1, with `null` for an absent side. Headers and notes have no source line. For a replacement in split view, `diff.pairedIndex` points to the opposite row. Press **t** to switch sides and keep that side as you move down.

Pass keyboard events to `diff.handle(event)`. For manual pointer routing, call `diff.selectAt(x, y)` with absolute screen coordinates after drawing. `view(diff, { id, onActivate })` handles clicks for you. After a move or search, the getter updates immediately. Enter and Space activate the selection once the view has drawn that row or a click has selected it on the displayed frame. Redraw after a search, including a miss. A requested split returns to unified mode below 72 cells.

Treat `path` as an untrusted patch label, and `text` as unescaped input that can include control characters. Call `diff.destroy()` when replacing a patch. The screen releases any remaining views on destruction. In a source checkout, `tests/diff_parity.py` compares the selected rows across seven languages.

## Browse and sort a table

This example uses `table.cursorBounds()` to confirm a visible cell. [Install the current checkout](#find-an-example) before running it.

Save this as `orders.mjs` and run `node orders.mjs`. The grid starts on **West**. Press **→** to reach Orders, **s** to sort by order count, then **↓** and **Enter** to print the East record. Clicking a header also requests a sort. Drag a header separator to resize, or use **Alt+←/→**. **Shift+arrows** or dragging selects a rectangle. **Esc** cancels a drag, collapses a selection or quits.

```js
import { runApp, themes } from "tidal-kit";

const records = [
  ["North", "1024", "Ready"],
  ["West", "8", "Queued"],
  ["East", "55", "Ready"],
];
let table, picked = [];

await runApp({
  mouse: true, focusedInput: true,
  draw(ui) {
    if (!table) {
      table = ui.dataGrid({ rows: records.length, widths: [12, 8, 10], frozen: 1 });
      table.select(1, 0);
    }
    table.draw(ui, {
      headers: ["Region", "Orders", "Status"],
      alignments: ["left", "right", "left"],
      theme: themes.dusk,
      cell: (row, column) => records[row][column],
    });
  },
  onEvent(event, { stop }) {
    if (!table) return;
    const action = table.handle(event);
    if (action.type === "sort") {
      const selected = records[table.state.row];
      const { column, order } = action;
      const sign = order === "ascending" ? 1 : -1;
      records.sort((a, b) => sign * a[column].localeCompare(b[column], "en", { numeric: true }));
      table.setRows(records.length);
      table.setSort(column, order);
      table.select(records.indexOf(selected), column);
    } else if (action.type === "activate" && table.cursorBounds()) {
      picked = records[action.row];
      stop();
    } else if (action.type === "ignored" && event.type === "key" && event.code === "escape") {
      stop();
    }
  },
});
if (picked.length) console.log(picked.join("\t"));
```

`ui.dataGrid` creates a controller on this screen. Keep it across frames. The screen destroys it when the session ends. Call `table.destroy()` sooner if you remove the table. In TypeScript, use `import type { DataGrid } from "tidal-kit"` and declare `let table: DataGrid | undefined`.

- Keep records and sorting in the app. Call `setRows` after replacement or reordering, even for the same count, and `setSort` after applying the order. To remove a marker use `setSort(0, "none")`. Selection is by position. The example follows the same record through a sort.
- For append-only streams, add records to your array and call `table.appendRows(batch.length)`. Existing indices must stay unchanged. The selection, in-progress drag and painted hit targets survive. Redraw to expose new records. If another control takes over a drag, call `table.cancelDrag()` and redraw when it returns `true`.
- `table.state` gives the active `row` and `column`. Its selection covers `[rowStart, rowEnd)` × `[columnStart, columnEnd)`. Coordinates and indices start at zero. A grid with zero records still supports sorting by header.
- `draw` requests plain strings only for visible cells and sends a single batch of up to 16 MiB of UTF-8, including headers. Use 1–256 widths of 1–8192 cells each, excluding separators. The host can supply up to 4,294,967,295 rows. A narrow screen can temporarily unpin columns to keep the active cell visible.
- `table.draw(ui.region(bounds), options)` clips to a pane. The returned frame uses **absolute** coordinates. Its `spans` give the visible columns, and rows run from `first` up to but excluding `end`. For custom painting use `table.withLayout(pane, frame => { … })`. Finish synchronously. Throwing abandons the pointer targets. Custom drawing already performed remains on the screen.
- Route events to the active grid, including pointer release and blur during a drag. `handle` returns an object. Test `action.type` for `"ignored"` before handling shortcuts.
- Keyboard navigation and Enter work before the first draw. After replacing painted rows with `setRows`, move to a different cell with the keyboard or redraw before confirming. Once a new layout starts, Enter waits for a successful draw that includes the cursor. This also applies after resizing or pressing on stale rows.

The example checks `table.cursorBounds()` before opening a record so a quick End then Enter cannot open an off-screen row. It returns the current cell’s absolute `{ x, y, width, height }` in the last committed layout, or `null` if unavailable, including during painting. This checks layout only. Terminal output may still be pending.

## Start from a working application

```sh
npx --no-install tidal new js notebook --template embed
cd notebook
npm test
npm start -- /path/to/screenshot.png
```

The notebook accepts up to eight PNGs. Press **:** to write a note and **Enter** to save it in memory. **q** exits and prints the latest 512 notes as JSON lines. Replace `onNote` in `main.js` to integrate with your application. The UI and its test live in `review.js` and `review.test.js`.

While you type, the heading shows the original entry number and the first eight characters of its image digest. The notebook keeps your draft and blocks saving if that entry or capture goes away. Press **Esc** to cancel. A pane smaller than 34 × 9 suspends editing. Enlarge it and press **Enter** again to save.

When embedding `SessionView`, read `session.draftTarget` during composition or inside `onSubmit`. It holds the original `{ seq, image, imageKey }` or is `undefined` without an entry. Check the current entry and capture before saving, as in `review.js`. Keep callbacks synchronous. Queue asynchronous work in your host and handle failures there.

### Choose a CLI starter

Both the npm CLI and the full SDK accept `tidal new js PROJECT` and `tidal new ts PROJECT`. JavaScript defaults to `dashboard`. Choose `--template pixels`, `agent`, `session` or `embed` for another example. TypeScript uses `palette`. Run `tidal new --help` for the list.

`new` creates a fresh directory and installs the bundled package offline with scripts and workspace discovery disabled. To move the project, keep `vendor/tidal-kit`, omit `node_modules` and run `npm install --offline --ignore-scripts --no-audit --no-fund --prefix . --workspaces=false` in the new location.

Use `npx --no-install tidal` for npm commands such as `inspect 80 24` (sample geometry) and `dev main.js` (watch a file). For project commands, run `./tidal` from the full SDK or source root (`py -3 tidal` on Windows) followed by `test`, `run`, `build`, `package`, `dev` or `inspect` and the app directory. For example, `./tidal inspect viewer` previews the actual app.

To install dependencies yourself, use `init`. It creates a new directory and copies the package into `vendor/tidal-kit`. It refuses to overwrite an existing directory. Pass `--local PATH` after the starter option to reference a trusted package directory or tarball instead.

Use the CLI and package from the same build. In the current checkout, `init` checks the Wasm exports used by the selected starter. For `--local file.tgz` it reads the archive with the system `tar` command. If `tar` is unavailable, it prints a warning and leaves the check to `npm test` after installation. To run the check up front on that machine, use an unpacked package directory.

| CLI command | What to try |
| --- | --- |
| `tidal init bytes` | Browse a file in hex and ASCII. Select a row with the mouse or jump to the end with End. |
| `tidal init palette --typescript` | Filter a typed color list, select a swatch and print the hex value. |
| `tidal init art --pixels` | Render pixels interactively or export with `node main.js --frame > halo.ppm` in a POSIX shell. |
| `tidal init review --agent` | Adapt the screenshot reviewer and its log reader. |
| `tidal init history --session` | Embed the transcript viewer and sample replay. |
| `tidal init notebook --embed` | Attach a note to a PNG and print the note with its image digest. |
| `tidal inspect 80 24` | Inspect the starter’s visible geometry as JSON. |
| `tidal bench` | Time in-memory rendering without terminal I/O. |
| `tidal dev main.js` | Restart trusted local code on changes. Application state resets on restart. |

Run local commands with `npx --no-install tidal` when the project’s `node_modules/.bin` directory is outside your shell’s search path. Use `tidal help` for the command list or `tidal session --help` for one command. Both `session` and `review` accept `--snapshot` for one ANSI frame without a terminal. Place `--` before image filenames that start with a dash.

The default JS starter opens its own source. Run `node main.js FILE` to inspect a local regular file up to 4 GiB. It reads visible rows on demand. A narrower terminal shows eight or four bytes per row and keeps the selected offset in view. The built-in `npm test` browses a million rows using a generated data source and checks how many rows were read, including in monochrome. A second test opens Help, resizes the viewer and checks that **End** reaches the last four bytes. Run it alone with `node --test viewer.test.js` in the new project.

In the current checkout, try the pixel starter at 42 columns. Press **3** to change the color. If the rings are moving, press **Space** to pause. Shrink the window to two rows and expand it again. The controls keep their state while the image is hidden. In `main.js`, `createPlayer` skips `paint` when the image has no room and returns `false` from `animating()` to stop the timer. A resize wakes the app. Press **Q** to quit.

## Follow a local session

Try `npx --no-install tidal session` for the sample or `npx --no-install tidal session --snapshot` for one ANSI frame. To follow your own producer, append UTF-8 JSON objects to `run.jsonl`, each followed by a newline.

```jsonl
{"id":"build","agent":"Builder","kind":"tool","text":"Running","state":"running"}
{"id":"build","delta":" — 4 tests passed","state":"done"}
{"agent":"Browser","text":"Review the new layout","image":1}
```

```sh
npx --no-install tidal session --events run.jsonl --cells desktop.png
```

An `id` updates an existing entry. A `delta` appends text. The log can select a one-based slot from up to 12 PNG paths you supplied at startup. It cannot choose a filesystem path. Finish writing the PNG before appending the record.

- **↑ / ↓** select a record, **Enter** folds it, **/** searches and **End** resumes following. **:** adds a local note. **q** quits.
- Each explicit image reference in an event log gets a separate capture by default. Supply `imageSHA256` to verify the source bytes. Keep originals if you need reliable replay. A path overwritten before it was read cannot recover the old image.
- `--live-images` shows the newest contents of a slot even on older entries and skips digest verification. Use it for monitoring.
- `--max-fps N` caps event-driven redraws at 1 to 240 per second. The default is 120. On a slow connection, try `--max-fps 30 --preview-max 480x360`. The limit does not start an animation timer.
- `--cells` uses text cells. Choose `--kitty` for compatible terminals or `--sixel 10x20` if your SIXEL terminal uses 10 × 20 pixel cells. `--preview-max 480x360` reduces decoded image dimensions. **Z** enlarges the pane using the same preview pixels.
- Copy is opt-in. `--clipboard` lets **Y** request a system clipboard write through OSC 52. Check the selected text before copying sensitive logs.

For side-by-side review, use `tidal review --compare before.png after.png`. The `--html comparison.html` export includes the **original PNG bytes, metadata and filenames**. Review the file before sharing it. Export is limited to 12 images and 32 MiB total.

## Choose an API

| Import | Use it for |
| --- | --- |
| [tidal-kit](index.d.ts) | `runApp`, `Tidal`, layouts, focus, multiline editors, data grids and virtual rows. |
| [tidal-kit/line-editor](line-editor.d.ts) | Single-line editing, selection, undo and explicit clipboard helpers. |
| [tidal-kit/testing](testing.d.ts) | Headless input, resize, manual time and snapshots. |
| [tidal-kit/session](session.d.ts) | `Transcript` and `SessionView` for structured events, search, notes and diffs. |
| [tidal-kit/markdown](markdown.d.ts) | Stream and format Markdown for terminal output. |
| [tidal-kit/attachments](attachments.d.ts) | Node image workers, preview caching and terminal image placement. |
| [tidal-kit/captures](captures.d.ts) | Capture identities and optional SHA-256 checks. |
| [tidal-kit/pixels](pixels.d.ts) | RGB drawing, PNG decoding and optional Kitty output. |

### Rendering and input

- Use `row`, `column`, `box` and `grid` for layout. `stack` and `modal` layer controls. Pass a persistent `Focus` to `ui.draw(tree, { focus })` and call `focus.dispatch(event)` before handling shortcuts. Give each interactive control a unique `id`.
- Place dialogs last in a `stack`. A positioned `modal` shifts inside the stack as it shrinks. Ordinary layers still clip. Give each sibling dialog a stable, unique `id`. Only the front dialog receives input. Outside clicks are consumed. Closing a dialog restores the previous control in the layer underneath. A temporarily empty layer has no active control but remembers its ID.
- A focused view controller can consume **Esc** to cancel an edit. Otherwise **Esc** calls the dialog’s `onDismiss`. During a drag it cancels capture before dismissal. Further input to those controls is ignored until redraw. If your own action opens or replaces a layer, call `focus.invalidate()` when changing state to guard against another key or click before redraw.
- `virtualList` builds only visible rows, each one cell high. Keep one `Viewport` per list. Change the selection before drawing or in an event handler. Changing the viewport inside a row factory or painter throws. Mount dialogs outside the row factory so they stay open when the row scrolls away. A mounted dialog keeps blocking other controls in its `Focus` tree even when its pane shrinks to zero.
- For a picker, use `virtualList({ id: "results", count, viewport, pointer: true }, renderRow)` with `Focus` and `mouse: true`. A press selects the row before `onActivate`, and the wheel works over the list. Keyboard focus stays in the filter. For a list with its own keyboard focus, use `focusable: true, onEvent: e => viewport.handle(e)`. This enables pointer routing by default. Set `pointer: false` to handle gestures in `onEvent` yourself. Clicks then leave the selection unchanged and skip the list’s `onActivate`. Enter and Space still activate an exposed selection.
- Use `viewport.selected` for navigation and `viewport.activationIndex` for Enter. Check for `null` and check the filter’s `canSubmit`. Empty, clipped, resized and incompletely painted lists cannot activate. Keep the list mounted at zero height when hidden.
- When replacing rows, call `viewport.fit(count, viewport.rows)` even if the count is unchanged. A press on stale rows then blocks activation and subsequent Enter until repaint. For changes to the whole control tree, use `focus.invalidate()`.
- `view` embeds a synchronous painter or a controller with `draw` and optional `handle`. Give controllers with `handle` a unique `id`, or pass `focusable: false` for display alone. Pointer-only views always need an `id`. Keep drawing within the supplied bounds.
- Coordinates start at zero. Colors use `0xRRGGBB`. Measure terminal columns with `ui.measure`. Emoji and combined characters can occupy different widths across terminals. Send untrusted text through `text` or `ui.text` and avoid writing raw escape sequences.
- `draw` and `onEvent` are synchronous. Store `frame.redraw` from `draw(ui, frame)` and call it after asynchronous state changes. The default is event-driven. `fps` requests periodic frames and `maxRedrawFps` caps redraws while continuing to deliver events.
- Use a synchronous `onDispose(ui)` to unmount an embedded root or read a final editor value. `runApp` and `await screen.close()` call it once after terminal or overlay cleanup and before destroying their screen, even if the first draw failed. Guard resources that may not have been created. An earlier session or close error takes precedence.
- During `draw`, call `frame.requestFrame(30)` while a transition is active. It asks for one more draw at 30 fps. The fastest request wins (integer 1–240, default 60). An earlier redraw replaces it. `maxRedrawFps` and output backpressure still apply. A saved request function returns `false` after this draw.
- `requestFrame` returns `false` on focus loss (enable `focus: true`) or when `frame.reducedMotion` is true. Set `reducedMotion` explicitly or use `TIDAL_REDUCED_MOTION` or `REDUCE_MOTION` (`1`, `true`, `on`, `yes`, case insensitive). Explicit periodic `fps` updates still follow `animating`.
- `TestScreen` defaults to `reducedMotion: false` regardless of the environment. Accepted requests set `screen.pending`. The result of `await screen.render()` includes `requestedFps` (0 if none). Advance the manual clock with `await screen.render(1 / requestedFps)` when positive.
- Keep control callbacks synchronous too. Returning a promise from `onActivate`, `onDismiss`, `handle` or a painter raises a `TypeError`, even when TypeScript accepts `async` for a `void` callback. For a background command, handle success and failure explicitly, for example `onActivate() { void save().then(showSaved, showError); }`. Both handlers should update state and request a redraw. Cancel outstanding work when the session ends.
- Use `mouse: true` and `focus: true` to request terminal reports. By default Ctrl+C stops the app. You can also abort with `signal`. Await cleanup before starting another session. A disconnected or stalled terminal may miss reset commands.
- If `onEvent` saves or confirms directly, set `focusedInput: true` in `runApp` or `TestScreen.create`. This requests focus reports automatically in a terminal. From focus loss until focus returns, the host drops keys, mouse events and pastes. It still delivers both focus notifications and honors redraw requests. Drags and releases need a fresh matching press. Built-in Ctrl+C still exits. With `quitOnCtrlC: false`, Ctrl+C follows the key filter. The default is off. Filtering depends on the terminal reporting focus changes.
- At startup and after a size change, `runApp` delivers keys, paste and focus events in order after writing the new grid. Ctrl+C still stops immediately by default. The session rejects if more than 4,096 events or 1,048,576 UTF-16 code units of paste accumulate while waiting.
- Pass the original event to `focus.dispatch(event)`. A redraw can replace the focused control while earlier keys from the same read are still running. `Focus` rejects a buffered paste or left press for that replacement, even if it looks identical. An ordinary Tab followed by a paste still works. Raw `onEvent` callbacks can see the paste before dispatch. If `Focus` or an editor rejects it because the owner or selection changed, `runApp` ignores only the plain Enter keys (including CR/LF) immediately after the terminator in that read. Any other event or a later read ends this guard.
- Even at the same size, a new control can replace one still on screen. While a grid update is waiting on the terminal writer, `runApp` ignores new left clicks, their drags and releases, and any Enter after a discarded press until the write completes. A late release from a discarded click also suppresses Enter in the same input chunk. Existing drags, typing and Escape still work. Image transfers alone do not block clicks. The writer cannot confirm when a terminal displays the update.
- A resize cancels a held left button at its last valid cell. Raw handlers receive `kind: "release", cancelled: true`. Check `event.cancelled` before committing on release. `Focus` routes cancellation to the captured control’s cancellation hooks, bypassing normal release handlers. `Split` and `DataGrid` roll back previews. Until the new grid is written, `runApp` ignores mouse reports and any Enter following a discarded left press. A fresh press starts a new drag. In `TestScreen`, `resize` cancels a press received through `feed`. For a press sent with `dispatch`, dispatch the cancelled release yourself before calling `resize`.
- Add `hover: true` alongside `mouse: true` to request unpressed motion on supporting terminals. Look for `event.type === "mouse" && event.kind === "move" && event.button === "none"`. Drags identify the held button. For busy views, try `maxRedrawFps: 30` to limit repaint work while `runApp` continues delivering input.
- For a caption underline, use `new Focus({ buttonHover: true })` with those motion reports. Only enabled, unfocused buttons get the cue. Padding stays plain and keyboard focus stays put. Moving within one button leaves `focus.hoverRevision` unchanged. A custom host should save that number before `focus.dispatch(event)` and redraw if dispatch returns true **or** the revision changes. The return value still indicates consumption alone. Call `focus.clearHover()` on pointer leave and redraw if it returns true. This preserves a held drag.

For a custom overlay, keep `begin`, `prepare` and `invalidate` synchronous. On exit, `runApp` waits up to 350 ms for an in-flight frame. If that finishes, it allows up to 350 ms for `overlay.close`. A stalled close revokes the writer and rejects the session after terminal restoration. Keep slow work, such as saving files, outside that callback.

Use `focus.bounds()` to position a popup beside the focused control or `focus.bounds("save")` to locate a button in a test. Both read the last draw without running layout again. The result is a copy of the clipped layout rectangle in absolute cells. Hidden, disabled and out-of-scope controls return `undefined`. For partially covered controls, only the uncovered cells accept presses. After resizing or destroying a screen, `Focus` remembers its preferred ID but ignores old hit boxes and actions until the next draw.

### Keep the editor visible on narrow screens

Call `ui.arrange` on each draw to divide a region into 1–64 columns or rows. Here the editor needs at least 24 cells. The action pane has higher priority than the sidebar.

```js
const plan = ui.arrange(ui.region(), "columns", 2, [
  { min: 12, max: 16, priority: 1 },
  { min: 24 },
  { min: 10, max: 10, priority: 2 },
]);
ui.clear();
if (plan.fits) {
  const [sidebar, editor, actions] = plan.rects;
  if (sidebar.width) ui.region(sidebar).text(0, 0, "Files");
  ui.region(editor).text(0, 0, "Draft");
  if (actions.width) ui.region(actions).text(0, 0, "Save");
} else {
  ui.text(0, 0, "> Widen to edit");
}
```

At 35 columns, the sidebar collapses and `plan.gap` shrinks to one cell. Hidden panes keep their indices with zero rectangles. Below 24 columns, `fits` is false and all rectangles are empty. Reuse the absolute rectangles for mouse input. Use `"rows"` to stack panes and `weight` to divide extra cells up to each maximum.

### Browse a virtual grid of cards

For a launcher or contact sheet, keep the selected index and paint only `[page.first, page.end)`. This example supports arrow keys, Page Up/Down, Home, End and clicks. Escape exits.

```js
import { Attr, runApp } from "tidal-kit";

let selected = 0;
/** @type {import("tidal-kit").Tiles | undefined} */
let page;
await runApp({
  mouse: true,
  draw(ui) {
    ui.clear();
    page = ui.tiles(ui.region(), 100_000, {
      minWidth: 14, minHeight: 3, gapX: 1, gapY: 1,
      first: page?.first, reveal: selected,
    });
    for (let i = page.first; i < page.end; i++) {
      const rect = page.rect(i);
      if (!rect) continue;
      const card = ui.region(rect);
      const active = i === selected;
      const bg = active ? 0x15535e : 0x202638;
      card.clear(bg);
      card.text(0, Math.floor(card.height / 2), (active ? "> " : "  ") + "Run " + (i + 1),
        { bg, attrs: active ? Attr.bold : 0 });
    }
  },
  onEvent(event, { stop }) {
    if (event.type === "key") {
      if (event.code === "escape") return stop();
      selected = page?.step(selected, event.code) ?? selected;
    } else if (event.type === "mouse" && event.kind === "press" && event.button === "left") {
      selected = page?.hit(event.x, event.y) ?? selected;
    }
  },
});
```

Pass a region or an absolute cell rectangle to `ui.tiles`. Set `maxColumns` or `maxRows` to cap capacity. A single tile shrinks to fit a narrow pane. Empty panes yield no items. `rect` and `hit` use absolute cells. Gutters and unused slots return `null` from `hit`. `step` can leave the page and returns `null` when no move is possible. Arrows never wrap.

The immutable snapshot stays tied to its open screen. It retains its original geometry across resizes. Replace it on each layout and discard it when changing the data so a stale click cannot select a different record. If the pane can collapse, keep the last nonempty page’s `first` separately.

### Separate clicks from drags

Create `const g = ui.gesture({ repeatMs: 400, slopPx: 3 })` once per interactive region. During each draw call `g.sync(region)`. In your event handler call `g.handle(event, Math.floor(performance.now()))`. Use the event clock for this, since an idle app may go minutes between draws.

On `"pressed"` save the origin. On `"dragged"` preview the move. Commit the final pointer position on `"released"` even if the terminal skipped intermediate moves. A `"clicked"` result gives you `g.clicks` from one to three without delaying the first click. On `"cancelled"` restore your original value. `sync` can also report cancellation. Use `g.cancel()` when replacing a target inside the same rectangle. The full SDK includes gesture examples in `bindings/js/interaction.test.js`.

### Let users drag away to cancel a click

Buttons activate on left press by default. For a consequential action, use `button("Publish", { id: "publish", activateOn: "release", onActivate: publish })`. Keep a `Focus` across draws and forward events to `focus.dispatch(event)`. Enable `mouse: true` and `focus: true`. Plain Enter and Space still activate immediately.

For a directional pad or button grid, opt in to arrow navigation locally. This example gives ordinary controls first chance at the keys. Inside a modal, which consumes unmatched keys, call `focus.moveFocus(event.code)` in the grid buttons’ `onEvent` instead.

```js
function onEvent(event) {
  if (focus.dispatch(event)) return;
  if (event.type === "key" && !event.ctrl && !event.alt && !event.shift)
    focus.moveFocus(event.code);
}
```

`focus.neighbor(code)` previews the ID without moving. It prefers controls aligned with the focused one, then the nearest edges and closest center on the cross axis, with ties in tree order. It uses clipped bounds in the current scope and skips hidden, disabled, pointer-only and unreadable buttons. Other keys, a missing neighbor and a stale layout return `undefined` (`false` for `moveFocus`). Arrows never wrap. Tab keeps its usual order.

If a resize completely clips the focused control, its ID is remembered and `focus.id` becomes `undefined`. Enter and Space cannot activate a neighbor. Expand to restore focus, or choose another control with Tab, a click or `focus.focus(id)`. Removing or disabling a control still allows normal fallback.

If a resize or overlap leaves only the button background visible, focus stays on the button. This prevents Enter from activating a neighbor. Until a complete non-space glyph is visible, clicks, activation and the button’s `onEvent` are blocked, and `focus.hit` omits it. Tab still moves focus. For compatibility, an empty string keeps the rectangular target. For a custom button, prefer a `view` painter with a visible label.

For an action that requires the whole label, check `if (focus.buttonCaption("delete") === "full") removeItem();` inside `onActivate`. The result is `"partial"` when the label is clipped or covered but at least one whole non-space glyph remains. It is `"hidden"` otherwise, including empty labels, disabled or missing controls, custom views and stale layouts. The query uses the last drawn tree and its overlays. It cannot see separate drawing calls made afterward.

For a footer shortcut, use `button("F2 Help", { id: "help", pointerOnly: true, activateOn: "release", onActivate: help })` and bind F2 to `help()` in the app. A `pointerOnly` button or `view` with an ID leaves the editor focused, even across redraws. Tab and `focus.focus(id)` skip it. For a custom action, leave the press and release unconsumed so `onActivate` can run. Changing the keyboard owner cancels the gesture.

A release button captures the pointer automatically. Dragging out removes the underline and clears `focus.pressedId`. Dragging back in restores both. Releasing outside the button or over a covering control cancels the click. A key, paste, lost focus, resize, changed label or position, modal switch or `focus.invalidate()` ends the gesture. Use a new ID when the action changes. Returning true from `onEvent` consumes the press or release before activation.

### Attach a menu to a control

Use an earlier visible control’s ID inside a `stack`. The layout resolves it again on every draw. Press Enter to open the menu. Esc or a left press outside the border closes it. The matching release is consumed, even over the newly exposed button.

```js
import { runApp, stack, modal, button, Focus } from "tidal-kit";

const focus = new Focus();
let open = false;
function show(value) { open = value; focus.invalidate(); }

await runApp({
  mouse: true,
  draw(ui, { stop }) {
    const file = button("File", { id: "file", width: 8, height: 1, onActivate: () => show(true) });
    const menu = modal({
      id: "menu", anchor: "file", width: 18, height: 4,
      placement: { side: "below", policy: "around" },
      dismissOnOutsidePress: true, onDismiss: () => show(false),
    }, button("Back", { id: "back", onActivate: () => show(false) }),
       button("Quit", { id: "quit", onActivate: stop }));
    ui.draw(stack({}, file, ...(open ? [menu] : [])), { focus });
  },
  onEvent(event) { focus.dispatch(event); },
});
```

- An `anchor` replaces the modal’s `x` and `y`. It can also be an absolute point `{ x, y }` or rectangle `{ x, y, width, height }`. If the trigger disappears, becomes disabled or fully covered, or the menu cannot fit even one cell, the modal stays active without painting. Keep an `onDismiss` handler or remove the modal when the trigger goes away. Outside presses dismiss only when enabled.
- For custom layers use `ui.placePopup(bounds, anchor, { width, height, side, align, gap, policy })`. Pass a region or a full rectangle as bounds and an absolute point or rectangle as anchor. This pure calculation returns `{ area, side }` in absolute cells, or `null`. Paint with `ui.region(area)`. The preferred side defaults to `"below"`, with `"above"`, `"right"` and `"left"` also available. The default `"flip"` policy tries the opposite side too. `"around"` tries all four and `"fixed"` tries just the preferred side. The largest visible area wins, preserving `gap` (default 0). Align with `"start"` (default), `"center"` or `"end"`.
- `focus.hit(x, y)` returns the control ID at an absolute cell without changing focus, even during pointer capture. It returns `undefined` for covered, disabled or out-of-scope controls and while the hit map is invalidated.
- To inspect a layout, [install the current checkout](#find-an-example). Import `ViewRecorder` from `tidal-kit`, create `const recorder = new ViewRecorder()` once and pass it to `ui.draw(tree, { focus, recorder })`. For the last draw, `recorder.hit(x, y)` returns the target index at an absolute cell. `recorder.pick(x, y)` also considers decoration when there is no target. Both return `undefined` on a miss. Use `recorder.records.find(r => r.focusSuspended)` to see which control lost its space but is waiting to regain keyboard focus. For example, if Cancel no longer fits in a dialog, Enter cannot silently activate Delete. The snapshot omits captions and input values. It includes IDs, so use fixed names without sensitive data.

### Return to the same button after Help

Press Tab and Enter to open Review, then Tab and Enter to open Help. Esc returns to the Help button. A second Esc returns to Review on the home screen. The outer dialog stays mounted while Help is open.

```js
import { Focus, button, column, modal, runApp, stack, text } from "tidal-kit";

const focus = new Focus();
let depth = 0;
function show(next) {
  focus.invalidate();
  depth = next;
}

await runApp({
  mouse: true, focusedInput: true,
  draw(ui, { stop }) {
    const home = column({},
      button("Quit", { id: "quit", onActivate: stop }),
      button("Review", { id: "review", onActivate: () => show(1) }));
    const actions = column({},
      button("Cancel", { id: "cancel", onActivate: () => show(0) }),
      button("Help", { id: "help", onActivate: () => show(2) }));
    const help = modal({ id: "tips", width: 26, height: 5, onDismiss: () => show(1) },
      text("Esc returns to Review"),
      button("Close", { id: "close", onActivate: () => show(1) }));
    const review = modal({ id: "review-dialog", width: 34, height: 9, onDismiss: () => show(0) },
      stack({}, actions, ...(depth === 2 ? [help] : [])));
    ui.draw(stack({}, home, ...(depth ? [review] : [])), { focus });
  },
  onEvent(event) { focus.dispatch(event); },
});
```

Nest a dependent dialog inside its parent as above. Sibling dialogs keep separate histories. If Help must be a sibling and belongs to a specific review, use a stable ID such as `JSON.stringify([reviewInstance, helpInstance])`. Change the instance ID when replacing the review. In React, set the modal’s `id` even if you also use a React key.

Call `focus.invalidate()` when switching actions or documents. It keeps the preferred focus but discards unfinished paste and left-press reports even if the next draw looks identical. Pass the original event to `focus.dispatch`. For ordinary status updates, just redraw. `runApp` requests a draw after input. Call the saved `frame.redraw()` after an asynchronous change.

### Align labelled inputs

Save this as `name.mjs` and run `node name.mjs`. Click in the field to position the caret. Enter accepts a nonblank name and Esc cancels. Resize to see the label move above the input.

```js
import { Focus, runApp, view } from "tidal-kit";
import { LineEditor } from "tidal-kit/line-editor";

const focus = new Focus(), name = new LineEditor();
await runApp({
  mouse: true, focus: true,
  draw(ui, { stop }) {
    ui.clear();
    const pane = ui.region({ x: 2, y: 1, height: 3 });
    const row = pane.formRow("Name", {
      labelWidth: 8, minInput: 10, reserveMessage: true,
      status: !name.canSubmit ? "invalid" : name.value.trim() ? "valid" : "normal",
      message: name.canSubmit ? "Enter to accept · Esc to cancel" : "Edit the rejected input",
    });
    pane.region(row.input).draw(view(name, {
      id: "name", onSubmit() { if (name.value.trim()) stop(); },
    }), { focus });
  },
  onEvent(event, { stop }) {
    if (event.type === "key" && event.code === "escape") stop();
    else focus.dispatch(event);
  },
});
```

Use the same `labelWidth` minimum across rows to align fields. The default `minInput` is 12 cells. `reserveMessage` keeps the field in place as status changes between `normal`, `pending` (~), `valid` (+) and `invalid` (!). Pass `theme` to both calls for matching colors.

`pane.measureFormRow(pane.width, 0, "Name", options).height` gives the requested height without painting. Supply the available height for actual geometry. Check `stacked`, `labelClipped` and `messageClipped` on tight layouts. The four rectangles (`label`, `input`, `message`, `marker`) start at the row’s origin, even with explicit `x` and `y`. Only the surroundings are painted. Forward absolute pointer coordinates unchanged to `Focus`. Label and message are single lines limited to 1 MiB of UTF-8 combined.

For **multiple fields**, one `draw(tree, { focus })` must contain all the controls. Each draw replaces that router’s entire hit map and Tab order. In this two-field example, each row paints its label first and places its editor above it. Click either field or press Tab to switch. Enter accepts two nonblank values. Esc cancels.

```js
import { Focus, runApp, stack, text, view } from "tidal-kit";
import { LineEditor } from "tidal-kit/line-editor";

const focus = new Focus();
const fields = ["From", "To"].map(id => ({ id, editor: new LineEditor() }));
await runApp({
  mouse: true, focus: true,
  draw(ui, { stop }) {
    if (ui.height < 2) return ui.draw(text("Need two rows"), { focus });
    const height = Math.min(3, Math.floor(ui.height / fields.length));
    const rows = fields.map(({ id, editor }, i) => {
      const opts = { labelWidth: 6, minInput: 10, reserveMessage: true,
        message: editor.canSubmit ? "Tab · Enter · Esc" : "Edit rejected input" };
      const { input } = ui.measureFormRow(ui.width, height, id, opts);
      return stack({ y: i * height, height },
        view((screen, bounds) => screen.region(bounds).formRow(id, opts)),
        view(editor, { id, ...input, onSubmit() {
          if (fields.every(f => f.editor.canSubmit && f.editor.value.trim())) stop();
        } }));
    });
    ui.draw(stack({}, ...rows), { focus });
  },
  onEvent(event, { stop }) {
    if (event.type === "key" && event.code === "escape") stop();
    else focus.dispatch(event);
  },
});
```

### Fit shortcuts on one row

In `draw`, replace the first row of a region or pass local bounds to `ui.hints`. Higher priorities fit first. Ties favor earlier items. The visible shortcuts stay in their original order.

```js
const items = [
  { key: "↑↓", label: "Navigate", compact: "Move" },
  { key: "Enter", label: "Open", priority: 2 },
  { key: "Esc", label: "Cancel", compact: "", priority: 1 },
];
const footer = ui.region({ y: ui.height - 1 });
const layout = footer.hints(items, { align: "center", key: { fg: 0x69e1e5 } });
```

Omit `compact` to require the full label. Set it to `""` to allow a bare key. Set `gap` for the preferred spacing (default 2, minimum 1) and `key` and `label` for styles. Up to 64 items, 1 MiB of UTF-8 total and priorities 0–255 are supported.

`ui.measureHints(width, items, options)` returns the same layout without drawing. Check `layout.shown`, `layout.width` and `layout.spans` (zero width means hidden). For a pointer on the footer row, use `layout.hit(event.x - footer.x)` to get the original index or `null`. The app handles keys and clicks. Pass the index as `pressed` for emphasis. Cancel a pending click if its target moves or changes.

### Wrap shortcuts across rows

Use the same items with `ui.hintBar` or a region. `minimal`, `keycaps`, `segmented`, `floating` and `toolbar` share the same hit testing. A floating frame needs three rows and a toolbar needs two. With fewer rows, both use keycaps.

```js
const pane = ui.region({ y: Math.max(0, ui.height - 4) });
const theme = ui.themePreset("harbor");
const options = { theme, variant: "floating", wrap: true, primary: 1, trailing: 2 };
const plan = pane.measureHintBar(pane.width, pane.height, items, options);
const barLayout = pane.hintBar(items, options);
```

`plan.variant` reports the actual variant. Only the first `plan.frame.height` rows are replaced. `barLayout.slots` contains local rectangles in input order. Use `barLayout.hit(event.x - pane.x, event.y - pane.y)` for a zero-based index or `null` on gaps, borders and disabled items. Pass an index as `hovered`, `selected`, `focused` or `pressed` without moving targets.

Here `primary: 1` accents the second key and label without selecting them. `trailing: 2` puts the third item and any later items on the right and keeps earlier items on the left. For a single centered group, omit `trailing` and use `align: "center"`. The layout reports the resolved `background` color.

When the first shortcut switches between `Space Play` and `Space Pause`, use `reserve: [11]` to keep the next shortcut still. Supply up to one content width per input item in cells (0–8192), before padding. Zero and omitted entries use natural widths. Spare cells after a shorter item ignore clicks. If space runs short, the bar drops all reservations together to fit more shortcuts and captions.

`padding` adds cells on both sides of the item. Keycaps also pad the key before its label. Set `padding: 0` to remove it or `separator: ""` to suppress dividers. The separator counts toward the 1 MiB limit. Override `key`, `label`, `surface` or `divider` with a style. For custom drawing, `ui.designStyle("keycap", { theme, focused: true })` returns a complete style. Use `ui.supportsHintBar` and `ui.supportsDesign` with older Wasm builds.

Use an array or `Set` for `disabled` so that measurement and each draw see the same indices.

For a live terminal, enable images with `runApp({ images: "auto", draw })`. Create a dedicated `PixelSurface` once and reuse it each frame. `presentHintBar` paints the cells first and requests a high-resolution overlay when supported. It returns the same cell layout for hit testing. The overlay may resize and overwrite the surface. Headless output, unsupported text and drawing inside a pixel clip all keep the readable cells.

```js
import { PixelSurface } from "tidal-kit/pixels";

const layer = await PixelSurface.create(1, 1);
function drawFooter(pane) {
  return layer.presentHintBar(pane, items, options);
}
```

Call `layer.destroy()` when the app exits.

For a `PixelSurface` sized to the same grid, try the pixel bar before drawing a cell fallback.

```js
const cellWidth = 10, cellHeight = 24;
const pixels = surface.supportsHintBar
  ? surface.hintBar(items, { ...options, cellWidth, cellHeight,
      width: pane.width * cellWidth, height: pane.height * cellHeight })
  : null;
if (pixels === null) pane.hintBar(items, options);
```

Missing glyphs or type too small to draw return `null` without changing the surface. A successful result with `pixels.cells.shown === 0` means nothing fit. Pixel bounds use absolute coordinates. `pixels.rect(pixels.cells.frame)` converts local cell geometry to pixels, and `pixels.hit(x, y)` checks the clip in effect when the bar was drawn.

### Show all shortcuts in a help pane

Reuse the bar’s `items` and `theme` above. The guide clears the pane and wraps full captions in declaration order, including shortcuts hidden by a narrow bar. Keep `first` between frames. Call `scrollHelp` with `event.code` for each navigation key and request a redraw. Measuring on each key lets several presses move through the guide before the next draw.

```js
let first = { item: 0, line: 0 };
function drawHelp(pane) {
  return pane.hintGuide(items, { first, system: { theme } });
}
function scrollHelp(pane, code) {
  const page = pane.measureHintGuide(pane.width, pane.height, items, { first });
  if (!page.rows) return;
  first = { up: page.previous, down: page.next, page_up: page.pageUp,
    page_down: page.pageDown, home: { item: 0, line: 0 }, end: page.last }[code] ?? first;
}
```

Positions count from zero. A nonzero `line` scrolls within a single tall action. Measure with height zero to get `totalRows` for sizing. Pass the same `disabled` array or Set to the bar and guide. The guide uses the system’s `title` style for keys and `body` for captions. Check `ui.supportsHintGuide` when loading older Wasm.

### Display an ANSI log line

`ui.ansiLine` accepts a string or UTF-8 `Uint8Array` up to 1 MiB. It stops at the first LF and returns the number of cells painted. `ansiWidth` measures the full line. Both expand tabs at multiples of `tabStop` (default 4, range 0–255, zero means one).

```js
const line = "\x1b[1;38;2;255;180;90mWARN\x1b[0m\t海";
const pane = ui.region({ y: 1, height: 1 });
const scroll = Math.max(0, pane.ansiWidth(line) - pane.width);
pane.ansiLine(0, 0, line, { scroll, colors: "foreground", bg: 0x121624 });
```

`scroll` and `maxWidth` count cells. A partly clipped wide glyph becomes a styled space. Only SGR can change styling. Other terminal commands, including link destinations and clipboard commands, are skipped. Styles can still disguise text. Use `colors: "plain"` with trusted `fg`, `bg` and `attrs` for untrusted logs. `"foreground"` protects the background and reverse attribute. The default `"all"` accepts colors and attributes. Ordinary `ui.text` never interprets SGR.

#### Pan and search a long log line

The v2.0.0 package can draw a line with `ui.ansiLine`. For indexed search, [install the current checkout](#find-an-example).

When a user scrolls the same line repeatedly, call `ui.indexAnsiLine` once and keep the result across frames. The index copies the line up to the first LF and fixes the tab spacing. This example draws the start of a line, then shows a search hit on the next row.

```js
const entry = ui.indexAnsiLine("deploy\tregion=東\x1b[1m京\x1b[0m done", { tabStop: 8 });
try {
  const preview = ui.region({ width: 14, height: 2 });
  const hit = entry.find("東京");
  entry.draw(preview, { ellipsis: true, colors: "plain" });
  if (hit) entry.draw(preview, {
    y: 1, scroll: Math.max(0, hit.start - 2), highlight: hit, colors: "plain",
  });
} finally {
  entry.destroy();
}
```

Use `entry.find("東京", { backward: true })` for the final occurrence. Add `caseSensitive: true` to distinguish `deploy` from `DEPLOY`. Both options default to `false`. If an older Wasm build only supports the default search, requesting either option throws.

`entry.width` and the range returned by `find` count terminal cells before scrolling. The end is exclusive. A search ignores styling and hidden commands, treats expanded tabs as spaces and uses Unicode simple case folding. Pass a UTF-8 query of at most 512 bytes. Empty queries and misses return `null`.

`highlight` accepts the range directly. By default it swaps the base foreground and background and clears attributes. Supply `fg`, `bg` or `attrs` on the range to customize it. `ellipsis: true` puts … in the last cell when more text follows. Use the original screen or any region of it. Destroying the screen releases its indexes. On older Wasm check `ui.supportsIndexedAnsiLine` and use `ansiLine` for one-off draws.

### Inspect cells and position the caret

Use `ui.graphemes("क्षि👩‍💻\r\n")` to split text into editing units. It returns `["क्षि", "👩‍💻", "\r\n"]` using Unicode 17 extended grapheme clusters (UAX #29). Screens and regions preserve the original text, including a leading U+FEFF. Lone UTF-16 surrogates and inputs over 1 MiB of UTF-8 raise `RangeError`. A cluster may span multiple display glyphs. Use `ui.measure` for cell widths.

`ui.fittedWidth(text, limit)` returns the width of the longest prefix of complete glyphs that fits. The limit defaults to the screen or region width. For example, `ui.fittedWidth("A海", 2)` returns 1.

`ui.cellAt(x, y)` returns a copy of `{ text, width, fg, bg, attrs }` with the original RGB colors even in mono mode. The second column of a wide glyph has empty text and width 0. Coordinates outside the grid and pending high-resolution images return `null`. Queries leave the next diff and queued images untouched. Use `screen.cellAt` and `screen.textCursor` on a `TestScreen` after awaiting `render()`, as in the prompt example above.

A focused `LineEditor` anchors the hidden terminal cursor at the painted caret. Some terminals use this position for IME candidates. A layer that covers the caret removes this automatic anchor. When the field loses focus, it reclaims the caret cell for text. The terminal handles composition. For a custom editor, call `ui.setTextCursor(x, y)` while painting and `ui.clearTextCursor()` on blur. `ui.textCursor` returns the requested position or `null`. A region uses local coordinates and only clears an anchor inside it. Clearing the screen or resizing it drops the anchor. The renderer appends one positioning sequence after a repaint or caret move and sends nothing for an unchanged frame.

### Switch themes

Choose `themes.dusk`, `themes.highContrastDark` or `themes.highContrastLight`. The original JavaScript palette is available as both `themes.default` and `defaultTheme`. In this example press Enter to switch between light and dark. Tab to **Quit** and press Enter to exit.

```js
import { box, button, Focus, progress, runApp, text, themes } from "tidal-kit";

const focus = new Focus();
let dark = true;
await runApp({
  mouse: true,
  draw(ui, { stop }) {
    const theme = dark ? themes.highContrastDark : themes.highContrastLight;
    ui.draw(box({ paddingX: 1 },
      text("Archive · 65%"),
      progress(0.65),
      button(dark ? "Use light" : "Use dark", {
        id: "contrast", onActivate() { dark = !dark; },
      }),
      button("Quit", { id: "quit", onActivate: stop }),
    ), { theme, focus });
  },
  onEvent(event) { focus.dispatch(event); },
});
```

Pass a theme to `ui.draw`, `region.draw` or a subtree such as `column({ theme: themes.dusk }, ...)`. React and Solid both export `themes`. Use `<Column theme={themes.dusk}>` in React and the same `column` call in Solid. The presets are frozen. Copy one to customize it, for example `{ ...themes.dusk, accent: 0xffdfaa }`.

The two high-contrast presets provide at least 7:1 for text and 3:1 for borders and progress bars in RGB and the standard xterm 256-color palette. Disabled buttons, editors, pickers and sliders use italics in these presets to preserve contrast. Other presets use dim text. In monochrome, `theme` alone keeps the dim cue. Custom views receive `bounds.disabled` and choose their own cue. Recheck contrast after overriding colors. Setting `edge` colors panel borders and the progress track, with `accent` for the fill. Buttons and selections use `surface`. A `LineEditor` in `view(editor, { id: "query" })` inherits the theme. In monochrome, focused buttons and carets use reverse video and selected text stays underlined. `SessionView` keeps its own `"light"` and `"dark"` themes.

To use your own colors, create a theme once per palette change on a screen or region.

```js
const theme = ui.themeFromColors({ bg: 0xfffaf5, fg: 0x393334, accent: 0xdd6143, highContrast: true });
ui.draw(tree, { theme, focus });
```

The frozen theme keeps `bg` and adjusts `fg` and `accent` when needed. Text colors meet 4.5:1 against both `bg` and `surface` in RGB and xterm indexed color. Progress fill meets 3:1 against its track. With `highContrast: true`, text meets 7:1 and borders meet 3:1 against `bg`. If the background cannot support the requested contrast, the method throws `RangeError`. Try a lighter or darker background.

### Share a design system across editors

With the current checkout, pass one `system` to `LineEditor`, `TextArea` and `Picker`. Here the search box stays active while the note is disabled. Omit the system’s `theme` for Harbor.

```js
import { Attr, Tidal, themes } from "tidal-kit";
import { LineEditor } from "tidal-kit/line-editor";

const ui = await Tidal.create(24, 6);
try {
  const system = ui.designSystem({
    theme: themes.highContrastDark,
    styles: { field: { add: Attr.bold } },
  });
  const query = new LineEditor();
  const note = ui.textArea({ value: "東京" });
  query.draw(ui, { system, placeholder: "Search notes" });
  note.draw(ui, { system, y: 1, disabled: true });
  console.log(ui.snapshot());
} finally {
  ui.destroy();
}
```

The `field` patch applies last, after the selection, caret and disabled cue. A single-line field styles only its first row. The high-contrast presets use italics for disabled system fields even in monochrome. Text snapshots omit these attributes. Inspect `ui.cellAt(0, 1).attrs` to check them.

With direct drawing, `disabled` hides the caret. Send events only to enabled controls. With `view(editor, { id, disabled })`, `Focus` handles that routing. Use either `theme` or `system` per draw. `note.supportsStyled` reports native support. Older Wasm with workspace support uses `restyle` when available.

### Color a reading and scroll its details

Build the scale once per palette. This example uses a live screen `ui`, whole percentages from 0 to 100 and a nonnegative row offset.

```js
const heat = ui.colorScale([0x102542, 0xffc447], 101);
const details = "The CPU limit was exceeded for three consecutive checks.";

function drawLoad(percent, scroll) {
  const bg = heat[percent];
  ui.text(0, 0, `CPU ${String(percent).padStart(3)}%`, { bg, fg: ui.ink(bg) });
  const pane = ui.region({ y: 1, width: 20, height: 2 });
  const last = Math.max(0, pane.wrappedHeight(details) - pane.height);
  pane.clear();
  pane.wrappedText(details, { offset: Math.min(scroll, last) });
}
drawLoad(83, 1);
```

- `colorScale(stops, size)` samples 1–256 evenly spaced OKLab stops into a reusable `Uint32Array` of 1–65,536 RGB values. `ink(bg, dark, light)` chooses the higher contrast foreground, defaulting to black and white. Check `contrastRatio(fg, bg)` for the ratio from 1 to 21. Both use the current mode, or accept a final `"rgb"`, `"indexed"` or `"mono"` argument. Indexed uses the standard xterm palette. Mono returns the dark choice and an unknown ratio (`null`).
- To vary a hue, start with `const tone = ui.oklchFromRGB(0x69e1e5)` and use `ui.oklchToRGB({ ...tone, h: tone.h + 30 })`. Hue wraps in degrees. Conversion reduces chroma if needed to fit sRGB. For a slider, use `ui.oklchMaxChroma(tone.l, tone.h)` for the continuous range from gray. Near blue, a stronger color can re-enter the gamut, so check an arbitrary tone with `ui.oklchInGamut(tone)`. Preview a 256-color terminal with `const { index, color } = ui.indexedColor(0x69e1e5)`. It returns the fixed xterm index and mapped RGB in every mode.
- `wrappedHeight(text, width, { maxRows, wrap })` counts rows. Width defaults to the pane width. `wrappedText(text, { x, y, width, height, offset, wrap, fg, bg, attrs })` returns the rows painted, including blank lines. Unused cells stay untouched. Default `"word"` drops spaces at soft breaks. Use `"glyph"` in both calls to keep indentation. CR, LF and CRLF break lines. A final break adds no extra row. A glyph too wide for the pane becomes `…`.
- Pass `{ wrap: "prose" }` to both calls to keep common closing punctuation and small kana off the start of a line when possible. This mode also drops spaces at soft breaks. For example, `ui.document("海辺。明日", 4, { wrap: "prose" })` gives three rows, `海`, `辺。` and `明日`. Use `doc.reflow(width)` to keep that mode after resizing or `doc.reflow(width, { wrap: "word" })` to switch back.

### Plot irregular measurements

In `draw(ui)`, place each sample at its actual time in seconds. A descending range puts larger signals at the top. A missing reading breaks the line. The axes use Braille dots, two across and four down per cell.

```js
ui.clear();
const plot = ui.region({ x: 4 });
if (plot.width && plot.height >= 3) {
  const time = plot.scale(0, 60, 0, 2 * plot.width - 1);
  const signal = plot.scale(1, 100, 4 * plot.height - 1, 0, "log");
  const seconds = [0, 4, 8, 19, 23, 41, 60];
  const readings = [2, 70, 22, NaN, 4, 32, 9];
  let lastX = 0, lastY = 0;
  for (const p of time.points(signal, seconds, readings)) {
    const x = Math.round(p.x), y = Math.round(p.y);
    plot.line(p.move ? x : lastX, p.move ? y : lastY, x, y);
    lastX = x;
    lastY = y;
  }
  for (const tick of signal.ticks(3)) {
    const dot = signal.project(tick);
    if (dot !== null) ui.text(0, Math.floor(dot / 4), String(tick));
  }
}
```

For a click, `time.nearest(seconds, 2 * (event.x - 4) + 0.5)` returns the closest visible source index in screen space, or `null`. Ties favor the first index. Missing readings are still selectable. Pass the same finite, nondecreasing times you drew. Both methods copy and validate the data on each call, so prefer a typed array for large series.

`time.points(signal, seconds, readings)` uses two axes from the same screen. Each rounded x column keeps up to four source readings in order (first, minimum, maximum and last). A point has projected `x`, `y`, the original `index` and a `move` flag that starts a stroke. Smaller runs in the same column may disappear. For a selection on an index-based `ui.trace` chart, call `brush.setDirectional(first, end, true)` after synchronizing a `Brush` to put its cursor on the first selected sample. Pass `false` for the last. The end index is exclusive.

Keep the latest `time` axis for picking. For example, `time.invert(2 * (event.x - 4) + 0.5)` maps a screen column’s center to seconds. Rebuild the axes when the plot size changes. Both intervals need distinct finite endpoints. The default scale is linear. Log domains must be positive.

`project` and `invert` return `null` for nonfinite or out-of-bounds inputs. `projectMany` and `invertMany` accept up to 1,048,576 numbers in an array, `Float32Array` or `Float64Array` and return a new `Float64Array` with `NaN` at missing positions. `ticks(capacity)` returns domain values in axis order, up to six by default and never more than 256.

### Clip a custom painter

Use `ui.region(bounds)` when a long label, chart or image should stop at a widget's edge. Its drawing methods start at the region's own `(0, 0)`. The outer screen owns rendering and cleanup.

```js
import { row, text, view } from "tidal-kit";

const badge = view((ui, bounds) => {
  const pane = ui.region(bounds);
  pane.clear(0x123044);
  pane.text(0, 0, "Building dependencies", { fg: 0x93ffda, bg: 0x123044 });
}, { width: 10, height: 1 });

const status = row({ gap: 1 }, badge, text("Cancel"));
```

`pane.region({ x: 2 })` starts two columns inside its parent. `pane.x` and `pane.y` give its absolute origin. `pane.draw(tree)` clips the layout to the region. Nested view callbacks still receive the original screen and **absolute** bounds, so call `ui.region(bounds)` again inside each custom painter. `pane.inspect(tree)` and `Focus` also report absolute coordinates.

Text stops before a wide glyph that would straddle an edge. Overwriting one half of a previously drawn wide glyph clears its other half, even across the boundary. Recreate regions from current bounds when layout changes.

### Highlight a row without replacing its text

After drawing the rows, tint the selected line and underline it so the selection remains visible in monochrome. Import `Attr` from `tidal-kit`.

```js
pane.restyle({ y: selectedRow, height: 1, bg: 0x247fac, opacity: 96,
  add: Attr.underline, remove: Attr.dim });
```

`ui.restyle(options)` and `pane.restyle(options)` take local `x`, `y`, `width` and `height`, defaulting to the entire area. Omit `fg` or `bg` to preserve that color. Integer `opacity` (0–255, default 255) affects only colors. Attributes are removed first, then added. Redraw the base before each translucent highlight to avoid accumulating the tint.

A partial wide glyph, a reserved image cell and the text cursor stay untouched. Regions clip to the current screen on each call. An empty region paints nothing. When loading an older Wasm file, check `ui.supportsRestyle` before calling.

### Cache a static background

Call `drawHeader(ui, count)` from each draw. Save the styled cells once per size, before adding the live count. Restoring the spaces also clears old digits when the number gets shorter.

```js
let header;
function drawHeader(ui, count) {
  const pane = ui.region({ height: 3 });
  if (header && header.width === pane.width && header.height === pane.height) {
    pane.drawLayer(header);
  } else {
    header?.destroy();
    pane.panel(0, 0, pane.width, pane.height);
    pane.text(2, 1, "Queue", { maxWidth: Math.max(0, pane.width - 3) });
    header = pane.captureLayer();
  }
  pane.text(8, 1, String(count), { maxWidth: Math.max(0, pane.width - 9) });
}
```

`ui.captureLayer(bounds)` and `pane.captureLayer(bounds)` copy the local rectangle, defaulting to the whole area. The immutable layer keeps its original `width`, `height` and absolute clipped `bounds` across resizes. An empty capture is valid. Capturing pending high-resolution image cells throws.

Use `pane.drawLayer(layer, { sourceX: 2, sourceY: 1, x: 0, y: 0, width: 10, height: 2 })` to copy a crop without scaling. Partial glyphs are skipped. The destination keeps its text cursor. Set `skipSpaces: true` for transparent plain spaces, even colored ones.

Each layer belongs to one screen and its regions. Rebuild it when the content or theme changes. Call `layer.destroy()` when replacing it. The screen frees remaining layers on destruction. Check `ui.supportsLayers` when loading older Wasm.

### Resize two panes

Keep one `Split` per divider and call `layout` on every draw. Paint each returned region independently. This example keeps the preview visible on narrow screens and restores the preferred ratio when space returns.

```js
import { runApp, Split, text } from "tidal-kit";

const split = new Split();
await runApp({
  mouse: true, focus: true,
  draw(ui) {
    const { first, divider, second } = split.layout(ui, {
      minFirst: 10, minSecond: 16, initialPercent: 35, narrow: "second",
    });
    first.draw(text("Files"));
    divider.clear(split.dragging ? 0x51e3c2 : 0x345574);
    second.draw(text("Preview · Q quit"));
  },
  onEvent(event, { stop }) {
    if (split.handle(event, true)) return;
    if (event.type === "key" && event.text === "q") stop();
  },
});
```

Drag the divider or use ← → for one cell and Shift for five. Esc cancels a drag. Enter or middle-click resets the size. Use `axis: "rows"` for top and bottom with ↑ ↓. Pass `true` only for the divider with keyboard focus. Keep calling `handle(event)` for the others so they see releases outside their bounds and terminal focus changes. Call `split.cancelPointer()` when opening a dialog.

Nest another split inside `second` or `ui.region(bounds)`. Save and restore `split.position` in basis points from 1 to 9999. For example, 3500 means 35%, and 0 follows `initialPercent`. Draw again after assigning it before sending more input.

### Keep typing while the screen catches up

Check imported values with `LineEditor.isValid(text, maxBytes)` before assignment. The default limit is 8,192 UTF-8 bytes. Invalid text throws on assignment and blocks submission without replacing the selection or history. Typing and paste reject a whole edit on invalid controls, bidi overrides, noncharacters or a detached U+200C. Persian and Arabic half-spaces are accepted after a supported Arabic letter and up to two combining marks. Line breaks and tabs in pastes become spaces. Emoji with ZWJ are accepted. The standalone `LineEditor` works without a screen and uses the host’s `Intl.Segmenter` for movement. Its boundaries can differ from `TextArea` and `ui.graphemes` on other Unicode versions. The bounded cell renderer can split long clusters or replace orphan marks and joiners. It does not perform bidi reordering.

For async suggestions, save `const revision = query.revision` before the request and apply its result only if `query.revision === revision` on the same `LineEditor`. This bigint changes on each accepted edit, assignment, undo or redo, even if the text is identical. Movement, selection and rejected edits leave it unchanged. Check `query.canSubmit` before confirming a result.

Several keystrokes can arrive in one read. Keep the editor and its ID stable. A `LineEditor` calls `onEdit` when its value changes and `onSubmit` on plain Enter. A rejected edit or truncated paste blocks submission until recovery. A `TextArea` reports accepted edits with `onEdit` and inserts a new line on Enter. Read the editor directly in these synchronous callbacks.

```js
import { Focus, Tidal, column, text, view } from "tidal-kit";
import { LineEditor } from "tidal-kit/line-editor";

const ui = await Tidal.create(40, 3);
const focus = new Focus();
const query = new LineEditor({ maxBytes: 512 });
let submitted = "";
const tree = () => column({},
  view(query, {
    id: "find", height: 1,
    onEdit() { focus.invalidate({ ui, tree }); },
    onSubmit() { submitted = query.value; },
  }),
  text(query.value ? "Press Enter to search" : "Type a query"),
);
try {
  ui.draw(tree(), { focus });
  for (const ch of "海辺") {
    focus.dispatch({ type: "key", code: "char", text: ch, shift: false, ctrl: false, alt: false });
  }
  focus.dispatch({ type: "key", code: "enter", text: "", shift: false, ctrl: false, alt: false });
  console.log(submitted); // 海辺, before the next frame
} finally {
  ui.destroy();
}
```

React and Solid handle invalidation for you. In a manual loop, `focus.invalidate({ ui, tree })` suppresses old actions while allowing further edits to the same exposed field in the same dialog. It checks the latest layout in the last painted bounds. The tree and visible row factories can run for each queued key. Keep them pure. This check runs no painters, adjusts no scroll positions and schedules no output. Request your next frame as usual.

Use `focus.invalidate()` without arguments when changing documents or replacing actions. Assigning `value` gives the editor a new `inputKey`. Paint it before relying on callbacks. A wrapper can forward `get inputKey() { return editor.inputKey; }` to opt in. Fields with `onEvent` interception or in pointer-driven virtual rows wait for paint.

### Drag across controls

Reject a paste marked `truncated` as a whole. Node also sets this flag and sends empty text for malformed UTF-8. Pass the original event to `focus.dispatch(event)`. If the focused control or modal changes during a bracketed paste, `Focus` consumes the paste without inserting it, even when focus returns. A raw `onEvent` still receives the complete event. Manually created or copied paste events target the current control.

When drawing a `LineEditor` or `SessionView` directly in a region, use local draw coordinates and absolute screen cells for mouse events. Pass `focused: false` when inactive so the focused pane keeps the caret.

Keep a single `Focus` and one editor instance between frames. Enable `mouse: true` and `focus: true`, call `ui.draw(view(editor, { id: "search", height: 1 }), { focus })` and forward events to `focus.dispatch(event)`. A `LineEditor` or `SessionView` that accepts a left press keeps receiving drag and release events outside its bounds. Wheel events still follow the pointer. A move with `button: "none"` means the release was missed. It cancels capture before routing hover under the pointer. A late release cannot commit that drag. A release with `button: "none"` is a valid way to end a live drag. For a custom host that loses pointer capture, call `focus.cancelPointer()` without changing keyboard focus.

For a custom focusable control, set `capturePointer: true` and handle absolute coordinates in `onEvent`. A view controller captures automatically when `handle` returns true for the press. Set `capturePointer: false` to opt out. `focus.capturedId` identifies the owner. Keep its ID and controller stable across draws. Blur, focus changes, removal, disabling, full occlusion and modal changes cancel capture. Clear transient drag state in `onPointerCancel()` or the controller's `cancelPointer()`. If you wrap an editor, divider or grid, forward that method too, for example `cancelPointer() { table.cancelPointer(); }`.

When removing a whole tree, call `focus.reset()` before releasing its controllers. It cancels any captured gesture, drops the hit map and forgets saved focus without changing the screen. Pass the same `Focus` to the next draw to start fresh.

### Draw RGB images in a layout

Pass the bounds of a `view` directly to `drawRGB`. This example stretches a 2 × 2 tile across the available area. Increasing the terminal size keeps the title on its own line. Press **Ctrl+C** to exit.

```js
import { column, runApp, text, view } from "tidal-kit";

const tile = Uint8Array.of(
   28,  35,  66,    89, 213, 210,
  246, 148, 127,    28,  35,  66,
);
const preview = view((ui, bounds) =>
  ui.drawRGB(2, 2, tile, { ...bounds, fit: "stretch" }));
await runApp({
  images: "auto",
  draw(ui) { ui.draw(column({}, text("Palette"), preview)); },
});
```

- Use tightly packed RGB bytes in row order, three bytes per pixel. The source can be a `Uint8Array`, `Uint8ClampedArray` or Node `Buffer`. Each axis is limited to 8,192 pixels and the image to 16,777,216 pixels. You can reuse the source as soon as the call returns.
- `drawRGB` clips the rectangle to the screen, then fits the image. Default `fit: "contain"` preserves aspect ratio with a black matte. Set `background` to another RGB color, use `"cover"` for a centered crop or `"stretch"` to fill both axes.
- Default `mode: "quadrants"` averages four regions per cell and chooses two colors. Try `"half"` for faster animations or `"mono"` for density characters. Monochrome screens select density characters automatically. Draw text afterwards to overlay a label.
- With a `PixelSurface`, use `pixels.drawTo(ui, { ...bounds, mode: "quadrants" })` to avoid creating an RGB snapshot. `drawTo` still defaults to half blocks. The normal cell renderer handles the diff for both paths. With a custom Wasm build, check `ui.supportsDrawRGB`.

### Save a PNG snapshot

`encodePNG()` returns an independent `Uint8Array` with the entire surface, including pixels outside the current clip. This Node example writes a new file and leaves any existing `chart.png` untouched.

```js
import { writeFile } from "node:fs/promises";
import { PixelSurface } from "tidal-kit/pixels";

const pixels = await PixelSurface.create(240, 64);
try {
  pixels.clear(0x102542).rect(12, 40, 160, 10, { color: 0x51e3c2 });
  pixels.text(12, 10, "Build 74%", { bold: true });
  await writeFile("chart.png", pixels.encodePNG(), { flag: "wx" });
} finally {
  pixels.destroy();
}
```

In a browser, use the bytes to create an `image/png` Blob. The PNG is lossless RGB8. You can reload it at its original size with `pixels.loadPNGExact(bytes)` if the encoded file fits the 16 MiB input limit. Large, detailed images can exceed this limit.

### Measure and center a localized pixel label

For a fixed set of labels, bake a fallback atlas once from a font that covers the characters and permits redistribution of the masks. Run this from the SDK source root with Pillow and FreeType installed. Repeat `--size` for each pixel size you use.

```sh
python3 src/fonts/coverage.py --font /path/to/font.otf --size 16 --size 24 --chars '海月' --out labels.tka
```

In Node, run this module alongside `labels.tka`. The built-in Inter subset draws the Latin letters. At size 16 the atlas supplies two glyphs.

```js
import { readFile } from "node:fs/promises";
import { PixelSurface } from "tidal-kit/pixels";

const pixels = await PixelSurface.create(160, 32);
try {
  pixels.setAtlas(await readFile(new URL("./labels.tka", import.meta.url)));
  const label = "Sea 海月", style = { size: 16 };
  const m = pixels.metrics(label, style);
  const x = Math.round((pixels.width - m.left - m.right) / 2);
  pixels.text(x, 6, label, style);
  console.log(m.advance, m.fallback, m.missing);
} finally {
  pixels.destroy();
}
```

`metrics` returns conservative ink bounds and a baseline relative to the drawing origin at the top of the em box. `measure` returns just the advance. `fallback` counts atlas glyphs and `missing` counts substitutions. All three text operations accept up to 4,096 UTF-8 bytes.

`setAtlas` copies a `Uint8Array` (up to 16 MiB) into one surface. The masks apply to both weights at the exact sizes baked. They survive resizing. A rejected replacement leaves the previous atlas active. Both `setAtlas` and `clearAtlas()` leave existing pixels untouched. For scripts requiring shaping, shape the run in the host and draw it with `pixels.mask`.

### Draw and hit-test a reusable path

Compile the outline once with `pixels.path`. Reuse it across frames and resizes, with the same transform for painting and hit tests. The pin below has a square hole. The two queries return `false` inside the hole and `true` on the tip.

```js
import { PixelSurface, Transform } from "tidal-kit/pixels";

const pixels = await PixelSurface.create(64, 48);
try {
  const pin = pixels.path([
    ["move", 12, 28], ["cubic", 7, 22, 1, 16, 1, 11],
    ["quadratic", 1, 1, 12, 1], ["quadratic", 23, 1, 23, 11],
    ["cubic", 23, 16, 17, 22, 12, 28], ["close"],
    ["move", 9, 8], ["line", 15, 8], ["line", 15, 14], ["line", 9, 14], ["close"],
  ], { tolerance: 0.125 });
  const transform = new Transform().scale(1.5).translate(14, 2);
  const stroke = { transform, thickness: 1.75 };
  pixels.clear(0x172330)
    .fillPath(pin, { transform, color: 0x64ced3 })
    .strokePath(pin, { ...stroke, color: 0xffdf97 });
  console.log(pin.contains(32, 18, { transform }));
  console.log(pin.containsStroke(32, 44, stroke));
} finally {
  pixels.destroy();
}
```

Start a path with `"move"` or `"arc"`. The same rule applies after `"close"`. A quadratic takes one control point, a cubic takes two, and both end with the destination. Fills close open contours and use `rule: "evenodd"` by default. Use `"nonzero"` for winding-based fills. Strokes have round caps and joins. The thickness stays in output pixels even when scaled.

`["arc", cx, cy, rx, ry, start, sweep]` draws an ellipse segment using a center and two positive radii. Angles are in radians. Zero points right, positive angles run clockwise and the sweep can span at most one turn. For example, `pixels.path([["arc", 24, 24, 18, 18, Math.PI, Math.PI]])` traces the top half of a circle. In an open contour a line connects the current point to the start of the arc. A zero sweep only moves or connects to that start.

Transforms are immutable and run in call order. Use `.rotate(radians)` for clockwise rotation on screen or `new Transform(a, b, c, d, tx, ty)` for an affine matrix. Hit tests take surface pixel coordinates and ignore clipping and opacity.

Filter candidates with `pin.bounds(stroke)`, then call `pin.nearest(x, y, { transform })` for the closest point on the centerline and its distance in pixels. Both return `null` for paths with no segments. Use `transform.inverse().point(x, y)` for local positions and `transform.inverse().vector(dx, dy)` for drag deltas. Inverting a singular transform throws `RangeError`.

The limit is 1,024 commands and 1,024 flattened vertices. A smaller `tolerance` (default 0.2 path units, range 0.001–4,096) preserves detail under enlargement. A path belongs to its creating surface's Wasm instance. Call `pin.destroy()` to release it early, especially when replacing a shape. Destroying the surface releases all its paths.

### Share a gradient across shapes

Use `pixels.gradient` for a vertical blend between two colors. For more stops or a different direction, create an immutable `Gradient`. You can reuse it on any surface. Both `fillPath` and `strokePath` accept either `gradient` or `color`.

```js
import { Gradient, PixelSurface } from "tidal-kit/pixels";

const gradient = new Gradient({
  from: [0, 0], to: [96, 0],
  stops: [
    { offset: 0, color: 0x82ebc5 },
    { offset: 0.5, color: 0x81adff },
    { offset: 1, color: 0xbf91fa, opacity: 0.6 },
  ],
});
const pixels = await PixelSurface.create(96, 32);
try {
  const line = pixels.path([["move", 4, 26], ["line", 92, 26]]);
  pixels.clear(0x0d1526)
    .paintRect(0, 0, 96, 16, { gradient, radius: 8 })
    .strokePath(line, { gradient, thickness: 5 });
  console.log(pixels.sampleGradient(gradient, 48, 8));
} finally {
  pixels.destroy();
}
```

Set 2–16 stops in order of increasing `offset` from 0 to 1. Repeat an offset for a sharp edge. The last stop at that offset wins. Colors blend in premultiplied OKLab. Stop opacity and overall opacity each range from 0 to 1.

For the default linear gradient, `from` and `to` mark the start and end of the color axis. With `kind: "radial"`, these points mark the center and a point on the outer circle. With `"sweep"`, they define the starting ray for one clockwise turn. The default `spread: "pad"` extends the end colors. Use `"repeat"` to tile the gradient or `"reflect"` to reverse every other tile.

Clipping and path transforms leave the gradient fixed in surface coordinates. `sampleGradient` reads the exact point before coverage and overall opacity. To sample pixel (x, y), pass (x + 0.5, y + 0.5).

### Zoom, pan and inspect a source pixel

Use an `ImageViewport` to keep a marker attached to the same source pixel as the picture moves. The example zooms around a point, drags the picture right and up, then draws a marker on the projected pixel center.

```js
import { PixelSurface } from "tidal-kit/pixels";

const image = await PixelSurface.create(320, 160);
let pane;
try {
  image.clear(0x172330).circle(120, 80, 36, { color: 0x64ced3 });
  pane = image.layer(200, 120);
  const camera = image.viewport(pane.width, pane.height);
  camera.zoomAt(2, 75, 60).drag(12, -5);
  pane.clear(0x101820).drawView(image, camera);
  const marker = camera.project(120.5, 80.5);
  pane.circle(marker.x, marker.y, 3, { color: 0xffdf97 });
  console.log(camera.pixelAt(marker.x, marker.y)); // { x: 120, y: 80 }
} finally {
  pane?.destroy();
  image.destroy();
}
```

- In a draw loop, keep the camera and both surfaces. Resize the pane and camera together to the measured raster dimensions, then use `pane.drawTo(ui, { fit: "stretch" })`. Use `image.layer` for direct access to the original pixels. A separate `PixelSurface.create` requires a temporary source copy per draw.
- `zoomAt` sets magnification relative to fit (1–8,192). `moveTo` sets the center in source coordinates. `reset()` fits the whole image again. `unproject` returns continuous source coordinates. `pixelAt` returns integer indices or `null` in margins and outside the viewport.
- `drawView` takes optional `{ x, y, sampling, opacity }`. Subtract the integer origin before hit testing. The default `"auto"` averages when shrinking and preserves pixels when enlarging. Choose `"linear"` for bilinear sampling or `"nearest"` for individual pixels. Margins retain the previous background.
- Keep the creating surface open. If the source dimensions change, make a new viewport. The camera needs no cleanup of its own. Destroy each surface separately.

### Measure cells and track the pointer inside a cell

By default `runApp` sends no size or pixel mouse queries. With `measureCells: true`, it asks for the cell size on startup and resize, including font changes reported by SIGWINCH. High-resolution panes wait up to 16 ms for a reply before drawing at an estimated size. When available, `frame.cellPixels` gives the measured `width` and `height` of one cell, even in text mode. Check each frame because a resize clears the measurement.

Use `mouse: true, mousePixels: "auto"` for subcell input in a direct local Kitty window on stdout. This also requests measurement there, independently of color or image settings. For a known terminal, specify how the terminal numbers its pixels with `"zero-based"` (Kitty) or `"one-based"` (xterm). Use a matching Wasm build for explicit options. Auto skips unsupported builds, SSH and multiplexers.

Mouse `x` and `y` stay zero-based cells. After confirmation, `event.pixel` adds absolute zero-based pixel coordinates and the cell size. For a pane starting at cell `(left, top)`, its local x in screen pixels is `event.pixel.x - left * event.pixel.cellWidth`. Check for `event.pixel` on each event. Motion can be dropped while units are uncertain. Handle cancelled releases before hit testing.

### Map pointer input and adjust a value

For an image stretched over a region, save `const map = pane.paneMap(pixels.width, pixels.height)` at draw time. An empty region returns `null`. Pass the same raster dimensions you drew, even when the terminal scales them. For mouse events, `map?.pointer(event)` gives local raster coordinates or `null` on a miss. Use this point with `path.contains` or `camera.pixelAt`. For captured drags, pass `"clamp"` as the second argument. `map.project(x, y)` converts back to absolute fractional cells.

A slider can drive the same image or a custom control. Keep it between draws and dispatch events to `focus`.

```js
import { Focus, Tidal, view } from "tidal-kit";

const ui = await Tidal.create(28, 6);
const focus = new Focus();
const gain = ui.slider(100, 35); // maximum, value, optional page
const track = view(gain, { id: "gain", height: 1 });
ui.draw(track, { focus });
focus.dispatch({ type: "key", code: "right", text: "", ctrl: false, alt: false, shift: true });
ui.draw(track, { focus });
console.log(gain.value); // 45
ui.destroy();
```

Arrows step by one, Shift+arrows by a page. Escape rolls back a drag. For a vertical track, call `gain.draw(pane, { axis: "rows" })`. For a custom painter, call `gain.sync(pane)` and paint from `gain.fraction`. In either direct mode, forward focused keys, blur and all drag events to `gain.handle(event)`. Redraw on `"preview"`, `"changed"` and `"cancelled"`. Commit on `"changed"`.

### Size a generated image to its pane

Call `ui.measureImage(bounds)` just before painting a chart or other generated image. On a region, bounds are local. Omit them for the entire pane. An empty intersection returns `null`. Create `pixels` once with `await PixelSurface.create(1, 1)` and destroy it after the session.

```js
const plot = view((ui, bounds) => {
  const pane = ui.region(bounds);
  const size = pane.measureImage();
  if (!size) return;
  const { rasterWidth: w, rasterHeight: h } = size;
  pixels.resize(w, h);
  pixels.clear(0x121728)
    .circle(w / 2, h / 2, Math.min(w, h) * 0.35, { color: 0x51e3c2 })
    .drawTo(pane, { fit: "stretch", mode: "quadrants" });
});
```

Use `rasterWidth` and `rasterHeight` for allocation. They preserve the target aspect ratio within 4,096 pixels per axis and 1,048,576 pixels total. `resize` does nothing when the size is unchanged. The full target `width` and `height` can be larger.

`kind` describes the target at draw time. With `"cells"`, each cell represents 8 × 16 target pixels and calls for 4 × 8 source samples before the caps. High-resolution panes use `"measured"` after a valid cell size reply. Until then, `"estimated"` assumes 8 × 16 pixels per cell. A later overlay can still cause cell rendering.

### High-resolution image panes in Node

The `images` option on `runApp`, React and Solid applies to both `ui.drawRGB` and `pixels.drawTo`. Call them in the normal drawing order on every frame. The session owns placement, output pacing and cleanup.

| Setting | Behavior |
| --- | --- |
| `"cells"` (default) | Draw in the text grid on all terminals. |
| `"auto"` | Use Kitty Graphics on a recognized local Kitty or Ghostty terminal. Stay in cells with SSH, multiplexers, `NO_COLOR`, an existing `overlay` or an older renderer. |
| `"kitty"` | Request Kitty Graphics on a known compatible terminal. Requires matching Wasm and cannot share output with a custom `overlay`. |
| `"sixel"` | Use SIXEL on a compatible terminal with a known cell size. Requires `sixelCell` and matching Wasm. |

For **Kitty**, up to eight panes use high-resolution graphics. Set `measureCells: true` for sharper tile boundaries on supporting terminals. Each pane transfers at most 1,048,576 pixels. Draw menus and labels after the image. If the transferred bitmap has whole pixels per cell on both axes and up to 16 exposed rectangles, moving the label reuses the stored pixels. Changing just the text inside the same opaque area needs no graphics commands. More complex cuts use cells for that picture, as do monochrome images and extra panes. Moving, hiding or omitting the entire pane retires its old placement.

For **SIXEL**, use `runApp({ images: "sixel", sixelCell: { width: 10, height: 20 }, draw })` only if each terminal cell is 10 × 20 pixels. Supply the actual integer dimensions (1–256 per axis). The session exposes them as `frame.cellPixels` and never probes for SIXEL. The terminal must erase images when text overwrites them. Restart after changing the font or zoom. Incorrect dimensions can cause overlap or scrolling. Use full screen without `overlay`, `measureCells`, `mousePixels` or `jobControl`.

SIXEL sends up to eight opaque panes with up to 256 colors each. Leave at least six pixels below each pane before the bottom of the terminal. Panes use cells if they extend into that margin or exceed 4,096 pixels per axis or 1,048,576 pixels total. A partly covered pane can show up to 16 disjoint rectangles using one shared palette. More complex coverage uses cells. Moving a menu may repaint the screen and send new crops. Monochrome mode uses cells. A terminal exceeding 65,535 pixels on either axis uses cells throughout. Updating a label outside the pane usually sends only text. Moving or removing a pane restores the grid and repaints remaining images.

For a custom transport, `KittyPresenter.presentRGB(width, height, bytes, placement, write)` accepts RGB24 directly. Await each call before sending the next frame, then `await presenter.close(write)`.

### Running your own loop

```js
import { Tidal } from "tidal-kit";

const ui = await Tidal.create(40, 4);
try {
  ui.text(0, 0, "Build complete");
  console.log(ui.snapshot().trimEnd());
  const first = ui.render();
  console.log(first.length, ui.render().length);
} finally {
  ui.destroy();
}
```

`snapshot()` returns plain text without consuming the next diff. `render()` returns owned UTF-8 ANSI bytes and advances the baseline. A second unchanged render emits zero bytes. Send frames in order, respect backpressure and call `invalidate()` after dropping output. Use one stable symbol per destination with `render(symbol)` if you alternate between outputs. A switch forces a full frame. `runApp` requires Node.

### Save a frame as SVG

`ui.snapshotSvg()` returns a standalone SVG string in Node and browsers. The grid uses 10 × 20 units per cell and the current RGB, indexed or monochrome mode. The viewer supplies the fonts. Use `vectorDots: true` for charts to draw Braille patterns as circles instead of font glyphs.

```js
import { writeFile } from "node:fs/promises";
import { Tidal } from "tidal-kit";

const ui = await Tidal.create(24, 5);
try {
  ui.clear();
  ui.text(1, 0, "Latency (ms)");
  ui.line(2, 17, 25, 5);
  ui.line(25, 5, 45, 12);
  await writeFile("latency.svg", ui.snapshotSvg({ vectorDots: true }));
} finally {
  ui.destroy();
}
```

Call `ui.snapshotSvg()` or `ui.snapshot()` at the end of `draw` to preview queued images as cells with labels on top. Both leave the pending graphics and next ANSI diff intact. With `TestScreen`, use `screen.snapshotSvg()` after `await screen.render()` to inspect the current grid without advancing time or repainting. Graphics already sent separately are outside that grid.

The SVG limit is 64 MiB of UTF-8. The method throws if the file would be larger or if your Wasm lacks the export. Check `ui.supportsSnapshotSvg` when loading an older binary. Older versions can consume queued images during a plain snapshot.

### Preview an app in a browser

For direct browser imports, serve these files from `node_modules/tidal-kit` in one directory. Import `Tidal` from `./index.js` and `PixelSurface` from `./pixels.js`. A cell-only application can omit the last two files. Each `create` method fetches its Wasm file unless you supply trusted bytes or a compiled module.

```text
index.js abi.js input.js batch.js data-grid.js diff-view.js text-area.js picker.js tidal.wasm canvas.js pixels.js pixel.wasm
```

If your bundler supports asset URLs via `?url` (for example Vite), you can supply the packaged Wasm explicitly. Omit the pixel imports and last line for a cell-only app.

```js
import { Tidal } from "tidal-kit";
import { PixelSurface } from "tidal-kit/pixels";
import coreURL from "tidal-kit/tidal.wasm?url";
import pixelURL from "tidal-kit/pixel.wasm?url";

async function bytes(url) {
  const response = await fetch(url);
  if (!response.ok) throw new Error(`Wasm HTTP ${response.status}`);
  return response.arrayBuffer();
}
const ui = await Tidal.create(80, 24, await bytes(coreURL));
const image = await PixelSurface.create(320, 160, await bytes(pixelURL));
```

The `?url` suffix is bundler-specific. If unsupported, copy the Wasm files from the same package version to your public assets directory and replace the URL imports with paths such as `const coreURL = "/assets/tidal.wasm"`.

For esbuild, emit a browser ES module and put the Wasm files beside it. `Tidal.create` and `PixelSurface.create` then load them automatically, without `?url` imports. Omit `pixel.wasm` for cell-only apps.

```sh
esbuild main.ts --bundle --platform=browser --format=esm --target=es2022 --outfile=public/app.js
cp node_modules/tidal-kit/tidal.wasm node_modules/tidal-kit/pixel.wasm public/
```

Use `CanvasRenderer` in the browser. Terminal sessions with `runApp`, `ImageDeck` and Kitty compression require Node.js. For a Node bundle, use `--platform=node --format=esm --packages=external` to load Wasm from the installed package.

In a bundle import `CanvasRenderer` from `tidal-kit/canvas`. Try a round-trip latency chart with sample data. Click a bar or focus the slider and use the arrow keys. For a plain page, add this markup and load the JavaScript as a module beside the files above.

```html
<canvas width="640" height="160" style="width:320px;max-width:100%;display:block"
        aria-label="Round-trip latency from Osaka to Tokyo"></canvas>
<label>Sample <input type="range" min="0" step="1"></label>
```

```js
import { Tidal, Attr } from "./index.js";
import { CanvasRenderer } from "./canvas.js";

const canvas = document.querySelector("canvas");
const slider = document.querySelector("input");
const ms = [8, 7, 6, 9, 10, 12, 23, 27, 19, 14, 11, 10, 12, 13,
            12, 14, 17, 22, 28, 32, 25, 13, 9, 8, 10, 11, 12, 9];
const ui = await Tidal.create(ms.length + 4, 4);
const screen = new CanvasRenderer(canvas.getContext("2d"));
const bg = 0x131a29;
function select(index) {
  slider.valueAsNumber = index;
  const reading = `#${index + 1}   ${ms[index]} ms`;
  slider.setAttribute("aria-valuetext", reading);
  ui.clear(bg);
  ui.text(2, 1, "大阪 → 東京", { fg: 0xf6f9fd, bg });
  ui.text(17, 1, reading, { fg: 0x61ead1, bg, attrs: Attr.bold });
  ms.forEach((value, i) => {
    const bar = "▁▂▃▄▅▆▇█"[Math.ceil(value / 4) - 1];
    ui.text(i + 2, 2, bar, { fg: i === index ? 0xffffff : 0x61ead1, bg });
  });
  ui.text(index + 2, 3, "▔", { fg: 0xffffff, bg });
  screen.present(ui);
}
slider.max = String(ms.length - 1);
slider.oninput = () => select(slider.valueAsNumber);
canvas.onclick = event => {
  const rect = canvas.getBoundingClientRect();
  const cell = screen.point((event.clientX - rect.left) * canvas.width / rect.width,
                            (event.clientY - rect.top) * canvas.height / rect.height);
  if (cell?.y === 2 && cell.x >= 2 && cell.x < ms.length + 2) select(cell.x - 2);
};
select(0);
```

Call `screen.present(ui)` after each draw. It consumes the diff and returns its byte count. The first frame and a switch back from another destination repaint the canvas. To reserve the last few grid rows for terminal-only shortcuts, pass `{ rows: visibleRows }`. The host sizes the backing bitmap. Give the renderer its own unclipped 2D context. Keep borders and padding on a wrapper so the point conversion stays exact. Integral cell sizes also provide `cell.pixel` for fine pointer input.

After changing fonts or clearing the same-size bitmap, call `screen.invalidate()` and present again. At teardown, detach your listeners, call `screen.invalidate()` and `ui.destroy()`. The renderer accepts a live Tidal grid. It uses the grid's Unicode boundaries and draws blocks and Braille in pixels. Browser fonts can still differ from a terminal. Keep accessible labels and keyboard controls in the page.

### Enter text with a browser IME

For a bundle, import `bindTextInput` from `tidal-kit/browser-input`. For direct imports add `browser-input.js` to the files above. Use a dedicated empty textarea for typing and composition. Keep the committed text available to screen readers in a separate labelled control.

```html
<label for="entry">Type into the note</label>
<p id="hint">This box clears after each edit. Tab to review or copy the committed text below.</p>
<textarea id="entry" rows="1" autocomplete="off" spellcheck="false" aria-describedby="hint"></textarea>
<label for="committed">Current note</label>
<textarea id="committed" rows="4" readonly dir="auto"></textarea>
<canvas id="preview" width="400" height="80" aria-hidden="true"></canvas>
```

```js
import { Tidal, Focus, view } from "./index.js";
import { CanvasRenderer } from "./canvas.js";
import { bindCanvasPointer, bindTextInput } from "./browser-input.js";

const canvas = document.querySelector("#preview");
const entry = document.querySelector("#entry");
const mirror = document.querySelector("#committed");
if (!(canvas instanceof HTMLCanvasElement) || !(entry instanceof HTMLTextAreaElement) ||
    !(mirror instanceof HTMLTextAreaElement)) throw new Error("Check the note controls");
const screen = new CanvasRenderer(canvas.getContext("2d"));
const ui = await Tidal.create(40, 4);
const note = ui.textArea({ wrap: "word" }), focus = new Focus();
const redraw = () => {
  ui.draw(view(note, { id: "note" }), { focus });
  screen.present(ui);
  mirror.value = note.value;
};
const focusNote = event => {
  if (event.isPrimary && event.button === 0 && focus.capturedId === "note" &&
      canvas.hasPointerCapture(event.pointerId)) entry.focus({ preventScroll: true });
};
let detach, detachPointer;
function dispose() {
  canvas.removeEventListener("pointerdown", focusNote);
  detach?.();
  try { detachPointer?.(); }
  finally { screen.invalidate(); ui.destroy(); }
}
try {
  redraw();
  detach = bindTextInput(entry, focus, redraw, { clipboard: [note] });
  detachPointer = bindCanvasPointer(canvas, screen, focus, redraw);
  canvas.addEventListener("pointerdown", focusNote);
} catch (error) {
  dispose();
  throw error;
}
```

Give each canvas its own input. Register `focusNote` after binding pointer events so a press that starts a selection also focuses the matching entry box.

`bindCanvasPointer` sends primary presses, captured drags and wheel steps through the same `Focus`. Pass `{ hover: true }` as its fifth argument for unpressed motion. It leaves DOM focus in the entry box when you drag a selection. For touch drawing, use `touch-action: none` only on a canvas that should own those gestures. With `new Focus({ buttonHover: true })`, the binding also redraws on caption changes and clears the cue on pointer leave without releasing capture.

The page can scroll over a canvas when no control handles the wheel. A `TextArea` that fits lets the page scroll. If its wrapped content is taller than the field, the editor keeps the vertical wheel even at the first and last rows. Return `true` from `onEvent` when your control handles the wheel itself. Ctrl/Cmd+wheel stays with the browser.

Use the default canvas image fit. CSS resizing, positive axis-aligned scaling, padding, borders and high-DPI bitmaps are supported. During a drag, the preview follows the edge. Releasing outside the content box, losing capture, window blur or resizing cancels the gesture. Present every new layout, including visually identical ones, before accepting input.

Call `dispose()` on unmount. The page owns DOM focus and Tab order. For multiple editors, set `focus.focus(id)` and redraw when the user selects one. Keep the input box visible near the editor. IME candidates follow its browser caret. To position it near the canvas caret, map `ui.textCursor` from cells to CSS pixels after drawing. Canvas draws individual glyphs in logical order and cannot shape joined Arabic text or reorder bidi runs. Use a native DOM editor when accessible selection, shaping or bidi navigation is essential.

The bridge sends an IME commit once as a paste. Enter during composition stays with the IME. Changing focus, the document or the selection during composition or between `beforeinput` and `input` cancels the pending edit. If the browser omits the final candidate before `compositionend`, the bridge treats one matching `insertText` without a new keydown as a duplicate. Plain text paste and compositions default to 65,536 UTF-8 bytes. Override with a fourth argument `{ maxPasteBytes: 1048576 }`. Oversize edits are rejected whole. Arrow keys, Shift selection and Ctrl/Cmd+A and Z act on the Tidal editor. Avoid a second text or Enter handler on the target.

By default copy and cut stay with the browser. Pass `clipboard: [note]` to enable them on the entry box for specific `TextArea` or `LineEditor` instances. Keep password fields out of the list. Only the focused editor’s selection is copied as plain text. An empty selection or an ongoing IME composition leaves the clipboard alone. Cut uses the normal undoable deletion after the browser accepts the text for transfer. The OS can still block the final clipboard update.

### Limits to plan around

| Resource | Limit or default |
| --- | --- |
| Grid | Up to 8,192 cells per axis and 1,048,576 total. |
| `ui.batch` | Up to 16,384 records and 1 MiB of UTF-8 strings per batch, subject to the renderer’s work limit. |
| Bracketed paste | Defaults to 65,536 bytes. Maximum 1 MiB. Check the event’s `truncated` flag. |
| `Transcript` | Defaults to 4,096 entries, 4 MiB of UTF-8 content and metadata, and 64 KiB of text per entry. |
| `ImageDeck` | Defaults to 12 cached previews and 8 MiB of RGB data, excluding worker and presenter memory. |
| PNG input | Up to 16 MiB, 16,777,216 pixels and 8,192 per axis by default. `allowTall` raises the height ceiling to 32,768. Use non-interlaced 8-bit PNGs. |

### Keep typing during a PNG change

Pass the same `ImageDeck` as the session’s `deck` and the app’s `overlay`. Await each `loadPNG` if every image matters. The worker keeps only one waiting request in addition to the running job. Call `await deck.destroy()` in a `finally` block.

For a file picker, give navigation its own deck. Start the request from a synchronous event handler. Draw the new filename right away, then request another frame when the image arrives. Keep stale file reads out of the queue as well.

```js
import { readFile } from "node:fs/promises";
import { ImageDeck } from "tidal-kit/attachments";

const deck = await ImageDeck.create({ maxWidth: 960, maxHeight: 540 });
let current, status = "";

function select(path, redraw) {
  current?.abort();
  current = new AbortController();
  const { signal } = current;
  status = "Loading";
  redraw();
  // The picker supplies local paths that have already passed its size checks.
  readFile(path, { signal })
    .then(bytes => deck.loadPNG("selection", bytes, { latest: true, signal }))
    .then(ok => {
      if (signal.aborted) return;
      status = ok ? "" : "Preview unavailable";
      redraw();
    })
    .catch(error => {
      if (signal.aborted) return;
      status = error.message;
      redraw();
    });
}
```

Draw `status` while it is nonempty. Otherwise call `deck.draw(ui, "selection", box)`. Abort `current` on exit before destroying the deck. A failed replacement preserves the previous pixels, so the status also keeps an older image from appearing under a new filename.

- `latest: true` supersedes an active latest-only request on the same deck, even for a different ID. The single waiting slot always takes the most recent submission. An ordinary active load runs to completion. Keep a separate queue for history that must never be dropped.
- An aborted or superseded request resolves to `false`. Invalid data and digest mismatches reject. Cancellation releases the caller immediately. The worker checks for cancellation between batches of scanlines. Hashing, chunk validation and an individual terminal packet chain still take time.
- By default the deck snapshots the input before returning. With `transfer: true`, pass a `Uint8Array` covering one entire transferable `ArrayBuffer`. All views detach on submission, even if decoding later fails. A pre-aborted request leaves the bytes alone. Keep the default for slices, pooled Buffers and shared memory.
- A large cell preview in `runApp` can appear in two passes. The first samples a fixed number of pixels per cell. The worker then computes the area-filtered result. When an ordinary load replaces an image in a visible slot, the worker can reuse the previous layout to prepare the final colors before the swap. This avoids two terminal writes per update on a slow connection. Use `ImageDeck.create({ progressive: false })` for exact first paint. Ordinary `deck.begin()` and `TestScreen` are synchronous. To opt a custom overlay into refinement, call `deck.begin({ redraw })` before drawing and `deck.prepare(ui)` before rendering.

When terminal output is slow, `runApp` can wait for a break in typing before starting an expensive Kitty tile. Unsent regions can stay blank while keys keep arriving. A tile already in flight must finish before the next text refresh.

In `runApp` and `TestScreen`, a Kitty deck shares the screen’s image panes with `ui.drawRGB`. Draw the attachment first, then the label or dialog. The renderer clips images around later drawing, hides fully covered panes and restores the editor cursor after image updates. Leave `images` at its default when passing `overlay: deck`. The same pane limits and cell fallbacks apply. Older Wasm and monochrome screens use cells.

In a manual loop with `deck.begin()` and `deck.present(write)`, reserve separate rectangles for Kitty or SIXEL attachments. The standalone presenter sends the source thumbnails directly and cannot see later screen drawing. Omit any covered placements for that frame.

## Reverse a transition without a jump

Keep one transition per animated value. Use monotonic seconds for both the clock and duration. Repeating the same target, duration and curve on each draw preserves the original start time.

```js
import { Bezier, Tidal } from "tidal-kit";

const ui = await Tidal.create(32, 1);
const fill = ui.transition(0);
fill.retarget(0, 1, 0.4, Bezier.linear);
console.log(fill.sample(0.2)); // { value: 0.5, active: true }
fill.retarget(0.2, 0, 0.2, Bezier.easeOut);
console.log(fill.sample(0.2).value); // 0.5
ui.destroy();
```

In `runApp`, sample with `fill.sample(frame.time, frame.reducedMotion)` and call `frame.requestFrame()` only while `active` is true. Reduced motion settles at the target immediately. For direct easing use `ui.ease(progress, curve)` with `Bezier.linear`, `Bezier.ease` (default), `Bezier.easeIn`, `Bezier.easeOut`, `Bezier.easeInOut` or `new Bezier(x1, y1, x2, y2)`. Input progress is clamped to 0–1. The output can overshoot.

## Other integrations and licensing

The optional `tidal-kit-react` and `tidal-kit-solid` archives are in the same SDK distribution. The full SDK also includes Zig, C, Rust, Go and Python entry points. See `README.md` at the SDK root for setup and `SECURITY.md` for reporting issues.

Tidal Kit uses the [MIT license](LICENSE). Keep the [third-party notices](NOTICE) and [Inter font license](LICENSE-Inter.txt) when redistributing the bundled assets. Check the license of any additional font used to generate a fallback atlas.
