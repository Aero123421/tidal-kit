# A searchable terminal view in Rust

Use [`pick`](../bindings/rust/examples/pick.rs) for a single menu. Use `Picker` when a selection drives another part of the screen. The [Projects app](../bindings/rust/examples/projects.rs) puts a Markdown preview beside the results and moves it below the list in a narrow terminal. In the list, Enter prints the original label. Esc or Ctrl+C exits without printing.

Using a standalone Rust archive? [Unpack the dependency](INSTALL-NATIVE.md#choose-a-package) and skip to [the headless example](#test-a-selection-in-your-own-app). The named examples such as Projects and Jobs are in the full SDK.

The Dusk theme pairs the preview with a [seven-day chart](CHARTS.md) of sample additions and deletions for the selected file. The bars and totals update when the selection changes. At small sizes Markdown takes priority. Below 24 columns or 10 rows the picker fills the screen.

## Try Projects

Start at the root of the full SDK ZIP with Rust 1.74+, Cargo and a native linker. It includes static libraries for Linux x86-64, Linux ARM64, macOS ARM64 and [Windows x64 MSVC](../bindings/rust/README.md#windows-x64-preview). Unset `TIDAL_LIB_DIR` if it points to an older build. In a source checkout, first run `zig build native-static -Doptimize=ReleaseSafe` with Zig 0.14.1. See [linking and installation](INSTALL-NATIVE.md) for an app outside the checkout and for other platforms.

```sh
cd bindings/rust
cargo run --locked --offline --features static --example projects -- --snapshot
cargo run --locked --offline --features static --example projects
cargo test --locked --offline --features static
```

The snapshot writes exactly 80 × 12 cells with spaces retained and no final LF. It needs no terminal. The interactive app uses a full-screen terminal with mouse input. Type `日本` to filter, use ↑ or ↓ to move, press Enter to choose or Esc to cancel.

When **Review** is visible, click it or press Tab then Enter. Tab or Shift+Tab switches between **Print** and **Cancel**. Enter or Space activates the focused button. Esc closes the dialog. Focus returns to Review if it still fits. Otherwise focus pauses until you enlarge the window or press Tab to focus the picker. Try resizing with the dialog open. Run `cargo test --locked --offline --features static --example projects` to exercise this flow headlessly.

To edit a standalone app, run `python3 tools/new.py rust my-rust-app --template projects` at the SDK root with Python 3.9+. Edit `my-rust-app/src/main.rs` and run `cargo test --offline` from `my-rust-app`. Choose `counter`, `jobs` or `compose` for a different starting point. The generated app enables `static` in its own manifest.

## Route input to multiple controls

1. Keep a `FocusRouter::new(capacity)?` in the app. Reserve 1–1,024 regions. Give each control a stable, unique nonzero ID.
2. On each draw, call `router.sync(ui, &regions, false)?` with `FocusRegion::new(id, area)` entries in paint order. Use the same rectangles to paint. Tab follows that order and the last region wins overlaps. A `.disabled()` region blocks clicks through it. `router.bounds(id)` gives the clipped rectangle of a visible, enabled control in the active layer.
3. Call `router.route(event)` once. If it returns `Some(result)` and `result.target` is `Some(id)`, deliver `result.event` to that control even when `result.consumed` is true. That flag suppresses fallback shortcuts. Redraw on focus changes. Highlight the control matching `router.current()`.
4. For immediate actions, `result.activates(id)` recognizes plain Enter or Space and a left press inside. Projects gives the user a chance to drag off a button and cancel. It registers `.capture()` on the button, compares `router.confirmed() == Some(id)` directly after routing and draws `ui.button_state(area, "Print", router.button_state(id), theme)?`. The pressed label keeps its text and gains an underline. A release confirms only over the same exposed button.
5. To open a dialog, mark its controls with `.modal()` and pass `true` to `sync`. An empty modal still blocks input behind it. On close, remove all modal entries from the slice before syncing the main controls with `false` to restore focus. Leaving any `.modal()` entry in that slice returns `Error::InvalidFocus`.

When switching documents or opening and closing a dialog, call `router.invalidate()` and request a redraw. This consumes input without a target until the next `sync`. It preserves the preferred focus ID and cancels a held click or paste. Projects also guards shortcuts handled outside the router. The OS can deliver buffered input after a draw, so verify the document ID and revision before committing an irreversible action.

For a draggable control, use `.capture()` to keep receiving motion and release outside its bounds. Custom controls can use the clamped local `result.x` and `result.y` and check `result.inside`. Built-in controls take the original event with absolute coordinates. If focus leaves an editor during a drag, send the editor `Event::Focus(false)`. If focus changes during a paste, call `cancel_paste()` on the original `Field` or `TextArea`. For a picker, send it `Event::Focus(false)` followed by `Event::PasteEnd` directly. The router drops the remaining paste bytes. See the [routing tests](../bindings/rust/tests/focus.rs) for examples.

## Resize a pair of panes

Use `rows` and `columns` for fixed layouts. To let the user move one divider, keep a `Split::default()` in the model. The [runnable preview](../bindings/rust/README.md#resize-two-panes) shows a file list that yields its space to the preview on a narrow screen.

- In `draw`, call `split.layout(area, options)?` with the current rectangle. The first pane starts at 50% of the available space by default. Set `SplitOptions::narrow` to `NarrowPane::Second` to keep the second pane when the two minima plus one cell no longer fit. The hidden pane and divider receive empty rectangles.
- With a focus router, register `FocusRegion::new(id, panes.divider).capture()`. Pass the original absolute event to `split.handle(event, router.current() == Some(id))` when the divider is the target. Forward the release even outside the divider. When focus leaves a dragging divider, cancel with `split.handle(Event::Focus(false), false)`. Redraw on consumption or cancellation. Let blur and paste start reach the rest of the app.
- Save `split.position()` after the drag ends. The preference is in basis points, so `5250` means 52.5%. Call `split.set_position(saved)?` before layout to restore it, or pass zero to use the initial percentage. The [split tests](../bindings/rust/tests/split.rs) exercise these transitions without a terminal.

## Test a selection in your own app

Save this as `src/main.rs` in a Rust binary crate with the [local dependency](INSTALL-NATIVE.md#rust-path-dependency). Both the standalone tarball and `--library` include `tidal-target.txt` and select static linking with just `tidal-kit = { path = "third_party/tidal" }`. A direct path to the full SDK’s `bindings/rust` defaults to shared linking and needs `features = ["static"]` for a static build. Unset `TIDAL_LIB_DIR` and run `cargo run --offline` from the app root. The program uses your real application callbacks and checks both the selected record and its rendered label. It opens no terminal and writes nothing on success.

```rust
use std::time::Duration;
use tidal_kit::{Action, App, Attrs, Event, Mode, Options, PickResult, Picker, Result,
                TestScreen, Theme, Tidal, Track::*};

struct Queue {
    picker: Picker,
    selected: Option<usize>,
}

impl App for Queue {
    fn event(&mut self, input: Event) -> Action {
        match self.picker.handle(input) {
            PickResult::Chosen(i) => {
                self.selected = Some(i);
                Action::Quit
            }
            PickResult::Cancelled => Action::Quit,
            PickResult::Changed | PickResult::Rejected => Action::Redraw,
            PickResult::Ignored => Action::Ignore,
        }
    }

    fn draw(&mut self, ui: &mut Tidal) -> Result<()> {
        let theme = Theme::HIGH_CONTRAST_DARK;
        ui.clear(theme.bg);
        let [list, help] = ui.rows(ui.area(), 0, [Flex(1), Fixed(1)])?;
        let inner = ui.titled_panel(list, "Queue", theme)?;
        self.picker.draw(ui, inner, true, theme)?;
        ui.label(help, "Enter select   Esc quit", tidal_kit::Align::Center, theme)
    }
}

fn main() -> Result<()> {
    let mut queue = Queue {
        picker: Picker::new(&["Build", "日本語ガイド", "Publish"])?,
        selected: None,
    };
    let mut screen = TestScreen::new(&mut queue, 36, 9, Options::default())?;
    screen.set_mode(Mode::Mono)?;
    screen.step(Duration::ZERO)?;
    screen.paste("日本".as_bytes());
    screen.step(Duration::ZERO)?;
    assert!(screen.snapshot()?.contains("日本語ガイド"));
    assert_eq!(screen.text_cursor(), Some((5, 1)));
    let selected = screen.cell_at(3, 2).unwrap();
    assert_eq!(selected.text(), "日");
    assert!(selected.style.attrs.contains(Attrs::REVERSE));
    assert_eq!(screen.step(Duration::from_secs(1))?, None);
    screen.feed(b"\r");
    assert!(screen.finished());
    assert_eq!(screen.app().selected, Some(1));
    Ok(())
}
```

Each `step` returns `Result<Option<usize>>`. After `?`, `None` means no frame was drawn. A redraw with no visible change returns `Some(0)`. Use `finished()` to distinguish an idle app from a closed one. The two wide characters in the query occupy four columns inside the border. The cursor is at column five. The selected result starts after the border and a two-column marker. Inspect its attributes separately because snapshots contain only text.

For an interactive executable, replace the `TestScreen` section with `tidal_kit::run_standalone(&mut queue, Options::default())?;`. Read `queue.selected` after the loop returns. Redraw on `Rejected` to show the built-in warning. The query and selected row stay unchanged. Enter cannot confirm until an edit, Ctrl+U, list navigation or reset.

## Browse a large queue

[Jobs](../bindings/rust/examples/jobs.rs) lets you page through 100,000 generated jobs. At 80 × 12 it formats just ten job rows. Try these commands from `bindings/rust` on Linux or macOS with the static library built above.

```sh
cargo run --locked --offline --features static --example jobs -- --snapshot
cargo test --locked --offline --features static --example jobs
job_id=$(cargo run --quiet --locked --offline --features static --example jobs)
printf '%s\n' "$job_id"
```

In the interactive command, press End and Enter to capture `#100000`. The screen uses the controlling terminal and only the chosen ID goes to stdout. Esc and Ctrl+C cancel without printing an ID. A left click selects a row. The wheel moves three rows per press. Page Up and Page Down move by one viewport.

### Pipe jobs into the example

Use `--tsv` with a pipe or redirected file. The first command previews two records without a terminal. In the second command, press Down and Enter to capture `docs/18`. The example prints the full original ID followed by a newline, even when the ID is clipped on screen.

```sh
printf 'api/17\tBuild API\trunning\ndocs/18\tTest 日本語\tqueued\n' |
  cargo run --quiet --locked --offline --features static --example jobs -- --tsv --snapshot
job_id=$(printf 'api/17\tBuild API\trunning\ndocs/18\tTest 日本語\tqueued\n' |
  cargo run --quiet --locked --offline --features static --example jobs -- --tsv)
printf '%s\n' "$job_id"
```

Supply 1–100,000 UTF-8 records totaling at most 16 MiB, including separators. Each row has exactly three tab-separated fields in order, with no header or quoting.

| Field | Accepted input |
| --- | --- |
| ID | 1–64 ASCII bytes from `[A-Za-z0-9#._:/-]` |
| Name | 1–4,096 UTF-8 bytes without control characters |
| Status | 1–4,096 UTF-8 bytes without control characters |

LF and CRLF are accepted. The final newline is optional. Blank rows, empty fields and C0, DEL or C1 controls inside fields are invalid. Spaces, duplicate IDs and input order are preserved. Invalid input exits with status 1 and a diagnostic on stderr before opening the terminal. Interactive TSV selection requires a foreground terminal on Linux or macOS, or an attached console on Windows x64. The flags `--snapshot` and `--tsv` work in either order.

### Connect your CLI's data

1. Keep records in your app and initialize `VirtualList::new(records.len())`. In `draw`, clear the old frame, split the current area and call `list.draw(ui, body, |ui, row, index, selected| self.queue.paint(ui, row, index, selected))?`. The closure borrows the queue separately from the list. The TSV example keeps a single input buffer alive and borrows the fields of each record. Use `ui.columns` and `ui.label` inside the supplied single-row rectangle so wide glyphs clip at cell boundaries.
2. Route input to the focused list. Return `Action::Redraw` when `list.handle(event)` returns true. For Enter use `list.activation_index().and_then(|i| records.get(i))`. It returns no record before the first draw, after a failed draw or if the list is empty or has no space. When hiding a pane, still draw the list with an empty rectangle. Keep `selected()` for inspecting the model.
3. For live updates, let a worker send changes through a bounded channel and then call `Waker::notify`. With `run_with_waker`, `App::wake` can drain the channel even when the terminal is unfocused. [The Rust cookbook](../bindings/rust/README.md#wake-an-idle-screen-from-a-worker) covers coalesced notifications and shutdown. Use `App::tick` for periodic updates while focused. After updating the records, call `list.set_len(records.len())` and request a redraw even if only a status changed. Selection follows the index. To preserve identity during sorting, save the selected ID first and call `list.select(new_index)` after finding it again.
4. For a paged backing store, use `list.visible()` to prioritize missing rows for the most recent layout. This range is empty before the first draw. Paint placeholders for cache misses and fetch them asynchronously. The list stores only indices and screen geometry.

For a [custom row painter](../bindings/rust/README.md#clip-a-custom-row-to-its-pane), pass `ui.view(row)` to a function taking `mut row: Canvas<'_>`. Draw at local coordinates starting at (0, 0). Use `row.area()` for a clipped selection overlay with `row.restyle`, and `row.bounds()` for absolute focus regions.

If your CLI already owns an event loop, use a [pull session](../bindings/rust/README.md#drive-the-terminal-from-your-own-loop). Give the supervisor a clone of `session.stop_handle()`. It can call `request_stop()` from a worker thread while the UI thread waits for input. The UI thread still owns drawing and cleanup.

Call `set_len` after a reorder, even when the count stays the same. It invalidates pointer hits while allowing a quick Down and Enter. Keep forwarding presses to `list.handle`. A plain left press inside the stale viewport leaves the selection unchanged and blocks activation until a successful repaint.

## Navigate by cell

Choose [`DataGrid`](../bindings/rust/README.md#navigate-a-data-grid) when a queue needs independently resizable columns and a rectangular selection. The example draws a job queue, pins its ID column and maps an activated cell through a separate display order. A `VirtualList` works well when the whole row is the target.

In `App::draw`, pass the current pane and keyboard focus to `grid.draw`. Use `frame.rows` and `frame.spans` for prefetching. A scrolled grid can skip columns after the frozen prefix, so use `span.column()` to index your data. In `App::event`, handle `GridEffect::Sort` in the model and redraw after updating the order. Use `GridEffect::Activate` to open a record. Forward unhandled shortcuts only on `Ignored`.

## Filter incoming records

Try the [job filter](../bindings/rust/README.md#filter-a-growing-list) to search a changing collection. F5 appends a batch and searches only the new labels. For background updates, send a batch through a bounded channel and call [`Waker::notify`](../bindings/rust/README.md#wake-an-idle-screen-from-a-worker) after sending. Append the labels in `App::wake` and filter once per batch.

1. Use `Field::new("", FilterIndex::MAX_QUERY_BYTES)?` for a search box. A standalone field can hold 1–65,536 UTF-8 bytes. Call `draw(ui, area, "Filter", focused, theme)?` each frame. Only the first row is used. Register a capture region for mouse selection. `state()?.cursor` and `state()?.selection` are UTF-8 byte offsets. For the screen position in cells, use `ui.text_cursor()`.
2. Route keys, focus changes and the entire paste to `field.handle(event)?`. Refilter on `FieldResult::Edited`. Redraw on `Moved` without searching. A paste commits only at its end. Tabs, line breaks, malformed UTF-8 or overflow reject the entire edit. On `Rejected`, keep the last results and display a warning. Only `Submitted` requests a choice. A rejected edit blocks Enter until a successful edit, set or Escape. Escape returns `Cancelled` and leaves the text intact.
3. Pack labels once with `FilterIndex::from_labels`, then append with `push` or `extend`. Each query scans up to 1,048,576 labels, 64 MiB total. Queries use up to 512 bytes. [Unicode simple case folding](TEXT-SEARCH.md) preserves duplicate positions and original byte offsets. NULs and newlines are valid inside labels. Invalid UTF-8 interrupts a match. Use `get_bytes` for raw data.
4. Save the selected original row before overwriting the results. Keep a `Vec<u32>` sized to `index.len()`, call `index.filter_into(query, &mut hits)?`, and pass the returned count to `list.set_len`. Use `hits[..count].binary_search(&old_row)` to restore selection if the same record still matches. Paint only visible rows. To reorder or remove records, call `clear` and rebuild the index in the new order.
5. For an unchanged query, save `first = index.len()` **before** appending. Resize `hits` to the new index length, then use `count += index.filter_from_into(query, first, &mut hits[count..])?` and update `list.set_len(count)`. The old hits remain valid and new IDs follow them in source order. After editing the query or rebuilding the index, repeat the full search in step 4.

For Enter in the search field, act only on `FieldResult::Submitted`. If the result list can take focus, check `field.can_submit()` before its Enter action too. It returns false for both a pending paste and a rejected edit. On either path, recover the original ID with `list.activation_index().map(|row| hits[row])`. The [filter example](../bindings/rust/examples/filter.rs) keeps the field focused and forwards navigation and pointer input to the list.

For an external Save button, use `field.submission()?` to get the accepted value, including an empty string, or `None` when submission is blocked. If routing changes mid-paste, call `field.cancel_paste()` on the original field to reject the unfinished edit. For a multiline draft, `TextArea::cancel_paste` discards the prefix without changing history or selection.

## Edit multiline text

From `bindings/rust`, try [Compose](../bindings/rust/examples/compose.rs) with the same static library. The first command uses `TestScreen` to print a 60 × 12 snapshot. The second keeps the interface on the controlling terminal on Linux and macOS. With stdout redirected on Windows, Compose uses the attached console.

```sh
cargo run --locked --offline --features static --example compose -- --snapshot
cargo run --locked --offline --features static --example compose | wc -c
```

Compose starts empty. Enter inserts a newline. Ctrl+S closes the session and writes the exact UTF-8 bytes to stdout. Esc and Ctrl+C write nothing. The pipeline counts the submitted bytes, including newlines. If an edit or paste is rejected, Ctrl+S stays blocked until you edit the draft or press F2 to keep the previous text. F2 leaves the editor open.

Use `TextArea::new("", 65_536)?` for a 64 KiB editor. Route events, including every paste byte, through `handle`, which returns `Result<EditResult>`. Handle errors in your app. Redraw on `EditResult::Moved` or `Edited` and show feedback on `Rejected`. Pass the current focus and rectangle to `draw`. Read `state()?.column` in terminal cells and slice `text()?` with `state()?.selection` in bytes. `insert` replaces that selection and `set` resets history. See [TextArea](TEXTAREA.md) for editing keys and limits.

For repeated snapshots, reuse a byte buffer. `text_len()?` gives the committed byte count without copying. `text_into(&mut buffer)?` and `selected_text_into(&mut buffer)?` return a UTF-8 slice borrowed from the buffer. A short buffer stays untouched and returns `Error::TextArea`. Unfinished pastes stay out of the snapshot.

## Review a patch with a command menu

Create a [DiffView](DIFF.md) from a UTF-8 unified patch and request paired rows with `view.set_split(true)?`. In `App::event`, `view.handle(event)` returns `Result<bool>`. Redraw on `Ok(true)`. After `view.draw(ui, area, theme)?`, read `view.info()?` for the effective layout and change counts. A view narrower than 72 columns shows unified rows. `selected` is the zero-based unified row and `hunk` is the zero-based hunk. Both are optional.

Use `view.draw_dusk(ui, area)?` to add syntax colors, inline edits and a hunk overview. On a mouse press call `view.select_at(x, y)` with absolute cell coordinates. Use `Theme::DUSK` for adjacent controls. For an overview of several files, draw a [clickable chart](CHARTS.md) with `ui.diverging_bars(area, &bars, options)?`.

For a [command palette](COMMANDS.md), keep your actions in the same order as the commands passed to `CommandPalette::new`. While it is open, route input to the palette and draw it last. Dispatch only on `CommandResult::Chosen(i)`. Both `Chosen(i)` and `Disabled(i)` refer to the original registry, even after filtering. Use `Disabled(i)` to show the reason. See the [Rust component tests](../bindings/rust/tests/components.rs) for aliases, disabled commands, paste rejection and layout changes.

## Choose the right ownership model

- `Picker::new` copies the labels. Keep a parallel slice of IDs in the same order. `selected()` and `Chosen(i)` refer to the original slice, even if two labels are identical. `count()` counts matches. A missing match gives `None`.
- The embeddable picker accepts an empty list, up to 131,072 labels and up to 16 MiB packed with one NUL per label. Interior NULs are rejected. The query accepts 1,024 UTF-8 bytes. The standalone `pick` accepts 1–16,384 labels, 1 MiB total including separators, and a 4,096-byte query. [Line prompts](TERMINAL.md) allow one pasted line ending. An embedded picker rejects pasted newlines. Both use substring search with [simple Unicode case folding](TEXT-SEARCH.md).
- Forward the entire paste sequence to the same control. A pasted shortcut is data. Route mouse input in absolute cell coordinates. `draw` updates the hit area. Recompute rectangles on every frame and set `mouse: true` in `Options` to request mouse events.
- `rows` and `columns` accept 1–64 tracks. Fixed tracks take space first. Percentages use the space after gaps. Flexible weights divide the remainder. Each panel returns its interior. A clipped empty rectangle is valid. A `button` paints a state while your app decides how input activates it.
- `run` owns presentation and cleanup. In a custom renderer, `render()?` borrows the ANSI bytes until the next mutable operation. Copy before retaining. `snapshot()?` returns an owned UTF-8 string and leaves the diff untouched. A redraw with no visual changes can send zero bytes.
- For `result=$(...)` on Linux and macOS, use [`choose`](../bindings/rust/examples/choose.rs) with `TerminalOptions { controlling_tty: true, inline_rows: 6 }`. It takes input from the pipe and keeps the interface on the controlling terminal. An inline view cannot enable mouse reporting. On Windows use `inline_rows: 0` for full-screen input from the attached console. See the [PowerShell example](../bindings/rust/README.md#windows-x64-preview). See [terminal ownership](TERMINAL.md).

See [the screen testing guide](TEST-SCREEN.md), [the corresponding Go app](GO-COMPONENTS.md) and [the shared snapshot checks](../tests/widgets_parity.py).
