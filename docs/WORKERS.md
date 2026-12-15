# Wake the UI from a worker

Use a wakeup for a result you cannot schedule in advance. Examples include
a language server reply, a page of search results, a file hash and a request
to stop a running command. When idle, the loop can wait for input and worker
notifications together. Wakes keep working when the terminal loses focus.

Use a tick for work with a regular cadence, such as updating a visible clock.
Ticks pause while unfocused. The [stream viewer](STREAMING.md) uses wakes
instead so a build keeps running when you switch tabs. Space pauses ingestion.

## Run it

The [Zig worker](../examples/worker.zig) hashes a regular file in 256 KiB
chunks. Press Enter to start. Escape or Ctrl+C cancels without printing a
partial digest. The UI runs on the foreground controlling terminal on Linux
and macOS or on the attached Windows console. Only the final hash goes to stdout.

```sh
zig build worker -- --sample
zig build apps
digest=$(zig-out/bin/worker < README.md)
printf '%s\n' "$digest"
```

The sample hashes the three bytes `abc`. On Windows, use
`zig-out\bin\worker.exe < README.md > digest.txt` in **cmd.exe**.
Use `--snapshot` on any platform to inspect the initial screen without a
terminal. The [Go worker](../bindings/go/cmd/worker/main.go) accepts the
same regular-file input. Pipes are rejected because a blocked file read
would delay cancellation. The
[Rust worker](../bindings/rust/examples/worker.rs) counts primes on a separate
thread. Its `--exit-on-done` flag prints the final count after terminal
restoration. See the [Rust](../bindings/rust/README.md) and [Go](../bindings/go/README.md) build guides.

## Connect a producer in Zig

Keep the waker and job at stable addresses. Pass the **same** waker to the
worker and to `ui.run`. This example starts its job immediately. A wake can
arrive before the first draw.

```zig
const std = @import("std");
const ui = @import("tidal");
const Job = ui.stream.Worker(u32, 8);

fn produce(_: void, sender: *Job.Sender) !void {
    for (1..101) |i| {
        try sender.sleep(20 * std.time.ns_per_ms);
        try sender.send(@intCast(i));
    }
}

const Progress = struct {
    job: *Job,
    percent: u32 = 0,
    done: bool = false,
    failure: ?anyerror = null,

    pub fn onWake(self: *Progress) ui.app.Action {
        var updates: [4]u32 = undefined;
        const batch = self.job.drain(&updates);
        if (batch.count > 0) self.percent = updates[batch.count - 1];
        self.done = batch.done;
        self.failure = batch.failure;
        return .redraw;
    }

    pub fn event(_: *Progress, ev: ui.input.Event) ui.app.Action {
        return if (ev == .key and ev.key.code == .escape) .quit else .ignore;
    }

    pub fn draw(self: *Progress, c: ui.Canvas, _: ui.app.Frame) void {
        c.clear(.{});
        const status = if (self.failure) |err| @errorName(err) else if (self.done) "Done" else "Working";
        _ = c.print(0, 0, "{s}  {d}%   Esc close", .{ status, self.percent }, .{});
    }
};

pub fn main() !void {
    var waker = try ui.Waker.init();
    defer waker.deinit();
    var job = Job.initWithWaker(&waker);
    try job.start({}, produce);
    defer job.deinit();
    var model = Progress{ .job = &job };
    try ui.run(std.heap.page_allocator, &model, .{ .waker = &waker, .max_redraw_fps = 30 });
}
```

Only the UI thread calls the model, owns widgets and presents frames.
`initWithWaker` sends a notification after each successful send and on
completion, including completion with no messages. `drain` never waits
for the next value. It rearms the wake when a nonempty buffer fills and
the job may have more data. Process the final batch before handling `done`
or `failure`. Values are copied by value. If messages contain pointers,
arrange ownership and release any undelivered allocations during shutdown.

Use a thread-safe allocator for data that can be freed on either thread.
Keep it alive until the worker has joined and the last result is released.
On Linux with Zig 0.14.1 and `-lc`, the default debug allocator can panic
while recording a stack trace on a worker, even during `free`. The
[Logs tests](../examples/log_tests.zig) use a local
`std.heap.DebugAllocator(.{ .thread_safe = true, .stack_trace_frames = 0 })`
for these messages. This keeps leak and double-free checks. The
[application](../examples/logs.zig) uses `std.heap.page_allocator`.

For CPU-heavy work call `sender.check()` between chunks. `sender.sleep`
is interruptible. `job.deinit()` closes the queue and joins the producer.
A blocking call inside a producer needs its own cancellation mechanism.
The example file reader checks between reads, so slow storage can delay
exit until the current read returns.

## Send only the latest request

For searches or previews, keep a `var requests = ui.stream.Latest(Request){};`
at a stable address and pass `&requests` to one worker. Any publisher can call
`requests.replace(request)` without waiting for queue space. The queue stores
one pending value inline. The worker claims it with `try requests.take(true)`.
Use `take(false)` to poll instead. An open, empty queue returns `null` when polled.

Check `requests.superseded()` between chunks to abandon stale work promptly.
Tag results with a request ID so the UI can discard replies that became stale
between that check and delivery.

Call `requests.close()` **before** `job.deinit()` on every exit path.
Closing wakes the worker and makes `take` return `error.Cancelled`.
The caller owns any request returned by `take`, `replace` or `close` and must
release its resources. After closure, `replace` returns the supplied request.

## Connect an existing queue

1. Publish the result to your synchronized queue. Give the queue a limit
   and decide whether to pause the producer or skip intermediate progress.
2. Notify the UI. Multiple pending notifications coalesce. One wake can
   cover any number of results. Even a wake with an empty queue is valid.
3. Drain a bounded batch on the UI thread. If results remain, notify again
   so that another turn can process them. If requests can finish out of
   order, check a generation number before applying a reply.
4. Stop producers, unblock outstanding sends and join workers on every
   exit path. Keep the notification handle alive through the final send.

| Host | Signal from the producer | Receive on the UI thread |
| --- | --- | --- |
| Zig | `try waker.notify()` | Set `.waker = &waker` and define `onWake() ui.app.Action` |
| [Rust](../bindings/rust/README.md) | Clone a `Waker` and call `notify()?` | `run_with_waker` invokes `App::wake` |
| [Go](../bindings/go/README.md) | Send to a buffered `chan struct{}` | Set `Options.Wake` and implement `Wake() Action` |
| [Python](../bindings/python/README.md#wake-the-ui-from-a-worker) | Call `app.notify()` after entering `with app:` | Pass `on_wake=receive` to `app.run`. Return an `Action` or `None` from `receive()`. |
| [Native C](../include/tidal.h) | `tidal_waker_notify` | `tidal_app_next_with_waker` returns `TIDAL_WAKE` |

Python's `app.notify()` returns `False` outside the active session or after
`app.stop()`. The [asyncio dashboard](../bindings/python/async_dashboard.py)
runs the full terminal session on a dedicated thread. On cancellation it
calls `app.stop()` and waits for terminal restoration.

Go's `RunContext` also responds to context cancellation while the UI
is waiting, including after focus loss. Use `errors.Is` to inspect context
errors. Other hosts can publish a stop message and return `Quit` from the
wake handler. No wake interrupts a running callback or a blocked frame write.
In C, create one waker per receiver and call `tidal_waker_destroy` only after
the receiver and every notifier have stopped. Wakers require matching native
2.0 libraries. Browser and Wasm hosts schedule their own events.

## Reproduce completion and cancellation

Use the [manual screen](TEST-SCREEN.md) to send `wake()` or `Wake()`
directly and check the next frame. For operating-system behavior, run
`python3 tests/workers.py --prefix dist/linux-x64` and repeat with
`--static`. These tests build independent consumers, send focus-out and Enter
in one packet, check the result, cancel jobs and compare terminal modes
before and after exit.
