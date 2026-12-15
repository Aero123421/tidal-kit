# Compose a terminal app in Zig

For a [shortcut bar](HINT_BARS.md), use `V.hintBar(&options, &actions)`. Give a command an `id` to activate it on pointer release. A legend without an ID leaves input to the pane.

Run `zig build projects` to try the [project review queue](../examples/projects.zig). Type to filter, move with ↑ and ↓, then press Enter to review a project. Use [Right](NAVIGATION.md) or Tab to reach Cancel. Esc dismisses the dialog. Esc clears a filter before quitting. Ctrl+Q quits immediately. If you used uppercase Q to quit in an earlier version, switch to Ctrl+Q while filtering. The filter now accepts Q as text. Changes last for the session.

Use a [wrapping action bar](FLOW.md) to fit translated buttons on narrow screens. For a one-row footer, give [keyboard hints](HINTS.md) priorities and short labels. A [scrolling column](SCROLL-FORMS.md) keeps fields below the bottom edge reachable. To let people drag the boundary between views, use a [resizable split](SPLIT.md).

[Preferences](PREFERENCES.md) sets `button_hover = true` on the root view and asks the terminal for pointer motion. Hover underlines an enabled button caption. The text cursor stays in the editor and the button keeps its bounds. Use [scoped shortcuts](SHORTCUTS.md) to change commands when a dialog opens.

Projects uses the [Harbor palette](DESIGN.md) and sets `.styles.field.bg` to the page background. The selected row stays tinted as you type. Use `ui.widgets.pathLabel(canvas, path, directory_style, name_style)` to preserve the filename and trailing folders when space runs out. For totals in two directions use a [clickable chart](CHARTS.md). Both accept clipped canvases.

Run `zig build projects -- --snapshot 60 17` to reproduce the grid below. For a color preview run `zig build projects -- --svg 84 20 > projects.svg`. This captures a real grid from `ui.testing`. In your own app, `ui.snapshot.writeSvg(&grid, writer)` writes a static SVG with escaped text and 10 × 20 pixel cells. Use a buffered writer and flush it afterward. It preserves RGB values, focus and decorations. The viewer supplies fonts. Pixel overlays, the terminal's palette and IME state are outside this export. See [the rendered example](projects.svg) and [snapshot regression checks](../tests/projects.py).

This is the first frame at 60 × 17. The upper right shows your position among matching projects. The lower left counts completed projects across the entire queue. Type `invoice`, press Enter twice and compare the two counts. The weekly chart appears at 60 × 17 and above.

```text
 Project review                                         1/6

   Filter                  Release notes            Emi Tan
 > Release notes           In review  85%
   Mobile checkout
   Search ranking          Next step
   Invoice export          Check the upgrade steps against
   日本語ガイド            a fresh install.
   Keyboard access
                           Activity · 7 days       38 edits
                                         ▅▅▅ ████ ▃▃▃▃
                           ▂▂▂ ▆▆▆▆ ▅▅▅▅ ███ ████ ████ ████
                           Mon Tue  Wed  Thu Fri  Sat  Sun

 0 of 6 complete                    Mark complete

 Enter Review  ↑↓ Move  Tab Focus                  Esc Quit
```

Below 60 columns, the next step moves under the queue. At 56 × 16 all six projects fit. At 36 × 8 or 30 × 9, one result, the full task and its action stay visible. A smaller window suspends the dialog. Enter does nothing until the controls reappear, and Esc still cancels.

The button and clickable footer wait for release inside the target. Test a pointer action with `try screen.clickId(&model.footer, .enter);` after drawing. If Enter has no effect, [inspect the confirmation state](CHOOSE.md#explain-why-enter-is-unavailable). Projects also sets [`.focused_input = true`](TERMINAL.md#ignore-input-while-the-terminal-is-unfocused) to ignore stray keystrokes when the terminal reports that it lost focus.

## Start with a form

For a persistent caption and a validation message use [`V.formRow`](FORM-ROWS.md). It measures the translated label before deciding whether to stack.

Give each control a stable enum tag. Pass your state to `draw` and `handle`. A field, text area, checkbox, list, tabs or picker looks up a struct field with the same name as its tag. A button only needs a tag. In this example `.name` edits `self.name`, and `.greet` runs an action.

```zig
const std = @import("std");
const ui = @import("tidal");
const V = ui.view.UI(enum { name, excited, greet });

const Form = struct {
    screen: V = .{},
    name: ui.view.Field,
    excited: bool = false,
    greeting: bool = false,

    fn nameProblem(self: *const Form) ?[]const u8 {
        const name = self.name.submission() orelse return "Check name (one line, 64 bytes max)";
        if (std.mem.trim(u8, name, " ").len == 0) return "Enter a name";
        return null;
    }

    pub fn event(self: *Form, ev: ui.input.Event) ui.app.Action {
        const r = self.screen.handle(self, ev);
        if (r.cancelled) return .quit;
        if (r.changed == .name or r.rejected == .name) self.greeting = false;
        if (r.activated == .greet or r.activated == .name) {
            self.greeting = self.nameProblem() == null;
            if (!self.greeting) _ = self.screen.focus(.name);
        }
        return r.action;
    }

    pub fn draw(self: *Form, c: ui.Canvas, _: ui.app.Frame) void {
        var buf: [80]u8 = undefined;
        const line = std.fmt.bufPrint(&buf, "Hello, {s}{s}", .{
            self.name.value(), if (self.excited) "!" else ".",
        }) catch unreachable;
        const problem = self.nameProblem();
        const status = if (self.greeting) line else "Tab to move, Esc to quit";
        self.screen.draw(self, c, V.panel("Greeting", &.{
            V.field(.name, "Your name"),
            V.checkbox(.excited, "Add an exclamation mark"),
            V.button(.greet, "Greet  (Alt+g)").shortcut('g').disabled(problem != null),
            V.text(problem orelse status).accent(),
        }).padding(1, 0));
    }
};

pub fn main() !void {
    var buffer: [128]u8 = undefined;
    var form = Form{ .name = ui.view.Field.init(&buffer) };
    try ui.run(std.heap.page_allocator, &form, .{ .terminal = .{
        .mouse = true, .focus = true, .standalone = true,
    } });
}
```

The app owns all storage. `Field.init` splits the buffer between the editor and an atomic paste buffer, so this example accepts 64 UTF-8 bytes. If a field, text area, picker or the terminal itself loses focus mid-paste, the view discards the whole paste and reports the original ID in `r.rejected` at the end. A dedicated state struct or fields containing mutable pointers work too. Supply the same state to both calls.

### Validate at submission time

Use `field.value()` for a live preview. Use `field.submission()` when a button or shortcut accepts the form. It returns the UTF-8 text Enter would submit, or `null` during a paste or after a rejected edit. A successful edit, a successful `set`, or Escape handled by the field clears a rejection. Both methods borrow the text until the next edit. An empty string can be valid, so the example checks for a blank name separately.

A disabled button gives feedback on the next draw. A paste and Alt+g can arrive in one batch while the previous button is still enabled. The handler checks the same rule again, focuses the invalid field and shows the reason on the status line. For several fields, check in form order and focus the first one that fails. A [scroll column](SCROLL-FORMS.md) reveals it on the next draw.

For a multiline draft, add `.body` to the enum and `body: ui.TextArea` to the form. Initialize it with `.body = try ui.TextArea.init(allocator, "", 4096)` and call `defer form.body.deinit();` after constructing the form. Add `V.textArea(.body)` to the column to share the remaining height, or use `.fixed(4)` for four rows. Enter inserts a newline. Tab and Shift+Tab move focus.

Read `form.body.text()` for a preview. Disable Save while `form.body.submission() == null` and check the result again in the Save handler. Use `form.body.submissionState()` to distinguish an unfinished paste from a rejected edit. Keep the draft visible and name the affected field in your status line. [Compose](TEXTAREA.md#accept-a-draft) offers F2 to keep the previous text after a rejection. In a form with several editors, bind that action to the focused editor.

## Build a layout

`V.column(.{}, children)` lays out children from top to bottom. `V.panel("Title", children)` adds a rounded border to a column. `V.row(.{ .gap = 1, .stack_below = 48 }, children)` lays out children side by side until the available width inside padding drops below 48 cells.

- A row shares width equally by default. In a column, text, buttons, checkboxes, fields, tabs, progress bars and sparklines default to one row. Other children share the remaining height.
- To [reserve a minimum and hide optional panes by priority](ARRANGE.md), set `.tracks` on a row or column. Supply one `ui.layout.TrackSpec` per child. Track settings override ordinary child sizes on that axis. A stacked row still uses the children's height settings.
- Use `.fixed(3)`, `.percent(30)` or `.flex(2)` on a child. Sizes apply to the current axis, including after a row stacks. Fixed sizes take priority, followed by percentages and flexible shares. Earlier fixed requests win when space runs out. `V.spacer()` takes a flexible share.
- `.gap` sets a preferred uniform spacing. Rows and columns shrink it to leave room for fixed sizes and a budget of one cell per positive percentage or flex track. The usual proportions and rounding still apply. Four one-line buttons with `.gap = 1` use seven rows at full spacing. With four to six rows the gaps disappear and all four buttons remain reachable. With three rows the last button is clipped and skipped by Tab. For exact gutter priority, use `ui.layout.split` or `splitInto` directly.
- `.padding(x, y)` insets the content on both sides of each axis. On a panel this comes inside the border. `V.text("…").alignText(.right)` aligns a clipped line. `V.paragraph(bytes)` wraps text within its assigned space.
- Set `screen.theme` to a `ui.widgets.Theme` or use `.themed(palette)` for a subtree. Text and paragraphs accept `.muted()` and `.accent()`. `V.progress(fraction)` and `V.sparkline(samples)` take values from 0 to 1.

### Keep a sidebar usable when the layout stacks

A fixed width of 24 columns can become a height of three rows on a narrow screen. Give the sidebar separate tracks for each axis. The editor receives the remaining space. Focus stays on the same control as long as it remains visible.

```zig
const content = V.row(.{ .gap = 1, .stack_below = 48 }, &.{
    V.list(.files, names).width(.{ .fixed = 24 }).height(.{ .fixed = 3 }),
    V.textArea(.body),
});
self.screen.draw(self, c, content);
```

Use `.width(track)` for a horizontal row and `.height(track)` for a column or stacked row. Each accepts a fixed, percent or flex track. Only the parent’s current axis applies. The matching axis override wins over `.fixed()`, `.percent()` or `.flex()`, which in turn win over `.fit()`. Unspecified axes keep their normal defaults.

### Size controls to their content

In a row, `.fit()` reserves the display width of a label, a checkbox with its mark, or a button with one extra cell on each side. In a column these controls take one row and a fitted paragraph takes the rows it actually wraps to. Both axes include explicit padding. Other node kinds keep their defaults. Fitted sizes use the fixed track budget, so place long text in a flexible track when actions must stay visible.

```zig
const actions = V.row(.{ .gap = 1 }, &.{
    V.text("Release notes"),
    V.checkbox(.done, "Ready").fit(),
    V.button(.save, "保存").fit(),
});
```

Here the button gets six cells at any width with room for the fixed controls and gaps. The title clips first. For custom drawing, `ui.widgets.paragraphHeight(text, width, max_rows)` measures wrapping with the same line breaks and glyph widths as `ui.widgets.paragraph`.

Children can be a runtime slice. For a dynamic form, fill a local `[n]V.Node` and pass its initialized prefix to a row or column. For a large dataset, use a single list, picker or virtualized custom control.

## Route input

Tab and Shift+Tab cycle through visible, enabled controls in declaration order. A left press focuses the target. `.disabled(true)` excludes a subtree. `.shortcut('g')` binds Alt+g within the active scope. It activates a button, toggles a checkbox or moves focus to the control. The terminal must report Alt.

Use plain Enter or Space to activate a button or checkbox. When a [caption cannot fit](ACCESSIBILITY.md#allow-a-click-to-be-cancelled), `r.rejected` carries the control ID and focus stays put. Show a resize hint or stack the controls. For a custom row, pass each painter a [clipped canvas](CANVAS.md) and use `restyle` to show focus without rewriting its text.

| Constructor | State field | Controls |
| --- | --- | --- |
| `V.button(.save, "Save")` | None | Enter, Space or left press |
| `V.checkbox(.done, "Done")` | `bool` | Enter, Space or left press |
| `V.field(.name, "Name")` | `ui.view.Field` | Edit, Shift+arrow or drag to select, paste, Enter to submit |
| `V.textArea(.body)` | `ui.TextArea` | Enter for a newline, drag to select, paste multiple lines |
| `V.list(.files, labels)` | `ui.widgets.Selection` | ↑/↓, Home/End, page keys, wheel, left press, Enter |
| `V.tabs(.page, labels)` | `ui.widgets.Selection` | ←/→, Home/End, page keys, wheel, left press, Enter |
| `V.picker(.search)` | `ui.Picker` | Filter by typing or paste, navigate with ↑/↓, click a row, Enter to choose |
| `V.custom(.jobs, self, paint)` | Caller-defined | Use `r.route(.jobs)` to receive events |

Use `V.button(.publish, "Publish").onRelease()` when a click commits a change. A left press focuses and underlines the button. Dragging off removes the underline and releasing there cancels. Dragging back before release arms it again. `screen.pressed()` exposes this preview. Only `r.activated` commits a button action. The same modifier on a checkbox defers the toggle and `r.changed` until release. Keyboard activation and Alt shortcuts still work.

Keep the same ID and label throughout the gesture. A change to either, a clipped resize, focus loss or a new key cancels it. If the underlying record changes without affecting the label, call `screen.invalidate()` and verify the record again at commit. [Projects](../examples/projects.zig) uses this mode on its review and confirmation buttons. For custom painters, `ui.widgets.buttonState` supports `.normal`, `.focused`, `.pressed` and `.disabled`.

Keep tab names short and put the distinguishing words first. A strip below 16 columns shows one tab. Starting at 16 it can keep a neighbour visible. Additional tabs appear when each gets at least eight cells and all names fit with a spare cell between them. Arrow keys and the wheel reach every tab. See [the same selection at two widths](LAYOUT-INSPECTION.md#measure-the-selected-caption).

When a list or picker overflows at three or more columns, click the scrollbar above or below its thumb to move one page. Drag the thumb to scroll while keeping the selected item at the same screen row. Release anywhere to finish. If the track moves or resizes, the item count changes, the control loses focus, or keyboard input takes over, the view cancels the drag. These gestures move the selection. Only Enter confirms it. Lists and tabs require a readable glyph in the selected label. If a jump moves outside the checked pages before a redraw, Enter reports `r.rejected`. Redraw so the user can confirm the new selection. A one-row track has no drag travel, so use the wheel or keyboard. Custom controls can call `ui.widgets.Scrollbar.init(total, rows, first)` for the same optional geometry as `ui.widgets.scrollbar`. Its `top` and `thumb` are in rows, and `firstAt(top)` converts a dragged thumb position to the first visible item.

`r.activated` identifies a submission or button action. Read a list or tab selection from `.index`. For a picker, call `picker.confirmable()` for the original item index at activation. `r.changed` identifies an edit, toggle or selection/navigation request, including navigation at an edge. `r.rejected` identifies rejected input such as an overflowing paste. `r.cancelled` reports Esc. Return `r.action` unless your app needs a redraw or quit of its own.

Use `picker.selected()` for a preview. In [Projects](../examples/projects.zig), both picker Enter and the Review button use `search.confirmable()` before opening the dialog. It returns `null` when there is no match, the built-in label is unreadable, a paste is pending, input was rejected, or the user clicked a result that filtering had already replaced. A picker hidden by a scrolling form waits for a fresh preview before accepting a choice. A stale click blocks confirmation until the new rows are drawn or the user edits the query or moves the selection.

Use `form.screen.bounds(.greet)` to get a control’s absolute hit rectangle in terminal cells after drawing. It returns `null` for missing, disabled, zero-sized or modal-blocked controls and after invalidation or a failed draw. In a [headless test](TEST-SCREEN.md#zig), `try screen.clickId(&form.screen, .greet);` uses this geometry to click the center of the button after it becomes enabled.

Input targets the most recent successful draw. If a handler removes a control or replaces a list, use `return self.screen.invalidate();` after the change. This requests a redraw and stops further events in the same batch from activating stale targets. The next frame restores focus by ID. Global shortcuts such as Esc still reach the application. Call `screen.focus(.name)` after registration to move focus explicitly, and request a redraw to display it.

## Select and replace text in a single line

The field and the first row of a picker share `ui.widgets.Editor`. In a picker, editing the query updates the matches. Selecting query text leaves the highlighted result alone.

| Gesture | Effect |
| --- | --- |
| Shift+← or Shift+→ | Extend or shrink the selection by one glyph |
| Ctrl or Alt with ← or → | Move by word. Hold Shift to select |
| Ctrl or Alt with Backspace or Delete | Erase the selection or delete back or forward to the same word boundary |
| Shift+Home or Shift+End | Select to the start or end of the line |
| Left drag or Shift+click | Select from the press or the existing anchor |
| ← or → | Collapse a selection to its left or right edge, or move one glyph |
| Home or Ctrl+A, End or Ctrl+E | Move to the start or end and clear the selection |
| Backspace or Delete | Delete the selection, or one adjacent glyph |
| Type or paste | Replace the selection if the entire edit fits |
| Ctrl+U | Clear the line |

The focused line underlines the selection. Both cells of a wide glyph belong to the same character. Mouse selection requires terminal mouse reporting. Some terminals reserve Shift+click for their own selection. A focus change ends a drag and keeps the selection. A rejected or empty paste leaves the value and selection intact. Moving the caret during a pending paste in a view rejects that paste at its closing delimiter.

Fields, picker queries and [multiline drafts](TEXTAREA.md#storage-and-input-rules) use the same word boundaries. At the end of `東京　大阪`, Ctrl+Shift+← selects `大阪`. At the start of `src/main.zig`, Ctrl+→ moves to `main`. These bindings require the terminal to report the modifier. A bare Backspace always removes one glyph or the selection.

To support an explicit Copy action, read `self.name.selected()` for a field or `self.search.editor.selected()` for a picker. The returned UTF-8 slice borrows storage until the next edit. Copy it into your own buffer to retain it. The editor leaves clipboard access and shortcut choice to the application. The default runtime uses Ctrl+C to quit.

After validation, focus the first invalid field and call `try self.name.selectBytes(start, end)` with its offending UTF-8 byte range. The user can fix it with the next keystroke. Moving the selection alone cannot clear a rejected edit. [Selection rules](TEXTAREA.md#jump-to-a-search-result-or-a-diagnostic)

For a background check, read `self.name.revision()` and copy the submitted bytes into the job on the UI thread. Send the result back with the same field identity and token. Apply it only while `self.name.revision() == job.revision` and `self.name.submission() != null`. An edit from `ada` to `bob` and back to `ada` invalidates the first result. Moving the cursor preserves it. A failed edit leaves the token unchanged, but blocks submission. Keep a separate request number if multiple checks of the same revision can finish out of order. See [worker ownership](WORKERS.md).

For programmatic selection, call `editor.moveTo(start, false)` followed by `editor.moveTo(end, true)`. Both arguments are byte offsets. The editor clamps them to the text and snaps to the glyph boundary on the left. `editor.selection()` returns the ordered half-open byte range. A custom filter can compare `editor.revision` before and after input to detect a replacement even when the byte count stays the same.

## Ask for confirmation

For menus at a button, pointer or selection see [Keep a menu next to its button](POPOVERS.md). The example also tests outside dismissal and a resize.

Use `screen.drawModal(self, c, root, dialog)` with a nullable `V.Dialog`. The dialog traps Tab, shortcuts and pointer input. Removing it restores the previous focus if that control still exists. IDs must be distinct across the root and dialog. A destructive action can put Cancel first so Enter initially backs out.

```zig
const dialog: ?V.Dialog = if (self.confirming) .{
    .title = "Discard edits?",
    .height = 3,
    .body = V.row(.{ .gap = 1 }, &.{
        V.button(.cancel, "Cancel"),
        V.button(.discard, "Discard"),
    }),
} else null;
self.screen.drawModal(self, c, root, dialog);
```

Include `.cancel` and `.discard` in your enum. Close on `r.cancelled` or `r.activated == .cancel`. Apply changes only on `r.activated == .discard`. Several events may arrive in a single batch. To block events during transitions, put `if (self.screen.modalActive() != self.confirming) return .redraw;` before `handle`. For [nested dialogs](DIALOGS.md), pass the full set of open dialogs to `drawDialogs`. Return `self.screen.invalidate()` whenever that set changes. For event bubbling through ancestors use `ui.scene.Scene`.

In a raw `ui.scene.Scene`, register controls in paint order. When two independent pointer regions coincide, only the front one can take focus. Even a disabled overlay blocks the region beneath it. One exposed cell keeps a control reachable, and an exposed child also keeps its ancestors eligible. For intentional keyboard-only targets use `.pointer = false`. They neither cover other regions nor require an exposed cell.

## Add a custom control

`V.custom` calls the painter synchronously with a clipped canvas, inherited theme and focus flag. Pass `null` as the ID for a decorative node. Interactive nodes receive pointer capture during a drag. `r.route(id)` returns a `ui.scene.Routed` with the original event, absolute bounds, optional local point and a clamped point for drags.

`screen.captured()` returns the owner of a left-button drag or `null`. A custom drag survives a redraw at the same clipped bounds. Moving or resizing the control, replacing its kind, losing focus, invalidating the view, a key, a paste or a missing button report ends the drag. The view discards the remaining drag and release. For a preview, handle the routed release first, then discard any unfinished preview if the control no longer owns capture. Check again after layout and programmatic focus changes. Call `screen.invalidate()` when a different record takes over the same ID and bounds.

Here is a model that embeds a virtualized table. It owns the records and delegates navigation to `ui.data.Table`. An app can handle its `.sort` and `.activate` results in the same switch.

```zig
const Jobs = struct {
    const View = ui.view.UI(enum { jobs });
    screen: View = .{},
    table: ui.data.Table = .{ .columns = &.{.{ .title = "Job" }} },
    names: []const []const u8,

    fn record(self: *Jobs, row: *ui.data.Table.Row, i: usize) void {
        row.write(self.names[i]);
    }

    fn paint(self: *Jobs, c: ui.Canvas, theme: ui.widgets.Theme, focused: bool) void {
        var colors = theme;
        if (!focused) colors.accent = colors.muted;
        _ = self.table.draw(c, self.names.len, colors, self, record);
    }

    pub fn draw(self: *Jobs, c: ui.Canvas, _: ui.app.Frame) void {
        self.screen.draw(self, c, View.custom(.jobs, self, paint));
    }

    pub fn event(self: *Jobs, ev: ui.input.Event) ui.app.Action {
        const r = self.screen.handle(self, ev);
        if (r.cancelled) return .quit;
        if (r.route(.jobs)) |msg| {
            switch (self.table.handle(msg.event, msg.bounds, self.names.len)) {
                .changed => return .redraw,
                else => {},
            }
        }
        return r.action;
    }
};
```

## Lifetimes and limits

A node borrows its children, text, samples and custom context **until draw returns**. Keep these alive and unchanged through both layout and paint. Never return a node pointing to a helper's local child array or formatting buffer. For reusable panels, pass storage from the caller. Avoid reentering the same screen from a painter.

A screen stores geometry and event metadata for each enum tag. It retains no canvas, node, custom pointer or model pointer. Field and picker buffers must still outlive their state. View traversal allocates no heap memory. Text area edits can allocate and report allocation failures through `r.rejected`. It permits 64 children per container, 24 levels including the root, 1,024 nodes per frame including the dialog and one active dialog.

`draw` and `drawModal` show the error name on invalid trees and expose `screen.last_error`. For explicit handling, use `try screen.tryDraw(model, c, root, dialog)`. Validation errors such as duplicate IDs, missing or incorrectly typed state, conflicting shortcuts or exceeded limits clear stale hit regions and leave the canvas untouched. A valid next frame restores routing.
