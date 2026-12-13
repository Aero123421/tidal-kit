# Test an App without a terminal

Test the same model you pass to `run` or `Run`. The screen owns a grid
and an input parser. You supply terminal bytes or events and a manual clock.
The default is RGB, independent of environment variables. The Rust and Go
examples need the matching native library. See [Rust](../bindings/rust/README.md) or [Go](../bindings/go/README.md).

## Zig

Add this test to an app with the [tidal module](EMBED.md) and run
`zig build test`. It splits an arrow key over two packets, checks a paste
and captures the renderer's actual output. It needs no terminal.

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

`screen.textCursor()` reports the requested terminal
cursor for the last frame. `screen.writeSvg(writer)` exports a standalone
image of that frame. See the [Projects exporter](../examples/projects.zig)
and [split diff](DIFF.md). Use synthetic data when publishing captures.


## Rust

Put this test in your crate's `tests/counter.rs` and run `cargo test`.

```rust
use std::time::Duration;
use tidal_kit::{Action, App, Event, Key, Options, Result, Style, TestScreen, Tidal};

struct Counter(u32);

impl App for Counter {
    fn event(&mut self, event: Event) -> Action {
        if let Event::Key { key: Key::Up, .. } = event {
            self.0 += 1;
            return Action::Redraw;
        }
        Action::Ignore
    }

    fn draw(&mut self, ui: &mut Tidal) -> Result<()> {
        ui.clear(0);
        ui.text(0, 0, &self.0.to_string(), Style::default())?;
        Ok(())
    }
}

#[test]
fn two_keys_one_draw() -> Result<()> {
    let mut app = Counter(0);
    let mut screen = TestScreen::new(&mut app, 3, 1, Options::default())?;
    screen.step(Duration::ZERO)?;
    screen.feed(b"\x1b[A\x1b[A");
    screen.paste(b"\x03");
    assert_eq!(screen.app().0, 2);
    assert!(screen.step(Duration::ZERO)?.unwrap() > 0);
    assert_eq!(screen.snapshot()?, "2  ");
    assert_eq!(screen.step(Duration::ZERO)?, None);
    Ok(())
}
```

## Go

Save as `counter_test.go` in a package named `counter` and run `go test -tags tidal_static` with the [static SDK](INSTALL-NATIVE.md). Omit the tag when the shared library is on your loader path.

```go
package counter

import (
    "strconv"
    "testing"

    tidal "github.com/Aero123421/tidal-kit/bindings/go/v2"
)

type counter struct{ value int }

func (c *counter) Event(e tidal.Event) tidal.Action {
    if e.Kind == tidal.Key && e.Code == tidal.Up {
        c.value++
        return tidal.Redraw
    }
    return tidal.Ignore
}

func (c *counter) Draw(ui *tidal.Surface) error {
    if err := ui.Clear(0); err != nil {
        return err
    }
    _, err := ui.Text(0, 0, strconv.Itoa(c.value), tidal.Style{})
    return err
}

func TestTwoKeysOneDraw(t *testing.T) {
    s, err := tidal.NewTestScreen(&counter{}, 3, 1, tidal.Options{})
    if err != nil {
        t.Fatal(err)
    }
    defer s.Close()
    if _, _, err := s.Step(0); err != nil {
        t.Fatal(err)
    }
    if err := s.Feed([]byte("\x1b[A\x1b[A")); err != nil {
        t.Fatal(err)
    }
    if n, drew, err := s.Step(0); err != nil || !drew || n == 0 {
        t.Fatalf("bytes=%d drew=%t err=%v", n, drew, err)
    }
    if got, err := s.Snapshot(); err != nil || got != "2  " {
        t.Fatalf("grid=%q err=%v", got, err)
    }
}
```

## Turn semantics

- Dispatch normalized events or feed terminal bytes in arbitrary chunks. Handlers run immediately. Call `timeout()` or `Timeout()` to resolve a lone Escape. Stepping never flushes the parser. Paste sends begin, one event per byte, then end. Only an actual Ctrl+C key quits automatically.
- Each step advances by the supplied duration, runs at most one due tick, then draws once if requested. The first draw is pending from construction. Disable ticks with `null` in Zig or a zero interval in Rust and Go. Positive intervals round up to whole milliseconds, with the first tick due immediately. A Zig interval of zero requests a one millisecond minimum. A late tick starts a fresh interval. Go rejects negative durations.
- Focus loss pauses ticks. Regaining focus forces a full repaint and makes the next tick due. Both focus events reach the app and request a draw. A successful size change blanks the grid immediately and requests a draw. Invalid or unchanged sizes preserve it.
- Zig `null`, Rust `None` and Go `drew == false` mean no draw on a successful step. A draw with zero output bytes means an empty diff. Snapshots preserve spaces and separate rows with LF. In Rust and Go a draw or render error stops callbacks. In Zig `stepTo` propagates writer errors and requests a full repaint on retry.
- Use `wake()` or `Wake()` to deliver a [worker notification](WORKERS.md) even while unfocused. A test screen never polls your real worker or advances time on wake.
- Inline mode uses the smaller of the reserved row count and physical height. A physical resize invalidates the frame even when the visible height stays capped. Inline mouse tracking is rejected. Rust and Go byte counts measure a full-screen surface diff for the clipped grid. Zig `stepTo` can also capture inline positioning. Terminal setup and teardown are outside all three counts.
- Use Go screens on one goroutine outside callbacks. Copies share a lifetime. Defer `Close` and never retain, resize, present or close the surface from `Draw`. Rust borrows the app exclusively and offers `app()` for assertions.
- Terminal setup, mouse reporting, environment preferences, polling and input batch limits are outside this harness. Inject mouse events directly. Keep app-owned timers and I/O under test control.
