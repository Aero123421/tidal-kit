# Who owns the terminal?

[日本語](ARCHITECTURE.md) · [Choose a language](README.md#choose-your-entry-point) · [Start an app](STARTERS.md)

Tidal Kit works as an application framework and as a drawing library. The choice depends on which part of your program reads input, decides when to draw and restores the terminal. Give those jobs to one owner at a time.

| What you are building | What to use | What your code owns |
| --- | --- | --- |
| A command that copies bytes and reports progress | [Live output](LIVE.md) | Data streams and update cadence. Send progress to stderr. |
| A command with one interactive question | [Picker](CHOOSE.md) | Options, cancel behavior and the value printed on success |
| An editor or a dashboard | [App runner](#follow-one-action-through-an-app) | Model, event handlers and the view |
| A graph with precise zoom and a text inspector | [Image panes](PANES.md) with [scales](SCALES.md) | Source samples, selected domain and labels |
| A host with an existing event loop | [Renderer](#keep-your-own-loop) | Terminal modes, input, timing, output and cleanup |
| A report or a reproducible layout test | [Test screen](TEST-SCREEN.md) or [snapshot](SNAPSHOTS.md) | Screen size, events, clock and output file |

### Follow one action through an app

Try the [Projects example](../examples/projects.zig) with Zig 0.14.1 from a checkout.

```sh
zig build projects
```

Type `invoice`, press **Enter**, then press **Esc**. The filter still contains your search. Repeat the review and confirm with **Enter** to mark the project complete. **Ctrl+Q** exits.

1. **Read input.** [`ui.run`](../src/app.zig) opens the terminal. The [loop](../src/runtime.zig) dispatches input to the model. The search field receives the characters and updates its selection.
2. **Decide what changes.** `Projects.event` asks the control which action fired. The first Enter stores the index from `search.confirmable()`. A rejected paste cannot silently confirm the previous match. Esc clears the pending review. Only the confirm action changes `done[index]`.
3. **Lay out the current state.** `Projects.draw` receives a clipped [canvas](CANVAS.md). At 60 columns, details fit beside the list. At 59 they move below it. Below 30 columns or nine rows the app suspends the controls and shows a resize hint. Restoring the window brings the model back into view.
4. **Present the changes.** The [renderer](../src/renderer.zig) compares dirty cells with the previous frame and sends the required cursor, style and text updates. A draw that makes no visible changes can emit zero bytes. Drawing does not imply that a key was accepted or that a file was saved.

Run `zig build projects -- --svg 59 17 > narrow.svg` to exercise the same model without a terminal. The [screen tests](TEST-SCREEN.md) inject input and advance the clock by hand. The [terminal tests](VTERM.md) check what a terminal emulator sees after processing actual output.

### Add interaction without a busy loop

Keep durable data on the model. A canvas, a frame and a callback's borrowed input are temporary. Cache the selection or the sample index, then compute the rectangle for the current size. [Layout tracks](ARRANGE.md) can collapse optional panes. Give each focusable item a stable ID and use the same visible rectangles for painting and [hit testing](GESTURES.md).

- Return a redraw action when an event changes something visible. For [motion](MOTION.md), request the next frame only while the transition is active. Zig's `frame.requestFrame(60)` stops scheduling when motion is reduced or focus is lost.
- Send slow work to a [worker](WORKERS.md). Publish the new data before waking the UI. Multiple notifications can coalesce, so drain the queue when woken. Stop producers before disposing of their shared state.
- For a picture, measure the [destination](PANES.md) after layout. Reissue the picture on every draw and paint menus last. The presenter can retain unchanged pixels between frames. Keep important values in text and test [keyboard and monochrome operation](ACCESSIBILITY.md).

### Keep your own loop

A renderer can live entirely in memory. In Zig, call `ui.Renderer.init`, draw through `renderer.canvas()` and choose when to `present` to a writer. In the bindings, create a surface and call `render` for ANSI bytes or [export the grid](SNAPSHOTS.md) without committing a diff. Check the binding's lifetime rules before retaining a byte slice. A host that loses a committed update should invalidate the renderer before presenting again.

If another library already puts the terminal into raw mode, keep it responsible for restoring the previous settings. If you adopt a managed runner, release that ownership first. For a pipeline, leave data on stdin and stdout and use a supported [controlling terminal or inline mode](TERMINAL.md). When no terminal is available, offer a plain command or a file export.

### How the packages fit

Zig applications import the [source module](EMBED.md). C, Rust, Go and Python call the same [native ABI](../include/tidal.h). The separate [pixel library](../include/tidal_pixels.h) adds vector paths, gradients, rasterization and PNG support. JavaScript and TypeScript load the portable core as Wasm and use a host adapter for terminal I/O. The [Node runner](../bindings/js/README.md) and [browser preview](../bindings/js/README.md#preview-an-app-in-a-browser) consequently have different platform capabilities. [React](../bindings/react/README.md) and [Solid](../bindings/solid/README.md) are optional.

Keep the wrapper, headers and binary from the same SDK. For example, a compatible older ABI 1 library may predate SVG export. [Check your installation](DOCTOR.md) and [target coverage](VALIDATION.md) before choosing a distribution format.
