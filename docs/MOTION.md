# Design a transition in the terminal

[日本語](MOTION.ja.md) · [Editor source](../examples/easing.zig) · [Timing functions](../src/bezier.zig) · [Tests](../tests/easing.py)

![A 480 ms curve with two red control handles. At 192 ms the preview has covered 30% of its travel.](easing.png)

At 40% of the time, the blue dot is only 30% of the way across the track. The hollow dots show where it lands every 48 ms. A tight cluster means slow movement. The first and last clusters extend beyond the endpoints because this curve pulls back before moving forward and overshoots before settling.

## Tune and export a curve

```sh
zig build apps -Doptimize=ReleaseSafe
zig-out/bin/easing
zig-out/bin/easing --curve ease-out --duration 180 --css
zig-out/bin/easing --curve '0.33,-0.37,0.67,1.37' --samples 11
```

Use the editor for a disclosure panel, a moving selection or a web transition. The third command prints `180ms cubic-bezier(0, 0, 0.58, 1)`. The last one writes CSV with elapsed milliseconds, normalized time and the resulting position. Both include the same curve evaluation your application can use.

| Action | Keys or pointer |
| --- | --- |
| Move a handle | Drag A or B. Or press `a` or `b`, then an arrow for 0.01. Shift moves by 0.1, Alt by 0.001 where the terminal reports it. |
| Change duration | `d`, then an arrow for 1 ms or Page Up / Down for 100 ms. Drag or scroll on the rail. |
| Inspect a moment | Click or drag in the graph away from a handle. Use `[` and `]` for 10% steps or `t` and an arrow for 0.1%. |
| Preview | Space or Play starts from zero. Press again to pause. |
| Compare | `1`–`6` change presets. `u` undoes a change, `U` redoes it. `r` restores the starting curve and duration. |
| Finish | Enter prints the value after restoring the terminal. `q` exits without printing. `?` opens help. |

Click **Enter  export CSS** in the heading or **Enter CSS** in the footer. Press and release on the same hint. Moving off it cancels the click. The other single-key hints in the footer work the same way. Use the keyboard for grouped reminders such as `1-6` and `u/U`.

A drag is a single undo step. Esc, focus loss or a change to the captured control's geometry cancels the preview. Use Tab and Shift+Tab to switch among both handles and both rails. At less than 34 columns or 10 rows, edits and export wait for more space.

The editor accepts durations from 50 to 2,500 ms and coordinates with up to three decimal places. Horizontal coordinates range from 0 to 1. Vertical coordinates range from −0.5 to 1.5 in the editor. Both a bare list and `cubic-bezier(x1, y1, x2, y2)` work. Choose `--samples N` for 2 to 10,001 equally spaced times including the endpoints.

If either standard stream is redirected, the default is to print the setting once. To keep the editor interactive while capturing its result, open the controlling terminal with `--tty`. This shell fragment skips the CSS declaration on cancel.

```sh
value=$(zig-out/bin/easing --tty --curve ease --duration 240) &&
  [ -n "$value" ] && printf 'transition: transform %s;\n' "$value"
```

The two pictures below show the same application. On the left the controls moved below the graph after a resize and a keyboard edit. On the right `--images=cells` draws the curve with Braille dots. Use `--mono` to check focus without color. `--snapshot` and `--svg` export a cell frame with optional `--width` and `--height`.

<p>
  <img src="easing-narrow.png" width="37%" alt="The selected B control moved to 0.660 in a 57-column terminal">
  <img src="easing-cells.png" width="61%" alt="A Braille curve with axis labels and a reversed A handle">
</p>

## Animate a value and let the terminal sleep

Retain a transition in the model. Set its target on input, sample it during draw and ask for one more frame only while moving. The test below uses a manual clock. Save it as `meter.zig` and run `zig test --dep tidal -Mroot=meter.zig -Mtidal=src/root.zig` in a checkout.

```zig
const ui = @import("tidal");
const std = @import("std");

const Meter = struct {
    level: ui.motion.Transition,
    target: f64 = 1,
    displayed: f64 = 0,

    pub fn event(m: *Meter, ev: ui.input.Event) ui.app.Action {
        if (ev != .key or ev.key.code != .left) return .ignore;
        m.target = 0;
        return .redraw;
    }

    pub fn draw(m: *Meter, c: ui.Canvas, frame: ui.app.Frame) void {
        const now = frame.seconds;
        m.level.retarget(now, m.target, 0.4, .ease_in_out) catch unreachable;
        const sample = m.level.sample(now, frame.reduced_motion) catch unreachable;
        m.displayed = sample.value;
        ui.widgets.progress(c, @floatCast(sample.value), .{});
        if (sample.active) _ = frame.requestFrame(60);
    }
};

test "reverse at the midpoint and sleep after reaching zero" {
    var meter = Meter{ .level = try ui.motion.Transition.init(0) };
    var screen = try ui.testing.init(std.testing.allocator, &meter, 32, 1, .{});
    defer screen.deinit();
    _ = screen.step(0);
    _ = screen.step(200);
    try std.testing.expectApproxEqAbs(0.5, meter.displayed, 1e-10);
    _ = screen.press(.left);
    _ = screen.step(0);
    try std.testing.expectApproxEqAbs(0.5, meter.displayed, 1e-10);
    _ = screen.step(410);
    try std.testing.expectEqual(0.0, meter.displayed);
    try std.testing.expect(screen.step(1000) == null);
}
```

- **Time** is in monotonic seconds. `screen.step` advances by milliseconds. Repeating the same target, duration and curve preserves the start time. Changing direction starts at the currently displayed value. Zero duration settles immediately.
- **Timing curves** map elapsed time to position. `ui.motion.Bezier.init(0.33, -0.37, 0.67, 1.37)` validates external input. `curve.at(t)` clamps time to 0–1 and keeps overshoot. `curve.range()` finds the true output limits so a track can stay fixed. Clamp the output yourself for opacity.
- **Scheduling** is local to a draw. The fastest accepted request wins, from 1 to 240 fps. An earlier redraw replaces the request. A redraw limit or slow output can delay it. Compute position from elapsed time so the animation can skip frames. Never keep the borrowed frame or its request callback after draw.
- **Preferences** come from `TIDAL_REDUCED_MOTION` or `REDUCE_MOTION`. For example, set `TIDAL_REDUCED_MOTION=1` to settle immediately. An unfocused frame also declines requests when focus reporting is enabled. A clock can advance while a pane is unfocused. Stop playback on blur if your editor should pause.

## Limit redraws during a drag

Update the model and request a redraw on every move. A cap combines pending draws and limits animation requests without starting a timer. The final position still appears after the pointer stops. The [curve editor](../examples/easing.zig) uses 60 fps and the [streaming log](../examples/stream.zig) uses 30.

Choose **1–240 fps** or **0** for no explicit cap. C, Rust, Go and Python need a matching source build for this option. The v2.0.0 SDK lacks the flag.

| Host | Set a 30 fps limit |
| --- | --- |
| Zig | `ui.app.Options` with `.max_redraw_fps = 30`. Zig clamps higher rates to 240. |
| C / C++ | `program.flags |= TIDAL_MAX_REDRAW_FPS(30);` or pass the flag to `tidal_app_open_ex`, `tidal_app_open_into` or `tidal_test_create`. |
| [Rust](../bindings/rust/tests/pacing.rs) | Add `fn max_redraw_fps(&self) -> u16 { 30 }` to `impl App`. For a pull session use `options.open_with_pacing(focused_input, 30)?`. |
| [Go](../bindings/go/README.md#limit-redraws-during-input-bursts) | Add `func (*model) MaxRedrawFPS() int { return 30 }` to the app. |
| [Python](../bindings/python/tidal_tests/app.py) | Pass `max_redraw_fps=30` to `App`, `run_async` or `TestScreen`. |
| [JavaScript / TypeScript](../examples/approvals.mjs) | Pass `maxRedrawFps: 30` to `runApp`. |

In C, set the flag once. The macro evaluates its argument once. Invalid rates fail at open or create. For static initializers without `__builtin_constant_p`, use a known valid constant such as `(30u << TIDAL_MAX_REDRAW_FPS_SHIFT)`.

Native input, ticks, wakes and quit still run without waiting for a draw. A resize or actual focus change bypasses the explicit cap and restarts the interval. In a C pull loop, a deferred draw survives `TIDAL_IDLE`. Node's [runApp](../bindings/js/app.js) can defer even a resize or focus repaint. Its [TestScreen](../bindings/js/testing.js) draws explicitly with `await screen.render(deltaSeconds)`.

**Test a burst at 10 fps** on a native manual clock with ticks and animation off. After the first draw, feed three edits requesting redraw. Advance 99 ms. Only the model has changed. Advance 1 ms to see all three edits together. A late draw starts a fresh interval without replaying missed frames. Zig `step` and [C `tidal_test_step`](../tests/native_test_screen.c) take milliseconds, Rust `step` and Go `Step` take durations, and Python `advance` takes seconds.

## Use the same model from another language

| Host | Sample in draw | Request one more draw |
| --- | --- | --- |
| [Rust](../bindings/rust/README.md#animate-only-while-a-value-changes) | `level.sample_frame(frame)?` | `ui.request_frame(60)?` |
| [Go](../bindings/go/README.md#animate-only-while-a-value-changes) | `level.Sample(frame.Seconds, frame.ReducedMotion)` | `s.RequestFrame(60)` |
| [Python](../bindings/python/README.md#request-a-frame-while-a-value-is-changing) | `level.sample(frame.seconds, frame.reduced_motion)` | `ui.request_frame(60)` |
| [JavaScript and TypeScript](../bindings/js/README.md#reverse-a-transition-without-a-jump) | `level.sample(frame.time, frame.reducedMotion)` | `frame.requestFrame(60)` |
| [C](../include/tidal.h) | `tidal_transition_sample(&level, f.seconds, f.reduced_motion, &value)` | `tidal_request_frame(ctx, 60)` |

The [C callback runner](../include/tidal_app.h) prepares each draw. In a pull loop call `tidal_app_prepare_frame` once after DRAW, then `tidal_frame_info` before sampling and `tidal_app_present` when finished.

For the drawing and hit tests see [the shared plot geometry](../examples/ease_plot.zig), [pointer mapping](VIEWPORT.md) and [vector drawing](VECTOR.md). Use [a slider](SLIDER.md) to edit the timeline without writing another pointer state machine.
