# Keyboard focus and color in cell apps

With default options, `ui.run` uses monochrome output when `NO_COLOR` has a nonempty value. An explicit `.mode` takes priority. Monochrome output retains cursor movement, reverse video, underline and bold. For plain output to a pipe, provide a text mode in your application. A grid snapshot preserves labels but drops style attributes.

## Follow focus without a mouse

In [`ui.view.UI`](../src/view.zig), Tab advances and Shift+Tab goes back. Disabled controls are skipped. A modal keeps focus inside its body until the app removes it. Use visible labels and show shortcut keys in the UI.

| Control | Keyboard | Visual cue |
| --- | --- | --- |
| Button or checkbox | Enter or Space | Reverse video on focus. Checkboxes also show `[x]` or `[ ]`. |
| Field | Left and Right move the caret. Enter submits. | A reversed cell or wide glyph marks the caret. |
| List or tabs | Up and Down for lists, Left and Right for tabs. Enter activates. | The selected item uses reverse video on focus and underline when focus leaves. An empty focused control reverses its first cell. |
| [TextArea](TEXTAREA.md) | Enter inserts a line. Shift with arrows selects. Ctrl+Z undoes. | A reversed cell marks the caret. The selection also remains visible when focus moves. |
| Picker | Type to filter, Up and Down to move, Enter to choose. | The caret and selected result use reverse video on focus. The selection stays underlined when focus leaves. |

List and picker rows reserve space for a marker only when at least four content cells remain. Give a picker at least two rows to show a result below its query. A rejected edit displays a warning. Edit, clear with Ctrl+U or navigate before choosing. The [optional xterm test](XTERM.md) checks both color modes.

Standalone [data views](DATA.md) rely on the app to route input. Tables and trees reverse the selected row. A log search reverses the matching row. Left and Right in a data table move the underline between column titles. Pressing `s` requests a sort. The arrow indicates the applied sort. When composing several views, identify the pane receiving keys in a heading or status line. Use a row's supplied style when painting custom cells.

## Choose a palette

The default palette is unchanged. Assign a preset to a Zig view’s `theme` or pass one directly to a widget. The Rust and Go bindings expose the same colors.

| API | Dark | Light |
| --- | --- | --- |
| [Zig](STARTERS.md) | `ui.widgets.Theme.highContrastDark` | `ui.widgets.Theme.highContrastLight` |
| [Rust](../bindings/rust/README.md) | `Theme::HIGH_CONTRAST_DARK` | `Theme::HIGH_CONTRAST_LIGHT` |
| [Go](../bindings/go/README.md) | `tidal.HighContrastDark()` | `tidal.HighContrastLight()` |

[Widget tests](../src/widgets.zig) calculate relative luminance from linearized sRGB for both presets. They also model the renderer’s six-level indexed conversion with the standard xterm color cube.

| Pairs tested in each palette | Minimum ratio required by the test |
| --- | --- |
| Foreground, muted text and accent against both background and selection | 7∶1 |
| Edge against background and progress fill against edge | 3∶1 |

These checks cover the named colors before effects such as modal dimming. Actual terminal palettes, transparency and font rendering can change the result. In monochrome mode the terminal supplies both colors.

## Check your app

Run `zig build test` for the library checks. The view test drives normalized Tab events, checks individual cells and inspects monochrome ANSI output. In your own tests, set `.mode = .mono` explicitly with `ui.testing.init`, which ignores environment hints. Check focus separately from text snapshots.

Try the app with `NO_COLOR=1` on each target terminal. Verify Tab order, reverse video, underlines, narrow layouts, modal return and cancellation. If a terminal suppresses attributes, add a text cue for focus. Label disabled actions in text when their availability matters. For motion-sensitive users, honor `frame.reduced_motion` and provide a static status. These headless checks do not establish screen reader support or accessibility conformance.
