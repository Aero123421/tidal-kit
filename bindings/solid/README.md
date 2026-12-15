# Tidal Kit for Solid

English · [日本語](README.ja.md) · [API types](index.d.ts) · [MIT](LICENSE)

Build terminal interfaces with Solid signals, effects and Tidal Kit’s layout functions. The adapter tracks the signals read while drawing, then schedules one repaint for a batch of changes. It runs in Node.js 20+ with ES modules and needs no DOM or JSX compiler.

The peer dependencies are `tidal-kit@^2.0.0` and `solid-js@~1.9.0`. The examples use Solid 1.9.20.

Solid’s type declarations reference DOM types even in Node. If you set TypeScript’s `lib` explicitly, use `["ES2022", "DOM"]`. Node needs no DOM at runtime.

## Try the packaged demo

Copy the two tarballs from `dist/npm/` in the [2.0.0 SDK ZIP](https://github.com/Aero123421/tidal-kit/releases/tag/v2.0.0) into your project. npm also needs Solid in its cache or access to your configured registry.

```sh
npm install --ignore-scripts ./tidal-kit-2.0.0.tgz ./tidal-kit-solid-2.0.0.tgz solid-js@1.9.20
node node_modules/tidal-kit-solid/demo.mjs
```

Use a terminal at least 44 × 16 cells. Adjust the level with **←** and **→**, toggle playback with **p** and quit with **q** or **Ctrl+C**. Set `REDUCE_MOTION=1` to start the demo paused.

## Build a counter

Save this as `counter.mjs` and run `node counter.mjs`. Click **Increment** or press **Enter** when the button has focus. Press **q** to exit. The [TypeScript example](counter.ts) uses the same setup pattern.

```js
import { render, createSignal, box, button, text } from "tidal-kit-solid";

await render(({ onInput, stop, size }) => {
  const [count, set] = createSignal(0);
  onInput(e => {
    if (e.type === "key" && e.text === "q") stop();
  });
  return () => box({ paddingX: 1 },
    text(`Width ${size().width} / Count ${count()}`),
    button("Increment", { id: "add", onActivate: () => set(n => n + 1) }),
  );
}, { mouse: true });
```

**Import reactive primitives from `tidal-kit-solid` in Node.** The default `solid-js` entry can resolve to the server-rendering implementation. This adapter shares the reactive runtime from `solid-js/dist/solid.js` and re-exports `createSignal`, `createMemo`, `createEffect`, `onCleanup`, `onMount`, `batch` and `untrack`.

## What runs when

`render(setup, options)` calls `setup` once. Create signals and subscriptions there. Return a synchronous function that reads the signals and produces a Tidal tree. Release timers and subscriptions with `onCleanup`. The adapter disposes the Solid root when the session ends.

| Setup parameter | Purpose |
| --- | --- |
| `size()` | Read the current terminal `width` and `height` in cells. |
| `frame()` | Read elapsed `time` and `delta` in seconds, plus `focused`. |
| `onInput(fn)` | Handle events left over after focused controls. The return value unsubscribes early. |
| `ui` | Measure text or create controls on the host-owned screen. |
| `focus` | Manage focus. Give buttons and modals unique IDs. Use **Tab** and **Shift+Tab** to navigate. |
| `redraw()` | Request a repaint after changing state outside Solid, such as a `Viewport`. |
| `stop()` | End the session and let the terminal restore its previous state. |

Rendering is event-driven by default. For animation, pass `{ fps: 24, focus: true }` and read `frame().time` inside the returned function. The packaged demo uses an effect to run a timer only during playback while focused.

Reading `frame()` starts no timer. For a short transition, request one more draw only while it is active. This progress bar fills over the first half second of a session.

```js
import { progress, render } from "tidal-kit-solid";

await render(({ frame }) => () => {
  const now = frame();
  const value = now.reducedMotion ? 1 : Math.min(1, now.time * 2);
  if (value < 1) now.requestFrame(30);
  return progress(value);
});
```

`requestFrame(fps)` defaults to 60 (1–240). It returns false after the draw, on focus loss or with reduced motion. Set `reducedMotion: true` or use `TIDAL_REDUCED_MOTION=1` or `REDUCE_MOTION=1` in Node. Explicit `fps` updates still run for data. For async work, update a signal or call `redraw()`.

A custom host can pass the first frame to `mount(ui, setup, controls, frame)` and subsequent frames to `root.draw(frame)`. Include `requestFrame` when the host can schedule a continuation.

Keep `onInput` and control callbacks synchronous. Returning a promise raises a `TypeError`. To start a background command, handle both outcomes inside the callback, for example `() => { void save().then(showSaved, showError); }`.

Pass `{ mouse: true, hover: true }` to `render` to request unpressed motion in terminal cells (`kind: "move"`, `button: "none"`). The first buttonless move during a left drag cancels it immediately and reaches the control under the pointer. Otherwise only the latest hover reaches the next draw. Resizing or receiving any other event discards the pending hover. Keys and clicks are dispatched immediately at a stable size. During startup and resize, Node waits for the new layout before dispatching keys and drops stale pointer reports. In a custom loop, `root.dispatch` stays immediate.

Pass `measureCells: true` to `render` to read the pixel size of one cell from `frame().cellPixels`. The optional `{ width, height }` can be absent before the terminal replies or while it remeasures after a resize.

For an image under a pointer, try `{ mouse: true, mousePixels: "auto", images: "auto" }`. Pixel input and high-resolution images are negotiated independently. Mouse `event.x` and `event.y` remain in cells. When available, `event.pixel` adds absolute zero-based screen pixels `x` and `y` plus `cellWidth` and `cellHeight`. Use `ui.measureImage(bounds)` inside the painter to check the actual image target.

Place `modal` layers last in a `stack` and give sibling dialogs distinct, stable IDs. Positioned dialogs shift inside the stack on resize. Outside clicks stay blocked. **Esc** first lets the focused view cancel an edit, then calls `onDismiss` if unhandled. Closing a dialog restores focus in the layer below.

Attach a menu to an earlier button with ID `file` using `modal({ id: "menu", anchor: "file", width: 18, height: 4, dismissOnOutsidePress: true, onDismiss: close }, ...items)`. Placement follows the current layout. If the trigger disappears the menu stays modal but invisible, so keep a dismissal handler or close it with its trigger. Outside dismissal consumes the entire left click.

The app owns the terminal until `await render(...)` finishes. Save other stdout writes until then. For cancellation, pass `signal: controller.signal` and call `controller.abort()`. When a terminal omits a bracketed paste terminator, `interruptPaste: true` lets a standalone Ctrl+C stop the app after at least 500 ms of input silence.

For an RGB24 image signal, return `view((ui, bounds) => ui.drawRGB(width, height, rgb(), bounds))`. The source dimensions are in pixels and the layout supplies terminal cell bounds. Updating the signal with a new byte array schedules a repaint.

## Show progress behind a dialog

A worker can report progress faster than the terminal repaints. After a reactive change, the adapter can consume **Esc** until the next draw to protect a replacement dialog. For a counter that only changes the displayed text, keep the latest number in a fixed-height view and request a redraw. The current dialog stays responsive between updates.

Here `feed` is a Node `EventEmitter` that emits `"progress"` with a completed count. Call `const status = progressLine(feed, redraw)` once in setup. Use `status` before the `modal` in your `stack`. A signal read inside the painter would also trigger a reactive update.

```js
import { onCleanup, view } from "tidal-kit-solid";

function progressLine(feed, redraw) {
  let done = 0;
  function update(n) { done = n; redraw(); }
  feed.on("progress", update);
  onCleanup(() => feed.off("progress", update));
  return view((ui, { x, y, width }) => {
    ui.text(x, y, String(done), { maxWidth: width });
  }, { height: 1 });
}
```

Keep the selected job, enabled actions, overlays and layout in signals. Their changes must invalidate the old input targets, even when the new dialog uses the same IDs.

## Type and submit between frames

A button that loses its caption during resize keeps focus while its background is visible. Enter, Space and clicks cannot activate it until a complete non-space glyph fits again. Tab moves to the next control. Disabled editors share the button’s dim or high-contrast italic styling.

Keep one editor and a stable ID per field. Update a live filter in `onEdit` and read the current value in `onSubmit` when the user presses Enter.

```js
import { render, createSignal, column, text, view } from "tidal-kit-solid";
import { LineEditor } from "tidal-kit/line-editor";

await render(() => {
  const line = new LineEditor();
  const [query, setQuery] = createSignal("");
  const [submitted, submit] = createSignal("");
  return () => column({},
    view(line, { id: "query", height: 1,
      onEdit: () => setQuery(line.value), onSubmit: () => submit(line.value) }),
    text("Filter: " + query()),
    text("Submitted: " + submitted()));
});
```

Typing and paste can continue through reactive updates while the same field stays visible and focused. After a rejected edit, submission stays blocked until recovery. A multiline `TextArea` also supports `onEdit`, with Enter inserting a newline.

When switching jobs in a form with `onSubmit`, load the new job’s initial name into `line.value` **even if both names are identical**. This clears undo history and blocks typing, paste and Enter on the old field until the new one is painted. Read `jobId()` when building the tree. Call this function from the job selection handler.

```js
function selectJob(job) {
  line.value = job.name;
  setJobId(job.id);
}
```

Fields with custom `onEvent` handlers and virtual rows skip this between-frame routing. A Tab or click during a pending update also blocks further input until paint. Keep the tree function pure. The adapter may evaluate it again to check the target without painting.

## Embed a session with a preview

Run this as a separate `.mjs` file. At 100 columns or wider the log and preview appear side by side. Press **/** to search or **Ctrl+C** to quit.

```js
import { ImageDeck } from "tidal-kit/attachments";
import { SessionView } from "tidal-kit/session";
import { column, render, text, view } from "tidal-kit-solid";

const deck = await ImageDeck.create({ mode: "auto" });
try {
  deck.putRGB("1", 2, 1, Uint8Array.of(20, 100, 150, 30, 200, 180));
  await render(() => {
    const session = new SessionView(undefined, { deck });
    session.transcript.push({ text: "Preview ready", image: 1 });
    return () => column({}, text("Review"), view(session, { id: "log" }));
  }, { mouse: true, overlay: deck });
} finally {
  await deck.destroy();
}
```

Use `view(painter, options)` for a synchronous drawing function or a controller with `draw` and optional `handle`. Controllers with `handle` take focus by default and need a unique ID. The host clears the assigned area. Draw within the absolute cell coordinates in `bounds`. Signal reads inside a painter are tracked. Keep the controller between frames and destroy externally owned resources after rendering stops.

## Edit a draft with a browser IME

`setup` provides the borrowed screen `ui` and `focus`. The same editor setup works in Node with `render`. Component cleanup runs before `onDispose(ui)` and before the host destroys the screen.

Give each draft its own input, read-only copy and canvas. The input holds only the current IME composition. Press Tab to review or copy the committed text in the next field. Hide the duplicate canvas preview from screen readers.

```html
<div role="group" aria-label="Release notes">
  <label>Draft input <textarea rows="1" autocomplete="off" spellcheck="false"></textarea></label>
  <label>Current draft <textarea rows="4" readonly dir="auto"></textarea></label>
  <canvas width="400" height="80" aria-hidden="true"></canvas>
</div>
```

Pass the existing screen and these elements to `attachDraft(ui, canvas, input, review)`. Omit the fourth argument if your page already exposes the committed text. Mounting leaves other forms focused. Tab to the input or click the draft on the canvas to type.

```ts
import { bindCanvasPointer, bindTextInput } from "tidal-kit/browser-input";
import { CanvasRenderer } from "tidal-kit/canvas";
import type { Tidal } from "tidal-kit";
import { mount, onCleanup, view } from "tidal-kit-solid";

export function attachDraft(ui: Tidal, canvas: HTMLCanvasElement,
    input: HTMLTextAreaElement, review?: HTMLTextAreaElement) {
  if (review && (review === input || !review.readOnly)) throw new TypeError("Use a separate read-only draft");
  const screen = new CanvasRenderer(canvas.getContext("2d")!);
  let pending: number | undefined;
  function redraw() {
    pending ??= requestAnimationFrame(() => {
      pending = undefined;
      root.draw();
      screen.present(ui);
    });
  }
  const root = mount(ui, () => {
    const field = ui.textArea({ wrap: "word" });
    onCleanup(() => field.destroy());
    return () => view(field, { id: "draft",
      onEdit() { if (review) review.value = field.value; } });
  }, { redraw });
  let keyboard: (() => void) | undefined, pointer: (() => void) | undefined;
  function focusDraft(event: PointerEvent) {
    if (event.isPrimary && event.button === 0 && root.focus.capturedId === "draft" &&
        canvas.hasPointerCapture(event.pointerId)) input.focus({ preventScroll: true });
  }
  let disposed = false;
  function dispose() {
    if (disposed) return;
    disposed = true;
    canvas.removeEventListener("pointerdown", focusDraft);
    if (pending !== undefined) cancelAnimationFrame(pending);
    pending = undefined;
    keyboard?.();
    try { pointer?.(); }
    finally { root.dispose(); }
    if (pointer) input.blur(); // End an active composition before this element is reused.
  }
  try {
    screen.present(ui);
    keyboard = bindTextInput(input, root.focus, redraw);
    pointer = bindCanvasPointer(canvas, screen, root.focus, redraw);
    canvas.addEventListener("pointerdown", focusDraft);
    if (review) review.value = "";
    return dispose;
  } catch (error) {
    dispose();
    throw error;
  }
}
```

Call the returned function before reusing the elements or calling `ui.destroy()`. It drops unfinished input and leaves the last committed draft available in the review field. The browser bindings send input to controls only. For a custom event source, `root.dispatch(event)` also forwards unhandled events to `onInput`. Send each event through just one path.

## Test without a terminal

```js
import { Tidal } from "tidal-kit";
import { mount, createSignal, text } from "tidal-kit-solid";

const ui = await Tidal.create(40, 6);
const [value, set] = createSignal("A");
let root;
try {
  root = mount(ui, () => () => text(value()));
  const first = ui.render();
  set("B");
  root.draw();
  const diff = ui.render();
  console.log(first.length, diff.length);
} finally {
  root?.dispose();
  ui.destroy();
}
```

`mount` draws the first frame on a caller-owned surface. Use `root.dispatch(event)` for input and `root.draw(frame)` to repaint. Call `ui.render()` to commit each ANSI diff. An optional third argument to `mount` accepts a `redraw` callback for an external scheduler. Dispose the root before destroying the surface.

For layout inspection, [install both packages from the current checkout](#from-a-source-checkout). The v2.0.0 core lacks `ViewRecorder`, and the v2.0.0 adapter ignores `recorder` even with a newer core.

Import `ViewRecorder` from `tidal-kit`, create `const recorder = new ViewRecorder()` once and pass it to `mount(ui, setup, { recorder })` or `render(setup, { recorder })`. Skipped paints leave the last snapshot intact. Use `recorder.hit(x, y)` for the pointer target index and `recorder.records.find(r => r.focusSuspended)` to find a clipped control awaiting keyboard focus. IDs are recorded, so use fixed names without sensitive data.

`root.dispose()` cancels any active pointer capture before Solid cleanup. It leaves the borrowed surface intact. A slider preview rolls back even if you reuse the controller in another root.

## From a source checkout

Check that `bindings/js` contains both `tidal.wasm` and `pixel.wasm`. Run these commands from the repository root to package the core and adapter together.

```sh
cd bindings/solid
npm pack ../js --ignore-scripts
npm pack --ignore-scripts
```

Copy both new tarballs into your app and run the [demo installation command](#try-the-packaged-demo) there. The filenames match those in the v2.0.0 SDK, so keep the two sets separate.

To test the adapter itself, run `npm ci --ignore-scripts`, `npm test`, `npm run check` and `npm run demo` from `bindings/solid`.
