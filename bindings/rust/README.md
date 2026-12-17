# Tidal Kit for Rust

Build an interactive terminal app with the `App` trait, or add a searchable [`pick` prompt](#add-tidal-to-an-existing-cli) to a CLI. The `tidal-kit` crate uses the standard library and the matching Tidal native runtime.

The Rust crate in [Tidal Kit 2.1.0](https://github.com/Aero123421/tidal-kit/releases/tag/v2.1.0) needs Rust 1.74+, Cargo and a native linker. The full SDK ZIP includes prebuilt static libraries for Linux x86-64, Linux ARM64, macOS 13+ on ARM64 and Windows x64 MSVC. For a source checkout, run `zig build native-static -Doptimize=ReleaseSafe` with Zig 0.14.1 at the repository root first. Linux ARM64, macOS ARM64 and Windows builds are previews.

[Use the standalone Rust tarball](#add-tidal-to-an-existing-cli) · [Start a new app](#start-a-new-app) · [Find a task](#rust-task-guide) · [Registry installation after publication](../../docs/REGISTRY-NATIVE.md)

## Try a screen without opening a terminal

Start in the crate directory, `bindings/rust` in the full SDK. Unset `TIDAL_LIB_DIR` if it points to an older SDK. If you copied `bindings/rust` out of the SDK by hand, set `TIDAL_LIB_DIR` to the absolute directory containing the matching target’s `libtidal_static.a` or `tidal_static.lib` from the same SDK version.

```sh
cargo run --offline --features static --example projects -- --snapshot
cargo test --offline --features static
cargo run --offline --features static --example projects
```

The first command renders [Projects](examples/projects.rs) to an 80 × 12 grid using the same `App::draw` as the interactive app. Run the last command in a terminal. Type to filter the list and use ↑/↓ to update the Markdown preview. Enter prints the selected label after `run_standalone` restores the terminal. Esc exits without printing.

To capture a selection in a POSIX shell, run `project=$(cargo run --quiet --offline --features static --example projects)`. Projects and [Pick](examples/pick.rs) use the controlling terminal when stdin or stdout is redirected. The result is one label on stdout, or no output on cancellation. Both still need a foreground terminal or attached Windows console. Use `--snapshot` with Projects in headless builds.

On a single row the picker shares space between the query and the selected label. Enter waits until the current result is visible. Widen the terminal if the label cannot fit.

When **Review** is visible, click it or press Tab then Enter. In the dialog, Tab switches between **Print** and **Cancel**. Esc returns focus to Review if it still fits. Try resizing the window with the dialog open. Run `cargo test --offline --features static --example projects` to check these interactions without a terminal.

If the focused **Review** button no longer fits, Enter and Space pause until you choose another target. Press Tab to focus the filter, or enlarge the window to restore Review. When the filter already has focus, Enter still prints the visible selection.

### Windows x64 preview

Use the `x86_64-pc-windows-msvc` Rust toolchain with Visual Studio C++ Build Tools and the Windows SDK. Open PowerShell in `bindings/rust` and use the commands above. The full SDK supplies `dist/windows-x64/lib/tidal_static.lib` with separate core and pixel objects. The `static` feature embeds the Tidal code so you can run without Tidal DLLs. Windows system and C runtime dependencies still apply.

To exercise both libraries, run `cargo test --locked --offline --features static,pixels --all-targets`. The preview has been cross-built with Rust 1.74. Tests under Wine cover headless rendering and selected console interactions. The [Windows Server 2025 job](https://github.com/Aero123421/tidal-kit/actions/runs/49320317437/job/151761530516) linked the static and shared builds with MSVC and tested the standalone starter. Desktop terminal and IME behavior still need manual checks.

To pipe input and capture the selected value in PowerShell, run these commands in an attached console. Press Down and Enter to select `beta`.

```powershell
$choice = 'alpha', 'beta' | cargo run --quiet --locked --offline --features static --example choose
$choice
```

[Choose](examples/choose.rs) uses `TerminalOptions { controlling_tty: true, inline_rows: 0 }` on Windows. The UI uses the attached console while stdin and stdout carry application data. Interactive inline mode is available on Linux and macOS only.

## Rust task guide

| Task | In the v2.1.0 SDK |
| --- | --- |
| Add a prompt | [Connect Cargo and pick one label](#add-tidal-to-an-existing-cli) or [check multiple rows](#choose-multiple-rows). |
| Fit the screen | [Arrange panes](#keep-the-editor-visible-on-narrow-screens), [clip a custom row](#clip-a-custom-row-to-its-pane) and [choose theme colors](#build-a-theme-from-your-colors). |
| Show keys and open a dialog | [Fit shortcut labels](#fit-shortcuts-to-a-footer) and [route focus with `FocusRouter::sync`](#route-input-to-multiple-controls). |
| Edit text | [Lay out a `Field`](#align-labelled-inputs), [filter a list](#filter-a-growing-list) or [paste into a draft](#paste-clipboard-bytes-into-a-draft). |
| Show data | [Navigate a table](#navigate-a-data-grid) or [draw an image](#draw-images-in-a-terminal). |
| Test without a terminal | [Replay a resize](#test-a-resize) or [save a frame as SVG](#save-a-screen-as-svg). |
| Run a CLI | [Wake the UI from a worker thread](#wake-an-idle-screen-from-a-worker) and [restore the terminal on exit](#recover-the-terminal-in-a-foreground-cli). |

**New in 2.1.0.** Build the crate and native library together for the [responsive build queue](#keep-retry-and-quit-visible-on-a-small-screen), [shortcut guide](#show-shortcuts-omitted-from-the-footer), [picker confirmation](#check-what-enter-would-accept), [styled pickers](#style-an-embedded-picker), [nested dialogs](#open-help-over-review), [guarded draft submission](#submit-a-draft) or [focus-aware input](#ignore-input-while-the-terminal-is-unfocused).

## Start a new app

For a static build, start at the full SDK root with Python 3.9+ and choose a fresh directory. In a checkout with both `dist/` and a fresh local build, append `--prefix zig-out` to both Python commands to [use the local build](#choose-the-target-library).

```sh
unset TIDAL_LIB_DIR
python3 tools/doctor.py rust --template projects
python3 tools/new.py rust my-rust-app --template projects
cd my-rust-app
cargo test --offline
cargo run --offline -- --snapshot
```

The generated app already enables the `static` feature in its manifest. Edit `src/main.rs` and run `cargo run --offline` to interact. Keep the generated `sdk/` directory with the app, including its target archive and notices.

Inside a parent Cargo workspace, see [how to keep the starter independent](../../docs/STARTERS.md#try-a-starter-inside-a-parent-workspace). This checkout adds `[workspace]` to the app. The v2.0.0 starter omits it.

| Template | Try it |
| --- | --- |
| [counter](examples/counter.rs) (default) | Press Enter or click to count. Esc quits. |
| [projects](examples/projects.rs) | Filter a list, review a choice and print the selected label. |
| [jobs](examples/jobs.rs) | Browse 100,000 rows or pipe three tab-separated fields per line with `--tsv`. |
| [compose](examples/compose.rs) | Edit a multiline draft and press Ctrl+S to write it to stdout. |

All four templates accept `--snapshot`. The counter prints a 33 × 2 preview without opening a terminal. For the complete setup and platform notes, see `docs/INSTALL-NATIVE.md` in the full SDK.

In a generated Compose app, compare `cargo run --offline -- --wrap=word --snapshot` with `cargo run --offline -- --wrap=glyph --snapshot`. Word wrapping keeps “terminal” together. Glyph wrapping splits it across rows. Try `--wrap=prose` for mixed East Asian and Latin text. Omit `--snapshot` to edit a blank draft. All modes preserve the line breaks you enter. Without `--wrap`, long lines scroll horizontally.

With stdin or stdout redirected, interactive Compose uses the controlling terminal or attached console. Ctrl+S restores the terminal, writes the draft to stdout without adding a newline and flushes it. Check the exit status for write failures. Esc writes nothing.

## Save a screen as SVG

`Tidal::snapshot_svg` and `TestScreen::snapshot_svg` return an owned UTF-8 string in the current color mode. Call `step` first on a test screen to include pending changes.

```rust
use tidal_kit::{SvgOptions, Tidal};

fn save_preview(ui: &Tidal) -> Result<(), Box<dyn std::error::Error>> {
    let svg = ui.snapshot_svg(SvgOptions { vector_dots: true })?;
    std::fs::write("preview.svg", svg)?;
    Ok(())
}
```

Each cell occupies 10 × 20 SVG units. The viewer supplies text fonts. `vector_dots` draws Braille dots as circles for charts. Use `SvgOptions::default()` to keep the glyphs. The matching native SDK limits each SVG to 64 MiB.

## Show progress without reading input

Use `present_live` in a CLI that already owns its output stream. This example writes to stderr, leaving stdout available for data. In a generated app, save it as `examples/progress.rs` and run `cargo run --offline --quiet --example progress`. With stderr redirected, only `Linked API` and `Build 2/2` appear, each on its own line.

```rust
use std::io;
use tidal_kit::{Live, LiveMode, LiveStream, Mode, Style, Tidal};

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let mut out = io::stderr().lock();
    let mode = match LiveStream::Stderr.size() {
        Some((cols, rows)) if cols >= 12 && rows >= 1 => LiveMode::Tty,
        _ => LiveMode::Plain,
    };
    let mut ui = Tidal::new(12, 1)?;
    ui.set_mode(Mode::detect())?;
    ui.text(0, 0, "Build 1/2", Style::default())?;
    ui.present_live(&mut out, Live::Update, mode)?;
    ui.present_live(&mut out, Live::Log("Linked API"), mode)?;
    ui.text(0, 0, "Build 2/2", Style::default())?;
    ui.present_live(&mut out, Live::Finish, mode)?;
    Ok(())
}
```

Use the matching native SDK. `LiveStream::Stderr.size()` works with piped stdin and stdout. It already reserves one column for wrapping, so this grid needs a terminal at least 13 columns wide. For long tasks, recheck before each refresh. Use plain output if the grid no longer fits or the query returns `None`, including `TERM=dumb` and Windows consoles without VT processing.

Start on a fresh line and reserve the display below it. Send messages with `Live::Log` so they appear above the status. Use `Live::Clear` to erase the block before switching modes or `Live::Finish` to keep it. For a custom sink, `render_live` returns borrowed bytes. Flush buffered writers yourself.

## Drive the terminal from your own loop

Try the [file size monitor](examples/session.rs) in the full SDK with `cargo run --offline --features static --example session -- README.md`. Append to the watched file from another shell. The monitor polls until its next metadata check, redraws only on changes or terminal updates, and uses `?` for both filesystem and drawing errors. Press q or Esc to close.

- `Session::open(options)?` owns the terminal on the calling thread. Use `SessionOptions { options, waker: Some(signal.clone()), ..Default::default() }.open()?` to receive `SessionStep::Wake` after a worker publishes data. Drain the queue on each wake. For a cancelable prompt use a dedicated signal with `pick_with_waker(&labels, terminal, &signal)?`.
- Use `session.wait()?` to block or `session.poll(timeout)?` to limit the input wait. `Duration::ZERO` checks immediately. On `Idle`, return to the host and avoid spinning. Process host deadlines even on busy turns. After state changes call `session.request_redraw()`.
- To let a worker or supervisor shut down the session, call `let stop = session.stop_handle();` before starting the loop and move `stop` into the worker. The handle is cheap to clone. `stop.request_stop()` returns true only on the first request while live. Later requests are harmless even after a new session opens. A configured waker shortens idle waits. Otherwise the loop caps each idle input wait at 200 ms. Keep driving the session through `Done` or close it on the owner thread.
- On `Draw`, take `let mut frame = session.frame()?`, paint through `frame.ui()` and call `frame.present()?`. The surface already matches the terminal and supports images and motion. Do not resize or replace it. Dropping a frame early closes the session. Skipping the draw or forgetting the guard closes it on the next poll or wait with `Error::InvalidDraw`.
- `Done` means the terminal is restored. On application exit use `session.close()?` to check cleanup errors. Dropping a live session also attempts cleanup on early return and panic unwind. By default the host keeps its own signal handlers.

A worker panic does not close the UI by itself. For a worker whose exit should always end the session, use a drop guard as shown in the [`Session::stop_handle` example](src/session.rs). This works during panic unwinding. Aborting the process skips destructors. Use a regular thread for cancellation because the handle takes a lock. It cannot interrupt your application code. If a terminal stops accepting output, cleanup may report `Error::TerminalIo` even when raw input mode was restored.

Sessions and pickers use `Mode::detect()`. A nonempty `NO_COLOR` or `TERM=dumb` selects monochrome. Truecolor hints and Windows Terminal take priority over a `-256color` suffix. Offscreen surfaces start in RGB. Use `ui.set_mode(Mode::detect())?` to preview the terminal palette.

## Limit redraws during bursts of input

Add `fn max_redraw_fps(&self) -> u16 { 30 }` to your `impl App` to
limit ordinary draws to 30 per second. Each event still updates the
model immediately. Return `Action::Redraw` after each change. The next
draw includes the last edit even if typing stops. A late draw starts a
fresh interval. Idle apps stay idle.

The app runners and `TestScreen` read the limit once at startup. Zero
(the default) leaves redraws uncapped. Use 1 through 240 with a matching
native build from this checkout. Larger values return
`Error::InvalidTerminalOptions` before terminal setup. For a host-driven
loop, `session_options.open_with_pacing(true, 30)?` also enables
[focused input](#ignore-input-while-the-terminal-is-unfocused). Use
`false` as the first argument to keep receiving input while unfocused.

Ticks and wakes keep their own schedule. Their redraws share the limit
with input and one-shot `ui.request_frame(fps)?` animation requests.
The first draw, resize and focus changes bypass the limit and start a
new interval. In `TestScreen`, advance the clock with `step` or
`step_bytes`. For example, at 60 fps a pending redraw waits 16,666,667
nanoseconds from the last draw. See the [manual clock tests](tests/pacing.rs).

## Ignore input while the terminal is unfocused

The `compose` starter protects drafts from stray edits and Ctrl+S when the
terminal reports focus loss. To opt in, add `fn focused_input(&self) -> bool { true }` to your
`impl App`. If you own the event loop, call
`session_options.open_with_focused_input(true)?` instead of
`session_options.open()?`.

This checkout requires a matching native build for this option. The v2.0.0
library rejects the flag. Apps default to off. The runtime and `TestScreen`
read the setting once at startup. On this checkout, standalone picker
prompts such as `pick` and `pick_many` enable it automatically.

Both focus events and wake notifications still arrive. While unfocused,
keys, mouse input and paste are discarded. The built-in Ctrl+C exit still
works. If your app handles Ctrl+C as a key, that key is discarded too.
Process signals and stalled-paste recovery keep their usual behavior.

Cancel any in-progress gesture on focus loss. After focus returns, a drag
needs a new press and paste needs a new start. Focus escape sequences inside
bracketed paste remain literal data. Terminals without focus reporting
cannot provide this protection.

## Handle Ctrl+C in your app

Ctrl+C normally closes the session before `App::event`. To handle it as a key, add `fn quit_on_ctrl_c(&self) -> bool { false }` to your `impl App`. In `event`, match `Event::Key { key: Key::Character('c'), mods }` with `mods.ctrl && !mods.alt && !mods.shift`. Provide another exit key such as Esc that returns `Action::Quit`.

The app runners and `TestScreen` read this setting once at startup. In a test, `screen.feed(b"\x03")` sends the key and `screen.paste(b"\x03")` delivers a paste byte instead. The setting leaves `pick` and process signal handlers unchanged.

## Recover the terminal in a foreground CLI

The interactive examples own the foreground terminal and opt in to signal handling. Choose the API that matches who owns process signals.

| Use | Foreground CLI | Host manages signals |
| --- | --- | --- |
| App loop | `run_standalone` | `run` |
| Worker notifications | `run_standalone_with_waker` | `run_with_waker` |
| One selection | `pick_standalone` | `pick` or `pick_with_options` |
| Multiple selections | `pick_many_standalone` | `pick_many` or `pick_many_with_options` |
| Host-driven loop | `SessionOptions { standalone: true, ..Default::default() }.open()?` | `Session::open(options)?` |

- On Linux and macOS, SIGINT, SIGTERM and SIGHUP request a normal return after cleanup. A cancelled picker returns `Ok(None)`. SIGWINCH requests a repaint. With default SIGTSTP and SIGCONT dispositions the session yields the terminal when suspended and repaints on foreground resume. Keep the native library loaded for the process lifetime.
- On these systems the guard temporarily replaces SIGINT, SIGTERM, SIGHUP and SIGWINCH handlers, even if inherited as ignored. Closing restores the previous handlers. Choose the host-managed API when those handlers must stay active.
- On Windows, standalone mode leaves process signal handlers alone.
- On every platform, an isolated Ctrl+C after 500 ms of silence during an unfinished bracketed paste exits a standalone session, even with `quit_on_ctrl_c` disabled. Ctrl+C in an ordinary paste remains data.

Keep callbacks short so the loop can service shutdown requests. When a POSIX terminal stops accepting output, cleanup prioritizes restoring input settings. Some screen or cursor reset sequences may not reach the terminal. Forced termination and `panic = "abort"` can prevent cleanup.

Write pipeline results **after** the session or picker returns. At this point the host's handlers apply again, even if a downstream reader stops draining stdout. See [Choose](examples/choose.rs) and [Worker](examples/worker.rs).

## Clip a custom row to its pane

Pass a borrowed `Canvas<'_>` to a reusable painter. All drawing coordinates are local, so a long row cannot write a new glyph into an adjacent preview. The view borrows the grid exclusively without allocating another surface.

```rust
use tidal_kit::{Attrs, Canvas, Rect, Result, Style, StylePatch, Tidal, VirtualList};

fn paint(mut row: Canvas<'_>, state: &str, selected: bool) -> Result<()> {
    let mut badge = row.view(Rect::new(0, 0, 4, 1));
    badge.text(0, 0, state, Style::default())?;
    if selected {
        row.restyle(row.area(), StylePatch {
            bg: Some(0x143252),
            add: Attrs::UNDERLINE,
            ..Default::default()
        })?;
    }
    Ok(())
}

fn main() -> Result<()> {
    let mut ui = Tidal::new(12, 1)?;
    ui.text(4, 0, "Preview", Style::default())?;
    let mut jobs = VirtualList::new(1);
    jobs.draw(&mut ui, Rect::new(0, 0, 4, 1), |ui, row, _, selected| {
        paint(ui.view(row), "Ready 🌊", selected)
    })?;
    assert_eq!(ui.snapshot()?.trim_end(), "ReadPreview");
    Ok(())
}
```

Use `row.area()` for the local rectangle starting at zero. `row.bounds()` gives the absolute rectangle for focus and pointer routing. Nest another view with `row.view(local_rect)` or trim padding with `ui.view(panel).inset(1, 1)`. An empty view draws nothing.

`restyle` preserves text, skips split glyphs and leaves the text cursor in place. Provide RGB colors, set `opacity` from 0 to 255 for color blending and use `remove` and `add` for attributes. Removal happens first. Repaint the base before repeating a translucent overlay. Overwriting half of an existing wide glyph clears the other half to a space in its original style, even across a pane boundary.

### Draw text inside a custom pane

`paragraph`, `wrapped_text` and `markdown` wrap at the clipped width. For a subrectangle, use `pane.view(area).area().w` with `wrapped_height`. For styled logs, use `pane.ansi_line` and measure with `ansi_width` using the same tab stop.

`draw_document` keeps the existing row index. To keep clickable links aligned, reflow at the clipped width before drawing. Here the second cell of a highlighted link still identifies the same glyph and tag.

```rust
use tidal_kit::{Attrs, Document, DocumentSpan, Rect, Result, Style, Tidal, Wrap};

fn main() -> Result<()> {
    let mut ui = Tidal::new(12, 4)?;
    let mut doc = Document::new("Help\n海", 12, Wrap::Prose)?;
    let base = Style::new(0xe6edf3, 0);
    let link = doc.find("海", 0, 1)?[0].range();
    doc.set_spans(&[DocumentSpan::new(link.clone(), base.with(Attrs::UNDERLINE)).with_tag(7)])?;
    let mark = DocumentSpan::new(link, base.with(Attrs::REVERSE));
    let mut pane = ui.view(Rect::new(2, 1, 8, 2));
    let b = pane.bounds();
    let first = 1;
    doc.reflow(b.w, Wrap::Prose)?;
    pane.fill(pane.area(), ' ', base);
    pane.draw_document(pane.area(), &doc, first, base, Some(mark))?;

    // For a screen click inside b, subtract the pane origin and add the scroll offset.
    let (x, y) = (3, 1);
    let hit = doc.hit(x - b.x, first + (y - b.y))?.unwrap();
    assert_eq!(hit.tag, 7);
    assert_eq!(&doc.text()[hit.range()], "海");
    Ok(())
}
```

## Align labelled inputs

Give related rows the same `label_width` in cells, at least as wide as the longest label. A row stacks the label above the field when fewer than `min_input` cells would remain. Zero selects 12. Measure with height zero to plan the space, then draw with the available height. All returned rectangles are local to the row. Convert the input to screen coordinates once for both focus and painting.

```rust
use tidal_kit::{layout_form_row, Button, Event, Field, FocusRegion, FocusRouter,
                FormRow, FormStatus, MouseKind, Rect, Result, Theme, Tidal};

fn main() -> Result<()> {
    let mut ui = Tidal::new(24, 5)?;
    let mut name = Field::new("Ada", 64)?;
    let mut focus = FocusRouter::new(1)?;
    let theme = Theme::HIGH_CONTRAST_LIGHT;
    let row = FormRow {
        label: "Name", label_width: 6, message: "Checking",
        status: FormStatus::Pending, reserve_message: true, ..Default::default()
    };
    let height = layout_form_row(16, 0, row)?.height;
    let area = Rect::new(2, 1, 16, height);
    let layout = ui.form_row(area, row, theme)?;
    let input = ui.view(area).view(layout.input).bounds();
    focus.sync(&ui, &[FocusRegion::new(1, input)], false)?;
    name.draw(&mut ui, input, "", focus.current() == Some(1), theme)?;

    let click = Event::Mouse {
        kind: MouseKind::Press, button: Button::Left,
        x: input.x + 1, y: input.y, mods: Default::default(),
    };
    if focus.route(click).unwrap().target == Some(1) {
        name.handle(click)?;
    }
    assert_eq!(name.state()?.cursor, 1);
    Ok(())
}
```

Keep the field and router across draws. Recompute the layout on resize and register all controls together. `reserve_message` keeps the input steady while a marker (`~` pending, `+` valid, `!` invalid) or message changes. For asynchronous checks, send the worker `name.revision()` and the accepted value from `name.submission()?`. Use its reply only if the same field still has that revision and `name.can_submit()` is true.

## Fit shortcuts to a footer

Use `Hint::new("F1", "Help")` when the caption is required. Set `compact: Some("Save")` for a shorter caption or `Some("")` to allow just the key. Higher priorities fit first and visible hints keep their original order. Measure without drawing with `layout_hints(width, &items, style)?`.

```rust
use tidal_kit::{Hint, HintStyle, Rect, Result, Theme, Tidal};

fn main() -> Result<()> {
    let mut ui = Tidal::new(24, 4)?;
    let items = [
        Hint::new("F1", "Help"),
        Hint { key: "Esc", label: "Cancel", compact: Some(""), priority: 2 },
    ];
    let bar = Rect::new(2, 3, 8, 1);
    let layout = ui.hints(bar, &items, HintStyle::themed(Theme::DUSK))?;
    assert_eq!(layout.hit(0), Some(1)); // Esc starts at screen column 2.
    Ok(())
}
```

Keep the returned layout for pointer events. Check the row and use `x.checked_sub(bar.x).and_then(|column| layout.hit(column))` with the absolute bar origin. Padding and gaps return `None`. Both `Tidal::hints` and `Canvas::hints` replace only the first row. Set `style.pressed` to the original item index for held feedback. Handle keys and clicks in your app, and cancel any pending click when a resize or data change moves its target.

### Keep Retry and Quit visible on a small screen

**New in 2.1.0.** The v2.0.0 downloads lack the workspace, shortcut bar and guide APIs below. Build the native library and generate a fresh project from this checkout with Zig 0.14.1 and Python 3.9+ at the repository root.

```sh
zig build native-static -Doptimize=ReleaseSafe
unset TIDAL_LIB_DIR
python3 tools/new.py rust queue-rust --prefix zig-out
cd queue-rust
```

Create `examples`, save the code as `examples/queue.rs` and run `cargo run --offline --example queue`. It prints two previews without opening a terminal.

```rust
use tidal_kit::{
    DesignState, DesignSystem, Hint, HintBarOptions, Rect, Result, Theme, ThemePreset, Tidal,
    WorkspaceHeading, WorkspaceOptions, WorkspaceRow,
};

fn main() -> Result<()> {
    let theme = Theme::preset(ThemePreset::Harbor)?;
    let sys = DesignSystem { theme: Some(theme), ..Default::default() };
    let mut keys = [Hint::new("R", "Retry"), Hint::new("F1", "Help"), Hint::new("Q", "Quit")];
    keys[0].priority = 2;
    keys[2].priority = 1;
    let options = HintBarOptions { theme, keep_gap: true, ..Default::default() };

    for width in [80, 23] {
        let mut ui = Tidal::new(width, 2)?;
        let panes = sys.split(Rect::new(0, 0, width, 1), WorkspaceOptions::default())?;
        let job = WorkspaceRow {
            label: "Build 42",
            meta: "Failed",
            state: DesignState::SELECTED,
            ..Default::default()
        };
        ui.workspace_row(panes.list, &job, &sys)?;
        if let Some(detail) = panes.detail {
            let reason = WorkspaceHeading { title: "Unit test timeout", ..Default::default() };
            ui.workspace_heading(detail, &reason, &sys)?;
        }

        let bar = ui.hint_bar(Rect::new(0, 1, width, 1), &keys, options)?;
        println!("{width} columns, {} shortcuts\n{}", bar.shown, ui.snapshot()?);
    }
    Ok(())
}
```

At 80 columns the detail pane explains why Build 42 failed. At 23 columns the list keeps the status and the detail pane disappears. The three captions need 20 cells plus two gaps. With `keep_gap: true`, each gap needs at least two cells, so the lower-priority Help command drops out. Change 23 to 24 to bring Help back while keeping the single pane. This example only draws the commands.

### Show shortcuts omitted from the footer

**New in 2.1.0.** In the [queue project](#keep-retry-and-quit-visible-on-a-small-screen), save this as `examples/help.rs` and run `cargo run --offline --example help`. The same hints give the footer Help and Quit while the guide also shows Retry failed jobs.

```rust
use tidal_kit::{DesignSystem, Hint, HintBarOptions, HintGuideOptions, Rect, Result, Tidal};

fn main() -> Result<()> {
    let mut ui = Tidal::new(24, 3)?;
    let mut keys = [Hint::new("F1", "Help"), Hint::new("R", "Retry failed jobs"), Hint::new("Esc", "Quit")];
    keys[0].priority = 2;
    keys[2].priority = 1;
    let footer = ui.hint_bar(Rect::new(0, 2, 24, 1), &keys, HintBarOptions::default())?;
    assert_eq!(footer.shown, 2);

    let system = DesignSystem::default();
    let area = Rect::new(0, 0, 24, 2);
    let mut options = HintGuideOptions::default();
    let page = ui.hint_guide(area, &keys, options, &system)?;
    println!("{}", ui.snapshot()?);
    options.first = page.page_down;
    ui.hint_guide(area, &keys, options, &system)?;
    println!("{}", ui.snapshot()?);
    Ok(())
}
```

Handle keys in your app. Set `options.first` to `previous` or `next` for the arrows, `page_up` or `page_down` for paging. Keep the requested position while resizing. A hidden pane has no visible rows and reports a zero position. To size a dialog before drawing, use `measure_hint_guide(area.w, 0, &keys, options, &system)?.total_rows`.

### Wrap shortcuts across rows

**New in 2.1.0.** Use `Tidal::hint_bar` or `Canvas::hint_bar` for two-dimensional targets. Choose `Minimal`, `Keycaps`, `Segmented`, `Floating` or `Toolbar`. A floating frame needs three rows and a toolbar needs two. Check `layout.variant` for fallback to keycaps.

```rust
use tidal_kit::{measure_hint_bar, Hint, HintBarOptions, HintVariant, Result,
                Theme, ThemePreset, Tidal};

fn main() -> Result<()> {
    let mut ui = Tidal::new(32, 4)?;
    let items = [
        Hint::new("S", "保存"),
        Hint::new("F1", "Help"),
        Hint::new("Esc", "Cancel"),
    ];
    let options = HintBarOptions {
        theme: Theme::preset(ThemePreset::Harbor)?,
        variant: HintVariant::Floating,
        wrap: true,
        keep_gap: true,
        primary: Some(0),
        trailing: Some(2),
        disabled: &[1],
        ..Default::default()
    };
    let layout = ui.hint_bar(ui.area(), &items, options)?;
    assert_eq!(layout, measure_hint_bar(32, 4, &items, options)?);
    let help = layout.slots()[1].key;
    assert_eq!(layout.hit(help.x, help.y), None);
    Ok(())
}
```

In this checkout, `keep_gap: true` keeps at least two cells between commands on the same row. Set `gap: 3` to require three. The bar can shorten labels, wrap or omit lower-priority commands. By default the gap can shrink to one.

Here `primary` accents the Save key and label without selecting them. `trailing` starts a right-aligned group at Esc and keeps earlier items on the left. Both indices start at zero. `layout.background` gives the resolved RGB background.

Each slot gives local cell rectangles for one original item. Convert both pointer coordinates to the clipped bar’s origin before calling `hit`. Padding counts as a hit. Dividers, gaps, hidden and disabled items return `None`. Changing `hovered`, `selected`, `focused` or `pressed` keeps targets in place. Padding surrounds the item. Keycaps also pad the key before its label. Use `padding: Some(0)` to remove it or `separator: Some("")` to hide dividers.

To keep the next shortcut steady when `P Play` changes to `P Pause`, set `reserve: &[7]` for the first item. Widths count terminal columns before padding, in original item order. Zero or omitted entries use natural widths. Extra space after a short caption ignores clicks. The bar drops reservations together when it needs room for commands or captions.

For custom controls, resolve a complete style with `theme.style(DesignRole::Keycap, DesignState::FOCUSED | DesignState::SELECTED)?`. Use `DesignState::default()` for idle controls. Both `ThemePreset::Paper` and `ThemePreset::Harbor` return ordinary editable themes.

## Route input to multiple controls

Keep a `FocusRouter` in your app. During each draw, call `sync` with the same rectangles you paint and one stable, nonzero `FocusRegion` ID per control. Use `current()` to draw focus. Call `route(event)` once per input and deliver the original event to the returned target, even if `consumed` blocks app shortcuts.

For a toolbar or grid of buttons, handle a plain arrow on the routed button with `focus.move_focus(key)` and redraw if it returns true. Use `focus.neighbor(Key::Right)` to preview the destination without moving. Arrows stop at the edge and stay within the active modal scope. The router forwards arrows normally so fields, sliders and lists can use them for editing or selection.

To let users drag away to cancel, register the button with `FocusRegion::new(PRINT, area).capture()`. Immediately after `route(event)` returns `Some`, check `focus.confirmed() == Some(PRINT)` before another event, `sync` or `set`. Plain Enter or Space also confirms the focused control without requiring capture. Always compare the ID because other controls can confirm too.

For an irreversible action require `focus.confirmed() == Some(DELETE) && focus.button_caption(DELETE, "Delete") == Caption::Full`. A click on exposed padding can confirm even when an overlay hides the label. Pass the original centered button text and register all overlays in paint order. The query uses geometry only. It returns `Partial` when some whole non-space glyphs survive and `Hidden` when none do. Resizing or dropping the surface retires its targets until the next sync.

After syncing, use `ui.button_state(area, "Print", focus.button_state(PRINT), theme)?`. [Projects](examples/projects.rs) underlines the label while held, including in monochrome. Redraw whenever `focus.pressed()` changes. Drag outside to remove the feedback, then back over the button and release to print. A change in the clipped bounds cancels the gesture. For actions that should run immediately on a left press, use `result.activates(id)` instead.

For a checkbox, register a one-row capture region and draw `ui.checkbox(row, "Notify", checked, focus.button_state(NOTIFY), theme)?`. Toggle the boolean in your model only when `focus.confirmed() == Some(NOTIFY)`. To block input, mark the region `.disabled()` too. For a styled caption use `ui.label_style(row, caption, Align::Left, style)?`. To measure the prefix that fits before adding a suffix, use `fitted_width(caption, limit)?`. A wide glyph may leave one column unused.

When a pane changes documents or a dialog opens or closes, call `focus.invalidate()` and request a redraw. Keep routing events. Until the next successful `sync`, the router consumes them without a target, so a queued click cannot edit the newly selected document using old coordinates. It cancels capture and confirmation but keeps the focus preference. Guard any app shortcuts that bypass routing too. Invalidation does not flush terminal input. Ordinary selection moves within a list need no invalidation.

While a dialog is open, mark its controls with `.modal()` and call `sync` with `true`. On close, **omit all modal regions** and pass `false` to restore the previous focus. When the dialog no longer fits, keep its modal scope with `sync(ui, &[], true)`. Hidden controls cannot activate, and the last focused button regains focus when it returns. Even a disabled modal region makes a nonmodal frame invalid.

### Open Help over Review

With a matching SDK built after v2.0.0, call `sync_path` on each draw with
the open dialog IDs, outermost first. Keep each ID stable across redraws.
A replacement dialog needs a fresh ID even if it reuses the same controls.
The path accepts up to 16 distinct nonzero IDs, independent of control IDs.
The boolean `sync` uses `&[]` for the main screen and `&[1]` for a single dialog.

```rust
use tidal_kit::{FocusRegion, FocusRouter, Rect, Result, Tidal};

fn main() -> Result<()> {
    let ui = Tidal::new(32, 6)?;
    let mut focus = FocusRouter::new(2)?;
    let cancel = FocusRegion::new(20, Rect::new(0, 2, 8, 1)).modal();
    let help = FocusRegion::new(21, Rect::new(9, 2, 8, 1)).modal();
    let close = FocusRegion::new(30, Rect::new(0, 4, 8, 1)).modal();

    focus.sync_path(&ui, &[cancel, help], &[7])?;
    assert!(focus.set(help.id));
    focus.invalidate();
    focus.sync_path(&ui, &[close], &[7, 9])?;
    assert_eq!(focus.current(), Some(close.id));
    focus.invalidate();
    focus.sync_path(&ui, &[cancel, help], &[7])?;
    assert_eq!(focus.current(), Some(help.id));
    Ok(())
}
```

Register only the top dialog’s controls as modal. If it cannot fit, keep its
path with an empty region slice. Call `invalidate()` on transitions and
request a redraw. Returning to a disabled or removed target falls back to
the first eligible control. A clipped target waits until it fits or the user
navigates elsewhere.

## Anchor a popup to a button

Recompute the anchor from the **current layout** on every draw, including after a resize. `place_popup` only calculates geometry. This example opens a one-action menu above a bottom toolbar, resizes it and restores focus when the app dismisses the menu.

```rust
use tidal_kit::{place_popup, FocusRegion, FocusRouter, PopupOptions, Result, Theme, Tidal, Track::*};

fn draw(ui: &mut Tidal, focus: &mut FocusRouter, open: bool) -> Result<()> {
    ui.clear(Theme::DUSK.bg);
    let [_, bar] = ui.rows(ui.area(), 0, [Flex(1), Fixed(1)])?;
    let [_, anchor] = ui.columns(bar, 0, [Flex(1), Fixed(9)])?;
    let menu = if open {
        place_popup(ui.area(), anchor, PopupOptions::new(14, 1))?
    } else {
        None
    };
    if let Some(popup) = menu {
        focus.sync(ui, &[FocusRegion::new(2, popup.area).modal()], true)?;
        ui.button(popup.area, "Retry build", focus.current() == Some(2), Theme::DUSK)?;
    } else {
        // With no room, keep an open modal from routing input to the toolbar.
        focus.sync(ui, &[FocusRegion::new(1, anchor)], open)?;
    }
    ui.button(anchor, "Actions", focus.current() == Some(1), Theme::DUSK)
}

fn main() -> Result<()> {
    let mut ui = Tidal::new(32, 5)?;
    let mut focus = FocusRouter::new(1)?;
    draw(&mut ui, &mut focus, false)?;
    draw(&mut ui, &mut focus, true)?;
    ui.resize(20, 4)?;
    draw(&mut ui, &mut focus, true)?;
    assert_eq!(focus.hit(19, 2), Some(2));
    draw(&mut ui, &mut focus, false)?;
    assert_eq!(focus.current(), Some(1));
    Ok(())
}
```

In an app, use `focus.route(event)` for activation. Close on Esc or an outside press, consume that event, then redraw with `open = false`. Here the whole menu is a button, so `focus.hit(x, y).is_none()` means outside. For a panel with padding, check the panel rectangle too. A hit query ignores capture and leaves focus unchanged.

By default a popup starts below the anchor and flips if more fits above. Use `PopupPolicy::Around` to consider all four sides or `FixedSide` to keep one. A missing anchor or no available space returns `Ok(None)`.

## Choose multiple rows

Try the [Choose](examples/choose.rs) example from `bindings/rust` in the SDK. Press Tab to check **docs** and move down, type `test`, then press Tab and Enter. The output contains **docs** and **tests** in input order.

```sh
printf 'docs\nsrc\ntests\n' | cargo run --offline --features static --example choose -- --multi
```

Use `pick_many(&labels)?` for a full-screen checklist. It returns `Some(Vec<usize>)` of original indices or `None` on cancellation. For pipelines use `pick_many_with_options` with `controlling_tty: true`. Choose uses `pick_many_standalone` to clean up on termination signals. To let a worker cancel an embedded terminal prompt, give `pick_many_with_waker` a dedicated `Waker`.

To embed a checklist in an app, keep a `MultiPicker`. Call `draw` each frame and forward events to `handle`. Tab toggles and advances. Shift+Tab toggles and moves back. When `FocusRouter` uses Tab for traversal, use F2 or a left click to toggle a row. Shift+Up/Down or Shift+click extends a range. Space stays part of the search. Ctrl+T checks all matches or clears them if all matches are already checked.

`selected()` tracks the highlighted row. Check marks survive filtering, even on duplicate labels. On `MultiPickResult::Confirmed`, use `checked()?` to read all checked indices. In search, Enter checks the highlighted row if nothing was checked. For a reusable buffer, `checked_into(&mut [u32])?` returns the required count and writes only if the full result fits. `reset()` clears both checks and filter.

### Review hidden checks with F3

**New in 2.1.0.** Use the matching native library. The v2.0.0 download lacks review. In `choose --multi`, check **docs**, type `test`, then press F3 to see **docs** even though the filter hid it. F2 removes or restores a check in place. Esc or F3 returns to the same search and keeps the edits. Enter in review needs at least one check.

Embedded lists leave F3 to your app. Call `picker.set_review_enabled(true)?` once on a `MultiPicker` to opt in. While `picker.reviewing()` is true, pass Esc to the picker before handling app shortcuts. Redraw on `MultiPickResult::Changed`. Enter and clicks wait for the first draw after either transition. During review, `count()` stays at the opening row count. Use `checked()?.len()` for the current output count.

### Check what Enter would accept

**New in 2.1.0.** Use the crate and native library from this checkout together. The v2.0.0 downloads lack this API.

Call `picker.can_confirm()` after drawing to decide whether to show an Enter hint. To explain the action, use `picker.confirmation()` instead. Both work with `Picker` and `MultiPicker` without changing the selection or any checks.

```rust
use tidal_kit::PickConfirmation;

fn enter_hint(status: PickConfirmation) -> &'static str {
    match status {
        PickConfirmation::Current => "Enter Select row",
        PickConfirmation::Checked => "Enter Accept checked",
        _ => "",
    }
}
```

Only those two states allow plain Enter. A checklist accepts all checks, including hidden rows, even with zero matches. Without checks it accepts and checks the current row. If you see `PickConfirmation::Stale`, redraw before retrying. On a single line, moving between identical labels can require a redraw even with no visible change. Your app still owns focus, disabled state and validation. Send the actual key to `handle` and commit only on `PickResult::Chosen` or `MultiPickResult::Confirmed`.

**日本語**　この機能は開発版のクレートとネイティブライブラリを組み合わせて使います。v2.0.0 配布版では使えません。`can_confirm()` は Enter で確定できるかを、`confirmation()` はその理由を、状態を変えずに返します。`Current` は現在の行、`Checked` は検索で隠れた項目を含むチェック済みの全件が対象です。1 行表示では同名の行に移動しただけでも `Stale` になるため、再描画してください。実際の確定には `handle` の結果を使います。

### Style an embedded picker

**New in 2.1.0.** Use the crate and native library from this checkout together. The v2.0.0 download supports `draw`. Both `Picker` and `MultiPicker` now offer `draw_styled`. Pass `&DesignSystem::default()` for Harbor or share a system with the surrounding panel.

Save this as `examples/choices.rs` in a [generated Rust project](#keep-retry-and-quit-visible-on-a-small-screen) and run `cargo run --offline --example choices`. The filter shows `build` while the footer reports `1 checked  1 hidden` for the earlier selection.

```rust
use tidal_kit::{
    Attrs, DesignPart, DesignState, DesignSystem, Event, Key, MultiPicker, Result,
    StylePatch, Theme, ThemePreset, Tidal,
};

fn main() -> Result<()> {
    let mut ui = Tidal::new(36, 5)?;
    let mut picker = MultiPicker::new(&["docs", "build", "tests"])?;
    let system = DesignSystem {
        theme: Some(Theme::preset(ThemePreset::Paper)?),
        styles: &[(DesignPart::Footer, StylePatch { add: Attrs::BOLD, ..Default::default() })],
        ..Default::default()
    };
    picker.set_checked(0, true)?;
    picker.handle(Event::Key { key: Key::Character('b'), mods: Default::default() });
    let area = ui.area();
    picker.draw_styled(&mut ui, area, DesignState::FOCUSED, &system)?;
    println!("{}", ui.snapshot()?);
    Ok(())
}
```

Use `DesignPart::Field` for the filter, `Marker` for the pointer, `Row` for the row background and `Body` for the label. Spacing overrides leave picker hit regions unchanged. Draw each frame with an absolute rectangle whose right and bottom edges are at most 8192 before clipping. In a single picker, a click moves the selection and Enter confirms it. In a checklist, a click toggles a check.

Use `DesignState::default()` for idle. Only `FOCUSED` and `DISABLED` flags are valid. **Disabled takes precedence over focus and affects drawing only.** Exclude disabled pickers from input routing, including mouse and paste events.

### Share a style across editors

**New in 2.1.0.** Use the same `DesignPart::Field` patch for the picker filter, a one-line title and a multiline draft. Pass separate rectangles from your layout. The title paints only the first row of its rectangle.

```rust
use tidal_kit::{
    Attrs, DesignPart, DesignState, DesignSystem, Field, Rect, Result,
    StylePatch, TextArea, Tidal,
};

fn draw_form(ui: &mut Tidal, title: &mut Field, draft: &mut TextArea,
             line: Rect, body: Rect) -> Result<()> {
    let system = DesignSystem {
        styles: &[(DesignPart::Field, StylePatch { add: Attrs::UNDERLINE, ..Default::default() })],
        ..Default::default()
    };
    title.draw_styled(ui, line, "Title", DesignState::FOCUSED, &system)?;
    draft.draw_styled(ui, body, DesignState::default(), &system)
}
```

Give `FOCUSED` to the active editor for IME cursor placement. `DISABLED` overrides focus and hides the caret. Skip input routing to disabled editors in your event loop. For the v2.0.0 download, keep using `draw` with a `Theme`.

## Grow a draft as you type

Enable soft wrapping once, then call `height_for_width` on each draw with the current pane width and an optional row limit. This example leaves room for the caret after a completely filled row.

```rust
use tidal_kit::{Result, TextArea, Wrap};

fn main() -> Result<()> {
    let mut draft = TextArea::new("abcdef", 256)?;
    draft.set_wrap(Some(Wrap::Word))?;
    assert_eq!(draft.height_for_width(3, Some(5))?, 3); // abc, def, caret
    assert_eq!(draft.height_for_width(8, None)?, 1);
    assert_eq!(draft.state()?.line_count, 1);
    assert_eq!(draft.text()?, "abcdef");
    Ok(())
}
```

`Wrap::Word` prefers breaks after ASCII spaces and tabs, falling back to grapheme boundaries for long words. `Wrap::Glyph` breaks at grapheme boundaries throughout. `Wrap::Prose` also looks for East Asian breaks. At four cells `海辺。明日` wraps to `海`, `辺。` and `明日`, plus a row for the caret. All modes preserve whitespace and line endings. Read the current mode with `draft.wrap()?`. It survives `set`. Restore the default horizontal scrolling with `draft.set_wrap(None)?`.

Widths range from 0 to 8,192 cells. Zero width or a zero cap gives zero rows. Measuring leaves the viewport unchanged. Redraw after a mode change before handling mouse input. Up, Down and the Page keys follow the drawn rows. Home, End, `move_to` and `state` use logical lines. Selection offsets still count UTF-8 bytes.

## Submit a draft

The v2.0.0 SDK provides `Field::submission` for single-line input.

**New in 2.1.0.** For a Send button or Ctrl+S in a multiline editor, use `TextArea::submission`.
Both `TextArea` and single-line `Field` return `Some(String::new())` for an
accepted empty value and `None` for pending pastes or rejected input.
Use `text()?` for autosave at any time.

`draft.submission_state()` distinguishes `SubmissionState::Ready`,
`PendingPaste` and `Rejected` before the next draw. A successful edit or
`set` clears a rejection. Compose also offers F2 Keep, which calls
`draft.acknowledge_rejection()` and leaves sending to a separate Ctrl+S.
Acknowledgement never ends a pending paste or marks the draft saved.

If a control stops receiving an unfinished paste, call `cancel_paste()` on
the **original** editor and discard the remaining paste events. Both editors
block submission. `TextArea` preserves selection, history and revision.
In a `Field`, Escape also clears the rejection.

## Paste clipboard bytes into a draft

When your host reads the clipboard, pass the bytes and the reader's truncation flag to `TextArea::paste` in one call. A successful paste replaces the selection as one undo step. Bare CR becomes LF and CRLF stays intact.

With v2.0.0, omit the block marked `New in 2.1.0` that tests the [submission guard](#submit-a-draft).

```rust
use tidal_kit::{EditResult, Result, TextArea};

fn main() -> Result<()> {
    let mut draft = TextArea::new("Notes\n", 256)?;
    assert_eq!(draft.paste(b"one\rtwo\r\n", false)?, EditResult::Edited);
    assert_eq!(draft.paste(b"partial", true)?, EditResult::Rejected);
    assert_eq!(draft.text()?, "Notes\none\ntwo\r\n");

    // New in 2.1.0.
    assert_eq!(draft.submission()?, None);
    assert!(draft.acknowledge_rejection()); // The user chose Keep.
    assert_eq!(draft.submission()?.as_deref(), Some("Notes\none\ntwo\r\n"));
    Ok(())
}
```

An empty, complete paste returns `Ignored`. Truncated input, invalid UTF-8, disallowed control characters and oversized edits return `Rejected` and preserve the draft and selection. For bracketed terminal paste, forward `PasteBegin`, every `PasteByte` and `PasteEnd` to `handle` once. Calling `paste` cancels any unfinished stream.

If a resize or dialog moves focus mid-paste, `FocusRouter` consumes the remaining bytes. A retained editor may still hold the prefix. Call `cancel_paste()` on that original editor to discard the unfinished edit.

When your terminal reports the modifiers, `Field`, `Picker` and `TextArea` support Ctrl or Alt with Left/Right to move by word. Add Shift to select. Ctrl or Alt with Backspace/Delete removes the selection or deletes to the previous/next word boundary. Underscores stay in identifiers. Unicode spaces separate words.

## Count editing units and terminal columns

`graphemes(text)?` returns a double-ended iterator over Unicode 17 extended grapheme clusters (UAX #29). It checks up to 1 MiB of UTF-8 and borrows each slice from the original string. The spelling stays unchanged. Use `measure` for display columns. A single editing unit can occupy multiple cells or display glyphs.

```rust
use tidal_kit::{graphemes, measure, Result};

fn main() -> Result<()> {
    let input = "क्षि\r\n海";
    let units: Vec<_> = graphemes(input)?.collect();
    assert_eq!(units, ["क्षि", "\r\n", "海"]);
    assert_eq!(measure(units[2])?, 2);
    Ok(())
}
```

In `Field` and `TextArea`, Left, Right, Backspace and Delete move or edit one cluster at a time. For example, the vowel sign stays with its consonant in `का`. A CRLF pair is one editing unit in `TextArea`. A single-line `Field` rejects line breaks.

## Select a search result and replace it

`TextArea::find` searches the live document without copying it. The default search is exact, starts after the selection and wraps once. Here Unicode simple case folding lets an ASCII query match the Kelvin sign. Undo restores the original spelling and selection.

```rust
use tidal_kit::{Event, Key, Modifiers, Result, SearchOptions, TextArea};

fn main() -> Result<()> {
    let mut draft = TextArea::new("Temperature: 20 K", 64)?;
    let options = SearchOptions { ignore_case: true, ..Default::default() };
    if draft.find("k", options)? {
        assert_eq!(draft.selected_text()?, "K");
        draft.insert("K")?;
        assert_eq!(draft.text()?, "Temperature: 20 K");
        draft.handle(Event::Key {
            key: Key::Character('z'),
            mods: Modifiers { ctrl: true, ..Default::default() },
        })?;
        assert_eq!(draft.selected_text()?, "K");
    }
    Ok(())
}
```

Set `backward: true` for the previous match or `no_wrap: true` to stop at the document edge. An empty query or miss returns `false` without moving the caret. Queries over 512 UTF-8 bytes return an error. For plain strings, the free function `tidal_kit::find` returns original byte offsets using simple case folding.

`Field` and `TextArea` accept `select_bytes(anchor, cursor)` in either direction. Ranges expand to whole grapheme clusters. Equal offsets place the caret at the left edge. Offsets past the end or inside a UTF-8 character return an error and leave the selection intact. `selected_text()` copies only the selected bytes, in document order.

For a line and column, use `draft.move_to(row, column, extend)?`. Both coordinates start at zero. The column counts terminal cells. Inside a tab or grapheme cluster the caret stops at its left edge. Pass `true` to extend from the current anchor.

For repeated reads, keep a `Vec<u8>` in your app. Call `buffer.resize(draft.text_len()?, 0)`, then `draft.text_into(&mut buffer)?`. The returned `&str` borrows the filled prefix of your buffer and survives later edits. For just the selection use `draft.selected_text_into(&mut buffer)?`. Both methods leave a short buffer untouched and return `Error::TextArea`.

## Track unsaved changes

Use `draft.modified()?` for the unsaved indicator. Capture `let (revision, text) = (draft.revision()?, draft.text()?)` together on the UI thread. Send the snapshot to your writer and serialize writes. After a successful write, call `draft.mark_saved(revision)?` on the UI thread using that snapshot's token. Newer edits stay marked as modified. Undoing back to the saved revision clears the indicator.

Tokens belong to one editor. A successful `draft.set(text)?` starts a clean document and invalidates earlier tokens. Discard pending save completions for the previous document.

## Filter a growing list

Use `Picker` for a fixed menu. For a changing collection, keep a `Field` for the query, a `FilterIndex` for the labels and a `VirtualList` for the visible results. Try the [job filter](examples/filter.rs) in the full SDK or a checkout.

```sh
cargo run --locked --offline --features static --example filter -- --snapshot
cargo run --locked --offline --features static --example filter
cargo test --locked --offline --features static --example filter
```

Type `café` to match `CAFÉ`. Press Down, then F5 to append another 10,000 jobs without losing the selected record. The example stops at 100,000. Ctrl+U clears the query. Enter prints the chosen label to stdout. Esc cancels. Matching records stay in insertion order.

Use `list.selected()` to preserve selection during updates and `list.activation_index()` for Enter. Draw with an empty rectangle when hiding the list. Resizing or dropping the surface disables pointer hits and activation until a successful redraw. After `list.set_len(count)`, keyboard navigation still works. A left press on stale results blocks activation until the next successful draw. If focus can move to the list, check `query.can_submit()` on that path too. It blocks pending pastes as well as rejections.

For a standalone dependency, start with this headless example. It searches duplicate labels and recovers a match in the **original label's UTF-8 bytes**, even when the query uses a different number of bytes.

```rust
use tidal_kit::{find, Field, FilterIndex};

fn main() -> tidal_kit::Result<()> {
    let query = Field::new("ks", FilterIndex::MAX_QUERY_BYTES)?;
    let mut labels = FilterIndex::from_labels(["海Kſ", "docs", "海Kſ"])?;
    let mut buffer = [0; FilterIndex::MAX_QUERY_BYTES];
    let q = query.text_into(&mut buffer)?;
    let mut hits = vec![0; labels.len()];
    let mut count = labels.filter_into(q, &mut hits)?;
    assert_eq!(&hits[..count], &[0, 2]);

    let first = labels.len();
    labels.extend(["KS", "help"])?;
    hits.resize(labels.len(), 0);
    count += labels.filter_from_into(q, first, &mut hits[count..])?;
    assert_eq!(&hits[..count], &[0, 2, 3]);
    let label = labels.get(hits[0] as usize).unwrap();
    assert_eq!(&label[find(label, q)?.unwrap()], "Kſ");
    Ok(())
}
```

`filter(query)?` returns a new vector. `filter_from(query, first)?` searches only the newly appended rows and returns their original IDs. Reuse results only if the query is unchanged and you kept every previous hit. After a query edit or index rebuild, start over with a full search.

The `_into` methods return the **total** matches in the searched rows, even when only a prefix fits. The example reserves enough slots for every match. With a smaller buffer, use `&hits[..count.min(hits.len())]`. For an input stream, [wake the app](#wake-an-idle-screen-from-a-worker) and refresh once per batch.

## Lay out a virtual card grid

Use `Tiles` for a launcher or contact sheet. The layout keeps only the geometry and visible range, so you can fetch labels or thumbnails just for those indices. Pass the clipped area in absolute cells. The same layout handles painting and clicks.

```rust
use tidal_kit::{Key, Theme, Tidal, TileOptions, Tiles};

fn main() -> tidal_kit::Result<()> {
    let tools = ["Jobs", "Docs", "Search", "Palette", "Settings"];
    let mut ui = Tidal::new(25, 3)?;
    let selected = 4;
    let options = TileOptions {
        gap_x: 1, gap_y: 1, reveal: Some(selected), ..TileOptions::new(12, 1)
    };
    let page = Tiles::new(ui.area(), tools.len(), options)?;
    for index in page.visible() {
        let area = page.rect(index).unwrap();
        ui.button(area, tools[index], index == selected, Theme::default())?;
    }
    assert_eq!(page.visible(), 2..5);
    assert_eq!(page.hit(0, 2), Some(selected));
    assert_eq!(page.hit(13, 2), None); // Empty slot on the last row.
    assert_eq!(page.step(selected, Key::Up), Some(2));
    println!("{}", ui.snapshot()?);
    Ok(())
}
```

Keep the last painted page for pointer hits. When `page.step(selected, key)` returns a new index, set `options.first = page.first()` and `options.reveal = Some(new_index)` on the next draw. Recompute after resize. Keep the previous scroll anchor while a pane has no space. Left and Right stay within a row. Page Up and Page Down move by a page. Home and End jump to the first and last items.

## Navigate a data grid

Use `DataGrid` for cell selection, sortable headers and resizable columns. Keep one grid per pane. Your app owns the records and the order in which they appear. This headless example shows the newest job first, moves to its duration and handles Enter.

```rust
use tidal_kit::{Align, DataGrid, Event, GridEffect, GridOptions, Key, Tidal};

fn main() -> tidal_kit::Result<()> {
    let jobs = [["api/17", "Build", "42s"], ["docs/18", "Test", "9s"]];
    let order = [1, 0];
    let mut grid = DataGrid::new(order.len(), &[9, 12, 8], 1)?;
    grid.select(0, 2, false)?;

    let mut ui = Tidal::new(36, 4)?;
    let area = ui.area();
    let options = GridOptions {
        alignments: &[Align::Left, Align::Left, Align::Right],
        ..Default::default()
    };
    let frame = grid.draw(&mut ui, area, &["ID", "Task", "Time"], options,
        |row, col| Ok(jobs[order[row]][col]))?;
    assert_eq!(frame.rows, 0..2);
    println!("{}", ui.snapshot()?);

    let enter = Event::Key { key: Key::Enter, mods: Default::default() };
    if let GridEffect::Activate { row, column } = grid.handle(enter)? {
        let job = jobs[order[row]];
        assert_eq!((job[0], job[column]), ("docs/18", "9s"));
    }
    Ok(())
}
```

- **Draw.** Supply 1–256 column widths in cells (1–8,192 each), the number of frozen columns and up to `u32::MAX` rows. Each draw asks for visible cells only, in row order. Return borrowed strings to avoid per-cell allocations. The grid reuses a buffer for one native paint with up to 16 MiB of visible labels including headers. Narrow panes temporarily drop pins to reveal the active cell. A single line shows data when available.
- **Select.** Route focused keys and absolute mouse events to `grid.handle(event)?`. Enable `Options.mouse` and forward captured moves and releases outside the pane. Arrow keys move, Shift extends a range, Esc cancels a drag or collapses a range. Read the half-open `selected_rows` and `selected_columns` from `grid.state()?`. With no records both ranges are empty and `row` is `None`. Redraw on `Changed` or `Resized`. Alt+Left/Right and dragging a header separator resize a column.
- **Sort.** Pressing `s` or clicking a header emits `GridEffect::Sort(sort)`. Save the active record ID, reorder your indices, call `grid.set_rows(order.len())?` even for a same-size replacement, then `grid.set_sort(Some(sort))?`. Restore the record at its new display position with `select(row, column, false)` and redraw. Clicks on an outdated layout cannot activate a replacement record.
- **Customize.** Use `grid.with_layout(&mut ui, area, |ui, frame| { ... })?` to paint your own headers, cells and scrollbar. `frame.cell(row, column)` gives a clipped absolute rectangle or `None` when hidden. Only a successful callback publishes pointer targets.

For a growing feed, append the records in your model and call `grid.append_rows(batch.len())?` with the number added. Existing rows must keep their indices. The current range and drag survive arrivals. Redraw to make new rows clickable. Use `set_rows` for replacement or reordering.

Register the grid with `.capture()`. Forward each event to its routed target first so a normal release commits the change. Then check `if focus.captured() != Some(GRID) && grid.cancel_drag() { /* request redraw */ }`. Check again after `focus.sync` before painting. This rolls back a resize interrupted by Tab or a lost release. The pointer can leave the grid during a drag, so use `captured()` here even when `pressed()` is empty.

### Review only a visible grid cell

**New in 2.1.0.** Pass the result of `grid.handle(event)?` to this helper. On `Some((row, anchor))`, look up the record ID in display order and use `anchor` to [place a popup](#anchor-a-popup-to-a-button).

```rust
use tidal_kit::{DataGrid, GridEffect, Rect};

fn review_target(grid: &DataGrid, effect: GridEffect) -> Option<(usize, Rect)> {
    let GridEffect::Activate { row, .. } = effect else { return None };
    Some((row, grid.cursor_bounds()?))
}
```

Keyboard navigation and Enter work before the first draw. After `set_rows` replaces painted rows, Enter waits for a keyboard move to another cell or a repaint. Once a draw starts, even a failed or hidden frame blocks activation until a successful draw includes the cursor.

`cursor_bounds()` returns the current cell’s absolute rectangle in the last committed layout. It returns `None` if the layout is invalid or the cell is outside it. Redraw after resizing. The query cannot detect overlays or confirm delivery to the terminal.

## Build a theme from your colors

Call `Theme::from_colors(0xffffff, 0x333333, 0xffc18f, true)?` once at startup. Keep the returned theme and use its adjusted colors for both widgets and custom rows. The background stays fixed. Foreground, accent and muted text meet 7:1 against both the background and selected rows in RGB and xterm indexed output. Set the last argument to `false` for 4.5:1.

Colors must fit in 24 bits. A background such as `0x808080` cannot support 7:1 text. On `Error::InvalidTheme`, choose another background or use `Theme::HIGH_CONTRAST_LIGHT` or `Theme::HIGH_CONTRAST_DARK`. Include a label or attribute so users can identify status in monochrome.

For a palette editor, start with `let mut accent = Oklch::from_rgb(theme.accent)?;`. Rotate hue in degrees with `accent.h += 60.0;` and call `accent.to_rgb()` to reduce chroma as needed for sRGB. For a chroma slider starting at gray, use `Oklch::max_chroma(accent.l, accent.h)` as the upper bound. Near blue, some stronger colors fit again beyond this limit, so use `accent.in_gamut()` to check an individual color.

Preview indexed output with `let swatch = indexed_color(accent.to_rgb())?;`. The renderer sends `swatch.index` to the terminal. Use `swatch.color` for the corresponding standard xterm RGB preview.

## Color a reading and scroll its details

Build an OKLab scale once for a range of readings. Keep the value in the label so it is readable without color. Use `ui.mode()` to choose the foreground after accounting for indexed output. In monochrome `ink` takes the first candidate and `contrast_ratio` returns `None`.

```rust
use tidal_kit::{color_scale, ink, wrapped_height, Attrs, Rect, Style, Tidal, Wrap};

fn main() -> tidal_kit::Result<()> {
    let heat = color_scale(&[0x14233a, 0xfaca62], 101)?;
    let mut ui = Tidal::new(16, 3)?;
    let bg = heat[82];
    let fg = ink(bg, 0, 0xffffff, ui.mode());
    ui.text(0, 0, "CPU 82%", Style::new(fg, bg).with(Attrs::BOLD))?;

    let details = "Last minute\nBuild queue busy\n3 jobs waiting";
    let pane = Rect::new(0, 1, 16, 2);
    let rows = wrapped_height(details, pane.w, None, Wrap::Word)?;
    let first = rows.saturating_sub(pane.h);
    ui.wrapped_text(pane, details, first, Wrap::Word, Style::default())?;
    println!("{}", ui.snapshot()?);
    Ok(())
}
```

`Wrap::Word` breaks at ASCII spaces when possible. Use `Wrap::Glyph` to keep indentation. All modes handle CR, LF and CRLF. Measure at the clipped width, or bound work with `Some(max_rows)`. The first visible row is zero-based. Drawing returns visible rows, including blank lines, and leaves unused cells untouched. Clear the pane when replacing old text.

For mixed prose, pass `Wrap::Prose` to both calls or to `Document::new` and `Document::reflow`. It follows `Wrap::Word` for spaces and avoids breaks after opening brackets or before common closing punctuation and small kana when possible. At six cells, `海「空」へ` wraps to `海`, `「空」` and `へ`.

## Inspect styled log lines

Use `ansi_line` for one line of captured command output. It accepts a string or bytes up to 1 MiB, stops at LF and skips terminal commands, including hyperlink URIs. Only supported SGR styling affects the grid. **Treat the appearance as untrusted.** For external logs, use `AnsiColors::Plain` with a trusted base style so a source cannot hide text with colors or attributes.

```rust
use tidal_kit::{ansi_width, AnsiColors, AnsiOptions, Attrs, Style, Tidal};

fn main() -> tidal_kit::Result<()> {
    let mut ui = Tidal::new(20, 1)?;
    let log = "\x1b[31mWARN\x1b[0m\t海";
    let opts = AnsiOptions {
        colors: AnsiColors::Plain,
        style: Style::new(0xffffff, 0).with(Attrs::BOLD),
        ..Default::default()
    };
    assert_eq!(ansi_width(log, opts.tab_stop)?, 10);
    ui.ansi_line(0, 0, ui.width(), log, opts)?;
    let cell = ui.cell_at(8, 0).unwrap();
    assert_eq!((cell.text(), cell.width), ("海", 2));
    assert!(cell.style.attrs.contains(Attrs::BOLD));
    Ok(())
}
```

For trusted output `AnsiColors::All` (default) accepts styling. `Foreground` keeps your background and reverse flag. `scroll` counts cells from the start of the line. Tabs advance to a multiple of `tab_stop` (default 4). Clipping half a wide glyph paints a styled space.

`cell_at` copies one cell without rendering. The second half of a wide glyph has width 0 and empty text. Out-of-bounds positions and pending high-resolution image cells return `None`. Use `ui.set_text_cursor(Some((x, y)))?` to anchor text input in a custom editor. Clear it with `None` or `ui.clear(bg)`. Inline prompts can anchor only on row zero.

In headless tests use `screen.cell_at(x, y)` and `screen.text_cursor()` after stepping. A text snapshot alone misses a moving caret or changes in selection style. `screen.set_mode(Mode::Mono)?` requests a redraw without color. `screen.step_bytes(elapsed)?` advances one turn and borrows its ANSI diff. See the [wide caret test](tests/cells.rs).

### Pan to a match in a long log line

With the matching native build from this checkout, prepare an immutable line once. Keep the index across frames and reuse the match until the query changes. The example shows the start of the line, then the first match. The tab puts 東京 at columns 4 through 7.

```rust
use tidal_kit::{AnsiColors, IndexedAnsiLine, IndexedAnsiOptions, Tidal};

fn main() -> tidal_kit::Result<()> {
    let line = IndexedAnsiLine::new("ok\t東\x1b[31m京\x1b[0mOK", 4)?;
    let mut ui = Tidal::new(5, 2)?;
    let mut opts = IndexedAnsiOptions {
        colors: AnsiColors::Plain,
        highlight: line.find("東京")?,
        ellipsis: true,
        ..Default::default()
    };
    ui.indexed_ansi_line(0, 0, 5, &line, &opts)?;
    if let Some(hit) = &opts.highlight {
        opts.scroll = hit.start;
        ui.indexed_ansi_line(0, 1, 5, &line, &opts)?;
    }
    assert_eq!(ui.snapshot()?, "ok  …\n東京…");
    Ok(())
}
```

To select the final `OK`, use `line.find_with_options("ok", tidal_kit::AnsiFindOptions { backward: true, ..Default::default() })?`. Set `case_sensitive: true` as well to select the lowercase `ok` at the start.

`width` and `find` work without a screen. The index owns the bytes before the first LF. The full input must fit 1 MiB. Search accepts up to 512 UTF-8 bytes, folds case and skips hidden links. An empty query returns `None`. Keep the half-open display columns as returned when you change `scroll`. Set `highlight_style` to override the default swapped base colors. A clipped `Canvas` supports the same call. Dropping the line frees the index.

## Track hover and subcell motion

Run `cargo run --offline --features static,pixels --example pixels -- --hover --images=cells` and move the pointer across the [tide chart](examples/pixels.rs). The marker tracks the nearest reading. Press q to exit. Input precision is independent of graphics output. The mouse API itself works without the `pixels` feature.

1. Pass `Options { mouse: true, ..Default::default() }` to the app runner. Use a full-screen session.
2. Return `MouseOptions { hover: true, pixels: MousePixelMode::Auto }` from `App::mouse_options(&self)`. This is read once at startup. For hover alone, set `pixels` to `MousePixelMode::Off`. Unpressed motion arrives as `MouseKind::Move` with `Button::None`.
3. Override `App::mouse_event(&mut self, event: Event, pixels: Option<MousePixels>) -> Action` for precision input. The default forwards each mouse event to `event` once. Use `event.mouse_position(pixels)` for fractional cell coordinates at the pixel center or, without a report, the cell center. Integer `Event::Mouse` coordinates stay in cells. Check bounds before indexing because a release can land outside the grid.

`Auto` probes local Kitty on Linux and macOS. SSH, multiplexers, controlling terminals and Windows use cells in this mode. Use `ZeroBased` or `OneBased` only if you know the terminal’s pixel origin. Either still requires a confirmed mode switch and an integral cell size. `TestScreen::feed` and `dispatch` deliver ordinary cell reports. For precise synthetic input, use `screen.dispatch_mouse(event, Some(pixels))?` with a pixel mode enabled, as in the [chart test](examples/pixels.rs). All four pixel values must fit in 16 bits, with positive cell dimensions and zero-based coordinates in the event's cell. Invalid input returns an error before reaching the app. The standalone `event.mouse_position` helper falls back to the cell center for malformed reports.

For a stretched chart, save `ui.pane_map(area)` each draw. Its `area` is the visible rectangle and its `width` and `height` are the recommended raster size. For an existing bitmap use `PaneMap::new(visible_area, width, height)` with its actual size. In `mouse_event`, `pane.pointer(event, pixels)` returns local pixel coordinates or `None` outside. For a captured drag, use `pane.pointer_with_mode(event, pixels, MapMode::Clamp)`. Use `pane.project(x, y)` to place a cell label beside a raster point.

## Distinguish a click from a drag

Keep one `Gesture::default()` per target and call `gesture.sync(ui.view(area).bounds())?` after layout. Keep an `Instant::now()` as your app's time origin. For each event, pass `start.elapsed().as_millis() as u64` to `gesture.handle(event, now_ms)?`, or use `gesture.handle_with_pixels(event, pixels, now_ms)?` with the optional report from `mouse_event`. No redraw timer is needed.

For example, on a chart, save the point on `Pressed`, preview a range on `Dragged`, then commit the range on `Released`. Use the release coordinates even if no motion event arrived. On `Clicked`, select a point immediately and zoom when `gesture.clicks() == 2`. Also offer a keyboard command for zoom. The default groups up to three clicks with matching modifiers and precision, within 400 ms of the previous release and three pixels per axis in the same cell. Use `Gesture::new(0, 3)` to disable grouping.

Forward captured motion and release outside the area. Call `gesture.cancel()?` if capture is lost or the target is replaced. Discard previews on `Cancelled`, including from `sync`. Forward keys, blur and paste start to the gesture as well as their usual handlers.

## Adjust a value with a slider

Keep a `Slider::new(100, 40)?` in your app. Draw it with `volume.draw(ui, track, Axis::Columns, focused, Theme::default())?`. Use `Axis::Rows` for a vertical track that increases upward. Forward keys to the focused slider with `volume.handle(event)?`. Arrows step by one, Shift+arrows step by a page, and Home and End jump to the limits.

Register the track with `FocusRegion::capture()` so a drag can finish outside. Forward mouse input with `volume.handle_with_pixels(event, pixels)?` and redraw on any result except `SliderResult::Ignored`. Show `volume.value()` during `Preview` and save it on `Changed`. Escape, focus loss and track changes restore the previous value. Call `volume.cancel()?` if the router drops capture.

## Keep the editor visible on narrow screens

Call `arrange` with an absolute rectangle on every resize. Here a 24-column editor is required. The action pane has higher priority than the sidebar. At 35 columns, only the editor, a one-cell gap and the action pane fit.

```rust
use tidal_kit::{arrange, Axis, Rect, Result, TrackSpec};

fn main() -> Result<()> {
    let panes = [
        TrackSpec { min: 12, max: 16, priority: 1, ..Default::default() },
        TrackSpec { min: 24, ..Default::default() },
        TrackSpec { priority: 2, ..TrackSpec::fixed(10) },
    ];
    let plan = arrange(Rect::new(0, 0, 35, 8), Axis::Columns, 2, &panes)?;
    assert!(plan.fits);
    assert_eq!(plan.rects[0], Rect::default());
    assert_eq!(plan.rects[1], Rect::new(0, 0, 24, 8));
    assert_eq!(plan.gap, 1);
    Ok(())
}
```

Use the same rectangles for drawing and mouse input. Hidden panes keep their indices. If `fits` is false, all rectangles are empty and you can draw a compact fallback. Use `Axis::Rows` to stack panes. No screen is needed.

## Resize two panes

Keep a `Split` for each divider. It returns three rectangles in absolute cells. Your app paints them. Try this in a binary crate with the local dependency. Run `cargo run --offline` in a terminal.

```rust
use tidal_kit::{run_standalone, Action, Align, App, Event, Key, NarrowPane, Options,
                Result, Split, SplitOptions, Style, Theme, Tidal};

struct Preview(Split);

impl App for Preview {
    fn draw(&mut self, ui: &mut Tidal) -> Result<()> {
        let panes = self.0.layout(ui.area(), SplitOptions {
            min_first: 8, min_second: 12, initial_percent: 40,
            narrow: NarrowPane::Second, ..Default::default()
        })?;
        let theme = Theme::DUSK;
        ui.clear(theme.bg);
        ui.label(panes.first, "Files", Align::Center, theme)?;
        ui.fill(panes.divider, '│', Style::new(theme.accent, theme.bg));
        ui.label(panes.second, "Preview", Align::Center, theme)
    }

    fn event(&mut self, event: Event) -> Action {
        let dragging = self.0.dragging();
        if self.0.handle(event, true) || dragging != self.0.dragging() {
            Action::Redraw
        } else if matches!(event, Event::Key { key: Key::Escape, .. }) {
            Action::Quit
        } else {
            Action::Ignore
        }
    }
}

fn main() -> Result<()> {
    run_standalone(&mut Preview(Split::default()), Options { mouse: true, ..Default::default() })
}
```

Drag the divider or press Left and Right. Hold Shift for five cells. Enter resets the position. Esc undoes a drag or exits. Below 21 columns only Preview remains. Widen the window to recover the previous split. Use `axis: Axis::Rows` for stacked panes and Up or Down to adjust them.

The example has only one focusable control. In a larger app pass `true` only for the focused divider. Forward pointer releases, Escape, focus loss and paste start even during a drag outside the divider. Focus loss and paste start can cancel a drag without consuming the event. Continue dispatching them to other controls.

## Add Tidal to an existing CLI

Start in the directory containing your app’s `Cargo.toml`. Choose **one** of these ways to create `third_party/tidal`. Use a fresh destination.

**Standalone archive.** No Python, Zig or full SDK is needed. On Linux x86-64, put the archive and its trusted checksum file in the app root. Verify the checksum before extracting.

```sh
file=tidal-kit-rust-2.1.0-linux-x64.tar.gz
sha256sum -c "$file.sha256" &&
  mkdir -p third_party &&
  mkdir third_party/tidal &&
  tar -xzf "$file" --strip-components=1 -C third_party/tidal
```

For ARM64 use the `linux-arm64` or `macos-arm64` package. On macOS, replace `sha256sum -c` with `shasum -a 256 -c`.

**Full SDK or checkout.** With Python 3.9+ and the SDK in `../tidal-kit` beside your app, generate the dependency. For a local build, append `--prefix ../tidal-kit/zig-out` to select it even if `dist/` contains an older SDK.

```sh
mkdir -p third_party
python3 ../tidal-kit/tools/new.py rust third_party/tidal --library
```

**Connect your app.** In either case, add this entry under `[dependencies]` in your app’s `Cargo.toml`.

```toml
tidal-kit = { path = "third_party/tidal" }
```

Keep the entire directory with your app. The included `tidal-target.txt` selects static linking automatically. Existing manifests with `features = ["static"]` also work. With any other dependencies cached, build your app and the local API guide from the app root.

```sh
unset TIDAL_LIB_DIR
cargo build --offline
cargo doc --offline
```

Open `target/doc/tidal_kit/index.html` for the local API guide. Use `tidal_kit` in imports. Try the example in `third_party/tidal/README.md` and run `cargo run --offline`. The [picker](examples/pick.rs) shows how `pick_standalone(&labels, terminal)?` returns the original zero-based index in `Some`, or `None` on cancellation.

**Distributing your CLI.** Ship a binary built with the matching static archives for each target, or distribute the source tree including `Cargo.lock` and the whole generated dependency. From a checkout for the matching target, users can run `cargo install --path . --locked`. Include the license and notices, plus the Inter license if you enable pixel graphics.

**Package the dependency for offline use.** From a clean `--library` directory outside any Cargo workspace on the matching target, run `cargo package --offline`. Add `--features pixels` to verify pixel support too. Both commands include the target marker, the target’s static libraries, headers and licenses. The default output is `target/package/tidal-kit-2.1.0.crate`. Keep each target's file separate because Cargo uses the same filename for every platform. Unpack it with `tar -xzf tidal-kit-2.1.0.crate` and point the path dependency at the extracted directory. The full SDK's `bindings/rust` directory by itself lacks the bundled libraries.

Keep the extracted dependency's `.gitignore`. It lets Git track the bundled archives even if the project ignores `*.a` or `*.lib`. If Git ignores an entire parent directory such as `vendor/`, use a tracked location such as `third_party/tidal` instead. Check that `git ls-files third_party/tidal` lists all bundled native files before sharing the project.

Registry publication is disabled for this local dependency. Packaging your **app** with `cargo package` does not bundle its path dependencies. Cargo rejects a versionless path dependency and strips the path from a versioned one, which then requires a registry crate.

**Direct SDK path.** If you keep the full SDK alongside your app and point Cargo directly at `bindings/rust`, the default is shared linking. For static linking use this dependency entry instead.

```toml
tidal-kit = { path = "../tidal-kit/bindings/rust", features = ["static"] }
```

For input from a pipe, see [Choose](examples/choose.rs). It keeps stdout free for the result and draws on the controlling terminal on Linux and macOS or the attached console on Windows. The full SDK includes an end-to-end selection test in `docs/RUST-COMPONENTS.md` and manual-clock examples in `docs/TEST-SCREEN.md`.

## Choose the target library

If you see `undefined symbol: tidal_hint_guide`, check which library the operating system loads at runtime. Point it to the same build you linked. An older library can report ABI 1 and still lack this function.

`TIDAL_LIB_DIR` overrides automatic lookup. Set it to the absolute directory containing the target library, or unset it before switching targets. When linking directly to this SDK, Cargo checks `zig-out/lib` first for native builds. Cross builds skip that directory and use `dist/<platform>/lib`. For example, with an ARM64 Rust standard library and cross linker configured, run this from `bindings/rust` in the full SDK to use `dist/linux-arm64/lib`.

```sh
unset TIDAL_LIB_DIR
cargo build --locked --offline --features static --target aarch64-unknown-linux-gnu --example jobs
```

The generator uses `zig-out` automatically only when the host core archive is absent from `dist`. To force a checkout build, pass `--prefix zig-out` from the checkout root or an absolute path to that build prefix from your app. Standalone archives, generated apps and `--library` dependencies each contain a single target. To switch targets, unpack the matching archive or generate a fresh dependency with the corresponding SDK flag, such as `--target linux-arm64`, and update your Cargo path.

For shared linking, use the full SDK binding without the `static` feature. Select the matching library directory at build time with `TIDAL_LIB_DIR`. At runtime, make the same library available to the loader, for example through `LD_LIBRARY_PATH` on Linux or `DYLD_LIBRARY_PATH` on macOS. On Windows x64 MSVC, link with `tidal.lib` and place `tidal.dll` beside your executable. With `pixels`, also link `tidal_pixels.lib` and place `tidal_pixels.dll` alongside it.

## Draw images in a terminal

If you already have packed RGB24 bytes, the core binding can display them directly. Call `ui.draw_rgb(ui.area(), &rgb, width, height, ImageOptions::default())?` in `App::draw`, then add labels or controls over the image. Supply exactly three bytes per pixel in row order. The grid clips the destination, fits the image inside it and tracks changes with the rest of the frame.

The default uses Unicode quadrant blocks and preserves the image’s aspect ratio on black. Choose `ImageFit::Cover` to crop or `ImageFit::Stretch` to fill the area. For frequent updates, try `ImageMode::Half` to sample two colors per cell. Set `ui.set_mode(Mode::Mono)?` before drawing a text snapshot to get ASCII brightness levels.

### Size a generated chart

Call `ui.measure_image(area)` just before drawing. The core API returns `None` for an empty or fully clipped pane. Otherwise, `ImageMetrics` describes its visible size for this frame.

Inside a custom control, pass the same local rectangle to `canvas.measure_image(area)` and `canvas.draw_rgb(area, &rgb, w, h, options)?`. Both clip to the canvas before fitting. A fully clipped rectangle returns `None` and draws nothing. With the `pixels` feature, `image.draw_to_canvas(&mut canvas, area, options)?` borrows the RGB data directly.

- `width` and `height` are target pixels. `PaneKind::Measured` uses reported terminal dimensions or an explicit Sixel cell size. `Estimated` and `Cells` use 8 × 16 pixels per cell.
- Allocate the bitmap using `raster_width` and `raster_height`. They preserve the aspect ratio within 4,096 pixels per axis and 1,048,576 pixels total. Cell rendering starts with four by eight samples per cell.

The [tide chart](examples/pixels.rs) reuses its `PixelSurface`, resizes only when the raster dimensions change and uses `ImageFit::Stretch` to cover the pane. Resizing a window changes the plot’s proportions while the marker stays round. A target size does not guarantee graphics output. Complex overlays or allocation failures can still trigger cell fallback.

### Reuse a static cell preview

When only a menu or cursor changes, replay the image cells and draw the overlay last. A `Layer` owns the copied glyphs and styles, so replay skips image sampling. Create a new preview when the source or fitting options change. This example also checks the current size and color mode. Native image placements still need `draw_rgb` each frame.

```rust
use tidal_kit::{ImageOptions, Layer, Mode, PaneKind, Rect, Result, Tidal};

struct Preview<'a> {
    rgb: &'a [u8],
    size: (u32, u32),
    cached: Option<(Mode, Layer)>,
}

impl Preview<'_> {
    fn draw(&mut self, ui: &mut Tidal, pane: Rect) -> Result<()> {
        let (w, h) = self.size;
        let area = ui.area().intersection(pane);
        let Some(metrics) = ui.measure_image(area) else { return Ok(()) };
        if metrics.kind != PaneKind::Cells {
            return ui.draw_rgb(area, self.rgb, w, h, ImageOptions::default());
        }
        if let Some((mode, layer)) = &self.cached {
            if *mode == ui.mode() && (layer.width(), layer.height()) == (area.w, area.h) {
                return ui.draw_layer(area, layer, Default::default());
            }
        }
        ui.draw_rgb(area, self.rgb, w, h, ImageOptions::default())?;
        self.cached = Some((ui.mode(), ui.capture_layer(area)?));
        Ok(())
    }
}

fn main() -> Result<()> {
    let mut ui = Tidal::new(24, 5)?;
    let rgb = [255, 0, 0, 0, 0, 255];
    let mut preview = Preview { rgb: &rgb, size: (2, 1), cached: None };
    let pane = ui.area();
    for frame in 0..2 {
        ui.clear(0);
        preview.draw(&mut ui, pane)?;
        assert_eq!(ui.render()?.is_empty(), frame == 1);
    }
    Ok(())
}
```

Capture allocates storage proportional to the clipped cell count. A pending high-resolution image or an allocation failure returns `Error::LayerCapture`. For scrolling, set `LayerOptions::source_x` and `source_y` in cells. Partial glyphs are skipped. Use `skip_spaces: true` for a text overlay with transparent plain spaces, including colored spaces. Leave it off for image backgrounds.

### Opt into high-resolution panes

Return `ImageProtocol::Auto` from `App::image_protocol` or set `SessionOptions::image_protocol` for a host-driven loop. The runtime reads the preference once at startup. This works with raw RGB and requires only the core library.

```rust
use tidal_kit::{Action, App, Event, ImageOptions, ImageProtocol, Result, Tidal};

struct Preview {
    rgb: Vec<u8>,
    width: u32,
    height: u32,
}

impl App for Preview {
    fn image_protocol(&self) -> ImageProtocol {
        ImageProtocol::Auto
    }

    fn draw(&mut self, ui: &mut Tidal) -> Result<()> {
        let mut area = ui.area();
        if area.h > 1 {
            area.h -= 1;
            ui.text(0, area.h, "Any key to exit", Default::default())?;
        }
        ui.draw_rgb(area, &self.rgb, self.width, self.height, ImageOptions::default())
    }

    fn event(&mut self, event: Event) -> Action {
        match event {
            Event::Key { .. } => Action::Quit,
            _ => Action::Ignore,
        }
    }
}
```

`Cells` is the default. `Auto` uses Kitty Graphics on recognized local Kitty and Ghostty terminals. It falls back to cells over SSH, in a multiplexer, in an inline prompt or when using the controlling TTY. It never selects Sixel. A nonempty `NO_COLOR` starts the renderer in monochrome and keeps images in cells.

Request `ImageProtocol::Kitty` or `ImageProtocol::Sixel` only on a known compatible terminal. Both require full-screen standard I/O. Combining either with inline or controlling TTY options returns `Error::InvalidTerminalOptions` before opening the terminal.

For Sixel, check that your terminal has private color registers, positions graphics at the cursor and erases them when text covers them. Reserve at least six pixels below the pane, typically one footer row as above. Insufficient space or an image wider or taller than 4,096 pixels or larger than 1,048,576 pixels gives cell output.

By default, Sixel uses `TIOCGWINSZ` on Linux and macOS. If the reported window does not divide evenly into cells or measurement is unavailable, the runtime draws cells. Some terminals include borders in the measurement. If you know the exact cell size excluding borders, implement `fn sixel_cell(&self) -> Option<(u16, u16)> { Some((12, 24)) }` on your `App` or call `session.set_sixel_cell(Some((12, 24)))?` before the first poll. This overrides measurement even on Windows, where you must verify terminal support first. Both dimensions must be 1–256 pixels, width first. A screen exceeding 65,535 pixels on either axis uses cells.

Update the size whenever the font or zoom changes. The app loop checks it before every draw, so request a redraw after updating your model. The session setter schedules a redraw itself. Pass `None` to restore automatic measurement.

Reissue each image inside every `App::draw`. The runtime manages up to eight pixel panes and removes retired placements. Extra images and panes that exceed memory limits use cells.

Draw menus and labels after the image. With Kitty Graphics or Sixel, a partly covered pane can keep its visible pixels if the runtime can divide the exposed area into at most 16 rectangles. Each cell must span a whole number of pixels on both axes of the transferred bitmap. Otherwise the exposed area uses cells. Kitty can update placements without uploading cached RGB tiles again. Sixel sends new crops with a shared palette when the menu moves.

Let the app loop present the frame. `ui.snapshot()` and `ui.snapshot_svg(options)` preview queued images as cells, preserving both the graphics and the next ANSI diff. Standalone `ui.render()` resolves the panes to cells for that frame. `TestScreen` always uses cells.

### Paint a chart or load a PNG

Enable the optional `pixels` feature for the drawing canvas, PNG thumbnails and Kitty Graphics encoding. From `bindings/rust` in a full SDK or checkout with static libraries, run the [tide chart](examples/pixels.rs).

```sh
cargo run --offline --features static,pixels --example pixels -- --snapshot
cargo run --offline --features static,pixels --example pixels
cargo test --offline --features static,pixels
cargo doc --offline --features static,pixels --no-deps
```

The first command prints a monochrome chart without opening a terminal. In the interactive chart, press Left or Right to inspect the next reading and q to quit. The interactive example uses `--images=auto` by default. Append `-- --images=cells` for portable output. On a known compatible terminal append `-- --images=kitty` or `-- --images=sixel`. For known 12×24 pixel cells, use `-- --images=sixel:12x24` and restart the example with the new size after a font change. Try `NO_COLOR=1 cargo run --offline --features static,pixels --example pixels` to inspect the monochrome fallback.

Keep the SDK files together. Linux and macOS use `libtidal_static.a` and `libtidal_pixels_static.a`. Windows x64 MSVC uses `tidal_static.lib` for both APIs. Bundled dependencies with `tidal-target.txt` select static linking automatically, so use `features = ["pixels"]` in your path dependency. With a shared SDK, use `pixels` alone and make both `tidal` and `tidal_pixels` available to the loader. To build both shared libraries from source, run `zig build native pixels -Doptimize=ReleaseSafe` at the repository root.

```rust
use tidal_kit::{ImageOptions, PixelRect, PixelSurface, Result, Tidal};

fn main() -> Result<()> {
    let mut image = PixelSurface::new(240, 120)?;
    let mut canvas = image.canvas();
    canvas.gradient(PixelRect::new(0., 0., 240., 120.), 0x101828, 0x173c65, 255)?;
    canvas.with_clip(PixelRect::new(40., 20., 160., 80.), |c| {
        c.glow(120., 60., 95., 0x70f4ce, 230)?;
        c.circle(120., 60., 18., 0xffdb95, 255)
    })?;

    let mut ui = Tidal::new(60, 15)?;
    let area = ui.area();
    image.draw_to(&mut ui, area, ImageOptions::default())?;
    assert!(!ui.render()?.is_empty());
    Ok(())
}
```

Use `image.rgb()` to borrow pixels and `image.rgb_mut()` to edit them directly. The canvas borrows the image exclusively. Its `with_clip` method restores the previous clip after success, an error or panic unwinding. All drawing coordinates stay absolute.

To export the whole image as a lossless RGB8 PNG, pass `image.encode_png()?` directly to a writer. This borrows the same output buffer as Kitty. Use `.to_vec()` for a snapshot that survives further painting. Large exports can exceed the decoder's 16 MiB input limit.

To open a thumbnail from memory, call `PixelSurface::from_png(&bytes, PngOptions::default())?`. The default fits within 1280 × 960 on white. Use `image.load_png(&bytes, options)?` to replace the image only on success. Match `Error::Pixels(PixelError::PngTooLarge)` to report an oversized file or source image separately from malformed data. The decoder accepts static non-interlaced 8-bit PNGs up to 16 MiB and 16,777,216 source pixels.

When managing terminal output yourself on a known Kitty Graphics terminal, `image.kitty(id, cols, rows)?` returns borrowed bytes for placement at the cursor. Allocate a unique nonzero ID and send `image.remove_kitty(id)?` to delete it. The host controls output. Copy with `.to_vec()` if the bytes must outlive the borrow.

### Present shortcuts in a live terminal

**New in 2.1.0.** Return `ImageProtocol::Auto` from `App::image_protocol` to enable terminal graphics. Create a dedicated `let mut scratch = PixelSurface::new(1, 1)?;` once. In each draw, use `let layout = ui.present_hint_bar(area, &items, options, &mut scratch)?;` on either `Tidal` or a nested `Canvas`. Use the returned cell layout for pointer events.

This paints ordinary shortcuts first and queues high-resolution artwork when the terminal and glyphs support it. The overlay may resize and overwrite the scratch image. Snapshots retain the text. Headless and monochrome draws skip the image and leave the scratch surface intact.

### Draw a shortcut bar on a pixel surface

**New in 2.1.0.** Use `image.hint_bar(area, 10, 24, &items, options)?` on a `PixelSurface` or clipped `PixelCanvas`. The integer `Rect` is in absolute pixels. `Some(layout)` includes the same `layout.cells` as a terminal bar with `area.w / 10` columns and `area.h / 24` rows. Pass absolute pixels to `layout.hit(x, y)`. Use `layout.rect(slot.key)` to project a cell rectangle before clipping.

If a visible glyph is unavailable or the type is too small, the call returns `None` and leaves the surface untouched. Draw `ui.hint_bar(dest, &items, options)?` in a terminal rectangle with the same column and row budget. A successful draw with no visible shortcuts still returns `Some(layout)`.

### Measure localized pixel labels

With the `pixels` feature, this example centers a label by its ink bounds and aligns its baseline at y=22. Run it first without an argument, then pass a matching `labels.tka` as the first argument. For a font containing 海 and 月, `missing` drops from two to zero and `fallback` becomes two.

```rust
use tidal_kit::{PixelFont, PixelSurface};

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let mut image = PixelSurface::new(128, 32)?;
    if let Some(path) = std::env::args_os().nth(1) {
        image.set_atlas(&std::fs::read(path)?)?;
    }
    let label = "海月 42";
    let font = PixelFont::new(16.);
    let m = image.metrics(label, font)?;
    let x = ((128. - m.left - m.right) / 2.).round();
    let advance = image.canvas().text(x, 22. - m.baseline, label, font, 0xffffff, 255)?;
    let png = image.encode_png()?;
    println!("advance={advance:.2} fallback={} missing={} PNG bytes={}",
             m.fallback, m.missing, png.len());
    Ok(())
}
```

To generate the file from a font you can redistribute, run `python3 src/fonts/coverage.py --font /path/to/font.otf --size 16 --chars "海月" --out labels.tka` in the source checkout. Only generation needs Pillow. Include any required font notices.

`set_atlas` copies up to 16 MiB. The masks apply at exact sizes for both weights and survive resizing and PNG loads. A failed replacement keeps the previous atlas. Redraw after `set_atlas` or `clear_atlas`. `PixelFont::measure` uses only the built-in font. Both `PixelSurface::metrics` and `PixelCanvas::metrics` include the atlas and accept up to 4,096 UTF-8 bytes. Bounds can extend beyond the advance and are all zero for text without ink.

### Paint a color scale

Use `Gradient` for linear, radial or clockwise sweep gradients. With
the `pixels` feature, this example draws a rounded scale and checks
the color at its center.

```rust
use tidal_kit::{
    Gradient, GradientKind, GradientSpread, GradientStop, PixelRect, PixelSurface, Result,
};

fn main() -> Result<()> {
    let mut image = PixelSurface::new(241, 24)?;
    let stops = [
        GradientStop { offset: 0., color: 0x173c65, alpha: 255 },
        GradientStop { offset: 0.5, color: 0x70f4ce, alpha: 255 },
        GradientStop { offset: 1., color: 0xffdb95, alpha: 255 },
    ];
    let g = Gradient::new(GradientKind::Linear, GradientSpread::Pad,
                          (0.5, 0.), (240.5, 0.), &stops)?;
    let bar = PixelRect::new(0., 0., 241., 24.).rounded(8.);
    image.canvas().paint_rect(bar, &g, 255)?;
    assert_eq!(image.color_at(120, 12), Some(0x70f4ce));
    assert_eq!(g.sample(120.5, 12.5)?, (0x70f4ce, 255));
    Ok(())
}
```

Use 2–16 stops in order. Equal offsets create a sharp edge. Reuse `&g`
with `fill_gradient` and `stroke_gradient` to keep the scale aligned across
transformed paths. Sampling returns color and alpha at the exact point
before coverage and overall opacity.

### Align an RGB trace with a terminal brush

Draw the cell lane with `brush.draw(&mut ui, lane, &samples, Default::default())?`. Its `TracePlot` supplies both the clipped width and the vertical scale. If `plot.extent()` returns `Some(extent)`, set `PixelTraceOptions { columns: plot.area.w, ..Default::default() }` and call `image.canvas().trace(pixel_area, &samples, extent, options)?`. Use an integer `Rect` in absolute pixels. The stroke respects the active clip and leaves the background intact. Nonfinite samples break the line.

For exact pointer correspondence, display the raster over the same lane with a whole number of pixels per cell, at least two horizontally. Pass the event and optional pixel report to `brush.handle_with_pixels`. For a selected index `i`, `trace.point(i, samples[i])` returns the pixel center for a marker, or `None` for a gap or a value outside the scale. The projection keeps no sample or canvas references. See the runnable example in the API docs for `PixelCanvas::trace`.

### Zoom around the pointer

With `pixels` enabled, keep an `ImageViewport` alongside the original image. This preview starts with the whole image fitted into an 80 × 80 target. Zooming holds the marked source pixel under the pointer when the image bounds allow it.

```rust
use tidal_kit::{PixelSurface, Result, Sampling};

fn main() -> Result<()> {
    let mut source = PixelSurface::new(160, 80)?;
    source.canvas().pixel(81, 41, 0xffbd70, 255)?;
    let mut view = source.viewport(80, 80)?;
    let mut preview = PixelSurface::new(96, 96)?;

    // The pointer is over pixel (48, 48). The target starts at (8, 8).
    let (x, y) = (48.5 - 8., 48.5 - 8.);
    assert_eq!(view.pixel_at(x, y)?, Some((81, 41)));
    view.zoom_at(4., x, y)?;
    assert_eq!(view.pixel_at(x, y)?, Some((81, 41)));
    preview.canvas().draw_view(&source, &view, (8, 8), Sampling::Auto, 255)?;
    let i = 3 * (48 * 96 + 48);
    assert_eq!(&preview.rgb()[i..i + 3], &[0xff, 0xbd, 0x70]);
    Ok(())
}
```

- **Coordinates.** Convert terminal input to preview pixels first. Subtract the target origin before calling `pixel_at` or `zoom_at`. A margin or outside point returns `Ok(None)` from `pixel_at`. Use `project` and `unproject` for continuous positions, including offscreen annotations.
- **Interaction.** `view.drag(dx, dy)?` moves the picture by a target-pixel displacement. `view.move_to(x, y)?` centers on a source point as far as the bounds allow. `view.zoom()` is relative to fit. `view.scale()` is target pixels per source pixel. Use `resize` to keep the zoom when layout changes and `reset` to fit again.
- **Drawing.** `Auto` averages the source area when shrinking and keeps sharp pixels when enlarging. Use `Nearest` to inspect individual pixels or `Linear` for bilinear filtering. Reuse the preview between frames. Clear it first if the margins need a fresh background.

The viewport stores geometry alone. Construct a new one when the source dimensions change. Keep source and destination surfaces separate. Use the matching Tidal Pixels library from the SDK. Older ABI 1 binaries may lack the viewport functions.

### Reuse a vector path

With `pixels` enabled, compile a shape once, then reuse it across frames and surfaces. This example draws two markers and checks a point on each. Use the same transform for drawing and for pointer coordinates mapped into image pixels.

```rust
use tidal_kit::{FillRule, PathCommand as P, PixelSurface, Result, Transform, VectorPath};

fn main() -> Result<()> {
    let marker = VectorPath::new(&[
        P::move_to(0., 8.),
        P::quadratic_to(-6., 2., -6., -1.),
        P::cubic_to(-6., -9., 6., -9., 6., -1.),
        P::quadratic_to(6., 2., 0., 8.),
        P::close(),
    ])?;
    let mut image = PixelSurface::new(48, 24)?;
    let mut canvas = image.canvas();
    for x in [12., 36.] {
        let pose = Transform::IDENTITY.translate(x, 12.);
        canvas.fill_path(&marker, pose, FillRule::EvenOdd, 0x64ced3, 220)?;
        canvas.stroke_path(&marker, pose, 1.5, 0xffdf97, 255)?;
        assert!(marker.contains(x, 12., pose, FillRule::EvenOdd)?);
        assert!(marker.contains_stroke(x + 6., 11., pose, 1.5)?);
        let bounds = marker.stroke_bounds(pose, 1.5)?.unwrap();
        assert!(bounds.contains(f64::from(x) + 6., 11.));
        let snap = marker.nearest(x + 6., 11., pose)?.unwrap();
        let local = pose.inverse()?;
        assert_eq!(local.try_apply(snap.x, snap.y)?, (6., -1.));
        assert_eq!(local.apply_vector(1., 2.)?, (1., 2.));
    }
    Ok(())
}
```

- **Arcs.** Start a contour with `move_to` or `arc`, including after `close()`. For a quarter ellipse, `P::arc(20., 12., 10., 6., 0., std::f32::consts::FRAC_PI_2)` runs clockwise from (30, 12) to (20, 18). Supply positive radii and a signed sweep of at most one turn in radians. An open contour connects to the arc’s first point. A zero sweep stops there. A pixel library that predates this command can return `PixelError::Path` even for a valid arc.
- **Geometry.** Fills close open contours. Strokes close only on `close()` and use round caps and joins. `EvenOdd` cuts a hole in nested contours regardless of direction. With `NonZero`, wind the inner contour in the opposite direction.
- **Coordinates.** `scale`, `rotate` (radians, clockwise on screen) and `translate` apply in written order. Stroke width stays in device pixels. Hit tests ignore clips, antialiasing and opacity. Check the visible area separately.
- **Snapping.** Cache `bounds(pose)?` or `stroke_bounds(pose, width)?` to reject distant markers. Inside the box, compare `nearest` centerline distance to half the stroke width plus any pick tolerance. Expand the cached box by the same tolerance. These queries return `None` for move-only paths. The marker above always has segments. Use the inverse to map positions with `try_apply` and drag deltas with `apply_vector`. Singular transforms still support picking but cannot be inverted.
- **Limits.** Use up to 1,024 commands and 1,024 flattened vertices. `VectorPath::with_tolerance(&commands, 0.1)` preserves more detail when zooming than the default 0.2 path units. Use the matching Tidal Pixels library from this SDK. Earlier ABI 1 libraries may lack the path symbols.

## Plot irregular sensor readings

Use a linear time axis for uneven sample intervals and a descending log axis for positive readings. This headless scatter plot keeps timestamps paired with measurements even when a sensor misses a sample. It works without the `pixels` feature.

```rust
use tidal_kit::{Result, Scale, Style, Tidal};

fn main() -> Result<()> {
    let mut ui = Tidal::new(47, 9)?;
    let time = Scale::linear((0., 10.), (6., 46.))?;
    let counts = Scale::log((1., 10_000.), (8., 0.))?;
    let mut seconds = [0., 0.5, 2., 5., 6., 10.];
    let mut readings = [1., 3., 80., f64::NAN, 450., 7600.];
    time.project_in_place(&mut seconds)?;
    counts.project_in_place(&mut readings)?;

    let mut labels = [0.; 5];
    for &value in counts.ticks(&mut labels) {
        let row = counts.project(value).unwrap().round() as u32;
        ui.text(0, row, &format!("{value:>5}"), Style::default())?;
    }
    for (x, y) in seconds.into_iter().zip(readings) {
        if x.is_finite() && y.is_finite() {
            ui.text(x.round() as u32, y.round() as u32, "*", Style::default())?;
        }
    }
    println!("{}", ui.snapshot()?);
    Ok(())
}
```

For live charts, keep the source data and call `time.project_into(&seconds, &mut columns)?` with a reusable, equal-length buffer. Each batch handles up to 1,048,576 samples. Map a click back to seconds with `time.invert(f64::from(column))`. A click in the label margin returns `None`.

For a dense line, pass the **original data** to `time.points(&counts, &seconds, &readings)?`. Times must be finite and nondecreasing. Repeated timestamps are valid. Each rounded x column retains up to four samples in source order, covering its endpoints and extrema. Start a new stroke whenever `point.move_to()` is true to avoid joining gaps. Use `point.index()` for the original row, or `time.nearest(&seconds, pointer_x)?` to inspect a reading even if it was omitted from the line. For repeated draws, reuse a vector with `time.points_into(&counts, &seconds, &readings, &mut points)?`.

If a linked `Brush` shows a different window of samples, rebase the half-open selection to its local indices. After syncing the new window, use `brush.set_directional(Some(first..end), true)?` to keep the cursor on the first sample of a right-to-left selection. Pass `false` for the last sample.

## Draw a clickable bar chart

Pass a slice of `Bar` values to `ui.diverging_bars(area, &bars, BarOptions::default())?`. Each bar has unsigned `up` and `down` magnitudes and a `muted` flag. For example, use `Bar { up: 24, down: 7, muted: false }` for 24 additions and seven deletions. Set `selected: Some(i)` to highlight a zero-based source index. Use `logarithmic: true` for large differences in scale or `monochrome: true` to choose glyphs that indicate direction without color. A monochrome renderer selects these glyphs automatically and suppresses color escapes. Use `Theme::DUSK` for widgets beside the chart.

Keep the returned `Plot` until the next draw. On a mouse press, `plot.at(x, y)` returns an optional half-open source range. Narrow charts group neighboring bars, so a single click may cover several items. Use `plot.band(i)` to position a tooltip for item `i`. See the [widget tests](tests/widgets.rs).

## Add commands to a patch review screen

Create a [`DiffView`](src/diff.rs) with `DiffView::new(patch)?` and call `view.set_split(true)?` for paired changes. In `App::event`, match on `view.handle(event)`. Return `Action::Redraw` for `Ok(true)` and handle errors in your app. Use `view.draw(ui, area, theme)?`, then read `view.info()?` for counts, the selected unified row, hunk and horizontal offset. Below 72 columns the view automatically falls back to unified lines. The row and hunk indices are zero-based. Use n and p to jump between hunks and the left and right arrows to pan.

Use `view.draw_dusk(ui, area)?` for syntax colors, inline changes and a clickable hunk overview. After either draw method, pass absolute, zero-based grid coordinates from a mouse press to `view.select_at(x, y)` and redraw when it returns `true`. Clicking the right side of a paired change selects the addition.

Use `let found = view.find("CAFÉ", false)?;` to highlight the next matching context, removed or added line. Pass `true` to search backwards. Search uses Unicode simple case folding and wraps once. Redraw after a miss too, since it clears the highlight. Use `view.clear_match()` to remove the highlight without moving, or `view.select_row(row)` to restore a saved zero-based unified row. An invalid row returns `false` and leaves the view unchanged.

For a modal [`CommandPalette`](src/palette.rs), start with `CommandPalette::new(&[Command::new("Toggle split"), Command::new("Close")])?`. Both widgets copy their input. Keep the requested split setting in your app so a narrow window can remember it. While the palette is open, route all input to it and draw it last. Only `CommandResult::Chosen(0)` should toggle the layout in this example. `Disabled(i)` identifies the original command for feedback. Show its reason, keep the palette open and never dispatch its action. See the [component tests](tests/components.rs) for aliases, disabled commands, paste handling and layout changes.

### Attach a comment to a diff row

**New in 2.1.0.** Use this crate and its matching native library. The v2.0.0 download lacks `row`. Use the unified row index even after clicking a paired change. Skip hunk headers and missing-newline notes, which have no source line.

```rust
use tidal_kit::{DiffRow, DiffView, Result};

fn comment_target(view: &DiffView) -> Result<Option<DiffRow<'_>>> {
    Ok(view.info()?.selected
        .and_then(|index| view.row(index))
        .filter(|row| row.old_line.is_some() || row.new_line.is_some()))
}
```

Store `row.index` with the patch to reopen the comment via `select_row`. Both `index` and `hunk` are zero-based. Use `new_line` for additions or context and `old_line` for deletions. These are one-based. `row` returns `None` out of range. Copy `path` and `text` with `to_owned()` before changing or dropping the view if you need them later. Treat the path as a patch label only. Both strings can contain NUL or control characters, so escape them before writing directly to a terminal.

## Animate only while a value changes

Press Space to move the meter, then press it again mid-transition to reverse direction. Press q to quit. The meter requests another draw only while moving, so it needs no periodic tick.

```rust
use tidal_kit::{run_standalone, Action, App, Event, Key, Options, Result, Style, Tidal, Transition};

struct Meter { level: Transition, target: f64 }

impl App for Meter {
    fn event(&mut self, event: Event) -> Action {
        match event {
            Event::Key { key: Key::Character(' '), .. } => {
                self.target = 1.0 - self.target;
                Action::Redraw
            }
            Event::Key { key: Key::Character('q'), .. } => Action::Quit,
            _ => Action::Ignore,
        }
    }

    fn draw(&mut self, ui: &mut Tidal) -> Result<()> {
        let frame = ui.frame_info().unwrap();
        self.level.retarget(frame.seconds, self.target, 0.4)?;
        let sample = self.level.sample_frame(frame)?;
        ui.clear(0x101826);
        ui.progress(0, 0, ui.width(), sample.value as f32, Style::new(0x70f4ce, 0x253550));
        if sample.active { ui.request_frame(60)?; }
        Ok(())
    }
}

fn main() -> Result<()> {
    let mut app = Meter { level: Transition::new(0.)?, target: 1. };
    run_standalone(&mut app, Options::default())
}
```

Repeating the same target, duration and curve keeps the original timeline. Use `retarget_with_curve` for a preset such as `Bezier::LINEAR` or a custom `Bezier::new(x1, y1, x2, y2)?`. Times are monotonic seconds. During `App::draw`, requests accept 1–240 fps. The fastest request wins and an earlier redraw supersedes it. While unfocused or with reduced motion, requests return `Ok(false)`.

Set `TIDAL_REDUCED_MOTION` or `REDUCE_MOTION` to `1`, `yes`, `true` or `on` to settle transitions immediately with `sample_frame`. For deterministic tests use `TestScreen::set_reduced_motion(true)` and advance time with `step`. A plain `Tidal::new` outside an app has no frame clock. Use `transition.sample(seconds)?` there.

## Wake an idle screen from a worker

Run the [prime counter](examples/worker.rs) from `bindings/rust` with a matching native library.

```sh
cargo test --offline --features static --example worker
cargo run --offline --features static --example worker -- --exit-on-done
```

At **Ready**, press Enter. The worker counts the primes through 100,000. With `--exit-on-done`, the app restores the terminal and prints `Done   9592 primes through 100000`. With stdout redirected, this mode uses the controlling terminal or attached console for interaction. Omit `--exit-on-done` to keep the result on screen until Esc or q. Ctrl+C cancels. The worker can finish even while the terminal is unfocused. The test sends focus loss before Enter, delivers several updates per wake and checks both exit modes without a terminal.

### Adapt an existing CLI

Save this as `src/main.rs` in your CLI with the path dependency above. Run `cargo run --offline -- Cargo.toml src/main.rs` to check file metadata. Esc closes the screen. The worker sends one result per path. The UI sleeps between notifications and needs no timer.

```rust,no_run
use std::{env, fs, sync::mpsc::{sync_channel, Receiver}, thread};
use tidal_kit::{run_standalone_with_waker, Action, Align, App, Event, Key, Options, Result, Theme, Tidal, Waker};

struct Scan {
    inbox: Receiver<bool>,
    total: usize,
    checked: usize,
    failed: usize,
}

impl App for Scan {
    fn wake(&mut self) -> Action {
        let before = self.checked;
        for ok in self.inbox.try_iter().take(32) {
            self.checked += 1;
            self.failed += usize::from(!ok);
        }
        if before == self.checked { Action::Ignore } else { Action::Redraw }
    }

    fn event(&mut self, event: Event) -> Action {
        match event {
            Event::Key { key: Key::Escape, .. } => Action::Quit,
            _ => Action::Ignore,
        }
    }

    fn draw(&mut self, ui: &mut Tidal) -> Result<()> {
        let theme = Theme::default();
        ui.clear(theme.bg);
        let line = format!("{}/{} checked, {} failed   Esc close", self.checked, self.total, self.failed);
        ui.label(ui.area(), &line, Align::Left, theme)
    }
}

fn main() -> Result<()> {
    let paths: Vec<_> = env::args_os().skip(1).collect();
    let signal = Waker::new()?;
    thread::scope(|scope| {
        let sender = signal.clone();
        let (tx, inbox) = sync_channel(32);
        let mut app = Scan { inbox, total: paths.len(), checked: 0, failed: 0 };
        let worker = scope.spawn(move || -> Result<()> {
            for path in paths {
                if tx.send(fs::metadata(path).is_ok()).is_err() { break; }
                sender.notify()?;
            }
            Ok(())
        });
        let result = run_standalone_with_waker(&mut app, Options::default(), &signal);
        drop(app);
        worker.join().expect("worker panicked")?;
        result
    })
}
```

**Publish before notifying.** `Waker` is a thread-safe, cloneable signal. Store data in a channel or another synchronized structure. Multiple calls to `notify` can produce a single `App::wake`. This example drains up to the channel’s full capacity on each wake. If you process fewer items, notify again when more work remains. For a [job list](examples/jobs.rs), send an index and status and let `VirtualList` paint only visible rows.

**Release the receiver before joining.** Dropping the app releases a worker blocked on a full channel, including when opening the terminal fails. An in-flight I/O call still needs to finish. Use timeouts for operations that may block indefinitely.

**Handle failures.** `Waker::new` and `notify` return `Error::Waker` on native resource or signaling failure. Success can mean a wake is already pending. It does not guarantee a running receiver. If notification fails while the app is idle, Esc still lets you leave the loop and retrieve the worker error. Only one terminal session can run at a time.

**Test without timing races.** Enqueue results directly and call `TestScreen::wake()` to run the callback synchronously. It returns the callback’s action. Call `step` to paint. The harness does not consume a native waker.

## Test a resize

From `bindings/rust` in the full SDK, run `cargo test --offline --features static --example projects resize`. Projects checks that a resize between a press and release cannot confirm an action.

In your own `TestScreen` test, draw once with `screen.step(Duration::ZERO)?`, then call `screen.resize(32, 8)?` and step again. Check `screen.snapshot()?` for the visible rows. Repeat at the original size to check that the selection returns.

**New in 2.1.0.** Use the matching native library. Each `screen.feed(...)` represents one terminal read. If a bracketed paste opener spans two reads, the paste survives reflow when the same control keeps keyboard focus. If the `FocusRouter` owner changes, the screen drops the paste and an adjacent Enter in the read containing its closing delimiter. With `App::focused_input` enabled, changing window focus via `dispatch` also cancels a split opener or unfinished paste and suppresses an adjacent Enter or CRLF in that read. Send Enter in a separate call to test a fresh submission.

A changed hit map, resize or window focus change via `screen.dispatch(Event::Focus(...))` retires a mouse press or move split across reads. With a standalone parser, call `Parser::retire_pointer()` when targets change. This preserves partial keys, UTF-8 and bracketed paste. Older ABI 1 libraries ignore this action.

Each `TestScreen` call to `feed` represents one terminal read. In full-screen mode, a discarded left press or its late release also drops an immediately following Enter or CRLF in that read. Ctrl+Enter and Enter in a later read still arrive. Inline screens ignore mouse reports and keep the following keys. Use a matching native library for this behavior.

## Test an inline prompt

The headless `TestScreen` can simulate inline prompts on any host. Pass the physical terminal dimensions to `TestScreen::new` and `resize`. With `options.terminal.inline_rows = 3`, a 60 × 20 terminal gives the app a 60 × 3 grid. Resizing to 60 × 10 keeps the grid and forces a repaint because the prompt can move. Resizing to 60 × 2 clears and shrinks the grid. Set `options.mouse = false` for inline mode. In this checkout, both raw and synthetic mouse reports are ignored in an inline prompt because they have no reliable screen origin. The harness counts the grid diff from `Tidal::render` and skips terminal-specific cursor positioning and cleanup.
