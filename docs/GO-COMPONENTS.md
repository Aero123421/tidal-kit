# Compose terminal components in Go

[Projects](../bindings/go/cmd/projects/main.go) combines a searchable list
with a Markdown preview. It switches from columns to rows below 60 cells.
Type to filter, use the arrow keys or click to select, then press Enter to
print the original label after terminal restoration. Esc cancels. To check
your selection before printing, press Tab and Enter or click **Review**.
Tab or Shift+Tab switches between Print and Cancel. Escape closes the
dialog. If Review still fits, focus returns to it. Otherwise focus pauses
until you enlarge the window or press Tab to edit the filter.

The Dusk theme pairs the preview with a [seven-day chart](CHARTS.md) of sample additions and deletions for the selected file. The bars and totals update when the selection changes. At small sizes Markdown takes priority. Below 24 columns or 10 rows the picker fills the screen.

## Run the example offline

Use Go 1.20+ with cgo and a C compiler. Keep the Go package, header and
library from the same SDK build. Start in the full SDK root for Linux x86-64,
Linux ARM64 ([QEMU coverage](ARM64.md)) or the macOS ARM64 preview. For the
[Windows x64 preview](../bindings/go/README.md#windows-x64-preview), follow
the PowerShell instructions to build and preview Projects. From a checkout,
first build the archive with Zig 0.14.1 and
`zig build native-static -Doptimize=ReleaseSafe`.

Choose your setup before running the examples.

- For a new app, use one of [four templates](../bindings/go/README.md#start-an-app).
  For an existing app, unpack a [standalone Go archive](INSTALL-NATIVE.md#choose-a-package)
  or generate a [local module](INSTALL-NATIVE.md#go-local-module) with `--library`.
  All three options link Tidal statically, including in vendor mode.
  Use `go test ./...`, `go build ./...` and `go run .` for an executable.
  In a generated Projects app, run `go run . --snapshot`.
- The examples below run from the full SDK’s `bindings/go` directory.
  This binding defaults to shared linking and needs `-tags tidal_static`
  for static builds. If you copied only this package, [configure native paths](../bindings/go/README.md#build-with-an-installed-or-copied-package).

Start at the full SDK root.

```sh
cd bindings/go
export CGO_ENABLED=1 GOTOOLCHAIN=local GOPROXY=off
go run -tags tidal_static ./cmd/projects
go run -tags tidal_static ./cmd/projects --snapshot
go test -tags tidal_static -count=1 ./...
```

The `--snapshot` command renders an 80×12 plain-text snapshot with no trailing
newline or terminal session. For shared linking, build `zig build native`
from the repository root or use the matching shared library from the SDK.
Omit `-tags tidal_static` and point the loader at the library directory
using `LD_LIBRARY_PATH` on Linux or `DYLD_LIBRARY_PATH` on macOS. See
[installation instructions](INSTALL-NATIVE.md) for a local Go module.

## Build a frame

Import `ui "github.com/Aero123421/tidal-kit/bindings/go/v2"`. Allocate the
picker once, before `ui.Run`. A picker owns a native copy of its labels.
Keep a Go slice of the same order if you need to map selections back to
your records.

```go
picker, err := ui.NewPicker([]string{"Build pipeline", "日本語ガイド", "Release notes"})
if err != nil { return err }
defer picker.Close()
```

Use the current surface for layout on every draw. This example reserves a
footer row and passes the panel's content rectangle directly to the picker.

```go
func draw(s *ui.Surface, picker *ui.Picker) error {
    theme := ui.DefaultTheme()
    theme.Accent = 0x7dd3fc
    if err := s.Clear(theme.BG); err != nil { return err }

    rows, err := s.Rows(s.Area(), 0, ui.Flex(1), ui.Fixed(1))
    if err != nil { return err }
    inside, err := s.TitledPanel(rows[0], "Projects", theme)
    if err != nil { return err }
    if err := picker.Draw(s, inside, true, theme); err != nil { return err }
    return s.Label(rows[1], "Enter select   Esc quit", ui.AlignCenter, theme)
}
```

- On a surface, `Rect{X, Y, Width, Height}` uses absolute zero-based cells.
  The surface clips rectangles, including empty regions after a resize.
  Negative arguments are invalid.
- `Rows` and `Columns` take a rectangle, a gap in cells and 1–64 tracks.
  Gaps reserve space first. Fixed sizes take priority. Percentages (0–100)
  use the full gap-free extent. Flex weights (0–65535) divide what remains.
  To pass a slice, call `s.Columns(area, gap, tracks...)`.
- `Label(area, text, align, theme)` uses `AlignLeft`, `AlignCenter` or
  `AlignRight`. `Button(area, text, focused, theme)` draws the button.
  The application decides when to activate it.
- `LabelStyle(area, text, align, style)` accepts a `ui.Style` for an aligned
  status or error label. It clips with an ellipsis and keeps whole glyphs.
  `ui.FittedWidth(text, limit)` measures the prefix that fits **without**
  an ellipsis. For example, `ui.FittedWidth("A海", 2)` returns `1, nil`.
  Reserve space for the input before sizing its label in a narrow form.
- `Paragraph(area, text, theme)` wraps plain text.
  `Markdown(area, text, firstRow, theme)` starts at a zero-based visual
  row. Both return the number of rows painted and an error.
- Component text accepts up to 1 MiB of valid UTF-8. Colors in
  `Theme{BG, FG, Muted, Edge, Accent, Selected}` use `0xRRGGBB`. Invalid
  drawing arguments return `ui.ErrRange`.

For a log viewer, [draw one ANSI line](../bindings/go/README.md#display-a-log-line-and-inspect-cells)
with `s.ANSILine` and measure it with `ui.ANSIWidth`. Choose `ui.ANSIPlain`
with a trusted base style when the input could disguise text. To test a
selected row or a focused editor after `Step`, inspect `screen.CellAt(x, y)`
and `screen.TextCursor()`. These reads leave the next frame unchanged.

## Draw a control in its own coordinates

A `Canvas` borrows part of the current surface. This control reserves one
column of padding on each side and places a progress bar below a checkbox.
At one row the progress bar disappears. A narrower parent clips both rows.

```go
func drawSync(s *ui.Surface, area ui.Rect, enabled bool, fraction float64, state ui.ButtonState) error {
    panel, err := s.View(area)
    if err != nil { return err }
    body, err := panel.Inset(1, 0)
    if err != nil { return err }
    theme := ui.DefaultTheme()
    width := body.Area().Width
    header, err := body.View(ui.Rect{Width: width, Height: 1})
    if err != nil { return err }
    if err := header.Checkbox(header.Area(), "Sync", enabled, state, theme); err != nil {
        return err
    }
    return body.Progress(0, 1, width, fraction, theme.Accent, theme.Edge)
}
```

Use `header.Bounds()` as the absolute checkbox region for focus routing.
`header.CellAt(0, 0)` inspects its first local cell. A view shares the
surface's lifetime and becomes invalid on a size change, so recalculate
the geometry for each draw. See [Clip a custom control](../bindings/go/README.md#clip-a-custom-control)
for a translucent highlight using `Restyle`.

## Resize panes with a divider

Keep one [`ui.Split`](../bindings/go/split.go) per divider. Its zero value
has no resources to release. Call `parts, err := split.Layout(area, opts)`
before painting each frame. The [drawing example](../bindings/go/README.md#resize-two-panes)
uses `parts.First`, `parts.Divider` and `parts.Second` directly. The default
`ui.SplitOptions{}` gives each column half the available space, with at
least one cell per pane. Set `Axis: ui.SplitRows` to stack panes.

1. When the minima and the one-cell divider no longer fit, the first pane
   occupies the whole area. Set `KeepSecond: true` to show the second instead.
   A later resize restores the preferred share. An empty area hides the split.
2. For keyboard and mouse routing, register `parts.Divider` with a stable ID
   and `Capture: true` in [FocusRouter](#route-input-between-controls).
   Enable mouse input and pass the original event to
   `split.Handle(e, r.Focused == dividerID)` when the divider is targeted.
   Keep sending captured moves and releases outside the divider.
3. Forward Esc during a drag, terminal focus changes and `ui.PasteBegin`
   even without keyboard focus. Focus loss and paste start cancel a drag
   without consuming the event. Check the error, redraw when consumed or
   when a drag ends, and continue dispatching unconsumed events. A change
   of area or options also rolls back an active drag. If a dialog takes
   capture away, send the split a synthetic `ui.Event{Kind: ui.Focus}`
   to discard its pending drag.

Save `split.Position()` while idle. The value is the first pane's share of
space excluding the divider, in basis points from 1 to 9999, or zero to use
`InitialPercent`. Check the error from `split.SetPosition(saved)`, then
lay out again before sending input. See the [headless tests](../bindings/go/split_test.go)
for keyboard, capture and resize examples.

## Route input between controls

Create a [FocusRouter](../bindings/go/focus.go) with
`router, err := ui.NewFocusRouter(2)`. Check the error, then defer
`router.Close()`. Capacity is the largest number of regions you register
in one frame, from 1 to 1,024. Copies share a lifetime. Keep the router
and its widgets on the app goroutine.

1. Give each control a unique, stable, nonzero `ui.FocusID`. In `Draw`,
   compute the current rectangles. Call `focused, err := router.Sync(s,
   regions, modal)` before painting the controls. Use the returned ID for
   their focus indicators. Register `ui.FocusRegion` values in tab and
   paint order, including after resize. Empty or disabled controls cannot
   receive focus. The last hit wins, and a disabled region blocks clicks
   through it. A rejected layout clears previous targets.
2. In `Event`, call `r, err := router.Handle(e)`. Check the error, then
   forward the original event to `r.Target` when nonzero. For a button,
   compare `r.Activated` to its ID to handle Enter, Space or a left press.
   A consumed event can still have a target. Skip fallback shortcuts when
   `r.Consumed` is true. Tab and Shift+Tab move focus without targeting
   a child. Redraw when `r.Focused` changes.
3. Set `modal` to true when showing a dialog and mark its regions
   `Modal: true`. You may omit the background regions. Even a dialog
   with zero targets blocks the background. Sync the root controls with
   `modal` false to restore the previous ID. A disabled or removed target
   gives focus to the first eligible control. An enabled target clipped
   to zero cells suspends focus. Several events can arrive before the next draw.
   [Projects](../bindings/go/cmd/projects/main.go) ignores further input
   while waiting for the new layer to be painted.

When a dialog opens or closes, or an editor switches to another file,
call `router.Invalidate()`, check the error and request a redraw. Until
the next `Sync`, `Handle` returns `Consumed: true` with no target. The
router preserves the preferred focus ID and cancels a held click or paste.
Guard shortcuts handled outside the router separately. The OS can deliver
buffered input after a draw, so check the record ID and revision again
before committing an irreversible action.

Use `router.Set(id)` for explicit focus and `router.Current()` to read
the current ID. `area, ok, err := router.Bounds(id)` reports clipped
absolute geometry only for an eligible control. For a draggable control,
set `Capture: true`. A left press keeps motion and release events on the
same target even outside its area. `r.Captured` identifies the owner.
Custom controls can use clamped local `r.X` and `r.Y` with `r.Inside`.
Picker and TextArea expect the original absolute mouse coordinates.

Deliver bracketed paste events in order. If focus changes during paste,
the router drops the remaining bytes and end marker. Call `CancelPaste()`
on the original `Field` or `TextArea` and check the error. For a retained
picker or palette, send it `ui.Event{Kind: ui.Focus, Focused: false}` then
`ui.Event{Kind: ui.PasteEnd}` directly. Also send a blur to a retained
editor that loses focus during a drag. The [Projects tests](../bindings/go/cmd/projects/main_test.go)
use `TestScreen` to exercise paste rejection, modal restoration, clicks
and resizes without opening a terminal.

### Confirm a button on release

Projects registers its buttons with `Capture: true`. After one successful
`router.Handle(e)`, read `id, err := router.Confirmed()` before another
event, `Sync` or `Set`. Check the error and compare the ID to the specific
button you intend to invoke. Plain Enter or Space confirms the focused
control even without capture. Other controls can also return IDs, so a
nonzero ID alone is insufficient.

The pointer can leave the button and return before release. After `Sync`,
read `held, err := router.Pressed()` to show feedback only while the pointer
is over the held button. A release outside, a new key, paste, lost focus,
changed button bounds or an overlay covering the original press point
cancels the click. Keep routing motion and release even outside the button.
Use `Confirmed` or `Activated` for a given action to avoid running it twice.

Draw with `s.ButtonState(area, label, state, theme)` or
`s.Checkbox(area, label, checked, state, theme)`. Use `ui.ButtonPressed`
when held, `ui.ButtonFocused` for keyboard focus and `ui.ButtonNormal`
otherwise. Held controls are underlined in monochrome. For a disabled
control, set both `ui.ButtonDisabled` and `FocusRegion.Disabled`.
The checkbox paints one row. Register that row and toggle the app's
boolean when its ID is confirmed. See the [form example](../bindings/go/README.md#add-a-setting-and-validate-before-saving).

## Handle picker input

Call `result, err := picker.Handle(event)` from your app's `Event` method.
Enable mouse input with `ui.Options{Mouse: true}`. The last draw determines
the click region. The `focused` drawing flag controls appearance. Route
events to the active component yourself. Pass bracketed paste events in
order so the picker can validate the entire paste before applying it.

| Result kind | Suggested action |
| --- | --- |
| `ui.PickIgnored` | Return `ui.Ignore`. |
| `ui.PickChanged` | Return `ui.Redraw` and refresh the preview. |
| `ui.PickChosen` | Read `result.Index`, the original zero-based label index. |
| `ui.PickCancelled` | Close the picker view or return `ui.Quit`. |
| `ui.PickRejected` | Return `ui.Redraw` for the warning. Enter is blocked until an edit, Ctrl+U, list navigation or reset. The query remains unchanged. |

An invalid Go event returns `ui.ErrRange`. To propagate an error from an
event handler, store it on the model and return `ui.Quit`. Check the error
after `ui.Run` returns. This gives the runtime a chance to restore the
terminal before the application reports the failure.

`picker.Selected()` returns `(index, ok, err)`. When there are no matches,
`ok` is false. `Count()` returns `(int, error)` for the number of matches.
`Query()` returns `(string, error)` with a Go-owned copy. `Reset()` clears
the filter, returns to the first available item and returns an error if closed.
Search matches substrings with [simple Unicode case folding](TEXT-SEARCH.md). Duplicate labels retain
their distinct original indices.

The embedded picker accepts 0–131,072 UTF-8 labels with no embedded NUL and
at most 16 MiB including one separator per label. The query holds 1,024
bytes. For a separate prompt, `i, ok, err := ui.Pick(labels)` opens a terminal
session and accepts 1–16,384 labels up to 1 MiB including separators.
Check `err` first. Esc, Ctrl+C and EOF return `ok == false` with a nil
error. On success, `i` indexes the original slice. The 4,096-byte
query accepts one [trailing pasted line ending](TERMINAL.md). Embedded
pickers reject newlines.

## Ownership and tests

Picker copies share one mutex and native allocation. `Close()` is
idempotent across copies. Later calls on a closed picker report
`ui.ErrPickerClosed`. Calls are serialized individually. Use one goroutine
per frame for predictable ordering. During `ui.Run`, the runtime owns the
surface. When drawing headlessly, allocate with `ui.New`, defer
`surface.Close()` and inspect `surface.Snapshot()`.

The [Go component tests](../bindings/go/widgets_test.go) cover layout,
clipping, narrow screens, Unicode paste, 100,000 labels, empty results,
pointer lifetimes and concurrent closure. Run `go test -race ./...` on a
race-detector target with the shared library configured, or add
`-tags tidal_static` to use the archive.

## Edit one line

Create `field, err := ui.NewField(initial, maxBytes)` with a capacity of
1–65,536 bytes. Check the error and defer `field.Close()`. Use
`ui.MaxQueryBytes` for a [searchable virtual list](../bindings/go/README.md#filter-a-changing-list).
`field.Draw(s, area, placeholder, focused, theme)` paints the first row,
updates mouse hit testing and places the text cursor when focused.

Pass the original event to `field.Handle(e)` and check its error. Forward
all events of a bracketed paste to the same field. A paste commits as
one edit or is rejected in full. A focus loss during paste prevents it
from committing. For dragging outside the field, register the region
with `Capture: true` in the focus router. Shift+Left and Shift+Right
extend the selection. Home and End move within the value.

- `Text()` returns a Go-owned string. `State()` reports the cursor, ordered
  selection bounds in UTF-8 bytes and a rejection flag. After checking
  both errors, use `value[state.SelectionStart:state.SelectionEnd]` to
  copy the selection while the value is unchanged.
- `Insert(text)` replaces the selection or inserts at the cursor. Check
  both the error and the returned `FieldKind`. `Set(text)` replaces the
  full value and moves the cursor to its end. Invalid UTF-8, controls,
  directional overrides and overflow reject the edit.
- For Enter, require `FieldSubmitted`. For a Save button, read
  `value, ok, err := field.Submission()`. Check the error first. A pending
  paste or unresolved rejection returns `ok=false`, even when `Text()`
  still holds a previous value. An accepted empty string has `ok=true`.
  Apply your own validation to that value. Esc returns `FieldCancelled`
  and leaves the text intact.

## Edit multiline text

[Compose](../bindings/go/cmd/compose/main.go) opens an empty 64 KiB
[TextArea](TEXTAREA.md) on the controlling terminal. From `bindings/go`,
run `go run -tags tidal_static ./cmd/compose` or add `--snapshot` for a
60×12 preview using `TestScreen`. Enter adds a line. Ctrl+S writes the exact
text to stdout after terminal restoration, with no added newline. Esc and
Ctrl+C cancel silently. You can redirect stdout while editing on `/dev/tty`
on Linux and macOS or on the attached console on Windows.
After rejected input, Compose blocks Ctrl+S until a successful edit
or F2 to keep the previous draft. F2 stays in the editor.

Create `editor, err := ui.NewTextArea(text, maxBytes)` with a limit of
1–1,048,576 bytes. After checking the error, defer `editor.Close()`. Copies
share ownership. Call `editor.Draw(s, area, focused, theme)` each frame.
Handle shortcuts first, then pass events in order,
including complete bracketed pastes. Check the error from
`kind, err := editor.Handle(e)` before using the result. Redraw on `ui.EditMoved` or
`ui.EditEdited`, show a hint on `ui.EditRejected` and skip `ui.EditIgnored`.

`Text()` returns `(string, error)` with a Go-owned copy. `State()` returns
`(ui.TextAreaState, error)` with a zero-based row and cell column, line count
and half-open selection in bytes. `Insert(text)` replaces the selection.
`Set(text)` resets history and moves to the end. Both return an error on failure.

## Select a range in a table

Use [DataGrid](../bindings/go/README.md#select-cells-in-a-data-grid)
for a table with host-owned rows, draggable column widths and a rectangular
selection. The example draws a job queue, applies sort requests and emits
the active ID on Enter. Pass a pane rectangle to `Draw` to embed the grid.
Route input only while focused or under the pointer. During a drag, keep
forwarding motion and release even outside the pane. See the
[grid tests](../bindings/go/grid_test.go) for clipped layouts, custom
drawing and handling a stale click after a reorder.

## Browse a large collection

[Jobs](../bindings/go/cmd/jobs/main.go) displays a generated queue of
100,000 jobs. It formats just ten records for an 80×12 screen, leaving
one row each for the header and keyboard hints. Run it from `bindings/go`
after the offline setup above.

```sh
go run -tags tidal_static ./cmd/jobs --snapshot
go run -tags tidal_static ./cmd/jobs > chosen-job.txt
```

The snapshot needs no terminal. The interactive command uses the controlling
terminal for input and display. Enter writes the selected ID, such as
`#000001`, and a newline to stdout after terminal restoration. Esc cancels
without printing an ID. Narrow screens hide the status column below 32 cells.
Screens shorter than three rows give the entire grid to the list.

### Read your own queue

Pass `--tsv` to load a file or pipe before opening the terminal. Include
one job per line with three tab-separated fields in the order ID, name,
status. Omit the header. For example, the first command previews two jobs
without a terminal. The second lets you pick a job and save its ID.

```sh
printf 'ci-42\tBuild API\trunning\nci-43\tTest 日本語\tqueued\n' |
  go run -tags tidal_static ./cmd/jobs --tsv --snapshot
go run -tags tidal_static ./cmd/jobs --tsv < queue.tsv > selected-id.txt
```

The reader accepts 1–100,000 UTF-8 records totaling up to 16 MiB, including
separators. Use LF or CRLF. The final newline is optional. Blank lines
and control characters in fields are invalid. IDs contain 1–64 ASCII
letters, digits or characters from `#._:/-`. Names and statuses each
use 1–4,096 bytes. Spaces, duplicate IDs and input order are preserved.
Enter prints the full original ID plus LF, even when the display clips it.
Invalid input or arguments produce a diagnostic on stderr and exit status
1 with empty stdout. Run `go run -tags tidal_static ./cmd/jobs --help`
for a summary.

### Add a virtual list to an app

Keep a single `list := ui.NewVirtualList(len(names))` on your app. The
list stores a count, selection, scroll offset and viewport. The application
owns the data and can look up each visible record by index. A list needs
no `Close`. The zero value is ready to use. Use one goroutine for drawing,
input and changes to the collection.

```go
func drawNames(s *ui.Surface, list *ui.VirtualList, names []string) error {
    theme := ui.DefaultTheme()
    if err := s.Clear(theme.BG); err != nil { return err }
    return list.Draw(s, s.Area(), func(s *ui.Surface, row ui.Rect, i int, selected bool) error {
        marker := "  "
        if selected { marker = "> " }
        return s.Label(row, marker+names[i], ui.AlignLeft, theme)
    })
}
```

`Draw` clips the viewport and calls the function once per visible item in
ascending order. Use the supplied single-row rectangle for labels or split
it with `s.Columns` for a table. Clear the background each frame to remove
stale rows after a shrink. The first callback error stops drawing. Avoid
mutating the list or resizing the grid inside the callback.

- Route events to the focused list. Return `ui.Redraw` when
  `list.Handle(e)` returns true. Unmodified Up and Down move one item,
  PageUp and PageDown move one viewport (minimum one item), and Home
  and End jump to the first and last items. With `Options.Mouse` enabled,
  a left press selects a row and the wheel moves three items inside the
  last clipped viewport. Handle Enter and Esc in the app.
- `list.Selected()` returns a zero-based index and an availability flag.
  `list.Select(i)` clamps to the available range and reports any change.
  `SetLen` keeps the index when possible and selects the last remaining
  item if needed. A nonpositive length clears selection. Growing an empty
  list selects the first item.
- On Enter, use `i, ok := list.ActivationIndex()` and act only when `ok`.
  This requires data and a successful draw with space for a row. Pass
  `ui.Rect{}` to `Draw` when hiding the list. In a filtered list, route
  Enter through the field and require `ui.FieldSubmitted` even after a
  focus change. A rejected edit leaves the previous results on screen.
- Call `list.SetLen(len(names))` when changing the data, even for a reorder
  with the same count, and request a redraw. To preserve the selected
  record after sorting, map its ID to the new index and call `Select`.
  Typing, Down and Enter can still run before the next frame. A left press
  inside the stale viewport blocks activation until a successful redraw,
  even though `Handle` returns false. Without a data change, a click after
  a navigation key still targets the row shown in the last completed draw.
- `start, end := list.Visible()` gives the half-open range for the current
  selection using the last draw geometry. It returns `0, 0` before the
  first draw or when no cells fit. A resize takes effect on the next
  draw, which reveals the selection.

The [list tests](../bindings/go/virtual_list_test.go) check callback counts,
Unicode clipping and selection after resizing. The
[queue tests](../bindings/go/cmd/jobs/main_test.go) use `TestScreen` to
drive keyboard and mouse input without opening a terminal.

## Add a command palette, patch review or background task

Use [CommandPalette and DiffView](../bindings/go/README.md#choose-a-command-and-review-a-patch)
to search commands by title or alias and review unified text patches.
Only `ui.CommandChosen` authorizes dispatch. A disabled result carries
the original index so the app can explain why the command is unavailable.
For patch navigation, read `info, err := view.Info()` after drawing. The
active layout depends on the available width.

Use `view.DrawDusk(s, area)` for syntax colors, inline edits and a hunk overview. Pass absolute mouse coordinates to `view.SelectAt(event.X, event.Y)` and redraw on a hit. Handle the error from each call. Use `tidal.DuskTheme()` for adjacent controls. For an overview of several files, draw a [clickable chart](CHARTS.md) with `s.DivergingBars(area, bars, options)`.

For [background work](../bindings/go/README.md#run-a-worker-without-polling),
publish progress before signalling `Options.Wake`. Update the model in
`Wake() ui.Action` on the UI goroutine. The [checksum example](../bindings/go/cmd/worker/main.go)
uses `RunContext` for cancellation and shows a one-row prompt on Linux and
macOS or a full-screen status on Windows. A notification wakes the loop
without interrupting a frame. Cancelling the context interrupts input
waits and can also stop stalled terminal output on Linux and macOS.
Check `errors.Is(err, ui.ErrTerminalIO)` separately from cancellation
because a full output queue can prevent screen cleanup.

[TestScreen](TEST-SCREEN.md) lets you drive input, wake notifications
and elapsed time without opening a terminal.
