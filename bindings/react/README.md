# Tidal Kit for React

English · [日本語](README.ja.md) · [API types](index.d.ts) · [MIT](LICENSE)

Build terminal apps with React state, effects and JSX. The reconciler sends a tree of terminal components to Tidal Kit. Its Zig/Wasm renderer computes the ANSI changes. Use this adapter when you want React to own the component lifecycle.

Requires Node.js 20+, ES modules, `tidal-kit@^2.0.0` and React 19.2.x. The adapter uses `react-reconciler@0.33.0`. React DOM, HTML elements and nested `Text` components are unsupported.

## Try the packaged demo

Copy both tarballs from `dist/npm/` in the [2.0.0 SDK ZIP](https://github.com/Aero123421/tidal-kit/releases/tag/v2.0.0) into your project. npm also needs the React dependencies in its cache or access to your configured registry.

```sh
npm install --ignore-scripts react@19.2.3 ./tidal-kit-2.0.0.tgz ./tidal-kit-react-2.0.0.tgz
node node_modules/tidal-kit-react/demo.mjs
```

The demo generates only the visible rows of a million-record list. Use the arrows, wheel or a click to select a record, **Home** and **End** to jump, **Space** to pause motion and **q** to quit. Use an interactive terminal of at least 48 × 14 cells.

## Build a counter

Use a project with `"type": "module"` in `package.json`. Save this as `panel.tsx`.

```tsx
import { useState } from "react";
import { App, Box, Button, Row, Text, Spinner, useApp } from "tidal-kit-react";

function Panel() {
  const [count, setCount] = useState(0);
  const { stop } = useApp();
  return (
    <Box padding={1} gap={1}>
      <Row gap={1} height={1}>
        <Spinner variant="wave" fg={0x69e1e5} />
        <Text gradient={[0x69e1e5, 0xbe94ff]}>TIDAL</Text>
        <Text>Count {count}</Text>
      </Row>
      <Row height={1} gap={2}>
        <Button id="add" onActivate={() => setCount(n => n + 1)}>Add</Button>
        <Button id="exit" onActivate={stop}>Quit</Button>
      </Row>
    </Box>
  );
}

await App.render(<Panel />, { mouse: true, focus: true });
```

```sh
npm install --save-dev --ignore-scripts typescript@5.9.3 @types/react@19.2.8
npx --no-install tsc panel.tsx --strict --module NodeNext --target ES2022 --jsx react-jsx
node panel.js
```

Use **Tab** and **Shift+Tab** to move focus. Press **Enter** or **Space** to activate the selected button. The example enables mouse clicks. **Ctrl+C** also exits. See the [meter example](counter.tsx) for arrow keys and a progress bar.

## Components and hooks

| Goal | API |
| --- | --- |
| Arrange a screen | `Box` adds a border to a vertical layout. Use `Column`, `Row`, `Spacer` and `Grid` for spacing, wrapping and responsive columns. Sizes are in cells. |
| Add controls | Give each `Button` a unique `id` and an `onActivate` callback. A `Modal` inside a `Stack` limits focus to the front dialog. |
| Display values | `Text` accepts inline strings and numbers. Colors use `0xRRGGBB`. Use `Progress` with a value from 0 to 1. `Spinner` supports `dots`, `wave` and `ascii`. |
| Show a large list | `VirtualList` takes `itemCount`, `start`, `rows` and `renderItem(index)`. Each item occupies one row. Your component owns scrolling. |
| Handle events | `useKey` receives keys. `useInput` also receives mouse, paste and focus events. Focused controls get the first chance to consume events. |
| Track the terminal | `useSize()` returns `width` and `height`. `useFrame()` returns `time` and `delta` in seconds plus `focused`. |
| Control the session | `useApp()` provides `ui`, `focus`, `stop` and `redraw`. Call `redraw` after changing a mutable controller outside React. |

By default, `App.render` targets 24 fps while an automatic frame hook or animated spinner is subscribed. Set `fps: 0` for event-driven rendering or choose a fixed rate up to 240. Enable `focus: true` for terminal focus reports.

For a short transition, `useFrame("manual")` reads the host clock without starting a periodic timer. Request one more draw from a layout effect while the transition is active. For example, fill a progress bar over the first half second of a session.

```tsx
import { useLayoutEffect } from "react";
import { Progress, useFrame } from "tidal-kit-react";

function Intro() {
  const frame = useFrame("manual");
  const value = frame.reducedMotion ? 1 : Math.min(1, frame.time * 2);
  useLayoutEffect(() => {
    if (value < 1) frame.requestFrame(30);
  }, [frame, value]);
  return <Progress value={value} />;
}
```

`useReducedMotion()` observes only the preference. Set `reducedMotion: true` or use `TIDAL_REDUCED_MOTION=1` or `REDUCE_MOTION=1` in Node. A reduced-motion `Spinner` stays still and releases its automatic clock. Ordinary `useFrame()` and explicit periodic data updates continue. `frame.requestFrame(fps)` defaults to 60 (1–240). It returns false after the draw, on focus loss or with reduced motion. For async work, use `useApp().redraw` instead.

A custom host can pass the current frame to `root.render(element, frame)` or `root.draw(frame)`. Include `requestFrame` to support one-shot requests. After painting, read `root.clockActive` to decide whether any automatic subscriber still needs ticks. Keep accepting redraw notifications while idle.

Keep `useKey`, `useInput` and control callbacks synchronous. Returning a promise raises a `TypeError`. To start a background command, handle both outcomes inside the callback, for example `() => { void save().then(showSaved, showError); }`.

Pass `{ mouse: true, hover: true }` to `render` to request unpressed motion in terminal cells (`kind: "move"`, `button: "none"`). The first buttonless move during a left drag cancels it immediately and reaches the control under the pointer. Otherwise only the latest hover reaches the next draw. Resizing or receiving any other event discards the pending hover. Keys and clicks are dispatched immediately at a stable size. During startup and resize, Node waits for the new layout before dispatching keys and drops stale pointer reports. In a custom loop, `root.dispatch` stays immediate.

Pass `measureCells: true` to `App.render` to read the pixel size of one cell from `useFrame().cellPixels`. The optional `{ width, height }` can be absent before the terminal replies or while it remeasures after a resize. Set `fps: 0` for event-driven rendering when using the hook only for measurements.

For an image under a pointer, try `{ mouse: true, mousePixels: "auto", images: "auto" }`. Pixel input and high-resolution images are negotiated independently. Mouse `event.x` and `event.y` remain in cells. When available, `event.pixel` adds absolute zero-based screen pixels `x` and `y` plus `cellWidth` and `cellHeight`. Use `ui.measureImage(bounds)` inside the painter to check the actual image target.

Place `Modal` layers last in a `Stack` and give sibling dialogs distinct, stable IDs. Positioned dialogs shift inside the stack on resize. Outside clicks stay blocked. **Esc** first lets the focused view cancel an edit, then calls `onDismiss` if unhandled. Closing a dialog restores focus in the layer below.

Attach a menu to an earlier button with ID `file` using `<Modal id="menu" anchor="file" width={18} height={4} dismissOnOutsidePress onDismiss={close}>`. Placement follows the current layout. If the trigger disappears the menu stays modal but invisible, so keep a dismissal handler or close it with its trigger. Outside dismissal consumes the entire left click.

Await `App.render` before writing to stdout. It uses the terminal exclusively and unmounts the React root on exit. Pass `signal: controller.signal` to request shutdown with an `AbortController`. For an incomplete bracketed paste, `interruptPaste: true` lets a standalone Ctrl+C end the session after at least 500 ms of input silence.

For RGB24 bytes already in memory, use `<View painter={(ui, bounds) => ui.drawRGB(width, height, rgb, bounds)} />`. The source dimensions are in pixels. The bounds are in terminal cells and follow layout changes. A monochrome screen automatically uses density characters.

## Show progress behind a dialog

A worker can report progress faster than the terminal repaints. After a reactive change, the adapter can consume **Esc** until the next draw to protect a replacement dialog. For a counter that only changes the displayed text, keep the latest number in a fixed-height view and request a redraw. The current dialog stays responsive between updates.

Here `feed` is a Node `EventEmitter` that emits `"progress"` with a completed count. Place `<ProgressLine feed={feed} />` before the `Modal` in your `Stack`.

```jsx
import { useLayoutEffect, useRef } from "react";
import { useApp, View } from "tidal-kit-react";

function ProgressLine({ feed }) {
  const done = useRef(0);
  const { redraw } = useApp();
  useLayoutEffect(() => {
    function update(n) { done.current = n; redraw(); }
    feed.on("progress", update);
    return () => { feed.off("progress", update); };
  }, [feed, redraw]);

  return <View height={1} painter={(ui, { x, y, width }) => {
    ui.text(x, y, String(done.current), { maxWidth: width });
  }} />;
}
```

Keep the selected job, enabled actions, overlays and layout in React state. Their changes must invalidate the old input targets, even when the new dialog uses the same IDs.

## Type and submit between frames

A button that loses its caption during resize keeps focus while its background is visible. Enter, Space and clicks cannot activate it until a complete non-space glyph fits again. Tab moves to the next control. Disabled editors share the button’s dim or high-contrast italic styling.

Keep one editor and a stable ID per field. Update a live filter in `onEdit` and read the current value in `onSubmit` when the user presses Enter.

```tsx
import { useState } from "react";
import { App, Column, Text, View } from "tidal-kit-react";
import { LineEditor } from "tidal-kit/line-editor";

function Search() {
  const [line] = useState(() => new LineEditor());
  const [query, setQuery] = useState("");
  const [submitted, submit] = useState("");
  return <Column>
    <View id="query" painter={line} height={1}
      onEdit={() => setQuery(line.value)} onSubmit={() => submit(line.value)} />
    <Text>Filter: {query}</Text>
    <Text>Submitted: {submitted}</Text>
  </Column>;
}
await App.render(<Search />);
```

Typing and paste can continue through reactive updates while the same field stays visible and focused. After a rejected edit, submission stays blocked until recovery. A multiline `TextArea` also supports `onEdit`, with Enter inserting a newline.

When switching jobs in a form with `onSubmit`, load the new job’s initial name into `line.value` **even if both names are identical**. This clears undo history and blocks typing, paste and Enter on the old field until the new one is painted. Use `useLayoutEffect` from React so the reset runs when the job changes. Keep the progress count out of its dependencies.

```tsx
useLayoutEffect(() => {
  line.value = job.name;
}, [line, job.id, job.name]);
```

Fields with custom `onEvent` handlers and virtual rows skip this between-frame routing. A Tab or click during a pending update also blocks further input until paint.

## Embed a session with a preview

Save this as a separate `.tsx` file and use the same compiler options. The preview appears alongside the log at 100 columns or wider. Use **/** to search and **Ctrl+C** to exit.

```tsx
import { ImageDeck } from "tidal-kit/attachments";
import { SessionView } from "tidal-kit/session";
import { App, Column, Text, View } from "tidal-kit-react";

const deck = await ImageDeck.create({ mode: "auto" });
try {
  deck.putRGB("1", 2, 1, Uint8Array.of(20, 100, 150, 30, 200, 180));
  const session = new SessionView(undefined, { deck });
  session.transcript.push({ text: "Preview ready", image: 1 });
  await App.render(
    <Column>
      <Text>Review</Text>
      <View id="log" painter={session} />
    </Column>,
    { mouse: true, overlay: deck },
  );
} finally {
  await deck.destroy();
}
```

A `View` painter can be a synchronous function or a persistent object with `draw` and optional `handle`. Controllers with `handle` take focus by default and need a unique ID. Keep drawing within the absolute cell coordinates supplied in `bounds`. The host clears that area before the call. Own your subscriptions and release any externally created image deck after rendering stops.

## Edit a draft with a browser IME

`useApp()` provides the borrowed screen `ui` and `focus`. The same editor setup works in Node with `render`. Component cleanup runs before `onDispose(ui)` and before the host destroys the screen.

Give each draft its own input, read-only copy and canvas. The input holds only the current IME composition. Press Tab to review or copy the committed text in the next field. Hide the duplicate canvas preview from screen readers.

```html
<div role="group" aria-label="Release notes">
  <label>Draft input <textarea rows="1" autocomplete="off" spellcheck="false"></textarea></label>
  <label>Current draft <textarea rows="4" readonly dir="auto"></textarea></label>
  <canvas width="400" height="80" aria-hidden="true"></canvas>
</div>
```

Pass the existing screen and these elements to `attachDraft(ui, canvas, input, review)`. Omit the fourth argument if your page already exposes the committed text. Mounting leaves other forms focused. Tab to the input or click the draft on the canvas to type.

```tsx
import { bindCanvasPointer, bindTextInput } from "tidal-kit/browser-input";
import { CanvasRenderer } from "tidal-kit/canvas";
import { useLayoutEffect, useState } from "react";
import type { TextArea, Tidal } from "tidal-kit";
import { View, createRoot, useApp } from "tidal-kit-react";

function Draft({ review }: { review: HTMLTextAreaElement | undefined }) {
  const { ui } = useApp();
  const [field, setField] = useState<TextArea | null>(null);
  useLayoutEffect(() => {
    const editor = ui.textArea({ wrap: "word" });
    setField(editor);
    return () => editor.destroy();
  }, [ui]);
  return field && <View id="draft" painter={field}
    onEdit={() => { if (review) review.value = field.value; }} />;
}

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
  const root = createRoot(ui, { redraw });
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
    finally { root.unmount(); }
    if (pointer) input.blur(); // End an active composition before this element is reused.
  }
  try {
    root.render(<Draft review={review} />);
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

Call the returned function before reusing the elements or calling `ui.destroy()`. It drops unfinished input and leaves the last committed draft available in the review field. The browser bindings send input to controls only. For a custom event source, `root.dispatch(event)` also forwards unhandled events to `useInput`. Send each event through just one path.

## Test without a terminal

```tsx
import { Tidal } from "tidal-kit";
import { Text, createRoot } from "tidal-kit-react";

const ui = await Tidal.create(60, 12);
const root = createRoot(ui);
try {
  root.render(<Text>こんにちは</Text>);
  const first = ui.render();
  root.draw({ time: 1, delta: 0.1 });
  console.assert(first.length > 0 && ui.render().length === 0);
} finally {
  root.unmount();
  ui.destroy();
}
```

`createRoot(ui, { redraw })` works with a caller-owned surface. For an external event loop, call `root.dispatch(event)`, `root.draw(frame)` and `ui.render()` in order. After `ui.resize`, call `root.draw` again. Unmount the root before destroying the surface.

For layout inspection, [install both packages from the current checkout](#from-a-source-checkout). The v2.0.0 core lacks `ViewRecorder`, and the v2.0.0 adapter ignores `recorder` even with a newer core.

Import `ViewRecorder` from `tidal-kit`, create `const recorder = new ViewRecorder()` once and pass it to `createRoot(ui, { recorder })` or `render(element, { recorder })`. Skipped paints leave the last snapshot intact. Use `recorder.hit(x, y)` for the pointer target index and `recorder.records.find(r => r.focusSuspended)` to find a clipped control awaiting keyboard focus. IDs are recorded, so use fixed names without sensitive data.

`root.unmount()` cancels any active pointer capture before component cleanup. It leaves the borrowed surface intact. A slider preview rolls back even if you reuse the controller in another root.

## From a source checkout

Check that `bindings/js` contains both `tidal.wasm` and `pixel.wasm`. Run these commands from the repository root to package the core and adapter together.

```sh
cd bindings/react
npm pack ../js --ignore-scripts
npm pack --ignore-scripts
```

Copy both new tarballs into your app and run the [demo installation command](#try-the-packaged-demo) there. The filenames match those in the v2.0.0 SDK, so keep the two sets separate.

To test the adapter itself, run `npm ci --ignore-scripts`, `npm test` and `npm run check` in `bindings/react`. Use `npm run demo` for the interactive list or `npm run build:example` followed by `node .verify/counter.js`. On POSIX, `python3 test-session.py` checks input, resizing and terminal restoration.
