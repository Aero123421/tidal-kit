---
name: tidal-kit
description: Build, integrate, debug and test Tidal Kit command-line tools and terminal applications in Zig, Rust, Go, C, Python, JavaScript or TypeScript. Use for projects that depend on Tidal Kit or explicitly request it, including pipelines, interactive editors, image panes, browser previews and input or layout regressions.
license: MIT
---

# Build an app with Tidal Kit

## Locate the app and the matching SDK

1. Identify the action, data source, cancel behavior and what the caller receives. Check the app's existing tests and an example invocation. Keep its language, package manager and terminal ownership. For a new app with no stated language preference, start with Zig.
2. Follow the manifest or imports to the actual dependency. Look for `.tidal` in `build.zig.zon`, a Cargo path, a Go replacement, `sdk/include/tidal.h`, the `tidal` Python package or `tidal-kit` in `package.json`. Start from the installed version. The sections marked “current checkout” use APIs added after 2.0.0. Check for each API in the local binding before using it. Use the headers, runtime and bindings from the same build. ABI 1 alone does not guarantee that a particular function exists.
3. The skill folder contains guidance. Resolve SDK paths from the app or a supplied checkout. A generated Zig app uses `vendor/tidal`. The Zig source bundle includes `src/` and Zig examples. The full SDK also has `docs/README.md`, binding guides and `tests/`. With Node.js 20+ at its root, try `node tools/help.mjs --json go TextArea` for paths and line numbers or `--print` for the matching section. Read the referenced implementation before relying on a signature.
4. Work on the app and its tests. Keep the dependency intact unless the task includes an SDK change. Use local fixtures. If the SDK is missing, identify what is needed and ask for its location. Check publication status before suggesting registry installation.

### Preview a generated starter (current checkout)

The published v2.0.0 ZIP predates the project launcher. From the checkout root use `./tidal` (`python tidal` on Windows). See `docs/PROJECT-CLI.md`. With Python 3.9+, Node.js 20+ and npm, try `./tidal new js viewer` in a fresh destination and `./tidal test viewer`. Only run trusted projects, including previews.

For an existing project, `./tidal vendor LANG PROJECT` copies the dependency and prints setup steps without changing manifests. With current multi-target SDK files use `--portable` for Rust and Go. For a generated starter, run `./tidal build APP` or `./tidal package APP --json` with a fresh destination. Check the file list and notices in the result, use `./tidal verify FILE`, then compare a relocated preview to the original. Use `--include` only for intended project files. See `docs/DISTRIBUTION.md` for runtime and target limits.

Run `./tidal inspect viewer --size 44 8 -- README.md`. At 45 columns the viewer doubles its bytes per row. Use `--check FILE` for reviewed text fixtures, `--stdin-file FILE` for a regular input file and `--` before app arguments. In a terminal `./tidal dev viewer --fit -- README.md` starts a fresh preview after each save. Test selection, capture and cursor across resizes in one test screen.

## Decide where input and output belong

| Task | Pattern | Working example in the SDK |
| --- | --- | --- |
| Show progress without reading keys | Check stderr independently of stdin. Reserve the wrap column. Use live output only on a suitable terminal. Write the final line on redirected output. | `examples/meter.zig` and `docs/LIVE.md` |
| Pick records from a pipe | Read bounded records from stdin. Use a controlling terminal for the UI. After restoration write only the selected original records to stdout. | `examples/choose.zig` and `docs/CHOOSE.md` |
| Keep command history visible | On a foreground Linux or macOS terminal, reserve a few inline rows and disable mouse reporting. Plan for narrow windows. | `docs/TERMINAL.md` |
| Own the full window | Use the host runner. Return from callbacks to let it restore the screen. Keep errors and results until it returns. | `examples/projects.zig` and `docs/STARTERS.md` |
| Embed in a long-lived process | Leave signal policy with the host. Use a pull session or host callbacks. Give blocking work a cancellation path. | `docs/WORKERS.md` and the host binding guide |

Preserve existing flags, redirected output and exit codes. Check absence of a terminal, cancellation, EOF and a closed downstream pipe. Missing input never grants approval. Render external records as data. Keep raw output bytes separate from display text. Treat paste as a single edit and dispatch shortcuts only on key events.

For actions that save, submit or start work, see `docs/TERMINAL.md`. Enable focused input where available. Forward focus changes and cancel pending input on blur. In a test screen split the paste opener after `\x1b[200`, send focus-out and focus-in, then feed `~old\x1b[201~\r\n`. Verify that it neither edits nor submits. Send Enter in a separate read and check the intended action.

For colored logs see `docs/LOGS.md`. In the current checkout, prepare an indexed line once per text revision for repeated horizontal scrolling. In Zig keep the source bytes alive and immutable until deinit. Test a query crossing a color change and a wide character. Keep the original record for export.

## Start or extend a Zig app

Use Zig 0.14.1 for the source framework. For Zig 0.17.1, check `bindings/zig17/README.md` in the full SDK for the native adapter's API and supported targets. In an existing Zig app check how `starter/build.zig` registers the module with both build and test targets.

For a new app set `SDK` to an absolute path containing `src/root.zig` and `starter/main.zig`. Set `APP` to a new absolute directory under an existing parent. Run these commands from a POSIX shell.

```sh
(cd "$SDK" && zig build new -- "$APP") &&
(cd "$APP" && zig build test install)
```

The default is `counter`. After `"$APP"` in the generator command you can add `--template projects` for search and confirmation, `--template compose` for drafts or `--template jobs` for virtual rows. Edit `main.zig` and its tests. Build again, then run `zig build run` in an interactive terminal. Preserve existing files on generator failure.

- Import `const ui = @import("tidal");`. Pass durable model state by pointer to `ui.run`. Reserve `.terminal.standalone` for an app that owns the process and terminal. Match the public `event` and `draw` signatures in `starter/main.zig`. Return `.ignore`, `.redraw` or `.quit`. Keep rendering separate from committing an action.
- For a fixed picker keep `ui.Picker.Storage` in place and labels alive and immutable. For clipboard lines ending in CR, LF or CRLF, see `Picker.initLinePrompt`. On `.chosen` map the original index to a stable ID before returning. Index zero is valid. Leave the result empty on `.cancelled`. Redraw after `.changed` and `.rejected`. In 2.0.0 check `picker.rejected` and `picker.paste.active` even before a separate button redraws. For newer checkouts see the action checks below.
- For multiline input try `var body = try ui.TextArea.init(allocator, "", 65536);` and `defer body.deinit();`. Use `V.textArea(.body)` in a typed form or follow `examples/compose.zig`. Keep Enter for line breaks and choose an explicit submit key. Check overlong paste, undo, cursor visibility and an edit that wraps at a wide character.
- For large datasets keep rows and stable IDs in the app. Paint the visible range of `ui.VirtualList`. Reconcile identity after filtering and sorting. For streaming input see `examples/stream.zig`. For a patch see `examples/changes.zig`. Keep the patch and source bytes at stable addresses, preserve `selectedRow()` across layout changes and test 71 and 72 columns.

Append this test to the counter starter to check a common failure in selection.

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

## Check the action at the time of input

These checks use the current checkout. Look up the host spelling in the indicated guide. A paste, two keystrokes and a click can arrive before the next draw. Check the model again in the action handler, even when a button still looks enabled.

| Action | What to check | Regression to exercise |
| --- | --- | --- |
| Accept a picker | See `docs/CHOOSE.md`. Use `picker.confirmation()` in Zig for eligibility and the reason. Route Enter through the picker. A multi-picker can return checked rows hidden by the filter. | Show one row, move to another with the same label and press Enter before repaint. Confirm the stable ID after repaint. |
| Send a draft | See `docs/TEXTAREA.md`. Use `draft.submission()` in Zig. An empty string is valid. A blocked result keeps the editor open. Require an explicit choice to keep previous text after a rejected edit. | Paste more than the byte limit and send in the same input batch. Check that stdout remains empty. |
| Move focus during validation | In Zig, call `view.focusForEvent(ev, id)` in direct response to the user's key or click. Use `view.focus(id)` for background changes. See `docs/TEST-SCREEN.md`. | Split the paste opener after Tab, repaint and complete the paste. Then replace the field mid-paste and check that a trailing Enter cannot submit its replacement. |
| Export a table row | See `docs/DATA-GRID.md` and `examples/sheet_view.zig`. Call `setRows` after reordering, even if the count stays the same. Resolve the intended ID and check `grid.cursorBounds()` in Zig. If absent, repaint and require a new Enter. | Move to an offscreen cell, press Enter immediately, then resize and retry. Replace the records and interrupt a paint. No stale row may be exported. |

## Design the screen around the action

- In the current checkout, start with the language table in `docs/DESIGN.md`. Share a design system across controls and custom painters. In Zig, pass one `ui.design.System` to `ui.view.UI` and the `ui.workspace` functions. Patch a named part, keep selection visible when focus moves and use the same measured bounds for drawing and hit testing.
- In the current checkout, use one set of commands per screen or dialog for the footer, Help and key lookup. See `docs/SHORTCUTS.md` and `docs/HINT_BARS.md`. Offer typing to the focused editor first. Keep F1 for Help when `?` is text. Cancel pending presses on a scope change. Press Quit, open Help and release over Close. Neither action should fire.
- The 2.0.0 archives have only one-row hints. Check the installed API before using `trailing` to align Help or `reserve` for changing labels. Make only unambiguous commands clickable. Fire only on a matching release within the painted target. Verify translated labels in the cell fallback.
- Give the main task the largest pane. Use real records and clear labels. Keep units, error locations and recovery actions visible. Drop secondary controls before truncating the primary action. Test both sides of each layout breakpoint and a resize back to the original size.
- Keep numbers and key names whole. Measure each translated label in cells. A cropped `10` can look like `1`. In the current checkout, see `starter/main.zig` for a test that increments 9 at one column, shows an ellipsis, then restores 10 at two columns.
- Recompute rectangles on each draw. Use local Canvas coordinates for painting and absolute bounds for routing. Clip at pane boundaries. Measure terminal cells, including wide characters. Use `ui.layout.arrange` to prioritize panes. In the current checkout wrap whole controls with `V.flow` and reserve the resulting height before laying out the list. See `docs/FLOW.md` and `examples/scroll_form.zig`.
- Assign stable IDs in `ui.view.UI` or `ui.scene.Scene`. Route input against the last drawn targets. Invalidate old targets when their meaning changes. Cancel capture when a dialog opens or a drag becomes invalid. Verify press inside, release outside, resize mid-press, focus loss and two events arriving before the next draw.
- For custom themes, sample a final cell on both the selected and ordinary row. In this checkout `docs/LAYOUT-INSPECTION.md` shows how to read the RGB and xterm ratios and how to assert them with `ui.testing.contrastRatio`. Check after applying translucent layers.
- Pair color with a word, symbol or position. Test monochrome, indexed color, reduced motion and keyboard-only use. Set the text cursor for IME input. Use `docs/ACCESSIBILITY.md` and `docs/IME.md`. Avoid timers for static views. Request frames only while an animation is active.
- Keep labels, controls and editable text in cells. For graphics, measure the destination before allocating a raster. Map input through the pane's actual fit and crop. Redraw cached layers after data, size or theme changes. Keep a useful cell fallback. See `examples/inspect_view.zig` for zoom, `examples/plot_paint.zig` for axes and `docs/PANES.md` for the lifetime of image buffers. Opt into SIXEL only with the right cell dimensions.

### When a dialog opens another dialog

In the current checkout, see `docs/DIALOGS.md` and `docs/PREFERENCES.md`. Use a stable nonzero ID for each layer. Send input only to the top one. Restore focus to its opener on close. Try `examples/preferences.zig` with a piped profile. At 24×6, open Review, move to Print, then open Help. Shrink to 23×5, press Enter and restore the window. Help must remain open and stdout must stay empty. Close Help and check that Print is still selected.

## Choose the host integration

Use `docs/STARTERS.md` for tested commands in the full SDK. For a source checkout, use `zig build native-static -Doptimize=ReleaseSafe` for Rust, Go or C, and `zig build native pixels -Doptimize=ReleaseSafe` for Python. Add `--prefix zig-out` to `tools/doctor.py` and `tools/new.py` commands to select a fresh local build. For generated apps keep the local SDK and follow the generated README. A standalone dependency may have a different directory layout.

- **Rust 1.74+**. Try `python3 tools/new.py rust my-app --template projects`. Use the static feature with the SDK archive. See `bindings/rust/examples/compose.rs` for editing. For a standalone CLI see `run_standalone`. Drive the real callbacks via `TestScreen::new`, then `step(Duration::ZERO)`. Check cancellation before indexing. Run `cargo test --offline` when dependencies are local.
- **Go 1.20+**. Use cgo and a C compiler. Try `python3 tools/new.py go my-app --template jobs`. For an existing dependency use `CGO_ENABLED=1 go test -tags tidal_static ./...` with the static archive. Follow the generated project's own tags. Close successful handles. Use `RunContext` for host cancellation and `RunCLI` for a standalone command. Check `err` and `ok` before using a picked index. Drive `NewTestScreen` with `Step(0)`.
- **C11**. Try `python3 tools/new.py c my-app --template queue`. Compile `test_queue.c` on its own. It includes `queue.c` and exercises the app callbacks without a terminal. Use `tidal_key_event` or `tidal_mouse_event` to keep typed fields and packed words in sync. Keep the drawing surface alive between events. `include/tidal_app.h` owns the loop in `tidal_run`. Return errors to the runner. Pair each create and destroy operation. Obey byte capacities and the lifetime of borrowed pointers in `include/tidal.h`.
- **Python 3.9+**. Try `python3 tools/new.py python my-app --template snippets`. Use context managers for native handles. Check `pick` or `pick_many` with `is not None`. Reserve `handle_signals="cli"` for a main-thread command. For asyncio follow `bindings/python/async_dashboard.py`. `TestScreen` draws on construction and dispatches synchronously. `render()` commits the pending diff.
- **JavaScript and TypeScript**. With Node.js 20+ try `node bindings/js/cli.js init my-app`. Add `--typescript` for the typed color picker and check its compiler requirements. Import `TestScreen` from `tidal-kit/testing`. Call `await screen.render()` before the first key or click and after changing the viewport. Time deltas are in seconds. Use `await screen.close()` in `finally`. For a browser use the canvas entry point. Keep the Node terminal runner out of browser startup. Dispose adapter roots when the host unmounts.

Keep updates bounded. Use `ui.Mailbox` with a waker in Zig, `Waker` with `run_with_waker` in Rust or `Options.Wake` with `RunContext` in Go. Only the UI thread draws. Limit work per wake, account for full queues and discard stale results. Copying a slice leaves shared storage. Give each message an owner. Cancel, unblock, join and free queued values before releasing the context.

## Verify the behavior

Drive the same model the app runs. This second test fits the default Zig starter.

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

- In Zig `step(ms)` advances a manual clock. A null result means no draw. A frame with `.bytes == 0` drew without terminal traffic. Test both. In all languages check the selected ID, visible text and cursor. A text snapshot can miss a caret or style change.
- Use `docs/TEST-SCREEN.md` for host examples. Split a key sequence across reads. Deliver a lone Esc via the parser timeout. Paste multilingual text, submit and cancel. Verify narrow and wide layouts with the same data. Compare output bytes when the caller depends on exact formatting.
- For shell integration run in an isolated pseudo-terminal. Check stdout, stderr, exit status and terminal restoration on success, Escape and Ctrl+C. Test image fallback and any promised real terminal protocols separately. Describe the actual host and any remaining platform checks.
- Report the changed behavior, the command to run the app, the tests performed and known limits. Leave installation, publishing and external communication within the scope the user authorized.
