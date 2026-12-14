# Streaming into a Tidal Kit application

[The stream example](../examples/stream.zig) follows a build log. A worker
reads stdin while the UI owns the terminal, a bounded log and all drawing.
In **this checkout**, switching tabs keeps the pipe flowing. Press **Space**
to pause deliberately. The v2.0.0 viewer uses a timer that pauses on focus loss.

```sh
zig build stream -- --sample
zig build apps
zig build test 2>&1 | zig-out/bin/stream
printf 'ok\r\nERROR failed\nlast' | zig-out/bin/stream --once
# lines=3 errors=1 clipped=0 repaired=0
```

For a live pipe, run in the foreground on Linux or macOS with a terminal
on stdout. Tidal Kit opens `/dev/tty` for input and rendering. The upstream
command may need its own line-buffering option. With a terminal as stdin the
viewer runs a short sample. Windows supports the terminal sample and the
noninteractive summary. Use `zig-out/bin/stream --once < build.log` for a
file summary. On Linux or macOS, use `cat build.log | zig-out/bin/stream`
to browse the file interactively. Redirecting stdout selects the summary,
which reads to EOF without opening a terminal or starting a worker. It
prints counts only.

**Space** holds or resumes ingestion. **Up**, **Home** and **Page Up** let you
inspect history. **E** finds the next retained line containing “error” with
ASCII case folding and scrolls the first match on that line into view.
**Left** and **Right** pan by up to eight display columns. Moving horizontally
holds ingestion, and the header shows how far you have moved. Press **0** to
return to the first column or **End** to follow the tail from the first column.
An ellipsis can mean the screen is too narrow or a record was shortened.
The clipping count includes only shortened records. Panning reveals the
retained portion. The viewer and summary search the same plain text in
this checkout. A color change inside “ERROR” no longer splits the word,
and “error” in a hidden link target no longer counts.

Press **Q**, **Esc** or **Ctrl+C** to exit, even with a silent pipe or a full
queue. The viewer stays open after EOF.

A blocked **terminal output** path is different from a silent input pipe.
While the viewer waits to write a frame, it can still read ahead up to 128
events for Q and Ctrl+C outside a paste. Esc needs the regular event loop.
If the read-ahead queue fills, restore the terminal reader to process more
keys. The standalone viewer also handles SIGTERM. See [the POSIX notes](PLATFORMS.md).

## Keep a turn short

The example uses `ui.stream.Worker(ui.stream.Lines(512).Line, 128)` and
`try job.startPipe(std.io.getStdIn())`. Only the worker waits on the pipe.
It sleeps in `poll` until input, EOF or a private cancellation pipe wakes it.
A [worker notification](WORKERS.md) wakes the UI to drain up to 64 lines.
A full batch schedules another wake. The UI can drain several batches
between frames. While unfocused it processes incoming lines without asking
for redraws, then repaints on focus return. Reduced motion leaves this path
active. **HOLD** stops draining, so a full queue eventually blocks the
writer. Resuming drains once immediately, even if EOF arrived while paused.

| Resource | Limit and behavior |
| --- | --- |
| Pipe input | One 8 KiB read buffer. One reader until the worker joins. |
| UTF-8 line | 512 decoded bytes before ANSI processing. Discard excess through the next LF. |
| Plain text | 512 bytes after removing controls and expanding tabs to four-cell stops. |
| Waiting messages | 128 inline lines. A full queue blocks the worker and eventually the upstream writer. |
| UI update | Up to 64 lines per wake. Ordinary redraws capped at 30 frames per second. |
| History | 1,024 records in `ui.data.LogView`. The oldest record is evicted first. |

The cap applies before matching. An error beyond the retained prefix is
not counted. Each line contributes at most one error, one clipping count and
one repair count. The header reports evictions separately. A prompt quit can
leave unread bytes upstream. For lossless capture, arrange separate storage.

## Write a producer

Use a fresh worker per task. Here a producer publishes progress roughly
every 100 ms. Substitute interruptible work for the simulated delay.

```zig
const Job = ui.stream.Worker(u8, 8);

fn report(_: void, sender: *Job.Sender) !void {
    for (0..101) |percent| {
        try sender.send(@intCast(percent));
        if (percent < 100) try sender.sleep(100 * std.time.ns_per_ms);
    }
}

// In main, before ui.run, with model.job declared as *Job
var waker = try ui.Waker.init();
defer waker.deinit();
var job = Job.initWithWaker(&waker);
try job.start({}, report);
defer job.deinit();
model.job = &job;
try ui.run(allocator, &model, .{ .waker = &waker, .max_redraw_fps = 30 });
```

In the model, keep the last progress value of each batch. For logs,
append every value. The same waker must outlive the worker and UI loop.

```zig
pub fn onWake(self: *Model) ui.app.Action {
    var values: [4]u8 = undefined;
    const batch = self.job.drain(&values);
    if (batch.count != 0) self.percent = values[batch.count - 1];
    self.done = batch.done;
    self.failure = batch.failure; // ?anyerror
    return if (batch.count > 0 or batch.done) .redraw else .ignore;
}
```

- Keep `job` at a stable address. The owner thread calls `start`, `drain`,
  `cancel` and `deinit`. Only the callback uses its `Sender`. The callback
  context and queued values are shallow copies. Pointers must outlive their
  use. Never send slices into a reused read buffer.
- `send` waits for space. A successful send transfers the value. On failure
  the producer still owns it. An empty batch can mean “waiting for data”.
  Consume `count` values even when `done` is true. Only then inspect
  `failure`. A failed producer leaves buffered messages intact.
- `cancel()` is idempotent and returns without joining. It closes the queue
  and interrupts `sender.sleep`, blocked sends and `startPipe` waits. Use
  `try sender.check()` inside long computations. Cancellation is cooperative.
  If the callback returns `error.Cancelled`, the final batch reports that
  error. A callback that already succeeded can still report success.
- `deinit()` cancels and joins, including on early exits from `ui.run`.
  Custom blocking I/O needs a timeout or its own interruption mechanism.
  The pipe helper accepts a borrowed pipe read end only. Do not close it
  or read from another thread until after `deinit`.
- Prefer inline records. If messages own allocations, release each value,
  including stale replies. On early exit cancel and drain through completion
  before discarding the queue. Use an allocator suitable for the participating
  threads. The worker never invokes a destructor for a queued value.

## Decode arbitrary byte chunks

`Lines` can be used independently. Keep one decoder per source. Pass each
chunk by pointer until consumed, then reuse its storage. On a clean EOF,
flush the last unterminated line once.

```zig
var decoder = ui.stream.Lines(512){};
var buffer: [8192]u8 = undefined;
while (true) {
    const n = try reader.read(&buffer);
    if (n == 0) break;
    var chunk: []const u8 = buffer[0..n];
    while (decoder.next(&chunk)) |line| try sender.send(line);
}
if (decoder.finish()) |last| try sender.send(last);
```

The decoder handles split UTF-8, LF, CRLF and empty records. A bare CR
remains data. Each malformed byte in the retained output becomes U+FFFD and
sets `repaired`. A scalar that would cross the byte cap is omitted and sets
`truncated`. This boundary can split a multi-scalar grapheme. An unbounded
line takes bounded space and emits only at LF or EOF. `line.text()` borrows
from that line and can include control characters. Never echo raw content
to the terminal.

### Extract the text you display

Use the new [`ui.ansi.plainText`](../src/ansi.zig) in this checkout to
index and display one line without styling. It follows the same rules as
`ui.ansi.drawLine`. It stops at LF, drops bare CR and other controls, and
discards an unfinished control string through the line end. This does
not emulate a terminal that overwrites progress lines on CR.

```zig
var buffer: [512]u8 = undefined;
const plain = ui.ansi.plainText(line.text(), &buffer, 4);
view.appendRecord(plain.text, line.truncated or plain.truncated);
```

The input and destination must be disjoint. The result borrows the buffer.
The third argument sets tab stops in display cells, with zero meaning one.
When space runs out, the helper keeps whole display glyphs and any tab
spaces that fit. Only omitted visible text sets `plain.truncated`. On raw
input the ANSI reader treats standalone C1 bytes as controls and replaces
other malformed UTF-8 with U+FFFD. Stream first runs the UTF-8 decoder above,
so send UTF-8 or seven-bit escape sequences in the pipe.

## Ignore stale replies from a host worker pool

If the host already schedules searches, give the model a
`ui.Mailbox(Reply, 8)`. Increment a `u64` generation on each edit and clear
the previous result. Pass that generation by value with a snapshot of the
query. The host returns `Reply = struct { generation: u64, matches: usize }`.
Request cancellation of obsolete work when possible. A completion may
already be in flight, so compare the generation on the UI thread too.

```zig
var buffer: [4]Reply = undefined;
const batch = self.replies.drain(&buffer);
var action: ui.app.Action = .ignore;
for (buffer[0..batch.count]) |reply| {
    if (reply.generation != self.generation) continue;
    self.matches = reply.matches;
    action = .redraw;
}
return action;
```

Have the owner close the mailbox before joining all producers on shutdown.
Do not reuse a generation while an older request carrying it can still reply.
The headless test in [stream.zig](../examples/stream.zig) delivers stale
results in the same batch and on a later tick, verifying that the current
match count stays on screen without an extra redraw.

Run `zig build test` and `zig build test-apps` for the library and model
tests. After `zig build apps`, use `python3 tests/streaming.py` on Linux or
macOS to exercise a real pipe and pseudo-terminal.
