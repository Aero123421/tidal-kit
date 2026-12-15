# Keyboard focus and color in cell apps

Try your app with the mouse disconnected and `NO_COLOR=1`. Can you find the current field, see a selection, recover from a rejected edit and close a dialog? A plain text snapshot preserves labels but loses most of these cues.

The interactive loops in Zig, C, Rust, Go, Python and Node apply the first matching color hint below. An explicit application mode takes priority.

| Environment | Output |
| --- | --- |
| Nonempty `NO_COLOR` or `TERM=dumb` | Monochrome |
| `COLORTERM=truecolor`, `COLORTERM=24bit` or nonempty `WT_SESSION` | RGB |
| `TERM` ends in `-256color` | 256 colors |
| Other terminals | RGB |

This check uses the process environment without probing the terminal. To choose a palette before opening a native session, read `ui.app.Capabilities.detect().mode` in Zig, `tidal_terminal_mode()` in C, `Mode::detect()` in Rust, `tidal.TerminalMode()` in Go or `Mode.detect()` in Python. An offscreen surface starts in RGB unless you override it.

Monochrome still emits terminal controls for positioning and emphasis. Offer a plain text path for pipes and for readers who prefer linear output. Include focus, selection, errors and disabled states in words where they matter.

## Follow focus without a mouse

Use [directional focus](NAVIGATION.md) for a group of buttons or cards. Reserve arrow keys for the current editor when entering text.

Resize a confirmation dialog until **Cancel** no longer fits but **Delete** does. If **Cancel** had focus and is still registered, focus pauses. Enter and Space cannot confirm **Delete**. Expand the dialog to restore **Cancel**, or use Tab, Shift+Tab or a click to pick a visible control. In a native app, keep registering the same enabled ID with a zero-sized rectangle through the resize.

Removing, disabling or covering the control with another target can transfer focus to the first eligible control. An empty scope keeps the preferred ID without an active keyboard target. Use stable IDs, invalidate a replaced record and check the selected record again in the action handler.

In [`ui.view.UI`](../src/view.zig), Tab advances and Shift+Tab goes back. Disabled controls are skipped. A modal keeps focus inside its body until the app removes it. Use visible labels and show shortcut keys in the UI.

| Control | Keyboard | Visual cue |
| --- | --- | --- |
| Button or checkbox | Plain Enter or Space | Reverse video on focus, underline during a held press. Disabled controls use dim or, with the high-contrast presets, italic. Checkboxes use `[x]` or `[ ]`, shortened to `x` or `-` in tight spaces. |
| Field | Left and Right move the caret. Enter submits. | A reversed cell or wide glyph marks the caret. |
| List or tabs | Up and Down for lists, Left and Right for tabs. Enter activates. | The selected item uses reverse video on focus and underline when focus leaves. An empty focused control reverses its first cell. |
| [TextArea](TEXTAREA.md) | Enter inserts a line. Shift with arrows selects. Ctrl+Z undoes. | A reversed cell marks the caret. Underlining marks the selected text even when focus moves. |
| Picker | Type to filter, Up and Down to move, Enter to choose. | The caret and selected result use reverse video on focus. The selection stays underlined when focus leaves. |

List and picker rows reserve space for a marker only when at least four content cells remain. Zig view lists and tabs keep the first readable glyph when it fits. If the label is unreadable, Enter reports the control ID in `rejected`. Show a resize hint and keep the current selection. A built-in picker displays ↔ in place of an unreadable label and ignores attempts to choose or check it. Provide meaningful text for each action or use a custom row painter to show identifying information. Give a picker at least two rows to show a result below its query. In one row, a native picker shows the query and current result side by side at six columns or wider. Enter waits for the new result to be painted. At narrower widths a resize hint replaces the one-row picker and Enter is disabled. The picker warns about rejected input. Edit, clear with Ctrl+U or navigate before choosing.

Standalone [data views](DATA.md) rely on the app to route input. Tables and trees reverse the selected row. A log search reverses the matching row. Left and Right in a data table move the underline between column titles. Pressing `s` requests a sort. The arrow indicates the applied sort. When composing several views, identify the pane receiving keys in a heading or status line. Use a row's supplied style when painting custom cells.

### Switch to another terminal

In this checkout, Zig typed views and retained JavaScript views keep the keyboard target when the terminal reports focus loss. The caret, focus mark and pressed state disappear. The selection and modal stay put. Returning restores the focus mark. Releasing an interrupted click cannot confirm it.

Forward focus reports to `view.handle` in Zig or `focus.dispatch` in JavaScript, including during a drag or paste. Use the built-in frame's focus flag for custom drawing. The logical owner (`view.focused()` or `focus.id`) can still be present while a [recorded control](LAYOUT-INSPECTION.md) has `focused = false`. Keep your own hover and press state separate from selection and clear it on blur.

For a native callback, combine your current control ID with the terminal's foreground state when passing a widget's `focused` flag. See [Rust](../bindings/rust/examples/projects.rs), [Go](../bindings/go/cmd/projects/main.go) and [Python](../bindings/python/snippets.py). A terminal without focus reports starts and stays foregrounded. Validate the action again when accepting input.

### Leave a browser canvas with Tab

Open [Studio](../TidalStudio.html) and press Tab through the canvas controls. Tab after **Speed** reaches **Help** when the adjustment panel is closed. Shift+Tab from **Help** returns to the last visible control. Shift+Tab from the first control leaves the canvas. Open Help with Enter on the button or with **?** on the canvas. Esc returns to the opener.

Press **A** on the canvas and wait for the adjustment panel to open. Shift+Tab twice reaches **Brightness**. Use the arrows to change its value. The [browser host](../playground/studio.js) updates a polite live region with the focused control, scene, playback state and settings. It uses the percentages shown in the panel and skips animation frames with unchanged text. The [offline checks](../playground/studio_check.py) verify focus and live region updates in English and Japanese. Check spoken feedback separately with your screen reader.

### Allow a click to be cancelled

In a [shortcut bar](HINT_BARS.md), keep the key and caption in one hit area. Let a user drag off the label to cancel. Keep help reachable when lower-priority items disappear, and check that a click leaves the text caret in the editor.

A control can keep its focus while a resize hides its caption. In Zig's `ui.view` a button or labeled checkbox needs at least one visible non-space glyph before activation. The view reports the ID in `rejected` if the caption does not fit. For a destructive action, require enough room for the **whole** name and show which record will change. When you draw and route controls separately, enforce that rule in the handler as well as the layout. Terminal settings may suppress italic or dim. Explain unavailable actions in words.

For a button that changes data, let the user press, drag away and release to cancel. Dragging back before release should restore the held feedback. Always offer a keyboard action and a visible way to back out. Confirm the record identity at the point of use.

| Interface | Opt in | Feedback |
| --- | --- | --- |
| [Zig](COMPONENTS.md) | `V.button(.apply, "Apply").onRelease()` | `screen.pressed()` |
| [JavaScript and TypeScript](../bindings/js/README.md) | `activateOn: "release"` on a button, also in React and Solid | `focus.pressedId` |
| [C](C.md) | `TIDAL_FOCUS_CAPTURE` and `tidal_focus_confirmed` | `tidal_focus_pressed` |
| [Rust](RUST-COMPONENTS.md) | `.capture()` and `router.confirmed()` | `router.pressed()` |
| [Go](GO-COMPONENTS.md) | `Capture: true` and `router.Confirmed()` | `router.Pressed()` |
| [Python](PYTHON.md) | `capture=True` and `focus.confirmed` | `focus.pressed` |

With a native focus router, check the confirmed ID immediately after routing each event. It can identify any focused or captured control. Compare it to the specific button ID. If a resize hides all actions, sync the empty scope so a later release cannot apply the old action.

### Keep typing after a click

Clicking **Help** next to a search field should leave the caret in the field. If the same action has a visible keyboard shortcut, you can keep its mouse target out of the Tab order. Example for a Zig form, `V.button(.help, "Alt+H Help").pointerOnly().onRelease().shortcut('h')`. Both the click and Alt+H report `.help` in `activated`. A checkbox uses `changed`. Text input remains with the previous field.

| Host | Pointer-only target | Confirm inside |
| --- | --- | --- |
| Zig Scene | Top-level `.focusable = false` | `.capture = true` with `ui.scene.Press` |
| C | `TIDAL_FOCUS_POINTER_ONLY` | Add `TIDAL_FOCUS_CAPTURE` |
| Rust | `.pointer_only()` | Chain `.capture()` |
| Go | `PointerOnly: true` | Set `Capture: true` |
| Python | `pointer_only=True` | Set `capture=True` |
| JS and TS | `pointerOnly: true` | Set `activateOn: "release"` |

Map the key to the same action in your handler when you use these lower-level options. For a [shortcut bar](HINTS.md), register only the spans that fit and keep their action IDs stable. If the keyboard owner changes while a click is held, the old action must not run. In a native app, buttonless movement after a lost release resumes hover over the actual target.

### Make input errors visible

For a [multiline editor](TEXTAREA.md#accept-a-draft), keep a rejected draft visible, hide or disable Submit and allow a separate action to keep the previous text. Recheck submission in the handler even if the button was enabled in the last frame.

Give the field a persistent label. Placeholder text disappears as soon as the user types. [Form rows](FORM-ROWS.md) can reserve space for an error while the user is typing.

- In a native `Field`, a rejected edit preserves the previous value and blocks Enter. Check the rejection flag after each event. Show a message such as “Input rejected. Edit or press Esc.” Clear it after a successful edit, replacement or cancellation. Only a submitted result accepts the value. In Python these checks are `field.state.rejected` and `result is FieldResult.SUBMITTED`.
- In Node, `LineEditor` reports a rejected edit in `lastError`. Read it immediately after `handle(event)`. Later events can clear the error. Check `canSubmit` before accepting Enter. It stays false through cursor movement after rejection. A successful edit, undo, redo or explicit assignment can restore it. The host decides when Enter submits.
- Route Tab and Shift+Tab through the focus manager. Route complete pastes to the active control as data. A user may press Esc or Enter while choosing a conversion candidate. Only handle keys the terminal actually delivers. See [IME placement](IME.md).

## Choose a palette

These named presets share the same RGB values across bindings. Dusk is a softer dark palette. The JavaScript default differs from the native default.

| API | Dusk | High-contrast dark | High-contrast light |
| --- | --- | --- | --- |
| [Zig](STARTERS.md) | `ui.widgets.Theme.dusk` | `ui.widgets.Theme.highContrastDark` | `ui.widgets.Theme.highContrastLight` |
| [C](C.md) initializers | `TIDAL_THEME_DUSK` | `TIDAL_THEME_HIGH_CONTRAST_DARK` | `TIDAL_THEME_HIGH_CONTRAST_LIGHT` |
| [Rust](../bindings/rust/README.md) | `Theme::DUSK` | `Theme::HIGH_CONTRAST_DARK` | `Theme::HIGH_CONTRAST_LIGHT` |
| [Go](../bindings/go/README.md) | `tidal.DuskTheme()` | `tidal.HighContrastDark()` | `tidal.HighContrastLight()` |
| [Python](../bindings/python/README.md) | `Theme.DUSK` | `Theme.HIGH_CONTRAST_DARK` | `Theme.HIGH_CONTRAST_LIGHT` |
| [JavaScript](../bindings/js/README.md), React, Solid | `themes.dusk` | `themes.highContrastDark` | `themes.highContrastLight` |

Use the theme background for the entire screen, including the margins and any popup. Pass the same theme to each native widget. For example, in Python use `ui.clear(theme.bg)` followed by `field.draw(ui, focused=active, theme=theme)`.

In JavaScript, use `ui.draw(tree, { theme: themes.highContrastLight, focus })` or set the theme on a subtree. A subtree passes its theme to a `LineEditor` with a stable ID. Keep the editor instance between frames.

| Adapter | Themed editor inside a column |
| --- | --- |
| [React](../bindings/react/README.md) | `<Column theme={themes.highContrastLight}><View id="name" painter={editor} height={1} /></Column>` |
| [Solid](../bindings/solid/README.md) | `column({ theme: themes.highContrastLight }, view(editor, { id: "name", height: 1 }))` |

Both adapters export `themes`. Import `LineEditor` from `tidal-kit/line-editor`. The default caret uses reverse video. Overriding `cursorFg` or `cursorBg` switches the caret to underline, which selection also uses. Check that you can still locate the caret in monochrome.

[Widget tests](../src/widgets.zig) calculate relative luminance from linearized sRGB for both high-contrast presets. Indexed output picks the nearest RGB match among the standard xterm six-level color cube and its 24 grayscale entries. [JavaScript tests](../bindings/js/theme.test.js) also check the colors emitted for actual widgets. The native `selected` color is called `surface` in JavaScript.

| Pairs tested in each high-contrast palette | Minimum ratio required by the test |
| --- | --- |
| Foreground, muted text and accent against both background and selection | 7∶1 |
| Edge against background and progress fill against edge | 3∶1 |

The [diff view](DIFF.md#make-changes-stand-out) has a separate Dusk preset with syntax and inline changes. Its tests check readable text and change signs against their actual backgrounds at 4.5∶1 or better in RGB and indexed modes. The JavaScript `SessionView` also has its own light and dark themes.

To check a custom palette in Zig, call `ui.testing.contrastRatio(foreground, background, mode)`. The result is an optional ratio from 1 to 21. Indexed mode compares the colors after mapping them to the standard palette. Monochrome returns `null` because the terminal supplies the colors. Pair color with a shape, a text label or emphasis. For example, the [file map](CHARTS.md) has a selection diamond and explicit signed counts.

These checks cover the named colors before effects such as modal dimming. Actual terminal palettes, transparency and font rendering can change the result.

### Start with your own colors

Run [Palette](PALETTE.md) to edit the background, text and accent together. The preview shows the lower contrast ratio on the normal and selected backgrounds. Export the result as a theme expression, CSS or JSON.

Suppose your project uses orange `#ee7400` on warm paper `#faf3e8`. The logo color is hard to read as a small label. Give Tidal the paper, preferred text and accent colors once when loading settings. It keeps the paper and adjusts the inks where needed. The [same inputs](../tests/interaction_parity.py) produce the same six colors across hosts. Pass the result to every component in the pane.

| Host | Standard contrast | High contrast |
| --- | --- | --- |
| Zig | `try ui.widgets.Theme.fromColors(bg, fg, accent, .standard)` | Use `.high` |
| C | `tidal_theme_from_colors(bg, fg, accent, 0, &theme)` | Pass 1 as the fourth argument |
| Rust | `Theme::from_colors(bg, fg, accent, false)?` | Pass `true` |
| Go | `theme, err := tidal.ThemeFromColors(bg, fg, accent, false)` | Pass `true` |
| Python | `Theme.from_colors(bg, fg, accent)` | Add `high_contrast=True` |
| JS and TS | `ui.themeFromColors({ bg, fg, accent })` | Add `highContrast: true` |

The standard setting targets 4.5∶1 for the three text colors on both surfaces and 3∶1 for the progress fill against its track. High contrast uses the stricter table above. Both settings check RGB and indexed output. For example, with `fg = 0x414b60` the orange label becomes `#703600` in the standard setting and `#612f00` in high contrast.

A fixed mid-gray background such as `#808080` cannot reach 7∶1 even with black or white ink. If generation fails, keep the previous palette or fall back to a named preset. C returns zero and leaves `theme` unchanged. Handle the error or exception in the other bindings.

For Markdown in Zig, pass `ui.richtext.Theme.fromBase(theme)`. It selects syntax colors for the inset code surface. Use `ui.diff.Theme.fromBase(theme)` for plus and minus lines. Native bindings do this when you supply a base theme. The [rendering tests](../src/palette.zig) check the text of a Rust code block, inline code and unified and split diffs under both high-contrast presets. If you set your own syntax colors or draw translucent [overlays](CANVAS.md), check the final cells again.

The [frozen layout viewer](LAYOUT-INSPECTION.md#check-the-selected-row-in-256-colors) shows the contrast of an individual cell in RGB and indexed color. Move between a normal row and the selected one to see how the background affects secondary text. Measure the unrounded value in tests, especially near 4.5.

## Check your app

1. Start with the [headless caret tests](TEST-SCREEN.md). Assert the cursor position and reverse attribute, then move focus away. A selection and an insertion point should be distinguishable. Cell inspection returns the original RGB values even in indexed and monochrome modes.
2. Test a narrow window with a wide glyph at the edge. Open a modal, cycle through its controls in both directions, cancel and check that the opener regains focus. Check that hidden or disabled actions cannot be triggered.
3. Try a real terminal with colors enabled and disabled. Check both light and dark backgrounds. The [optional xterm test](XTERM.md) exercises a real terminal. If attributes are hard to distinguish, provide a text cue. For motion-sensitive users, honor Zig’s `frame.reduced_motion` and provide a static status.

These checks do not establish screen reader support or accessibility conformance. Test with the terminal and assistive technology your audience uses.
