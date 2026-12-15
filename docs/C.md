# Write a terminal app in C11

[日本語](C.ja.md) · [List and preview](#fit-a-list-and-preview-to-the-screen) · [Design system](DESIGN.md#fit-the-available-columns) · [ANSI logs](#find-and-reveal-a-match-in-an-ansi-log)

Try the [print queue](../examples/queue.c) with a C compiler and the matching native Tidal Kit SDK. The app uses one library, `libtidal`. The optional [tidal_app.h](../include/tidal_app.h) header handles the event loop, terminal cleanup and resizing. It adds no shared-library symbols. Keep it with [tidal.h](../include/tidal.h) and the library from the same release. Older ABI 1 builds can lack the focus, polling, image or pixel mouse functions.

## Generate a standalone queue

Start in the extracted [v2.0.0 full SDK](https://github.com/Aero123421/tidal-kit/releases/tag/v2.0.0) root with Python 3.9+ and a C11 compiler. Use the tools bundled with that download. The [setup check](DOCTOR.md) prints commands for your host. On Linux or macOS, use a new directory and run the screen test before opening the app.

**From a checkout**, first run `zig build native-static -Doptimize=ReleaseSafe` with Zig 0.14.1 at the repository root. Append `--prefix zig-out` to each `doctor.py`, `new.py` (including `--library`) and `tests/c_starters.py` command below. The release libraries in `dist/` lack functions used by this checkout.

```sh
python3 tools/doctor.py c --template queue
python3 tools/new.py c print-queue --template queue
cd print-queue
cc -std=c11 -Wall -Wextra -Isdk/include test_queue.c sdk/lib/libtidal_static.a -o test_queue
./test_queue
cc -std=c11 -Wall -Wextra -Isdk/include queue.c sdk/lib/libtidal_static.a -o queue
./queue --snapshot
```

Run `./queue` in a terminal. Edit `queue.c` and recompile after changes. Keep the local `sdk/` directory with the source when moving the project. The executable links Tidal statically. On Windows x64 use a Visual Studio x64 Developer Command Prompt, replace `python3` with `python` and use the generated README’s `cl` command.

For the smallest app, run `python3 tools/new.py c my-counter` from the SDK root. For an existing project, `python3 tools/new.py c my-sdk --library` writes headers in `my-sdk/include`, static libraries in `my-sdk/lib` and the accompanying notices.

- **Linux and macOS** use `libtidal_static.a` for the terminal and `libtidal_pixels_static.a` for the raster API. Link just the libraries your app uses. The packaged Apple Silicon libraries target macOS 13 or later.
- **Windows x64** uses `tidal_static.lib` for both APIs. It contains separate objects so cell-only programs can omit the rasterizer. With MSVC, link `tidal_static.lib kernel32.lib ntdll.lib`. With MinGW-w64 GCC, put `-lntdll` after `tidal_static.lib`. The Queue example writes UTF-16 to a Windows console and UTF-8 to a pipe.

To run the exact build commands printed for both projects, use `python3 -I tests/c_starters.py` from the SDK root. On Windows, use `python` from the x64 Developer Command Prompt.

## Test an interaction without a terminal

The [queue test](../examples/test_queue.c) includes `queue.c` with `TIDAL_NO_MAIN` defined. Compile each file separately. A passing test exits silently. The test enters **東**, narrows the screen to 32 columns and checks that the selected job is still Tokyo. It cancels the first confirmation, returns to 72 columns and releases just that job.

In this checkout, both C starters run the production `tidal_program` on a `tidal_test_screen` from [tidal_app.h](../include/tidal_app.h). Use the matching library and headers built after v2.0.0.

1. Initialize a fresh screen with `tidal_test_init` and call `tidal_test_step(&s, 0)` to paint. Keep the screen alive for the interaction.
2. Pass one terminal read to `tidal_test_feed` or send a typed event with `tidal_test_send`. A read can end midway through UTF-8, a pointer report or a bracketed paste. Call `tidal_test_timeout` to resolve a standalone Escape. The [counter test](../examples/test_counter.c) combines raw keys and a typed click.
3. Change the physical size with `tidal_test_resize`. Step again to update the hit regions. Check the model and the grid with `tidal_cell_at` or `tidal_snapshot` on `s.ctx`. Call `tidal_test_deinit` when finished.

The screen follows `tidal_run` for Ctrl+C keys outside a paste and for focus changes. With `TIDAL_FOCUSED_INPUT`, Enter during focus loss cannot approve a job. Try the [two-Enter test](#test-the-counter) below.

With `TIDAL_STANDALONE` or `TIDAL_INTERRUPT_PASTE`, use a [terminal test](../tests/c_app.py) to check that Ctrl+C alone exits after 500 ms of silence during a paste. On a test screen, `0x03` inside a bracketed paste remains paste data even after `tidal_test_step(&s, 500)` or `tidal_test_timeout(&s)`.

To test a window switch during a paste, [split the opener across reads](TEST-SCREEN.md#split-a-paste-across-a-focus-change) and send focus events with `tidal_test_send`. A custom decoder that accepts out-of-band window events can pass `TIDAL_RETIRE_FOCUS` to `tidal_parser_step` on each focus transition. If the app received a paste begin, cancel its edit and ignore the tail through the matching end. Use read markers to guard against an adjacent Enter.

In this checkout, the queue test also interrupts a paste by hiding the list or losing terminal focus. The queue tracks whether the picker received paste-begin because `tidal_resize` can clear the current focus ID before the next draw. If the list disappears, `cancel_paste` sends focus-out and paste-end directly to the picker. The previous filter survives. Edit it or move the selection before pressing Enter again. A resize that keeps the list visible lets the paste finish normally.

Return to the SDK root for the direct build below.

## Run the queue

Build the queue in this checkout with Zig 0.14.1 and a C11 compiler. It uses `TIDAL_FOCUSED_INPUT`, added after v2.0.0. If you have the released SDK, use the queue source and build commands supplied with that SDK.

```sh
zig build native native-static -Doptimize=ReleaseSafe
sdk=zig-out
cc -std=c11 -Wall -Wextra -I"$sdk/include" examples/queue.c "$sdk/lib/libtidal_static.a" -o queue
./queue --snapshot 72 14
./queue
```

Type `gallery` to filter, or select a job with the arrow keys or mouse. Press Enter to review it. **Cancel** has initial focus. Tab to **Release** and press Enter to move the job from held to ready. Repeat to put it back on hold. Esc backs out, clears a filter or exits. Ctrl+C exits from anywhere. Changes stay in memory and the example never sends work to a printer.

At 64 columns the ticket sits beside the list. Try `./queue --snapshot 32 12` to see it underneath. Snapshots use the same draw callback as the interactive app, without terminal setup or escape sequences. They retain spaces and omit the final newline.

For a shared library on Linux, replace the archive with `-L"$sdk/lib" -ltidal` and run `LD_LIBRARY_PATH="$sdk/lib" ./queue`. On macOS use `DYLD_LIBRARY_PATH`. The header accepts both C11 and C++11 callers. The example source uses C11 syntax.

**Linux and libm.** With the shared libraries built from this checkout, put `-lm` before `-ltidal` and `-ltidal_pixels` if you need the system math library’s behavior, including `errno`. The build still provides weak runtime symbols used by older binaries. The public C API consists of the `tidal_*` functions in the installed headers.

If you use the **published v2.0.0 SDK** with libm, choose the SDK’s static archives. On x86-64 with glibc 2.41 we reproduced a crash before `main` when the loader brought in libm before either v2.0.0 shared library. The current checkout [tests both link orders](../tests/compat_math.c).

## Start with two callbacks

Save this as `counter.c` and use the same compile command with `counter.c` and `-o counter`. Press Enter to count and Esc to quit.

```c
#include <tidal_app.h>
#include <stdio.h>

static int draw(void *model, tidal_ctx *ctx, tidal_rect screen) {
    char line[64];
    int n = snprintf(line, sizeof line, "Count %u    Enter +1    Esc quit", *(unsigned *)model);
    tidal_clear(ctx, 0x0b0e18);
    return n >= 0 && (size_t)n < sizeof line &&
           tidal_label(ctx, &screen, line, (uint32_t)n, TIDAL_CENTER, NULL);
}

static enum tidal_action update(void *model, enum tidal_step step, const tidal_event *e) {
    if (step != TIDAL_EVENT || e->kind != TIDAL_KEY) return TIDAL_IGNORE;
    if (e->key.code == TIDAL_KEY_ESCAPE) return TIDAL_QUIT;
    if (e->key.code != TIDAL_KEY_ENTER) return TIDAL_IGNORE;
    ++*(unsigned *)model;
    return TIDAL_REDRAW;
}

static const tidal_program app = {
    .draw = draw, .update = update,
    .flags = TIDAL_STANDALONE | TIDAL_FOCUSED_INPUT
};

#ifndef TIDAL_NO_MAIN
int main(void) {
    unsigned count = 0;
    const char *error = tidal_run(&app, &count);
    if (error) fprintf(stderr, "%s\n", error);
    return error != NULL;
}
#endif
```

`tidal_run` calls both functions serially on the calling thread. Your model and any widget handles belong to you. The runner owns the terminal session and drawing surface.

`tidal_run` starts in the mode returned by `tidal_terminal_mode()`. This checks [environment hints](ACCESSIBILITY.md) including `NO_COLOR`, `TERM` and `COLORTERM`. To honor an explicit application preference, call `tidal_set_mode(ctx, mode)` in the draw callback. Use 0 for RGB, 1 for indexed color or 2 for monochrome. Surfaces created directly with `tidal_create` start in RGB.

- **Draw** receives a borrowed surface and its current rectangle in cells. Paint the whole frame and return nonzero on success. Clear first to erase old text. The renderer sends only changed cells. Leave resizing, presenting and destroying this surface to the runner.
- **Update** returns `TIDAL_IGNORE`, `TIDAL_REDRAW`, `TIDAL_QUIT` or `TIDAL_FAIL`. Several updates can arrive before a draw. The queue checks that the visible dialog matches its state before acting on another key.
- **Cleanup** runs on Ctrl+C, EOF, a quit action or a reported error. Return normally from callbacks. Avoid `exit`, `longjmp` and C++ exceptions across the runner. Print diagnostics after `tidal_run` returns. Its result is NULL on success or a static message on failure. By default, the host owns all process signal handlers.

### Test the counter

Save this as `test_counter.c` beside `counter.c`. Send two Enter keys. Only the second arrives while the app has focus. The model should count one and the user should still see that value after a resize to one row.

```c
#define TIDAL_NO_MAIN
#include "counter.c"
#undef NDEBUG
#include <assert.h>

int main(void) {
    unsigned count = 0;
    tidal_test_screen s;
    assert(tidal_test_init(&s, &app, &count, 48, 3));
    assert(tidal_test_step(&s, 0) && s.drawn);

    /* Enter while blurred, then Enter after focus returns. */
    const char input[] = "\033[O\r\033[I\r";
    assert(tidal_test_feed(&s, input, sizeof input - 1));
    assert(count == 1);
    assert(tidal_test_resize(&s, 36, 1));
    assert(tidal_test_step(&s, 16) && s.drawn);

    uint8_t text[37];
    assert(tidal_snapshot(s.ctx, text, 36) == 36);
    text[36] = 0;
    assert(strstr((const char *)text, "Count 1"));
    assert(tidal_test_feed(&s, "\003", 1) && s.finished && !s.error);
    tidal_test_deinit(&s);
    return 0;
}
```

From the checkout root, compile only `test_counter.c`. It includes the program with its interactive `main` disabled.

```sh
cc -std=c11 -Wall -Wextra -Izig-out/include test_counter.c \
  zig-out/lib/libtidal_static.a -o test_counter
./test_counter
```

Pass elapsed milliseconds to `tidal_test_step`. Each turn runs at most one tick and one draw. Inside `draw`, `tidal_frame_info` and `tidal_request_frame` work against the manual clock. A draw with no visual changes sets `s.drawn` and leaves `s.bytes == 0`. Set `s.reduced_motion = 1` to test motion preferences.

The screen starts in RGB. Use `tidal_set_mode` to change it. Images use their cell fallback. Send `TIDAL_WAKE` and `TIDAL_IDLE` explicitly with `tidal_test_signal`. Keep [terminal tests](../tests/c_app.py) for terminal setup, signal delivery and image transfer.

## Run a foreground CLI

If your program owns the process and its signals, set `.flags = TIDAL_STANDALONE` as in the counter above and [queue.c](../examples/queue.c). The same flag works with `tidal_app_open_ex`, `tidal_pick_ex` and `tidal_pick_with_waker`. Leave it off in an embedded runtime or a library that can be unloaded. Keep Tidal loaded for the life of the process.

On Linux and macOS the session temporarily handles SIGINT, SIGTERM, SIGHUP and SIGWINCH. Closing restores the previous handlers. Keep these signals unblocked. Signal handlers only set flags. The loop acts on them when it regains control.

- SIGINT, SIGTERM and SIGHUP request a normal exit (`TIDAL_DONE` for a pull loop), even during the first terminal write or a stalled frame. A callback must still return. If the initial write makes no progress for about two seconds, opening fails. Always close a successfully opened session once. On blocked output, cleanup prioritizes restoring input settings and some screen modes may remain active.
- SIGWINCH forces a full repaint even if the terminal returns to the same size. With default SIGTSTP and SIGCONT dispositions, the app yields the terminal before suspension and repaints on foreground resume. See [job control](JOB-CONTROL.md) for limits including forced stops. Raw Ctrl+Z remains a key.

Windows keeps its console signal policy. On all three platforms, standalone mode also lets the user abandon an unfinished bracketed paste. After at least 500 ms without input, pressing Ctrl+C alone ends the session. Windows requires a native Ctrl+C key record. Discard any partial paste on exit. This gesture also applies when `TIDAL_HANDLE_CTRL_C` routes ordinary Ctrl+C keys to your callback.

If your runtime manages signals, set `TIDAL_INTERRUPT_PASTE` to opt into just that gesture. It requests `TIDAL_DONE` from the app loop or returns zero from a picker. Leave both recovery flags off if even an isolated byte 3 in a slow transfer should always count as data.

### Cancel a picker from another thread

Use `tidal_pick_with_waker(labels, length, mode, flags, inline_rows, cancel)` in a host that already handles signals or timeouts. Create a dedicated `tidal_waker` before starting the worker. On cancellation the worker calls `tidal_waker_notify(cancel)`. The picker consumes the notification even when unfocused, restores the terminal and returns zero. With no worker, pass NULL or use `tidal_pick_ex`.

If a selection and cancellation race, the selection may finish first. The return value is the one-based index in the original list, zero for cancellation or `UINT32_MAX` for failure. Join the worker and let the picker return before destroying the waker. Never use this function as a signal handler.

## Route input to controls

The queue combines `TIDAL_STANDALONE | TIDAL_FOCUSED_INPUT` in the program flags. If a terminal reports focus loss, a stray Tab and Enter can no longer release a job. Both focus events still reach the callback, so pass them to `tidal_focus_event` to cancel a press in progress. The [queue test](../examples/test_queue.c) in this checkout sends focus events directly. The dialog remembers the selected button while the window is inactive, removes the focus cue and ignores Enter. Focus-in restores the cue. [Focus handling](TERMINAL.md#ignore-input-while-the-terminal-is-unfocused) also covers hosts that poll the C API directly.

For actions that change data, let the user drag away before committing. [queue.c](../examples/queue.c) registers both dialog buttons with `TIDAL_FOCUS_CAPTURE | TIDAL_FOCUS_MODAL`. After `tidal_focus_event` succeeds, it checks `tidal_focus_confirmed(focus) == APPLY`. Plain Enter and Space confirm the focused control. A pointer must press and release over the same exposed button. Moving off the button disarms it. Moving back before release arms it again.

The paint functions do not register hit targets. Check that a confirmation label fits before enabling the action. Use [clipped rectangles](CANVAS.md) for both input and drawing. The queue calls `tidal_restyle` on the list before drawing the dialog so job names remain legible behind it.

Initialize a `tidal_theme` with `TIDAL_THEME_HIGH_CONTRAST_LIGHT`, `TIDAL_THEME_HIGH_CONTRAST_DARK`, `TIDAL_THEME_DUSK` or `TIDAL_THEME_DEFAULT`. To [adapt your own colors](ACCESSIBILITY.md#start-with-your-own-colors), start with a preset and call `tidal_theme_from_colors(bg, fg, accent, 1, &theme)`. If it returns zero, the preset is still intact. Use `theme.bg` when clearing the screen and pass `&theme` to the widgets.

Check the ID once per event, before the next sync, focus change or event. A label can change without moving. Use a new ID if it now performs a different action. Recheck the underlying record in the handler. During painting, `tidal_focus_pressed(focus)` identifies the captured control under the pointer. Both queries return zero for no match. Compare against your button IDs because captured editors can also report a press.

Changing the button bounds or covering the press point cancels a click. If a tiny screen hides the whole dialog, still sync the empty modal scope. Restoring the old dimensions must never revive a previous press.

On `TIDAL_EVENT`, inspect `e->kind` before reading the corresponding field. Every typed field uses host byte order. The event pointer is valid for the callback. Copy `*e` by value if needed later.

| Kind | Fields |
| --- | --- |
| `TIDAL_KEY` | `e->key.code`, Unicode scalar `e->key.cp` for `TIDAL_KEY_CHAR`, and `e->mods` |
| `TIDAL_MOUSE` | `e->mouse.kind`, `button`, absolute zero-based `x` and `y`, and `e->mods` |
| `TIDAL_FOCUS` | `e->focused` is 1 on focus-in and 0 on blur |
| `TIDAL_PASTE_BEGIN`, `TIDAL_PASTE_END` | Delimit a single transaction |
| `TIDAL_PASTE_BYTE` | `e->byte` is one raw byte, possibly zero or part of a UTF-8 character |

Paste bytes are untrusted. Never interpret them as shortcuts or pass them straight to the terminal. Forward the whole transaction to one editor. The original `e->words` remain six **little-endian** words for `tidal_focus_event`, `tidal_picker_event` and `tidal_textarea_event`. When using the lower-level parser directly, call `tidal_decode_event(words)` only after `tidal_parser_step` reports a valid event.

For multiple controls, follow the queue's layout and routing pattern.

1. Compute rectangles with `tidal_layout_split`. Use the same cells to paint and register each control. Call `tidal_focus_sync` with stable, nonzero IDs in Tab order each draw. Use `tidal_focus_current` to style the focused control. Last painted wins for overlapping hits. Disabled controls block clicks behind them.
2. Pass each event through `tidal_focus_event`. Forward the original words to the returned `target` when nonzero, even when `consumed` prevents fallback shortcuts. Plain Tab and Shift+Tab traverse focus. The result's clamped local `x,y` and `inside` are useful for custom drags. Built-in widgets expect the original absolute coordinates.
3. Mark dialog controls with `TIDAL_FOCUS_MODAL` and pass 1 for the modal argument while open. Closing restores the previous eligible control. A focus change drops any remaining paste bytes. If a retained child already received paste-begin, send it focus-out and paste-end directly to abandon the edit. The queue prevents opening a dialog mid-paste.
4. Destroy the handles once after the run. The picker copies packed NUL-terminated labels. Its selected value is the original job index plus one, or zero for no match. Filtering never changes which job a ticket represents.

One read can contain several keys. When the queue opens or closes its dialog it calls `tidal_focus_invalidate` and returns `TIDAL_REDRAW`. Until the draw callback registers the new controls, `tidal_focus_event` consumes events without a target. The preferred focus ID survives. A held click or paste does not. Invalidate when replacing a control's record too, even if its position stays the same. The OS can still deliver buffered input after the next draw. For irreversible actions, verify the record ID and revision before committing.

For [nested dialogs](DIALOGS.md) in this checkout, use `tidal_focus_sync_path` with the IDs of all open dialogs. Keep a dialog ID stable until it closes, even when the terminal is too small to show it. The [C tests](../tests/native_focus.c) exercise both return paths and replacement at the same depth.

### Connect Save to the editor

Check `tidal_field_can_submit(field)` before reading the string for an external action. An empty value is eligible. A rejected edit or unfinished bracketed paste blocks Save, just as it blocks Enter. When a resize hides a field and its router drops the rest of a paste, call `tidal_field_cancel_paste(field)`. This rejects the incomplete value. Ask the user to edit, reset with `tidal_field_set` or acknowledge the previous value with Escape. In a multiline draft, `tidal_textarea_cancel_paste(editor)` discards uncommitted bytes and leaves history alone. Your app still decides which values are valid.

Paint the button with `tidal_button_ex` and pass one of `TIDAL_BUTTON_NORMAL`, `TIDAL_BUTTON_FOCUSED`, `TIDAL_BUTTON_PRESSED` and `TIDAL_BUTTON_DISABLED`. A held button underlines its caption even when the text has no uppercase form. `tidal_checkbox` takes the checked value before that same state. Keep disabled controls disabled in the focus router too. `tidal_label_style` aligns and ellipsizes status text with explicit colors and emphasis. Use `tidal_fitted_width` for hits on ordinary unellipsized text. With two cells available, `A海` paints only the `A`.

When validation runs in a worker, copy the text and record `tidal_field_revision(field)` on the UI thread. Check this token on the same live field when the reply arrives. Ignore the reply if the token changed or `tidal_field_can_submit(field)` is false. Assignments and edits advance the token even if the byte count stays constant. A rejected edit blocks submission without changing the token. Use a separate request ID for duplicate checks on one revision.

For a shared palette, pass the same `tidal_system` to `tidal_field_draw_styled` and `tidal_textarea_draw_styled`. A null system uses Harbor. The state accepts `TIDAL_STATE_FOCUSED`, `TIDAL_STATE_DISABLED`, both or zero. Disabled wins. It ends the current paste and leaves input routing to the host. A field owns only the first row of its area. See [editor styles](DESIGN.md#style-a-title-and-its-draft) and the [C comparison client](../tests/editor_parity/main.c).

## Draw the visible rows

For a two-dimensional table, use a [data grid](DATA-GRID.md) with your own records. Call `tidal_grid_begin` each draw. Fill a single byte buffer with the visible heading labels, followed by visible data in row-major order. Use the returned column spans to look up the original column numbers. Frozen columns may precede a gap. Pass the offsets, including the end offset, to `tidal_grid_paint`. The [C test](../tests/smoke.c) scrolls to the last row of a virtual table with `UINT32_MAX` rows and supplies four labels.

To anchor a menu or require a visible record before export, call `tidal_grid_cursor_bounds(grid, &rect)` after handling the event. It returns zero if no cell is available. The [C client](../tests/grid/main.c) covers a failed paint, a zero-width viewport and recovery. This call requires the header and library from this checkout.

For long descriptions, choose `TIDAL_WRAP_WORD` for prose or `TIDAL_WRAP_GLYPH` to keep spaces. Pass the clipped width and the same wrap mode to `tidal_wrapped_height` and `tidal_wrapped_text`. The latter starts at a zero-based wrapped row. Fill the area first if shorter text must erase an older value. Both return a row count or `TIDAL_RENDER_ERROR`.

For a heatmap, sample an array of RGB stops once with `tidal_color_scale`. For each background, use `tidal_color_ink` to choose the foreground with higher contrast. `tidal_contrast_ratio` uses the standard xterm palette in indexed mode. A zero result means contrast is unknown. Keep a label, marker or underline visible [without color](ACCESSIBILITY.md).

## Track hover and precise pointer positions

For a canvas or a draggable divider, set `.mouse = 1` and `.flags = TIDAL_MOUSE_HOVER | TIDAL_MOUSE_PIXELS_AUTO` in the program. Hover reports motion without a pressed button. You can use either option independently. For example, this helper tests a narrow drag handle centered on a divider at column 12. Call it only on `TIDAL_EVENT`.

```c
static int over_handle(const tidal_event *e) {
    if (e->kind != TIDAL_MOUSE || e->mouse.kind != TIDAL_MOUSE_MOVE ||
        e->mouse.button != TIDAL_MOUSE_NONE) return 0;
    double x = tidal_mouse_center_x(e);
    double y = tidal_mouse_center_y(e);
    return x >= 12.25 && x < 12.75 && y >= 2 && y < 8;
}
```

The helpers return the center of a reported pixel in cell units. On a cell-only terminal, cell (2, 1) gives (2.5, 1.5). With 8 × 16 pixels per cell, pixel (17, 24) in that cell gives (2.1875, 1.53125). Both reports keep `e->mouse.x == 2` and `e->mouse.y == 1` for hit testing.

- Check `e->mouse.cell_w != 0` before using `pixel_x`, `pixel_y`, `cell_w` and `cell_h`. These fields give zero-based absolute pixel coordinates and cell dimensions in pixels. All four are zero without a pixel report. A release outside the grid can have out-of-bounds cell coordinates and no pixel data.
- AUTO probes local Kitty sessions with an exact pixel grid. For a known zero-based or one-based terminal, choose `TIDAL_MOUSE_PIXELS_ZERO` or `TIDAL_MOUSE_PIXELS_ONE` instead. Select at most one pixel flag. Motion stays in cells when the terminal lacks support. Windows supports hover in cells. Pointer flags are independent of image mode.
- The runner copies optional pixel data into the event. `tidal_decode_event(words)` alone has only cell coordinates. With a raw app loop call `tidal_app_mouse_pixels` immediately after a mouse event and before requesting another step. On success it returns four little-endian words in the order above.

## Fit a list and preview to the screen

**Checkout only.** Try the [design system’s default split](DESIGN.md#fit-the-available-columns) without opening a terminal. In v2.0.0, see the queue’s `tidal_layout_split` instead. Save this as UTF-8 in `preview.c` at the repository root.

A zeroed `tidal_system` gives both panes the Harbor theme and regular spacing. Set `match_start` and `match_end` to UTF-8 byte offsets, with the end excluded.

```c
#include <tidal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int preview(uint32_t width) {
    const tidal_system design = {0};
    const tidal_rect area = {0, 0, width, 1};
    const char label[] = "archive/2026/weekly-print-report/東京/final.pdf";
    const char hit[] = "東京";
    const char *match = strstr(label, hit);
    if (!match) return 0;
    const uint32_t start = (uint32_t)(match - label);
    const tidal_row row = {
        .label = label, .label_len = sizeof label - 1,
        .state = TIDAL_STATE_SELECTED | TIDAL_STATE_FOCUSED,
        .match_start = start, .match_end = start + sizeof hit - 1
    };
    const tidal_heading title = {
        .title = "Ready to print", .title_len = sizeof "Ready to print" - 1,
        .inset = UINT32_MAX
    };
    tidal_workspace panes;
    tidal_row_layout layout;
    tidal_ctx *ui = tidal_create(area.w, area.h);
    if (!ui) return 0;
    int ok = tidal_workspace_split(&area, &design, NULL, &panes) &&
             tidal_workspace_row(ui, &panes.list, &design, &row, &layout) &&
             (!panes.has_detail || tidal_workspace_heading(ui, &panes.detail, &design, &title));
    uint32_t n = ok ? tidal_snapshot(ui, NULL, 0) : 0;
    uint8_t *text = n && n != TIDAL_RENDER_ERROR ? malloc(n) : NULL;
    ok = text && tidal_snapshot(ui, text, n) == n &&
         printf("%s | ", layout.clipped ? "clipped" : "full") >= 0 &&
         fwrite(text, 1, n, stdout) == n && putchar('\n') != EOF;
    free(text);
    tidal_destroy(ui);
    return ok;
}

int main(void) {
    return preview(79) && preview(80) ? 0 : 1;
}
```

On Linux or macOS, use Zig 0.14.1 and a C11 compiler.

```sh
zig build native-static -Doptimize=ReleaseSafe
cc -std=c11 -Wall -Wextra -Izig-out/include preview.c zig-out/lib/libtidal_static.a -o preview
./preview
```

At 79 columns the full path fits. At 80 the preview shows “Ready to print” on the right. The list drops the start of the path but keeps the match “東京” visible. In an app, split the screen rectangle on every draw and use `detail` only when `has_detail` is true.

Pass `NULL` as the first argument to `tidal_workspace_row` to measure before drawing. The [C parity test](../tests/workspace_parity/main.c) exercises both paths and captures the colors and highlighted match in SVG.

## Show the commands missing from the footer

In the current checkout, the print queue can keep **F1 Help** and **Esc Quit** on one line. At 24 columns, **Retry failed jobs** no longer fits. Reuse the same array to show all three commands in a [scrollable guide](HINT_BARS.md). Save this as `help.c` and use the build commands above with `help` in place of `preview`.

The first call to `tidal_hint_guide` measures the two available rows without drawing. The second paints the page reached by pressing Page Down once.

```c
#include <tidal.h>
#include <stdio.h>

int main(void) {
    const tidal_hint keys[] = {
        {.key = "F1", .key_len = 2, .label = "Help", .label_len = 4, .priority = 2},
        {.key = "R", .key_len = 1, .label = "Retry failed jobs", .label_len = 17},
        {.key = "Esc", .key_len = 3, .label = "Quit", .label_len = 4, .priority = 1}
    };
    const tidal_rect bar = {0, 2, 24, 1}, pane = {0, 0, 24, 2};
    tidal_hint_guide_options options = {0};
    tidal_hint_guide_layout page;
    tidal_ctx *ui = tidal_create(24, 3);
    if (!ui) return 1;
    int ok = tidal_hint_bar(ui, &bar, keys, 3, NULL, NULL, NULL, NULL) == 2 &&
             tidal_hint_guide(NULL, &pane, NULL, keys, 3, &options, &page);
    if (ok) {
        options.first = page.page_down;
        ok = tidal_hint_guide(ui, &pane, NULL, keys, 3, &options, &page);
    }
    uint8_t screen[128];
    uint32_t n = ok ? tidal_snapshot(ui, screen, sizeof screen) : 0;
    tidal_destroy(ui);
    return n && n <= sizeof screen && fwrite(screen, 1, n, stdout) == n ? 0 : 1;
}
```

```text
R    Retry failed jobs
Esc  Quit
F1 Help  Esc Quit
```

In a live app, keep `options` in the model. On each navigation key, measure again at the current size before assigning `previous`, `next`, `page_up` or `page_down` to `options.first`. Two keys may arrive between draws. Preserve the position when the pane has no space. The key labels are display text. Route F1 and Esc in your own handler.

The fixed snapshot buffer here fits three rows of 24 ASCII cells. For arbitrary labels, query the byte count first as in `preview.c`. Lengths in `tidal_hint` count UTF-8 bytes.

## Find and reveal a match in an ANSI log

For a single draw, use `tidal_ansi_line` (also in v2.0.0). For repeated horizontal scrolling, build an index once with the **current checkout**. Save this as UTF-8 in `log.c` and use the [preview commands](#fit-a-list-and-preview-to-the-screen) with `log` in place of `preview`.

The query matches across color changes. The tab advances to column 8, and `海` spans two cells, so the match covers display columns `[8, 15)`. Pass the start as the scroll offset and the original range as the highlight. The nine-cell snapshot reads `ERROR海 …`.

```c
#include <tidal.h>
#include <stdio.h>

int main(void) {
    const char raw[] = "build\t\x1b[31mER\x1b[0mROR海 queue stalled";
    const char query[] = "error海";
    tidal_ansi_index *line = tidal_ansi_index_create(raw, sizeof raw - 1, 4);
    if (!line) return 1;
    uint32_t hit[2];
    if (tidal_ansi_index_find(line, query, sizeof query - 1, hit) != 1) {
        tidal_ansi_index_destroy(line);
        return 1;
    }
    const uint32_t mark[] = {hit[0], hit[1], 0x101820, 0xffd166, TIDAL_BOLD};
    tidal_ctx *ui = tidal_create(9, 1);
    int ok = ui && tidal_ansi_index_draw(ui, line, 0, 0, 9, 0xffffff, 0, 0,
                                         hit[0], TIDAL_ANSI_FOREGROUND, 1, mark) == 9;
    uint8_t screen[32];
    uint32_t n = ok ? tidal_snapshot(ui, screen, sizeof screen) : 0;
    if (ui) tidal_destroy(ui);
    tidal_ansi_index_destroy(line);
    return n && n <= sizeof screen && fwrite(screen, 1, n, stdout) == n ? 0 : 1;
}
```

For an exact search, use `tidal_ansi_index_find_ex(line, query, sizeof query - 1, 0, hit)`. Here that returns 0 because the log uses `ERROR`. Pass `TIDAL_SEARCH_BACKWARD | TIDAL_SEARCH_IGNORE_CASE` to select the last match regardless of case. Only read `hit` after a return value of 1.

The index copies bytes up to the first LF. The entire input must fit in 1 MiB. Search visible text with a UTF-8 query of at most 512 bytes. A miss or empty query returns 0 and leaves `hit` unchanged. Invalid arguments to find, width or draw return `TIDAL_RENDER_ERROR`.

In a viewer, keep the index until the line changes. Search again when the query changes. To pan, change just the scroll offset. Pass `NULL` for no highlight. The [C client](../tests/ansi_parity/main.c) checks cell styles and pans to the end of a long line.

## Let the app handle Ctrl+C

The default loop exits on Ctrl+C. Use `.flags = TIDAL_HANDLE_CTRL_C` in a `tidal_program` to receive that key in the event callback. This lets an editor copy its selection or a search cancel its current request. Provide a separate exit such as Esc. This flag alone leaves bytes inside a bracketed paste as data. Combine it with `TIDAL_STANDALONE` using `|` for the foreground CLI behavior above.

## Schedule work without a busy loop

The zero-initialized program blocks for input. Use the options below for scheduling, input and presentation. For steps other than `TIDAL_EVENT`, the update callback receives a NULL event pointer.

| Option | Behavior |
| --- | --- |
| `.mouse = 1` | Enable mouse reporting. Incompatible with inline rows. |
| `.tick_ms = 250` | Receive `TIDAL_TICK` before the first draw and periodically while focused. |
| `.waker = signal` | Publish work to your synchronized queue, then call `tidal_waker_notify(signal)` from a worker. Drain on `TIDAL_WAKE`. Notifications can coalesce. Create the waker before running and destroy it after the runner and workers stop. |
| `.poll_ms = 50` | Receive `TIDAL_IDLE` after a wait times out. Useful for servicing another loop. Zero selects blocking mode. |
| `.inline_rows = 4` or `.flags = TIDAL_CONTROLLING_TTY` | Inline rows draw below a prompt on Linux and macOS. The controlling terminal keeps stdin/stdout available to a pipeline, including in an attached Windows console. |
| `.images = TIDAL_IMAGES_AUTO` | Prepare embedded images before each draw. Reissue `tidal_draw_rgb` on every frame. The default uses cells. Forced Kitty images require full screen and standard terminal streams. |

If another loop owns the thread, use `tidal_app_open_ex`, `tidal_app_poll`, `tidal_app_present` and `tidal_app_close` directly. The raw poll API permits a zero timeout for a nonblocking check.

To cancel a live pull session from a worker, call `tidal_app_request_stop(app)` and notify its waker, in that order. A stop is permanent. On Linux and macOS it also interrupts [managed terminal writes](TERMINAL.md) when output is blocked. Ordinary worker notifications remain data events. Let the UI thread finish the current callback, observe `TIDAL_DONE` and close the session. **Join every caller of `tidal_app_request_stop` before close.** Check the close result even after cancellation. A terminal with a full output queue can recover input settings and still fail to accept a display reset.

When embedding in a runtime that can interrupt a foreign function on return, install cleanup **before** calling `tidal_app_open_into`. Start with `tidal_app *app = NULL` and optionally `tidal_waker *wake = NULL`. Pass `&app, &wake` as the last two arguments, or `&app, NULL` without a waker. The native call fills both slots on success and leaves both empty on failure. Cleanup can now find the handles even if an exception interrupts the assignment of the return value. Close a non-null app once, stop all producers, then destroy a non-null waker.

### Integrate a POSIX signal pipe

A host that already owns signal handling on Linux or macOS can call `tidal_app_watch_signals(app, fd, (1u << SIGTERM) | (1u << SIGHUP))` from the UI thread. Use a **dedicated**, nonblocking pipe read end above descriptor 2. The host sends one byte per signal on the nonblocking write end. Tidal consumes the bytes during input waits and output stalls. A matching bit requests `TIDAL_DONE` and other bytes are discarded. The host still records the actual signal and decides the exit status. See the [Python CLI binding](../bindings/python/tidal.py) for one implementation.

Keep both ends open and the read end nonblocking until `tidal_app_watch_signals(app, -1, 0)` or session close. Tidal closes neither end. Check the return value, as zero indicates an unsupported platform or an invalid request. Keep signal handlers out of the Tidal API. For worker cancellation, use `tidal_app_request_stop` instead.

## Test from a checkout

```sh
zig build native native-static -Doptimize=ReleaseSafe
sdk=zig-out
python3 tests/c_app.py --prefix "$sdk"
python3 tests/c_app.py --prefix "$sdk" --static
```

The [C client tests](../tests/c_app.py) compile against the selected SDK and exercise snapshots, mouse and keyboard input, resizing, Unicode paste, callback failures and terminal restoration in a pseudo-terminal on Linux or macOS.
