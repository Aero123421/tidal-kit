---
name: tidal-kit
description: Build, extend or debug terminal applications that use Tidal Kit. Use for Zig screens, pickers, keyboard and mouse input, live updates, headless tests, or apps using Tidal’s Rust, Go or JavaScript bindings. Applies when the user requests Tidal Kit or the target project already depends on it.
license: MIT
---

# Build an app with Tidal Kit

## Find the application and its SDK

1. Identify the requested user action, the data source, how to cancel and what the caller receives. Keep the app’s language, package manager and terminal ownership. For a new Tidal project without a language preference, start with Zig.
2. Inspect the app’s manifest and imports. Follow the actual dependency, such as `.tidal` in `build.zig.zon`, a Rust path dependency, a Go module replacement or the installed `tidal-kit` package. Check the version before editing. These workflows target 2.0.0.
3. Treat the skill directory as documentation. Resolve SDK paths from the app, a supplied directory or the current checkout. For Zig, verify `build.zig.zon`, `src/root.zig` and `starter/main.zig` there. A generated app usually has this SDK in `vendor/tidal`. A Zig-only bundle may omit `docs/` and other bindings. If a required SDK is absent, identify the missing input and request its location. Avoid guessing a registry release.
4. Change application files and tests. Keep the SDK intact unless the user asks to update it. Work locally. Building an app does not authorize installing global tools, sending its data anywhere or publishing packages.

## Zig first

Use Zig 0.14.1 to build the framework from source. If the application already uses Zig 0.17.1, read `bindings/zig17/README.md` in the full SDK and check the adapter’s smaller API and target support before choosing a component. The native adapter provides `App`, `TestScreen`, `Picker`, `TextArea` and `VirtualList`. Use its Compose and Jobs examples with a matching target archive. For a new project using the source framework, set `SDK` to the absolute path of a trusted SDK and `APP` to a **new** absolute directory with an existing parent. From a shell where both are defined, run the following.

```sh
(cd "$SDK" && zig build new -- "$APP") &&
(cd "$APP" && zig build test install)
```

For a responsive filter, detail pane and confirmation dialog, add `--template projects` after `"$APP"` in the generation command. For a multiline draft submitted to stdout, add `--template compose`. For a large fixed-height queue, add `--template jobs`. The Jobs example reads tab-separated records with `--tsv` and returns one ID. The executable name matches the template, defaulting to `counter`. Rename `app_name` in the generated `build.zig` if needed. Edit the generated `main.zig`, including its tests. Run `zig build test install` again in the app. Use `zig build run` only in an interactive terminal. If generation fails, inspect the error and preserve existing files. For an existing project, skip generation and check the module wiring in the SDK’s `starter/build.zig` against the application’s build and test targets.

- Import `const ui = @import("tidal");`. Keep durable state in the model passed by pointer to `ui.run`. Use standalone terminal mode only when the app owns the process and terminal.
- Implement public `event` and `draw` methods using `starter/main.zig` as the signature reference. Return `.ignore` for unused events, `.redraw` for a visible change and `.quit` to leave. Keep the result in the model and print it after the loop restores the terminal.
- Recompute layout from the supplied `ui.Canvas` every draw. Hold canvas views only during that draw. Clear stale content, use cell widths for alignment and check a narrow size. Respect color and reduced-motion settings. Render imported data as text. Never forward raw control sequences or interpret pasted text as commands.
- For a multiline draft use `ui.TextArea.init(allocator, "", 65536)` with `try` and defer `deinit()`. Pass `V.textArea(.body)` to a typed form or follow `examples/compose.zig`. Enter inserts a newline. Choose an explicit submit key and handle only key events as shortcuts. Check that an overflowing paste leaves the previous value intact and that cancel emits no draft.
- For a fixed list, use `ui.Picker.Storage(item_count, query_bytes)`. Keep the storage in place and labels alive and immutable throughout use. Handle rejection, cancellation and no match. Look up the chosen **original** index in the host’s records. Confirm any consequential operation separately.
- For many records, keep stable row IDs in your data source. Paint only the visible rows of `ui.VirtualList`. Hit-test against the last frame that the user saw. Check selection after sorting, filtering or a resize. See `examples/jobs.zig`.
- For searchable actions, use `ui.CommandPalette`. Store the registry, aliases and search storage for the lifetime of the palette. Dispatch only a `.chosen` result. Handle disabled actions and rejected paste. For a finite patch, use `examples/changes.zig` and `src/diff.zig`. Keep the patch and its source bytes alive at a stable address. Use `view.selectedRow()` and `view.selectRow(index)` to save and restore a source row. Use `view.find(query, false)` for the next matching line and `view.clearMatch()` to dismiss the mark. Exercise both 71 and 72 columns.
- For a trusted Git worktree, see `examples/review.zig` and `examples/review/model.zig`. Keep the UI responsive by loading one file at a time on a worker. Handle prompts while loading, including queries containing the quit key. Discard superseded results and join the worker before freeing borrowed paths. Keep review read-only unless a separate action is requested.
- For piped input or output, preserve the app’s existing plain or structured output contract. See `examples/logs.zig` for a noninteractive route. Inspect `examples/gallery.zig` for layout and large lists, `src/picker.zig` for selection, and `src/root.zig` for actual exports.

For a picker, start by testing the mapping between labels and your data. This test can be appended to the counter starter.

```zig
test "filtered choices retain the original index" {
    const labels = [_][]const u8{ "Build", "Review", "Review" };
    var storage: ui.Picker.Storage(labels.len, 64) = undefined;
    var picker = try storage.init(&labels);
    _ = picker.handle(.{ .key = .{ .code = .char, .cp = 'R' } });
    _ = picker.handle(.{ .key = .{ .code = .down } });
    switch (picker.handle(.{ .key = .{ .code = .enter } })) {
        .chosen => |index| try std.testing.expectEqual(2, index),
        else => return error.ExpectedChoice,
    }
    try std.testing.expect(picker.handle(.{ .key = .{ .code = .escape } }) == .cancelled);
}
```

In an app, store the index on `.chosen` and return `.quit`. On `.cancelled` leave the result empty. Request a redraw for `.changed` and `.rejected` so the built-in warning is visible. After a rejected edit, Enter stays blocked until an edit, Ctrl+U, list navigation or reset. If a separate button acts on `picker.selected()`, guard its handler against `picker.rejected` and `picker.paste.active`. Several inputs can arrive before a disabled button redraws. Use `Picker.initLinePrompt` for clipboard lines that can end in CR, LF or CRLF. Store a stable record identifier when the backing data can change. See `examples/choose.zig` for end-to-end I/O.

- For multiple controls, start with `examples/projects.zig` and `docs/COMPONENTS.md`. Use `ui.view.UI` with unique enum IDs. Preserve the same IDs across resizes. Call `screen.invalidate()` before replacing the contents or meaning of a control between draws.
- For a large table, tree or live log, keep application data outside `ui.data` and draw the visible range. Refer to `docs/DATA.md` or `src/data.zig`. Use `ui.stream.Worker` for a cancellable producer and `ui.stream.Lines` for chunks that can split UTF-8, as in `examples/stream.zig`.
- For shell selection in a Linux or macOS foreground process, set `.terminal = .{ .controlling_tty = true, .inline_rows = 6 }` to reserve the UI on the terminal while keeping stdout clean. Disable mouse in inline mode. Preserve the plain path for CI and detached sessions. Never turn a missing terminal into implicit agreement.

## Design for the task and the terminal

- Start with the action people take most often. Give that pane the space. Prefer real counts, status and input to decorative statistics. At small sizes hide secondary panels before clipping labels. Test a narrow size, the exact layout boundary and a wide size.
- For a dark palette start with `ui.widgets.Theme.dusk`. Pair colors with text and shapes. Check foreground and background pairs using `ui.testing.contrastRatio` in `.rgb` and `.indexed` modes. With `.mono` the terminal chooses colors, so inspect the text and attributes directly. Avoid animating idle views.
- Draw two magnitudes per item with `ui.charts.divergingBars` and `.monochrome = frame.mode == .mono`. Save the returned `Plot` only until the next layout. `plot.at(mouse.x, mouse.y)` returns a half-open source range. Keep selection by source index when columns regroup. See `examples/review/map.zig`.
- For inline edits and clickable hunk counts, create a view with `try patch.splitView()`, choose `.layout`, draw with `ui.diff.Theme.dusk` and use `view.selectAt` on a mouse press. Hit tests use absolute grid coordinates. Rust and Go have `draw_dusk` / `DrawDusk` and `select_at` / `SelectAt`. Use `ui.widgets.pathLabel` to retain the useful end of long paths.
- For interactive graphics, see `examples/demo.zig`. The wave probe, trefoil and editable cell map use terminal glyphs. Honor `frame.reduced_motion` and keep redraws under input control when paused. Confirm actual screenshots with `--svg` when the app provides it.

## Verify behavior without a terminal

Test the same model that the application runs. This test can be appended to the unmodified Zig starter. Replace the assertions with the user’s acceptance criteria as the model changes.

```zig
test "counter accepts input in a narrow viewport" {
    var model = Counter{};
    var screen = try ui.testing.init(std.testing.allocator, &model, 50, 9, .{});
    defer screen.deinit();
    _ = screen.step(0);
    try screen.resize(8, 3);
    _ = screen.step(0);
    _ = screen.press(.enter);
    _ = screen.step(0);
    try screen.resize(50, 9);
    _ = screen.step(0);
    try std.testing.expect(model.count == 1);
    try screen.expectContains("カウント   1");
    try std.testing.expect(screen.step(1000) == null);
}
```

In `src/testing.zig`, `step(ms)` advances a manual clock. A null result means no draw. A result with `.bytes == 0` means drawing produced no terminal traffic. Check both content and traffic. Establish the initial frame with `_ = screen.step(0);`. Use `feed(bytes)` to test split UTF-8 or escape sequences and `timeout()` for a lone Esc. Use `paste` for bracketed input and `click(x, y)` for a visible target. Call `step` after input and before activating a newly opened dialog. Inspect `textCursor()` for editors, `stepTo(ms, writer)` for real ANSI bytes and `writeSvg` for a visual artifact. Include cancellation, empty data and an error path relevant to the app. Headless tests cannot prove terminal restoration or physical display behavior.

## Keep updates bounded

Use `tickIntervalMs` with `onTick` for periodic data. Expect a tick before the initial draw when enabled. Return `null` from the interval method when done. Keep blocking work off the UI thread. When the next update has no predictable time, use `ui.Waker` and `onWake` as in `examples/worker.zig`. Wake notifications coalesce. Store data separately and schedule another wake if a bounded drain leaves items queued. For `ui.stream.Worker` consider `initWithWaker`. Exercise the callback with `screen.wake()`. Test completion when focus is lost.

- Let workers send values through a bounded `ui.Mailbox`. Only the UI thread updates the model and draws. Limit messages drained per tick and redraw only when necessary.
- Define ownership for each message. Copying a slice leaves its backing memory shared. Handle full or closed queues, propagate failures and discard stale results after a query changes.
- Give blocking operations a cancellation or timeout path. Stop work, close the mailbox to wake blocked senders, join workers and free any queued payloads before releasing shared storage.

## Use the host language

For a full SDK on Linux x64, see `docs/INSTALL-NATIVE.md`. Use one version for headers, bindings and the target archive. With a source checkout, run `zig build native-static -Doptimize=ReleaseSafe` from the SDK root. A matching packaged archive can skip that build. The paths below assume sibling app and `sdk` directories. Adapt them to the actual layout.

- If the app has a standalone Rust or Go dependency from a release tarball or `--library`, follow that directory's README. These packages select static linking automatically. Keep Rust's `tidal-target.txt` or Go's `link.go` with the header and archive. Run `cargo test --offline` or `go test ./...` from the app root. A direct dependency on the full SDK has different defaults.
- From a full SDK with Python 3.9+, generate an offline Rust or Go app with `python3 tools/new.py rust my-app --template projects` or `python3 tools/new.py go my-app --template compose`. Either language accepts `counter`, `projects`, `compose` and `jobs`. For setup errors run `python3 tools/doctor.py rust` or `python3 tools/doctor.py go` in the full SDK. Use the generated README commands, keep `sdk/` intact and run the included headless tests.
- For an existing CLI that needs a portable dependency, use `python3 ../sdk/tools/new.py rust third_party/tidal --library` or the corresponding `go` command from the app root with an existing `third_party` parent. Read the generated README and point the manifest at that directory. Include the archive, header and notices. For the direct SDK paths below, keep the full SDK available at build time.
- For **Rust**, under `[dependencies]` use `tidal-kit = { path = "../sdk/bindings/rust", features = ["static"] }`. See `bindings/rust/examples/pick.rs` for `tidal_kit::pick(&labels)?` returning an optional index. For an interactive model see `counter.rs` in that directory. Test drawing with `Tidal::new` and `snapshot()?`. Run `cargo test --offline` and `cargo build --offline` when dependencies are local.
- For **Go**, use cgo and a C compiler. In `go.mod`, require `github.com/Aero123421/tidal-kit/bindings/go/v2 v2.0.0` and add `replace github.com/Aero123421/tidal-kit/bindings/go/v2 => ../sdk/bindings/go`. Follow `bindings/go/cmd/pick/main.go` for `i, ok, err := tidal.Pick(labels)`. Check the error, then handle cancellation before indexing. For an app see `bindings/go/cmd/counter/main.go`. Test with `tidal.New`, defer `Close()` on success and inspect `Snapshot()`. Run `CGO_ENABLED=1 go test -tags tidal_static ./...` and use the same tag for builds.
- With **Node.js 20+** and the JS package already available, import `TestScreen` from `tidal-kit/testing`. Pass the app’s `draw` and `onEvent` to `await TestScreen.create(options)`. Call `screen.press("enter")` and inspect `await screen.render()` for `text` and `ansi.length`. Time deltas here are **seconds**. Always `await screen.close()` in `finally`. Check the package’s `testing.d.ts` and `index.d.ts` for exact types.

For multiline messages with undo, follow `bindings/rust/examples/compose.rs` or `bindings/go/cmd/compose/main.go`. Pass `--snapshot` to verify a sample frame offline. Replay app input with `TestScreen` as shown in `docs/TEST-SCREEN.md`. For embedded selection and details see `bindings/rust/examples/projects.rs` and `bindings/go/cmd/projects/main.go`. For command substitution on Linux or macOS, use `pick_with_options` or `PickWithOptions` with `controlling_tty` or `ControllingTTY` enabled. The `choose` examples validate piped input and print a single line only after a successful selection. If an extracted Go app cannot obtain VCS metadata, use `go build -buildvcs=false` with the same tags.

When testing a native app, follow `docs/TEST-SCREEN.md`. Rust `TestScreen::new(&mut app, width, height, options)?` and Go `tidal.NewTestScreen(app, width, height, options)` run the actual callbacks without a terminal. Supply durations, feed real input bytes, call `timeout` or `Timeout` for a lone Esc, then check idle vs empty output. Close the Go screen. For a focused widget in an existing app, construct a `Picker` once, forward its events, and update its hit area on each draw. See `docs/RUST-COMPONENTS.md` and `docs/GO-COMPONENTS.md` in a full SDK.

For worker updates use Rust `Waker` with `run_with_waker` and `App::wake`, or Go `Options.Wake` and `RunContext`. Cancellation is cooperative. See the host’s worker example. For palette and diff integration start with `tests/review_widgets` in a full SDK. Rust `DiffView::find` and Go `DiffView.Find` take a query and a backwards flag. The wrappers use zero-based source rows. Test the matching side of a replacement across resize. Use `docs/AGENT-UI.md` for streamed Node sessions, local screenshots, cancellation and explicit notes.

In native app callbacks return errors through the binding. Let the runtime present and restore the terminal. Avoid exiting the process inside a callback. Separate terminal-only picker checks from headless tests.

## Example requests

- “Build a Zig log selector that returns the original file number.” Test filtering duplicate labels, narrowing the screen, cancellation and redirected output.
- “Add a target picker to my existing Go command.” Preserve its noninteractive flags. Test the selected record and cancellation independently of the terminal.
- “Review a streamed patch in my Rust app.” Bound the incoming patch, render a preview and retain the selected source row when changing layouts. Keep command selection distinct from applying an edit.
- “My dashboard keeps repainting.” Reproduce with a fixed clock and sample data. Check idle draw count and output bytes after an unchanged frame.

Finish by reporting how to run the app, the checks actually run, and what still needs a real terminal or a different host.
