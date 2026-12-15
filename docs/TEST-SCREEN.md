# Test an app without a terminal

A text snapshot can stay identical while the caret moves to the wrong cell. In the tests below, the field starts with `A海` and a caret at column 3. Pressing Left moves to the start of `海` at column 1. A good test checks the requested **text cursor**, the **reversed glyph** and its **width of two cells**. All coordinates start at zero.

| Host | Send Left | When to inspect the grid |
| --- | --- | --- |
| Zig | `screen.press(.left)` | After `step(0)` or `stepTo(0, writer)` |
| [C11](C.md#test-the-counter) | `tidal_test_send(&s, tidal_key_event(TIDAL_KEY_LEFT, 0, 0))` | After `tidal_test_step(&s, 0)` |
| Rust | `screen.feed(b"\x1b[D")` | After `step(Duration::ZERO)` or `step_bytes(Duration::ZERO)` |
| Go | `s.Feed([]byte("\x1b[D"))` | After `s.Step(0)` |
| Python | `screen.send(KeyEvent("left"))` | Immediately on return if the handler requested a redraw |
| JavaScript | `screen.press("left")` | After `await screen.render()` |

In this checkout, C11 and C++11 can run a [`tidal_program`](../include/tidal_app.h) with a manual clock. `tidal_test_feed` sends one read through the parser and focus rules. `tidal_test_timeout` expires a lone Escape. After a call that returns 1, inspect `s.finished` for a normal exit. A callback failure returns 0 and sets `s.error`. See the [queue](../examples/test_queue.c) for a resize during a paste.

For inline prompts, supply the physical terminal dimensions. A height change below the reserved rows can move the prompt and requires a repaint. Injected window mouse events have no reliable origin in that mode and are ignored. Test hit targets in a full-screen session.

Headless screens default to RGB regardless of `NO_COLOR`. The field tests request monochrome explicitly. Cells retain the original colors and attributes even then. Inspect emitted ANSI separately to check output mode. For [contrast](ACCESSIBILITY.md), try both high-contrast themes in RGB and indexed mode too. For [IME positioning](IME.md), repeat in a real terminal.

The second column of a wide glyph is a continuation. Rust, Go, Python and JavaScript report empty text and width 0 for that cell. A missing cell can mean a position outside the grid or, on a live screen, a pending high-resolution image. Reading a cell leaves the next diff pending.

With the [C API](../include/tidal.h), inspect a `tidal_ctx` directly. Pass `uint32_t words[14]` to `tidal_cell_at(ctx, x, y, words)`. On success, decode the little-endian words as ten zero-padded Unicode scalars, width, foreground RGB, background RGB and an attribute mask. On failure the buffer stays unchanged.

## Split a click across a resize

A terminal can deliver a click in two reads. In this checkout, test it with a button at the same coordinates before and after a resize.

1. Draw an 80×24 screen and feed the bytes `\x1b[<0;2;`. This is the start of a left press at column 2.
2. Resize to 40×5 and draw a different button in the first row. Feed `1M\x1b[<0;2;1m` to complete the press and release. Neither button should fire.
3. Send the full click `\x1b[<0;2;1M\x1b[<0;2;1m`. Only the new button should fire, once.

Now repeat the interrupted press with `1M\r\n` and send `\x1b[<0;2;1m\r\n` in a later read. In full screen, neither the discarded press nor its late release can submit a replacement button. An independent Enter after the repaint still works. In an inline prompt both mouse reports are ignored and the Enter keys reach the app.

All seven hosts accept this byte sequence in their test screens. The [format chooser](../tests/screen_parity.py) checks the same sequence in [Zig](../tests/screen_parity/main.zig), [C](../tests/screen_parity/main.c), [Rust](../tests/screen_parity/main.rs), [Go](../tests/screen_parity/main.go), Python, [JavaScript and TypeScript](../tests/screen_parity/main.mts). Run `python3 -I tests/cross_language.py --only screen --link shared` with the [test prerequisites](../CONTRIBUTING.md). The [PTY check](../tests/resize_input.py) covers a real terminal session.

For a custom decoder loop, finish draining each byte. After a resize or a change of pointer targets call `Parser::retire_pointer()` in Rust, `Parser.RetirePointer()` in Go, `Decoder.retire_pointer()` in Python or `tidal_parser_step(storage, TIDAL_RETIRE_POINTER, words)` in C. A discarded press takes its drag and release with it. A release that ends a valid press still reaches the app. Keys, split UTF-8 and bracketed paste continue through a resize. Resetting the decoder here can turn a fragment of a mouse report into text.

This requires a library built from the same checkout. Older ABI 1 libraries ignore this action. A standalone parser without read boundaries preserves the Enter keys. Use the native `begin_read` and `end_read` calls [below](#split-a-paste-across-a-focus-change) for the full-screen behavior. For an inline prompt, pass `TIDAL_INLINE_INPUT` to `tidal_parser_step` once after reset and before the first byte. A host is still responsible for cancelling its own active gesture if its target disappears.

## Split a paste across a focus change

Use two text fields, with the first focused. The following tests exercise the typed Zig view and the native focus router. Each line of bytes is a separate read. Draw between reads. In Python, the test screen draws automatically on a redraw request.

| First read | Between reads | Second read | Expected result |
| --- | --- | --- | --- |
| `\t\x1b[200` | Repaint after Tab | `~ok\x1b[201~` | The second field receives `ok`. |
| `\x1b[200` | Resize, keeping the same field focused | `~ok\x1b[201~` | The first field receives `ok`. |
| `\x1b[200` | Replace the focused field | `~old\x1b[201~\r` | Neither field changes and Enter does not submit. |
| `\x1b[200` | Send typed focus-out and focus-in with [focused input](TERMINAL.md#ignore-input-while-the-terminal-is-unfocused) enabled | `~old\x1b[201~\r\n` | The partial opener is discarded. Neither Enter submits. |
| `\x1b[200~a` while unfocused | Send typed focus-in | `b\x1b[201~\r` | No paste or submit. A third read with just `\r` submits once. |

Repeat the field replacement case with the opening `~` moved to the first read. The app now receives the end of the paste, but it must still leave the replacement field alone. After each interruption, send `\r` in **another** read and check that Enter works. These cases depend on a matching build from this checkout. The examples in [Zig](../src/view_input_test.zig) and [a live PTY](../tests/apps_focus.py) make the redraw explicit. The [terminal guide](TERMINAL.md#keyboard-input-across-reads) describes the limits of input tracking.

For a native C host that uses `tidal_focus`, create the parser once with `tidal_parser_size()` and `tidal_parser_reset()`. Use the same parser and surface throughout the stream. For each nonempty read, call `tidal_parser_begin_read(parser, ctx)`, dispatch events and drain each byte, then call `tidal_parser_end_read(parser, ctx)` **before** a wake or redraw. The second call records focus changes made during dispatch, such as Tab. See [the complete C test](../tests/native_focus.c). Standalone byte decoders have no view or focus router.

## Zig

Add these tests to an app with the [tidal module](EMBED.md) and run
`zig build test`. The first test splits a key over two packets, checks a paste and captures the renderer's actual output. The second checks a single-line field.

```zig
const std = @import("std");
const ui = @import("tidal");

const Counter = struct {
    n: usize = 0,

    pub fn event(self: *Counter, ev: ui.input.Event) ui.app.Action {
        if (ev == .key and ev.key.code == .up) {
            self.n += 1;
            return .redraw;
        }
        return .ignore;
    }

    pub fn draw(self: *Counter, c: ui.Canvas, _: ui.app.Frame) void {
        c.clear(.{});
        _ = c.print(0, 0, "{d}", .{self.n}, .{});
    }
};

test "two arrow keys share a single draw" {
    const t = std.testing;
    var app = Counter{};
    var screen = try ui.testing.init(t.allocator, &app, 3, 1, .{});
    defer screen.deinit();
    _ = screen.step(0);
    screen.feed("\x1b[");
    try t.expect(screen.step(1) == null);
    screen.feed("A\x1b[A");
    screen.paste("\x03");
    try t.expect(!screen.finished() and app.n == 2);
    var output = std.ArrayList(u8).init(t.allocator);
    defer output.deinit();
    const diff = (try screen.stepTo(0, output.writer())).?;
    try t.expect(diff.bytes == output.items.len and diff.bytes > 0);
    try screen.expectText("2  ");
    try t.expect(screen.step(0) == null);
}

const Prompt = struct {
    field: ui.Field,

    pub fn event(self: *Prompt, ev: ui.input.Event) ui.app.Action {
        return if (self.field.handle(ev) == .ignored) .ignore else .redraw;
    }

    pub fn draw(self: *Prompt, c: ui.Canvas, _: ui.app.Frame) void {
        self.field.draw(c, "", true, ui.widgets.Theme.highContrastLight);
    }
};

test "caret on a wide glyph" {
    const t = std.testing;
    var storage: [64]u8 = undefined;
    var prompt = Prompt{ .field = ui.Field.init(&storage) };
    try t.expect(prompt.field.set("A海"));
    var screen = try ui.testing.init(t.allocator, &prompt, 8, 1, .{ .mode = .mono });
    defer screen.deinit();
    _ = screen.step(0);
    try t.expect(screen.textCursor().?.x == 3);
    _ = screen.press(.left);
    _ = screen.step(0);
    try screen.expectText("A海     ");
    const cursor = screen.textCursor().?;
    try t.expect(cursor.x == 1 and cursor.y == 0);
    const c = screen.renderer.canvas();
    try t.expect(c.get(1, 0).cp == '海' and c.get(1, 0).style.attrs.reverse);
    try t.expect(c.get(2, 0).cp == 0);
}
```

`screen.click(x, y)` dispatches a left press and release at zero-based
screen coordinates. For a [view-based form](COMPONENTS.md#start-with-a-form),
`try screen.clickId(&form.screen, .greet);` sends the same events to the
center of the enabled button. Pass the view that drew the current screen.
Call `step` to draw before clicking, including after resizing or requesting a
redraw. The helper returns `error.FramePending` while waiting for a draw,
`error.ControlUnavailable` for an absent or inactive target, and
`error.ScreenFinished` after quitting. To target a particular cell of a
control, get the rectangle with `form.screen.bounds(.name)` and use `click`.
For a [shortcut bar](HINT_BARS.md) in this checkout, use
`try screen.clickId(&model.footer, .open);` after each layout change.
The controller looks up the visible command by ID even when its label shrinks.

`screen.textCursor()` reports the requested terminal
cursor for the last frame. `screen.writeSvg(writer)` exports a standalone
image of that frame. See the [Projects exporter](../examples/projects.zig)
and [split diff](DIFF.md). Use synthetic data when publishing captures.

## Save the painted grid

Use a [plain or SVG snapshot](SNAPSHOTS.md) after a step that drew the view. The bindings capture the grid without advancing the test clock or consuming the next diff. To include pending pictures as cells when a graphics sink is in use, export from the surface at the end of the draw callback.

## Rust

Put this test in `tests/counter.rs` in a crate with the [Rust binding](../bindings/rust/README.md) and run `cargo test`. The diff from `step_bytes` is borrowed. Copy it if it must outlive the current turn.

```rust
use std::time::Duration;
use tidal_kit::{Action, App, Attrs, Event, Field, Mode, Options, Result, TestScreen, Theme, Tidal};

struct Prompt(Field);

impl App for Prompt {
    fn event(&mut self, event: Event) -> Action {
        self.0.handle(event).unwrap();
        Action::Redraw
    }

    fn draw(&mut self, ui: &mut Tidal) -> Result<()> {
        self.0.draw(ui, ui.area(), "", true, Theme::HIGH_CONTRAST_LIGHT)
    }
}

#[test]
fn wide_caret() -> Result<()> {
    let mut prompt = Prompt(Field::new("A海", 32)?);
    let mut screen = TestScreen::new(&mut prompt, 8, 1, Options::default())?;
    screen.set_mode(Mode::Mono)?;
    screen.step(Duration::ZERO)?;
    let before = screen.snapshot()?;
    assert_eq!(screen.text_cursor(), Some((3, 0)));
    screen.feed(b"\x1b[D");
    let diff = String::from_utf8_lossy(screen.step_bytes(Duration::ZERO)?.unwrap());
    assert!(!diff.contains("38;") && !diff.contains("48;"));
    assert_eq!(screen.snapshot()?, before);
    assert_eq!(screen.text_cursor(), Some((1, 0)));
    let cell = screen.cell_at(1, 0).unwrap();
    assert_eq!((cell.text(), cell.width), ("海", 2));
    assert!(cell.style.attrs.contains(Attrs::REVERSE));
    assert_eq!(screen.cell_at(2, 0).unwrap().width, 0);
    assert_eq!(screen.step(Duration::ZERO)?, None);
    Ok(())
}
```

## Go

Save as `counter_test.go` in a package named `counter` and run `go test -tags tidal_static` with the [static SDK](INSTALL-NATIVE.md). Omit the tag when the shared library is on your loader path. This test forces monochrome inside its test model. In a live app, let `Run` choose the initial mode unless the user overrides it.

```go
package counter

import (
    "testing"
    tidal "github.com/Aero123421/tidal-kit/bindings/go/v2"
)

type prompt struct {
    field *tidal.Field
    t *testing.T
}

func (p *prompt) Event(e tidal.Event) tidal.Action {
    if _, err := p.field.Handle(e); err != nil {
        p.t.Fatal(err)
    }
    return tidal.Redraw
}

func (p *prompt) Draw(ui *tidal.Surface) error {
    if err := ui.SetMode(tidal.Mono); err != nil {
        return err
    }
    area := tidal.Rect{Width: 8, Height: 1}
    return p.field.Draw(ui, area, "", true, tidal.HighContrastLight())
}

func TestWideCaret(t *testing.T) {
    field, err := tidal.NewField("A海", 32)
    if err != nil { t.Fatal(err) }
    defer field.Close()
    s, err := tidal.NewTestScreen(&prompt{field, t}, 8, 1, tidal.Options{})
    if err != nil { t.Fatal(err) }
    defer s.Close()
    check := func(want int) {
        t.Helper()
        if _, drew, err := s.Step(0); err != nil || !drew {
            t.Fatalf("drew=%t err=%v", drew, err)
        }
        x, y, ok, err := s.TextCursor()
        if err != nil || !ok || x != want || y != 0 {
            t.Fatalf("cursor=(%d,%d) ok=%t err=%v", x, y, ok, err)
        }
    }
    check(3)
    if err := s.Feed([]byte("\x1b[D")); err != nil { t.Fatal(err) }
    check(1)
    c, ok, err := s.CellAt(1, 0)
    if err != nil || !ok || c.Text() != "海" || c.Width != 2 || c.Style.Attrs&tidal.Reverse == 0 {
        t.Fatalf("caret=%+v ok=%t err=%v", c, ok, err)
    }
}
```

## Python

Use the [Python wheel](../bindings/python/README.md) or the source binding with a matching library. The constructor draws immediately. `send()`, `feed()` and `timeout()` dispatch synchronously and coalesce redraws within each call. `render()` commits the pending ANSI diff without calling your draw function again.

```python
from tidal import Action, Attr, Field, TestScreen, Theme

with Field("A海") as field:
    def draw(ui):
        field.draw(ui, theme=Theme.HIGH_CONTRAST_LIGHT)

    def update(event):
        field.handle(event)
        return Action.REDRAW

    with TestScreen(8, 1, draw, update, mode="mono") as screen:
        before = screen.snapshot()
        assert screen.text_cursor == (3, 0)
        screen.render()
        screen.feed(b"\x1b[")
        assert screen.text_cursor == (3, 0)
        screen.feed(b"D")
        assert screen.text_cursor == (1, 0)
        screen.assert_snapshot(before)
        cell = screen.cell_at(1, 0)
        assert (cell.text, cell.width) == ("海", 2)
        assert cell.attrs & Attr.REVERSE
        assert screen.cell_at(2, 0).width == 0
        diff = screen.render()
        assert diff and b"38;" not in diff and b"48;" not in diff
```

`feed(bytes)` uses the VT decoder, including split UTF-8 and bracketed paste. A complete paste arrives as one `PasteEvent`. Check its `truncated` flag. With `on_tick`, one tick precedes the initial draw and another runs on refocus. Use `tick()` for further intervals. Ticks pause while unfocused. `advance(seconds)` can run a requested frame. `resize()` draws immediately. For an inline prompt, pass `inline_rows=2` and check the relative ANSI diff with `render()`.

For [worker results](WORKERS.md), pass the same `on_wake` callback as in `App.run`. Enqueue a result and call `screen.wake()` on the test thread. It runs the callback once and applies its action even while unfocused. The manual screen does not schedule or coalesce notifications. In both hosts, leave the borrowed screen open and at its original size during `draw`.

## JavaScript

Save as `prompt.mjs` and run `node prompt.mjs` with [tidal-kit](../bindings/js/README.md) installed. Use `press` for a named key or a single Unicode scalar, `paste(text, truncated)` for a paste or `dispatch` for a decoded event. With a build from this checkout, `feed(Uint8Array)` runs one terminal read through the Node decoder. Call `timeout()` to resolve a lone Escape without advancing frame time.

```js
import assert from "node:assert/strict";
import { Attr, themes } from "tidal-kit";
import { LineEditor } from "tidal-kit/line-editor";
import { TestScreen } from "tidal-kit/testing";

const editor = new LineEditor({ value: "A海" });
const screen = await TestScreen.create({
  width: 8, height: 1, mode: "mono",
  draw(ui) { editor.draw(ui, { theme: themes.highContrastLight }); },
  onEvent(event) { editor.handle(event); },
});
try {
  const before = await screen.render();
  assert.deepEqual(screen.textCursor, { x: 3, y: 0 });
  screen.press("left");
  const after = await screen.render();
  assert.equal(after.text, before.text);
  assert.deepEqual(screen.textCursor, { x: 1, y: 0 });
  const cell = screen.cellAt(1, 0);
  assert.equal(cell.text, "海");
  assert.equal(cell.width, 2);
  assert.ok(cell.attrs & Attr.reverse);
  assert.equal(screen.cellAt(2, 0).width, 0);
  assert.doesNotMatch(new TextDecoder().decode(after.ansi), /38;|48;/);
} finally {
  await screen.close();
}
```

Keep callbacks synchronous and await each frame before the next operation. `render(delta)` advances the clock by **seconds** and always draws, even if `pending` is false. A frame can have an empty `ansi` diff. Read the grid before the app calls `controls.stop()` or you call `screen.close()`. There is no automatic timer. For a split Left key, replace `screen.press("left")` above with `screen.feed(Uint8Array.of(27, 91))` followed by `screen.feed(Uint8Array.of(68))`.

For [React](../bindings/react/README.md), create a root with `createRoot(ui)` and call `root.render(element)`. For [Solid](../bindings/solid/README.md), `mount(ui, setup)` paints the first frame. With either adapter, dispatch a decoded event with `root.dispatch(event)`, call `root.draw()`, then inspect `ui.cellAt(x, y)` and `ui.textCursor` on your own `Tidal` surface. Commit with `ui.render()` when comparing diffs. Call `root.unmount()` in React or `root.dispose()` in Solid before `ui.destroy()`.

## Turn semantics for Zig, Rust and Go

- Dispatch normalized events or feed terminal bytes in arbitrary chunks. Handlers run immediately. Call `timeout()` or `Timeout()` to resolve a lone Escape. Stepping never flushes the parser. Paste sends begin, one event per byte, then end. Only an actual Ctrl+C key quits automatically.
- Each step advances by the supplied duration, runs at most one due tick, then draws once if requested. The first draw is pending from construction. Disable ticks with `null` in Zig or a zero interval in Rust and Go. Positive intervals round up to whole milliseconds, with the first tick due immediately. A Zig interval of zero requests a one millisecond minimum. A late tick starts a fresh interval. Go rejects negative durations.
- Focus loss pauses ticks. Regaining focus forces a full repaint and makes the next tick due. Both focus events reach the app and request a draw. A successful size change blanks the grid immediately and requests a draw. Invalid or unchanged sizes preserve it.
- Zig `null`, Rust `None` and Go `drew == false` mean no draw on a successful step. A draw with zero output bytes means an empty diff. Snapshots preserve spaces and separate rows with LF. In Rust and Go a draw or render error stops callbacks. In Zig `stepTo` propagates writer errors and requests a full repaint on retry.
- Use `wake()` or `Wake()` to deliver a [worker notification](WORKERS.md) even while unfocused. A test screen never polls your real worker or advances time on wake.
- Inline mode uses the smaller of the reserved row count and physical height. A physical resize invalidates the frame even when the visible height stays capped. Inline mouse tracking is rejected. Rust and Go byte counts measure a full-screen surface diff for the clipped grid. Zig `stepTo` can also capture inline positioning. Terminal setup and teardown are outside all three counts.
- Use Go screens on one goroutine outside callbacks. Copies share a lifetime. Defer `Close` and never retain, resize, present or close the surface from `Draw`. Rust borrows the app exclusively and offers `app()` for assertions.
- Terminal setup, mouse reporting, environment preferences, polling and input batch limits are outside this harness. Inject mouse events directly. Keep app-owned timers and I/O under test control.
