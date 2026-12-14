# Pick a job from a large queue

Use a virtual list for fixed-height records you can fetch by index. The
sample draws the first page of 100,000 jobs without building 100,000 labels.
The interactive version can also read a finite list from a pipeline.

Try it with Zig 0.14.1 from the repository root.

```sh
zig build jobs -- --snapshot
zig build jobs
```

Press **End** to jump to job `#100000`. **Enter** prints that ID and a
newline after closing the UI. **Esc** or **Ctrl+C** exits silently. Up, Down,
Home, End, Page Up, Page Down, the wheel and left click change the selection.
Clicking never submits a job. The example has no network or execution step.

**Enter requires room for the entire ID.** If you see `↔`, `Grow` or `Resize`,
widen the terminal or move to a job with a shorter ID. Navigation and Esc
still work. At one or two rows the list uses the header space for jobs.
When the ID fits but its `>` marker would clip it, reverse video marks
the selected row, including with `NO_COLOR` set.

## Bring your own records

On Linux and macOS, run this in a foreground terminal. Pick the second row
to get `test.85`. The UI goes to the controlling terminal so the calling
shell can capture just the ID.

```sh
zig build apps
printf 'ci.84\tFetch sources\tready\ntest.85\tTest 日本語\tqueued\n' > jobs.tsv
choice=$(zig-out/bin/jobs --tsv < jobs.tsv)
printf 'Picked %s\n' "$choice"
```

On Windows, open **cmd.exe** in an attached console and run
`zig-out\bin\jobs.exe --tsv < jobs.tsv > selected.txt`. The UI uses the
console while the result goes to the file. For scripts without a terminal,
add `--snapshot` to print an 80 × 12 preview on any platform.

| Field | Accepted values |
| --- | --- |
| ID | 1–64 ASCII bytes, letters, digits or `#._:/-` |
| Name | 1–4,096 bytes of UTF-8 |
| Status | 1–4,096 bytes of UTF-8 |

Separate the three fields with literal tabs, with no header, escaping or
quoting. Use LF or CRLF. The final newline is optional. C0, DEL and C1
controls inside fields are rejected. The input must contain 1–100,000 rows
and fit in 16 MiB. The example reads to EOF and validates the entire file
before opening the UI. Repeated IDs are preserved. Assign unique IDs upstream
if two rows must be distinguishable by the calling process. Long selections
also show their ID in the header when there is room.

A malformed row stops the command before it opens the terminal. All three
examples identify the line and the failing field on stderr. Line numbers
start at 1. For example, `jobs: TSV row 100000: expected ID of 1-64 ASCII letters, digits or #._:/-`
points to the last ID in a full queue. The command leaves stdout empty
and omits field values from the message. Put translated text in the name
or status and use a stable ASCII ID for the calling program.

`--tsv` holds the input and a row index in memory. For a continuous source,
use a [bounded stream](STREAMING.md). For several resizable columns, use
a [table](DATA.md).

## Paint only what fits

In this Zig test a million logical rows cost four calls to `paint` on a
four-line canvas. Scrolling to the end takes another four. No test terminal
or clock is needed.

```zig
const std = @import("std");
const ui = @import("tidal");

fn paint(calls: *usize, row: ui.Canvas, i: usize, selected: bool) void {
    calls.* += 1;
    _ = row.print(0, 0, "{s} {d}", .{ if (selected) ">" else " ", i + 1 }, .{});
}

test "the last page of a million rows" {
    var grid = try ui.Grid.init(std.testing.allocator, 18, 4);
    defer grid.deinit();
    var list = ui.VirtualList.init(1_000_000);
    var calls: usize = 0;
    const canvas = grid.canvas();
    canvas.clear(.{});
    list.draw(canvas, &calls, paint);
    try std.testing.expect(calls == 4);
    try std.testing.expect(list.handle(.{ .key = .{ .code = .end } }));
    canvas.clear(.{});
    list.draw(canvas, &calls, paint);
    try std.testing.expect(calls == 8);
    try std.testing.expect(list.activationIndex().? == 999_999);
    try std.testing.expect(canvas.get(0, 3).cp == '>');
}
```

`draw` passes one clipped row, the absolute zero-based index and selection.
Do expensive lookups outside the paint callback. A remote list can return
a cached label or a placeholder and [wake the UI](WORKERS.md) after a page
arrives. Keep record identity in your data model.

Route input to `handle` while the list has focus. Its return value reports
selection movement. Your app decides when to activate the selection.
Pointer coordinates refer to the last painted frame, even if a navigation
key was queued before the click. After changing the data, call `setLen`
even for a same-size reorder. Select the new index for the previous stable
ID if it still exists, then request a redraw.

Use `selected()` to display a cursor and `activationIndex()` when handling
Enter. A user can type a query, press Down and confirm before the next
frame. If a click lands on a stale row between those keys, activation
waits for the next paint. Draw a zero-height body when hiding the list
so Enter has no target. Check for rejected queries even after the cursor
leaves the field. Require a separate confirmation for irreversible actions.

The same check is `activation_index()` in [Rust](RUST-COMPONENTS.md),
`ActivationIndex()` in [Go](GO-COMPONENTS.md) and `activation_index` in
[Python](../bindings/python/README.md).

## Start with a working app

The [Zig](../examples/jobs.zig), [Rust](../bindings/rust/examples/jobs.rs)
and [Go](../bindings/go/cmd/jobs/main.go) examples share the same snapshot
and pipeline contract. The [starter generator](STARTERS.md) copies a
standalone app and its tests. For Rust and Go first [prepare the static
SDK](INSTALL-NATIVE.md).

```sh
zig build new -- queue-zig --template jobs
python3 tools/new.py rust queue-rust --template jobs
python3 tools/new.py go queue-go --template jobs
```

Run [the consumer tests](../tests/jobs.py) with
`python3 tests/jobs.py --prefix dist/linux-x64` after a release build.
Repeat with `--static` to exercise static linking.
