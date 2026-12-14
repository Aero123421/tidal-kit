/* ABI 1 baseline. Keep this independent of the generator or implementation.
 * New exports may be added. Changing a published signature or enum value
 * requires an explicit compatibility decision. Compiled by tests/compat.py. */
#include <tidal.h>
#include <tidal_pixels.h>
#include <stddef.h>

#define VALUE(name, value) _Static_assert((name) == (value), #name)
VALUE(TIDAL_ABI_VERSION, 1);
VALUE(TIDAL_PIXELS_ABI_VERSION, 1);
VALUE(TIDAL_RENDER_ERROR, UINT32_MAX);
VALUE(TIDAL_KEEP_COLOR, UINT32_MAX);
VALUE(TIDAL_BOLD, 1);
VALUE(TIDAL_DIM, 2);
VALUE(TIDAL_ITALIC, 4);
VALUE(TIDAL_UNDERLINE, 8);
VALUE(TIDAL_REVERSE, 16);
VALUE(TIDAL_STRIKE, 32);
VALUE(TIDAL_ANSI_ALL, 0);
VALUE(TIDAL_ANSI_FOREGROUND, 1);
VALUE(TIDAL_ANSI_PLAIN, 2);
VALUE(TIDAL_IMAGE_CONTAIN, 0);
VALUE(TIDAL_IMAGE_STRETCH, 1);
VALUE(TIDAL_IMAGE_COVER, 2);
VALUE(TIDAL_IMAGE_QUADRANTS, 0);
VALUE(TIDAL_IMAGE_HALF, 1);
VALUE(TIDAL_IMAGE_MONO, 2);
VALUE(TIDAL_DRAIN, 256);
VALUE(TIDAL_TIMEOUT, 257);
VALUE(TIDAL_KEY, 1);
VALUE(TIDAL_MOUSE, 2);
VALUE(TIDAL_FOCUS, 3);
VALUE(TIDAL_PASTE_BEGIN, 4);
VALUE(TIDAL_PASTE_BYTE, 5);
VALUE(TIDAL_PASTE_END, 6);
VALUE(TIDAL_CTRL, 1);
VALUE(TIDAL_ALT, 2);
VALUE(TIDAL_SHIFT, 4);
VALUE(TIDAL_KEY_CHAR, 0);
VALUE(TIDAL_KEY_ENTER, 1);
VALUE(TIDAL_KEY_TAB, 2);
VALUE(TIDAL_KEY_ESCAPE, 3);
VALUE(TIDAL_KEY_BACKSPACE, 4);
VALUE(TIDAL_KEY_UP, 5);
VALUE(TIDAL_KEY_DOWN, 6);
VALUE(TIDAL_KEY_LEFT, 7);
VALUE(TIDAL_KEY_RIGHT, 8);
VALUE(TIDAL_KEY_HOME, 9);
VALUE(TIDAL_KEY_END, 10);
VALUE(TIDAL_KEY_PAGE_UP, 11);
VALUE(TIDAL_KEY_PAGE_DOWN, 12);
VALUE(TIDAL_KEY_INSERT, 13);
VALUE(TIDAL_KEY_DELETE, 14);
VALUE(TIDAL_KEY_F1, 15);
VALUE(TIDAL_KEY_F2, 16);
VALUE(TIDAL_KEY_F3, 17);
VALUE(TIDAL_KEY_F4, 18);
VALUE(TIDAL_KEY_F5, 19);
VALUE(TIDAL_KEY_F6, 20);
VALUE(TIDAL_KEY_F7, 21);
VALUE(TIDAL_KEY_F8, 22);
VALUE(TIDAL_KEY_F9, 23);
VALUE(TIDAL_KEY_F10, 24);
VALUE(TIDAL_KEY_F11, 25);
VALUE(TIDAL_KEY_F12, 26);
VALUE(TIDAL_MOUSE_LEFT, 0);
VALUE(TIDAL_MOUSE_MIDDLE, 1);
VALUE(TIDAL_MOUSE_RIGHT, 2);
VALUE(TIDAL_MOUSE_NONE, 3);
VALUE(TIDAL_MOUSE_WHEEL_UP, 4);
VALUE(TIDAL_MOUSE_WHEEL_DOWN, 5);
VALUE(TIDAL_MOUSE_WHEEL_LEFT, 6);
VALUE(TIDAL_MOUSE_WHEEL_RIGHT, 7);
VALUE(TIDAL_MOUSE_PRESS, 0);
VALUE(TIDAL_MOUSE_RELEASE, 1);
VALUE(TIDAL_MOUSE_MOVE, 2);
VALUE(TIDAL_BELOW, 0);
VALUE(TIDAL_ABOVE, 1);
VALUE(TIDAL_RIGHT_OF, 2);
VALUE(TIDAL_LEFT_OF, 3);
VALUE(TIDAL_ALIGN_START, 0);
VALUE(TIDAL_ALIGN_CENTER, 1);
VALUE(TIDAL_ALIGN_END, 2);
VALUE(TIDAL_FLIP, 0);
VALUE(TIDAL_AROUND, 1);
VALUE(TIDAL_FIXED_SIDE, 2);

/* C11 checks the host declarations. On Wasm the pointers additionally force
 * typed imports. Instantiating that module links the two real renderers to
 * this C client, so the Wasm engine rejects incompatible calling signatures. */
#ifdef __wasm__
#define IMPORT(name) __attribute__((import_module("env"), import_name(#name)))
#else
#define IMPORT(name)
#endif
#define INLINE_API(symbol, result, ...) \
    _Static_assert(_Generic(&(symbol), result (*)(__VA_ARGS__): 1, default: 0), #symbol)
#define API(symbol, result, ...) \
    INLINE_API(symbol, result, __VA_ARGS__); \
    extern result symbol(__VA_ARGS__) IMPORT(symbol); \
    result (*const check_##symbol)(__VA_ARGS__) __attribute__((used)) = &(symbol)

typedef uint32_t U;
typedef int32_t I;
typedef float F;
typedef tidal_ctx *Grid;
typedef tidal_pixels_ctx *Pixels;
typedef const uint8_t *Bytes;
typedef const char *Text;

VALUE(TIDAL_COLUMNS, 0);
VALUE(TIDAL_ROWS, 1);
VALUE(TIDAL_KEEP_FIRST, 0);
VALUE(TIDAL_KEEP_SECOND, 1);
VALUE(sizeof(tidal_rect), 16);
INLINE_API(tidal_subrect, tidal_rect, tidal_rect, tidal_rect);
INLINE_API(tidal_inset, tidal_rect, tidal_rect, U, U);
INLINE_API(tidal_text_in, U, Grid, tidal_rect, U, U, Text, U, U, U, U);
VALUE(TIDAL_WRAP_WORD, 0);
VALUE(TIDAL_WRAP_GLYPH, 1);
API(tidal_color_scale, U, const U *, U, U *, U);
API(tidal_color_ink, U, U, U, U, U);
API(tidal_theme_from_colors, U, U, U, U, U, tidal_theme *);
VALUE(TIDAL_MAX_HINTS, 64);
VALUE(sizeof(tidal_hint_style), 36);
VALUE(sizeof(tidal_hint_span), 12);
API(tidal_hints, U, Grid, const tidal_rect *, const tidal_hint *, U, const tidal_hint_style *, tidal_hint_span *);
VALUE(TIDAL_FORM_NORMAL, 0);
VALUE(TIDAL_FORM_PENDING, 1);
VALUE(TIDAL_FORM_VALID, 2);
VALUE(TIDAL_FORM_INVALID, 3);
VALUE(sizeof(tidal_form_options), 16);
VALUE(sizeof(tidal_form_layout), 80);
API(tidal_form_row, U, Grid, const tidal_rect *, Bytes, U, Bytes, U, const tidal_form_options *, const tidal_theme *, tidal_form_layout *);
API(tidal_contrast_ratio, double, U, U, U);
API(tidal_oklch_from_rgb, U, U, double [3]);
API(tidal_oklch_to_rgb, U, double, double, double);
API(tidal_oklch_in_gamut, U, double, double, double);
API(tidal_oklch_max_chroma, double, double, double);
API(tidal_indexed_color, U, U, U [2]);
API(tidal_wrapped_height, U, Text, U, U, U, U);
API(tidal_wrapped_text, U, Grid, const tidal_rect *, Text, U, U, U, U, U, U);
VALUE(sizeof(tidal_doc_range), 8);
VALUE(sizeof(tidal_doc_row), 12);
VALUE(sizeof(tidal_doc_position), 8);
VALUE(sizeof(tidal_doc_hit), 12);
VALUE(sizeof(tidal_doc_span), 24);
API(tidal_document_create, tidal_document *, Bytes, U, U, U);
API(tidal_document_destroy, void, tidal_document *);
API(tidal_document_data, Bytes, const tidal_document *);
API(tidal_document_rows, U, const tidal_document *);
API(tidal_document_reflow, U, tidal_document *, U, U);
API(tidal_document_row, U, const tidal_document *, U, tidal_doc_row *);
API(tidal_document_locate, U, const tidal_document *, U, tidal_doc_position *);
API(tidal_document_hit, U, const tidal_document *, U, U, tidal_doc_hit *);
API(tidal_document_set_spans, U, tidal_document *, const tidal_doc_span *, U);
API(tidal_document_selection, U, const tidal_document *, U, U, tidal_doc_range *);
API(tidal_document_find, U, const tidal_document *, Bytes, U, U, tidal_doc_range *, U);
API(tidal_document_draw, U, const tidal_document *, Grid, const tidal_rect *, U, U, U, U, const tidal_doc_span *);
API(tidal_place_popup, U, const tidal_rect *, const tidal_rect *, const tidal_popup_options *, tidal_popup *);
VALUE(sizeof(tidal_split), 48);
API(tidal_split_layout, U, tidal_split *, const tidal_rect *, U, U, U, U, U, tidal_rect [3]);
API(tidal_split_event, U, tidal_split *, const U [6], U);

VALUE(TIDAL_LEFT, 0);
VALUE(TIDAL_CENTER, 1);
VALUE(TIDAL_RIGHT, 2);
VALUE(sizeof(tidal_theme), 24);
VALUE(TIDAL_GRID_UNSORTED, 0);
VALUE(TIDAL_GRID_ASCENDING, 1);
VALUE(TIDAL_GRID_DESCENDING, 2);
VALUE(TIDAL_GRID_IGNORED, 0);
VALUE(TIDAL_GRID_HANDLED, 1);
VALUE(TIDAL_GRID_CHANGED, 2);
VALUE(TIDAL_GRID_ACTIVATE, 3);
VALUE(TIDAL_GRID_SORT, 4);
VALUE(TIDAL_GRID_RESIZED, 5);
VALUE(sizeof(tidal_grid_state), 48);
VALUE(sizeof(tidal_grid_effect), 12);
VALUE(sizeof(tidal_grid_span), 16);
VALUE(sizeof(tidal_grid_frame), 84);
API(tidal_grid_create, tidal_grid *, U, const U *, U, U);
API(tidal_grid_destroy, void, tidal_grid *);
API(tidal_grid_set_rows, U, tidal_grid *, U);
API(tidal_grid_freeze, U, tidal_grid *, U);
API(tidal_grid_select, U, tidal_grid *, U, U, U);
API(tidal_grid_set_sort, U, tidal_grid *, U, U);
API(tidal_grid_set_width, U, tidal_grid *, U, U);
API(tidal_grid_width, U, const tidal_grid *, U);
API(tidal_grid_get_state, U, const tidal_grid *, tidal_grid_state *);
API(tidal_grid_event, U, tidal_grid *, const U [6], tidal_grid_effect *);
API(tidal_grid_begin, U, tidal_grid *, Grid, const tidal_rect *, tidal_grid_frame *, tidal_grid_span *, U);
API(tidal_grid_commit, U, tidal_grid *, U);
API(tidal_grid_paint, U, tidal_grid *, Grid, U, Bytes, U, const U *, U, const U *, U, const tidal_theme *);

VALUE(TIDAL_EDIT_IGNORED, 0);
VALUE(TIDAL_EDIT_MOVED, 1);
VALUE(TIDAL_EDIT_EDITED, 2);
VALUE(TIDAL_EDIT_REJECTED, 3);
typedef const tidal_rect *Area;
API(tidal_restyle, U, Grid, Area, U, U, U, U, U);
API(tidal_layer_capture, tidal_layer *, Grid, Area, tidal_rect *);
API(tidal_layer_destroy, void, tidal_layer *);
API(tidal_layer_draw, U, const tidal_layer *, Grid, Area, U, U, U);
typedef const tidal_theme *Colors;
typedef tidal_textarea *Editor;
API(tidal_textarea_create, Editor, Bytes, U, U);
API(tidal_textarea_destroy, void, Editor);
API(tidal_textarea_set, U, Editor, Bytes, U);
API(tidal_textarea_insert, U, Editor, Bytes, U);
API(tidal_textarea_revision, uint64_t, const tidal_textarea *);
API(tidal_textarea_modified, U, const tidal_textarea *);
API(tidal_textarea_mark_saved, U, Editor, uint64_t);
VALUE(TIDAL_SEARCH_BACKWARD, 1);
VALUE(TIDAL_SEARCH_IGNORE_CASE, 2);
VALUE(TIDAL_SEARCH_NO_WRAP, 4);
API(tidal_textarea_find, U, Editor, Bytes, U, U);
API(tidal_textarea_select, U, Editor, U, U);
API(tidal_textarea_move_to, U, Editor, U, U, U);
API(tidal_textarea_selected, U, const tidal_textarea *, uint8_t *, U);
API(tidal_textarea_paste, U, Editor, Bytes, U, U);
API(tidal_textarea_text, U, const tidal_textarea *, uint8_t *, U);
API(tidal_textarea_state, U, const tidal_textarea *, U [5]);
API(tidal_textarea_event, U, Editor, const U [6]);
API(tidal_textarea_cancel_paste, void, Editor);
API(tidal_textarea_draw, U, Editor, Grid, Area, U, Colors);

VALUE(TIDAL_PICK_IGNORED, 0);
VALUE(TIDAL_PICK_CHANGED, 1);
VALUE(TIDAL_PICK_CANCELLED, 2);
VALUE(TIDAL_PICK_REJECTED, 3);
VALUE(TIDAL_PICK_CHOSEN, 4);
typedef tidal_picker *Picker;
API(tidal_picker_create, Picker, Bytes, U);
API(tidal_picker_destroy, void, Picker);
API(tidal_picker_reset, void, Picker);
API(tidal_picker_count, U, const tidal_picker *);
API(tidal_picker_selected, U, const tidal_picker *);
API(tidal_picker_query, U, const tidal_picker *, uint8_t *, U);
API(tidal_picker_event, U, Picker, const U [6]);
API(tidal_picker_draw, U, Picker, Grid, Area, U, Colors);
VALUE(TIDAL_PICK_CONFIRMED, 131076);
API(tidal_picker_create_multi, Picker, Bytes, U);
API(tidal_picker_checked, U, const tidal_picker *, U *, U);
API(tidal_picker_is_checked, U, const tidal_picker *, U);
API(tidal_picker_set_checked, U, Picker, U, U);

VALUE(sizeof(tidal_sample_range), 8);
VALUE(sizeof(tidal_trace_plot), 32);
VALUE(sizeof(tidal_trace_options), 44);
VALUE(sizeof(tidal_brush), 64);
VALUE(TIDAL_BRUSH_IGNORED, 0);
VALUE(TIDAL_BRUSH_PREVIEW, 1);
VALUE(TIDAL_BRUSH_CHANGED, 2);
VALUE(TIDAL_BRUSH_CANCELLED, 3);
API(tidal_trace_draw, U, Grid, const tidal_rect *, const F *, U, const tidal_trace_options *, tidal_brush *, tidal_trace_plot *);
API(tidal_trace_hit, U, const tidal_trace_plot *, U, U, U, tidal_sample_range *);
API(tidal_trace_band, U, const tidal_trace_plot *, U, U, tidal_rect *);
API(tidal_trace_dot, U, const tidal_trace_plot *, U, F, U *);
API(tidal_trace_value, U, const tidal_trace_plot *, U, U, F *);
API(tidal_brush_sync, U, tidal_brush *, const tidal_rect *, U);
API(tidal_brush_set, U, tidal_brush *, U, U);
API(tidal_brush_cancel, U, tidal_brush *);
API(tidal_brush_event, U, tidal_brush *, const U *, const U *);

VALUE(sizeof(tidal_pane_map), 24);
VALUE(TIDAL_MAP_FREE, 0);
VALUE(TIDAL_MAP_INSIDE, 1);
VALUE(TIDAL_MAP_CLAMP, 2);
API(tidal_pane_project, U, const tidal_pane_map *, double, double, double *);
API(tidal_pane_unproject, U, const tidal_pane_map *, double, double, U, double *);
API(tidal_pane_pointer, U, const tidal_pane_map *, const U *, const U *, U, double *);
VALUE(sizeof(tidal_gesture), 80);
VALUE(_Alignof(tidal_gesture), 4);
VALUE(offsetof(tidal_gesture, reserved), 36);
VALUE(TIDAL_GESTURE_IGNORED, 0);
VALUE(TIDAL_GESTURE_PRESSED, 1);
VALUE(TIDAL_GESTURE_DRAGGED, 2);
VALUE(TIDAL_GESTURE_CLICKED, 3);
VALUE(TIDAL_GESTURE_RELEASED, 4);
VALUE(TIDAL_GESTURE_CANCELLED, 5);
API(tidal_gesture_init, U, tidal_gesture *, U, U);
API(tidal_gesture_sync, U, tidal_gesture *, Area);
API(tidal_gesture_cancel, U, tidal_gesture *);
API(tidal_gesture_event, U, tidal_gesture *, const U *, const U *, uint64_t);

VALUE(sizeof(tidal_slider), 48);
VALUE(TIDAL_SLIDER_IGNORED, 0);
VALUE(TIDAL_SLIDER_PREVIEW, 1);
VALUE(TIDAL_SLIDER_CHANGED, 2);
VALUE(TIDAL_SLIDER_CANCELLED, 3);
API(tidal_slider_init, U, tidal_slider *, U, U, U);
API(tidal_slider_set, U, tidal_slider *, U);
API(tidal_slider_sync, U, tidal_slider *, Area, U);
API(tidal_slider_cancel, U, tidal_slider *);
API(tidal_slider_event, U, tidal_slider *, const U *, const U *);
API(tidal_slider_draw, U, tidal_slider *, Grid, Area, U, U, Colors);
VALUE(sizeof(tidal_bezier), 32);
VALUE(sizeof(tidal_transition), 64);
API(tidal_ease, U, const tidal_bezier *, double, double *);
API(tidal_transition_init, U, tidal_transition *, double);
API(tidal_transition_retarget, U, tidal_transition *, double, double, double, const tidal_bezier *);
API(tidal_transition_sample, U, tidal_transition *, double, U, double *);

#if !defined(__wasm__)
VALUE(TIDAL_DONE, 0);
VALUE(TIDAL_EVENT, 1);
VALUE(TIDAL_TICK, 2);
VALUE(TIDAL_DRAW, 3);
VALUE(TIDAL_CONTROLLING_TTY, 1);
VALUE(TIDAL_HANDLE_CTRL_C, 0x10);
VALUE(TIDAL_STANDALONE, 0x20);
VALUE(TIDAL_MOUSE_HOVER, 0x100);
VALUE(TIDAL_MOUSE_PIXELS_AUTO, 0x200);
VALUE(TIDAL_MOUSE_PIXELS_ZERO, 0x400);
VALUE(TIDAL_MOUSE_PIXELS_ONE, 0x800);
#define NATIVE_API API
VALUE(TIDAL_BUTTON_NORMAL, 0);
VALUE(TIDAL_BUTTON_FOCUSED, 1);
VALUE(TIDAL_BUTTON_PRESSED, 2);
VALUE(TIDAL_BUTTON_DISABLED, 3);
VALUE(TIDAL_FIXED, 0);
VALUE(TIDAL_PERCENT, 1);
VALUE(TIDAL_FLEX, 2);
VALUE(sizeof(tidal_track), 8);
VALUE(TIDAL_FOCUS_DISABLED, 1);
VALUE(TIDAL_FOCUS_CAPTURE, 2);
VALUE(TIDAL_FOCUS_MODAL, 4);
VALUE(TIDAL_FOCUS_POINTER_ONLY, 8);
VALUE(sizeof(tidal_focus_region), 24);
VALUE(sizeof(tidal_focus_result), 28);
NATIVE_API(tidal_focus_create, tidal_focus *, U);
NATIVE_API(tidal_focus_destroy, void, tidal_focus *);
NATIVE_API(tidal_focus_invalidate, void, tidal_focus *);
NATIVE_API(tidal_focus_sync, U, tidal_focus *, Grid, const tidal_focus_region *, U, U);
NATIVE_API(tidal_focus_current, U, const tidal_focus *);
NATIVE_API(tidal_focus_pressed, U, const tidal_focus *);
NATIVE_API(tidal_focus_confirmed, U, const tidal_focus *);
NATIVE_API(tidal_focus_set, U, tidal_focus *, U);
NATIVE_API(tidal_focus_bounds, U, const tidal_focus *, U, tidal_rect *);
NATIVE_API(tidal_focus_hit, U, const tidal_focus *, U, U);
NATIVE_API(tidal_focus_neighbor, U, const tidal_focus *, U);
NATIVE_API(tidal_focus_event, U, tidal_focus *, const U [6], tidal_focus_result *);
NATIVE_API(tidal_layout_split, U, Grid, Area, U, U, const tidal_track *, U, tidal_rect *);
NATIVE_API(tidal_label, U, Grid, Area, Text, U, U, Colors);
NATIVE_API(tidal_label_style, U, Grid, Area, Text, U, U, U, U, U);
NATIVE_API(tidal_button, U, Grid, Area, Text, U, U, Colors);
NATIVE_API(tidal_button_ex, U, Grid, Area, Text, U, U, Colors);
NATIVE_API(tidal_checkbox, U, Grid, Area, Text, U, U, U, Colors);
NATIVE_API(tidal_panel_title, U, Grid, Area, Text, U, Colors, tidal_rect *);
NATIVE_API(tidal_paragraph, U, Grid, Area, Text, U, Colors);
NATIVE_API(tidal_markdown, U, Grid, Area, Text, U, U, Colors);
VALUE(sizeof(tidal_bar), 12);
VALUE(sizeof(tidal_bar_options), 12);
VALUE(sizeof(tidal_plot), 28);
VALUE(sizeof(tidal_bar_range), 8);
NATIVE_API(tidal_diverging_bars, U, Grid, Area, const tidal_bar *, U, const tidal_bar_options *, tidal_plot *);
NATIVE_API(tidal_plot_at, U, const tidal_plot *, U, U, tidal_bar_range *);
NATIVE_API(tidal_plot_band, U, const tidal_plot *, U, tidal_rect *);
VALUE(TIDAL_COMMAND_IGNORED, 0);
VALUE(TIDAL_COMMAND_CHANGED, 1);
VALUE(TIDAL_COMMAND_CANCELLED, 2);
VALUE(TIDAL_COMMAND_REJECTED, 3);
VALUE(TIDAL_COMMAND_CHOSEN, 4);
VALUE(TIDAL_COMMAND_DISABLED, 5);
VALUE(sizeof(tidal_diff_info), 36);
NATIVE_API(tidal_palette_create, tidal_palette *, Bytes, U);
NATIVE_API(tidal_palette_destroy, void, tidal_palette *);
NATIVE_API(tidal_palette_reset, void, tidal_palette *);
NATIVE_API(tidal_palette_count, U, const tidal_palette *);
NATIVE_API(tidal_palette_selected, U, const tidal_palette *);
NATIVE_API(tidal_palette_query, U, const tidal_palette *, uint8_t *, U);
NATIVE_API(tidal_palette_event, U, tidal_palette *, const U [6]);
NATIVE_API(tidal_palette_draw, U, tidal_palette *, Grid, Area, Colors);
NATIVE_API(tidal_diff_create, tidal_diff *, Bytes, U);
NATIVE_API(tidal_diff_destroy, void, tidal_diff *);
NATIVE_API(tidal_diff_set_split, U, tidal_diff *, U);
NATIVE_API(tidal_diff_select_row, U, tidal_diff *, U);
NATIVE_API(tidal_diff_select_at, U, tidal_diff *, U, U);
NATIVE_API(tidal_diff_find, U, tidal_diff *, Bytes, U, U);
NATIVE_API(tidal_diff_clear_match, void, tidal_diff *);
NATIVE_API(tidal_diff_event, U, tidal_diff *, const U [6]);
NATIVE_API(tidal_diff_draw, U, tidal_diff *, Grid, Area, Colors);
NATIVE_API(tidal_diff_draw_dusk, U, tidal_diff *, Grid, Area);
NATIVE_API(tidal_diff_get_info, U, const tidal_diff *, tidal_diff_info *);
VALUE(TIDAL_FIELD_IGNORED, 0);
VALUE(TIDAL_FIELD_MOVED, 1);
VALUE(TIDAL_FIELD_EDITED, 2);
VALUE(TIDAL_FIELD_REJECTED, 3);
VALUE(TIDAL_FIELD_SUBMITTED, 4);
VALUE(TIDAL_FIELD_CANCELLED, 5);
NATIVE_API(tidal_field_create, tidal_field *, Bytes, U, U);
NATIVE_API(tidal_field_destroy, void, tidal_field *);
NATIVE_API(tidal_field_set, U, tidal_field *, Bytes, U);
NATIVE_API(tidal_field_insert, U, tidal_field *, Bytes, U);
NATIVE_API(tidal_field_select, U, tidal_field *, U, U);
NATIVE_API(tidal_field_selected, U, const tidal_field *, uint8_t *, U);
NATIVE_API(tidal_field_text, U, const tidal_field *, uint8_t *, U);
NATIVE_API(tidal_field_can_submit, U, const tidal_field *);
NATIVE_API(tidal_field_revision, uint64_t, const tidal_field *);
NATIVE_API(tidal_field_cancel_paste, void, tidal_field *);
NATIVE_API(tidal_field_state, U, const tidal_field *, U [4]);
NATIVE_API(tidal_field_event, U, tidal_field *, const U [6]);
NATIVE_API(tidal_field_draw, U, tidal_field *, Grid, Area, Bytes, U, U, Colors);
NATIVE_API(tidal_app_open, tidal_app *, U, U);
NATIVE_API(tidal_terminal_mode, U, void);
NATIVE_API(tidal_app_open_ex, tidal_app *, U, U, U, U);
NATIVE_API(tidal_app_open_into, U, U, U, U, U, tidal_app **, tidal_waker **);
NATIVE_API(tidal_app_next, U, tidal_app *, U, U [6]);
NATIVE_API(tidal_app_mouse_pixels, U, tidal_app *, U [4]);
VALUE(TIDAL_WAKE, 4);
VALUE(TIDAL_IDLE, 5);
VALUE(TIDAL_IMAGES_CELLS, 0);
VALUE(TIDAL_IMAGES_AUTO, 1);
VALUE(TIDAL_IMAGES_KITTY, 2);
NATIVE_API(tidal_app_images, U, tidal_app *, Grid, U);
VALUE(sizeof(tidal_frame), 16);
NATIVE_API(tidal_app_prepare_frame, U, tidal_app *, Grid, U);
NATIVE_API(tidal_frame_info, U, const tidal_ctx *, tidal_frame *);
NATIVE_API(tidal_request_frame, U, Grid, U);
NATIVE_API(tidal_app_poll, U, tidal_app *, U, U [6], tidal_waker *, U);
NATIVE_API(tidal_app_next_with_waker, U, tidal_app *, U, U [6], tidal_waker *);
NATIVE_API(tidal_waker_create, tidal_waker *, void);
NATIVE_API(tidal_waker_notify, U, tidal_waker *);
NATIVE_API(tidal_waker_destroy, void, tidal_waker *);
NATIVE_API(tidal_app_present, U, tidal_app *, Grid);
NATIVE_API(tidal_app_request_stop, void, tidal_app *);
NATIVE_API(tidal_app_watch_signals, U, tidal_app *, I, U);
NATIVE_API(tidal_app_close, U, tidal_app *);
NATIVE_API(tidal_pick, U, Bytes, U, U);
NATIVE_API(tidal_pick_ex, U, Bytes, U, U, U, U);
NATIVE_API(tidal_pick_many, U, Bytes, U, U, U, U, tidal_waker *, U *, U);
NATIVE_API(tidal_pick_with_waker, U, Bytes, U, U, U, U, tidal_waker *);
#endif

API(tidal_version, U, void);
API(tidal_set_mode, U, Grid, U);
API(tidal_batch, U, Grid, Bytes, U, Bytes, U);
API(tidal_alloc, void *, U);
API(tidal_free, void, void *, U);
API(tidal_create, Grid, U, U);
API(tidal_destroy, void, Grid);
API(tidal_resize, U, Grid, U, U);
API(tidal_clear, void, Grid, U);
API(tidal_fill, void, Grid, U, U, U, U, U, U, U, U);
API(tidal_text, U, Grid, U, U, U, Text, U, U, U, U);
API(tidal_width, U, Text, U);
API(tidal_fitted_width, U, Text, U, U);
API(tidal_ansi_line, U, Grid, U, U, U, Text, U, U, U, U, U, U, U);
API(tidal_ansi_width, U, Text, U, U);
API(tidal_find, U, Bytes, U, Bytes, U, U [2]);
API(tidal_filter, U, Bytes, U, const U *, U, Bytes, U, U *, U);
API(tidal_filter_from, U, Bytes, U, const U *, U, U, Bytes, U, U *, U);
API(tidal_cell_at, U, Grid, U, U, U [14]);
API(tidal_text_cursor, U, Grid, U [2]);
API(tidal_set_text_cursor, U, Grid, U, U, U);
API(tidal_panel, void, Grid, U, U, U, U, U, U);
API(tidal_line, void, Grid, U, U, U, U, U);
API(tidal_progress, void, Grid, U, U, U, U, U, U);
VALUE(TIDAL_PANE_CELLS, 0);
VALUE(TIDAL_PANE_ESTIMATED, 1);
VALUE(TIDAL_PANE_MEASURED, 2);
VALUE(sizeof(tidal_image_metrics), 20);
API(tidal_measure_image, U, Grid, U, U, U, U, tidal_image_metrics *);
API(tidal_draw_rgb, U, Grid, U, U, U, U, Bytes, U, U, U, U, U, U);
API(tidal_invalidate, void, Grid);
API(tidal_render, U, Grid);
API(tidal_render_inline, U, Grid);
API(tidal_output, Bytes, Grid);
API(tidal_snapshot, U, Grid, uint8_t *, U);
API(tidal_parser_size, U, void);
API(tidal_parser_reset, U, void *);
API(tidal_parser_step, U, void *, U, U *);

API(tidal_pixels_version, U, void);
API(tidal_pixels_create, Pixels, U, U);
API(tidal_pixels_resize, U, Pixels, U, U);
API(tidal_pixels_destroy, void, Pixels);
API(tidal_pixels_width, U, Pixels);
API(tidal_pixels_height, U, Pixels);
API(tidal_pixels_data, uint8_t *, Pixels);
API(tidal_pixels_color_at, U, const tidal_pixels_ctx *, U, U);
API(tidal_pixels_input, uint8_t *, Pixels, U);
API(tidal_pixels_push_clip, U, Pixels, F, F, F, F);
API(tidal_pixels_pop_clip, U, Pixels);
API(tidal_pixels_clear, U, Pixels, U);
API(tidal_pixels_pixel, U, Pixels, I, I, U, U);
API(tidal_pixels_rect, U, Pixels, F, F, F, F, F, U, U);
API(tidal_pixels_border, U, Pixels, F, F, F, F, F, F, U, U);
API(tidal_pixels_gradient, U, Pixels, F, F, F, F, F, U, U, U);
API(tidal_pixels_shadow, U, Pixels, F, F, F, F, F, F, U, U);
API(tidal_pixels_glass, U, Pixels, F, F, F, F, F, U, U, U);
API(tidal_pixels_circle, U, Pixels, F, F, F, U, U);
API(tidal_pixels_glow, U, Pixels, F, F, F, U, U);
API(tidal_pixels_line, U, Pixels, F, F, F, F, F, U, U);
API(tidal_pixels_trace, U, Pixels, const tidal_pixels_plot *, const F *, F, U, U);
API(tidal_pixels_trace_point, U, const tidal_pixels_plot *, U, F, F *);

/* Foreign clients write these records directly, including in Wasm memory.
 * Check each field as well as the stride so reordered floats cannot pass. */
VALUE(TIDAL_PATH_MOVE, 0);
VALUE(TIDAL_PATH_LINE, 1);
VALUE(TIDAL_PATH_QUADRATIC, 2);
VALUE(TIDAL_PATH_CUBIC, 3);
VALUE(TIDAL_PATH_CLOSE, 4);
VALUE(TIDAL_EVEN_ODD, 0);
VALUE(TIDAL_NON_ZERO, 1);
#define MEMBER(record, name, type, offset) \
    VALUE(offsetof(record, name), offset); \
    _Static_assert(_Generic(&((record *)0)->name, type *: 1, default: 0), #record "." #name)
VALUE(sizeof(tidal_pixels_plot), 32);
MEMBER(tidal_pixels_plot, x, U, 0);
MEMBER(tidal_pixels_plot, y, U, 4);
MEMBER(tidal_pixels_plot, w, U, 8);
MEMBER(tidal_pixels_plot, h, U, 12);
MEMBER(tidal_pixels_plot, columns, U, 16);
MEMBER(tidal_pixels_plot, count, U, 20);
MEMBER(tidal_pixels_plot, min, F, 24);
MEMBER(tidal_pixels_plot, max, F, 28);
VALUE(sizeof(tidal_path_command), 28);
VALUE(_Alignof(tidal_path_command), 4);
MEMBER(tidal_path_command, kind, U, 0);
MEMBER(tidal_path_command, x1, F, 4);
MEMBER(tidal_path_command, y1, F, 8);
MEMBER(tidal_path_command, x2, F, 12);
MEMBER(tidal_path_command, y2, F, 16);
MEMBER(tidal_path_command, x3, F, 20);
MEMBER(tidal_path_command, y3, F, 24);
VALUE(sizeof(tidal_transform), 24);
VALUE(_Alignof(tidal_transform), 4);
MEMBER(tidal_transform, a, F, 0);
MEMBER(tidal_transform, b, F, 4);
MEMBER(tidal_transform, c, F, 8);
MEMBER(tidal_transform, d, F, 12);
MEMBER(tidal_transform, tx, F, 16);
MEMBER(tidal_transform, ty, F, 20);
VALUE(sizeof(tidal_image_view), 40);
MEMBER(tidal_image_view, source_w, U, 0);
MEMBER(tidal_image_view, source_h, U, 4);
MEMBER(tidal_image_view, width, U, 8);
MEMBER(tidal_image_view, height, U, 12);
MEMBER(tidal_image_view, center_x, double, 16);
MEMBER(tidal_image_view, center_y, double, 24);
MEMBER(tidal_image_view, zoom, double, 32);
#undef MEMBER
VALUE(TIDAL_SAMPLE_AUTO, 0);
VALUE(TIDAL_SAMPLE_NEAREST, 1);
VALUE(TIDAL_SAMPLE_LINEAR, 2);
API(tidal_pixels_view_init, U, tidal_image_view *, U, U, U, U);
API(tidal_pixels_view_resize, U, tidal_image_view *, U, U);
API(tidal_pixels_view_reset, U, tidal_image_view *);
API(tidal_pixels_view_move_to, U, tidal_image_view *, double, double);
API(tidal_pixels_view_drag, U, tidal_image_view *, double, double);
API(tidal_pixels_view_zoom_at, U, tidal_image_view *, double, double, double);
API(tidal_pixels_view_scale, double, const tidal_image_view *);
API(tidal_pixels_view_project, U, const tidal_image_view *, double, double, double [2]);
API(tidal_pixels_view_unproject, U, const tidal_image_view *, double, double, double [2]);
API(tidal_pixels_view_pixel_at, U, const tidal_image_view *, double, double, U [2]);
API(tidal_pixels_draw_view, U, Pixels, const tidal_pixels_ctx *, const tidal_image_view *, I, I, U, U);
API(tidal_pixels_path_create, tidal_pixels_path *, const tidal_path_command *, U, F);
API(tidal_pixels_path_destroy, void, tidal_pixels_path *);
API(tidal_pixels_fill_path, U, Pixels, const tidal_pixels_path *, const tidal_transform *, U, U, U);
API(tidal_pixels_stroke_path, U, Pixels, const tidal_pixels_path *, const tidal_transform *, F, U, U);
API(tidal_pixels_path_contains, I, const tidal_pixels_path *, const tidal_transform *, U, F, F);
API(tidal_pixels_path_contains_stroke, I, const tidal_pixels_path *, const tidal_transform *, F, F, F);

API(tidal_pixels_composite, U, Pixels, Bytes, U, U, U, F, F, F, F, F, U);
API(tidal_pixels_mask, U, Pixels, Bytes, U, U, U, I, I, U, U);
API(tidal_pixels_measure, F, Text, U, F, U, F);
API(tidal_pixels_text, F, Pixels, F, F, Text, U, F, U, F, U, U);
API(tidal_pixels_kitty, U, Pixels, U, U, U);
API(tidal_pixels_remove_kitty, U, Pixels, U);
API(tidal_pixels_output, Bytes, Pixels);
#ifdef CHECK_PNG
API(tidal_pixels_load_png, U, Pixels, Bytes, U, U, U, U);
#endif
#ifdef CHECK_PNG_STATUS
VALUE(TIDAL_PNG_ALLOW_TALL, 1);
VALUE(TIDAL_PNG_EXACT, 2);
VALUE(TIDAL_PNG_OK, 0);
VALUE(TIDAL_PNG_INVALID_OPTIONS, 1);
VALUE(TIDAL_PNG_INVALID, 2);
VALUE(TIDAL_PNG_UNSUPPORTED, 3);
VALUE(TIDAL_PNG_TOO_LARGE, 4);
VALUE(TIDAL_PNG_ANIMATED, 5);
VALUE(TIDAL_PNG_NO_MEMORY, 6);
API(tidal_pixels_load_png_status, U, Pixels, Bytes, U, U, U, U, U);
#endif

#if !defined(__wasm__)
#include <stdio.h>
#include <string.h>

/* Exercise the public C API from the client generated by link_clients.py. */
#define CHECK(expr) do { if (!(expr)) { \
    fprintf(stderr, "TextArea failed at line %d: %s\n", __LINE__, #expr); \
    status = 1; goto done; \
} } while (0)

int check_textarea(void) {
    const uint8_t initial[] = "A\n海";
    const uint8_t expected[] = "A\nB波";
    const uint8_t paste[] = "波";
    const tidal_rect area = {0, 0, 12, 3};
    U state[5], words[6] = {TIDAL_KEY, TIDAL_KEY_LEFT, 0, TIDAL_SHIFT};
    uint8_t out[128] = {0};
    int status = 0;
    Grid grid = tidal_create(area.w, area.h);
    Editor editor = tidal_textarea_create(NULL, 0, 6);
    CHECK(grid && editor);
    CHECK(!tidal_textarea_create(NULL, 0, 0));
    CHECK(tidal_textarea_set(editor, initial, sizeof initial - 1));
    CHECK(tidal_textarea_state(editor, state));
    CHECK(state[0] == 1 && state[1] == 2 && state[2] == 2);
    CHECK(tidal_textarea_event(editor, (U[6]){TIDAL_PASTE_BYTE, 0, 256}) == UINT32_MAX);
    CHECK(tidal_textarea_event(editor, words) == TIDAL_EDIT_MOVED);
    CHECK(!tidal_textarea_set(editor, (Bytes)"\xff", 1));
    CHECK(!tidal_textarea_insert(editor, (Bytes)"12345", 5));
    CHECK(tidal_textarea_state(editor, state));
    CHECK(state[1] == 0 && state[3] == 2 && state[4] == 5);
    CHECK(tidal_textarea_insert(editor, (Bytes)"B", 1));

    CHECK(tidal_fitted_width("A海", 4, 2) == 1);
    CHECK(tidal_fitted_width("A海", 4, 3) == 3);
    CHECK(tidal_textarea_event(editor, (U[6]){TIDAL_PASTE_BEGIN}) == TIDAL_EDIT_IGNORED);
    CHECK(tidal_textarea_event(editor, (U[6]){TIDAL_PASTE_BYTE, 0, 'X'}) == TIDAL_EDIT_IGNORED);
    tidal_textarea_cancel_paste(editor);
    CHECK(tidal_textarea_event(editor, (U[6]){TIDAL_PASTE_END}) == TIDAL_EDIT_IGNORED);
    CHECK(tidal_textarea_event(editor, (U[6]){TIDAL_PASTE_BEGIN}) == TIDAL_EDIT_IGNORED);
    for (U i = 0; i < sizeof paste - 1; i++)
        CHECK(tidal_textarea_event(editor, (U[6]){TIDAL_PASTE_BYTE, 0, paste[i]}) == TIDAL_EDIT_IGNORED);
    CHECK(tidal_textarea_text(editor, NULL, 0) == 3);
    CHECK(tidal_textarea_event(editor, (U[6]){TIDAL_PASTE_END}) == TIDAL_EDIT_EDITED);
    CHECK(tidal_textarea_event(editor, (U[6]){TIDAL_KEY, TIDAL_KEY_CHAR, '!'}) == TIDAL_EDIT_REJECTED);
    const U size = sizeof expected - 1;
    CHECK(tidal_textarea_text(editor, NULL, 0) == size);
    CHECK(tidal_textarea_text(editor, out, size - 1) == size && out[0] == 0);
    for (U i = 0; i < 2; i++) {
        memset(out, 0xff, sizeof out);
        CHECK(tidal_textarea_text(editor, out, size) == size);
        CHECK(!memcmp(out, expected, size) && out[size] == 0xff);
    }
    CHECK(!tidal_textarea_draw(editor, grid, &area, 2, NULL));
    CHECK(tidal_textarea_draw(editor, grid, &area, 1, NULL));
    U n = tidal_snapshot(grid, out, sizeof out);
    CHECK(n < sizeof out);
    out[n] = 0;
    CHECK(strstr((Text)out, "B波"));
    n = tidal_render(grid);
    CHECK(n && n != TIDAL_RENDER_ERROR);
    CHECK(tidal_textarea_paste(NULL, NULL, 0, 0) == UINT32_MAX);
    CHECK(tidal_textarea_paste(editor, NULL, 1, 0) == UINT32_MAX);
    CHECK(tidal_textarea_paste(editor, NULL, 0, 2) == UINT32_MAX);
    CHECK(tidal_textarea_paste(editor, NULL, 0, 0) == TIDAL_EDIT_IGNORED);
    CHECK(tidal_textarea_paste(editor, NULL, UINT32_MAX, 1) == TIDAL_EDIT_REJECTED);
    CHECK(tidal_textarea_paste(editor, (Bytes)"1234567", 7, 0) == TIDAL_EDIT_REJECTED);
    CHECK(tidal_textarea_set(editor, NULL, 0));
    CHECK(tidal_textarea_paste(editor, (Bytes)"a\r\nb\r", 5, 0) == TIDAL_EDIT_EDITED);
    CHECK(tidal_textarea_text(editor, out, sizeof out) == 5);
    CHECK(!memcmp(out, "a\r\nb\n", 5));
    CHECK(tidal_textarea_event(editor, (U[6]){TIDAL_KEY, TIDAL_KEY_CHAR, 'z', TIDAL_CTRL}) == TIDAL_EDIT_EDITED);
    CHECK(tidal_textarea_text(editor, NULL, 0) == 0);
    CHECK(tidal_textarea_select(NULL, 0, 0) == 0);
    CHECK(tidal_textarea_selected(NULL, NULL, 0) == UINT32_MAX);
    CHECK(tidal_textarea_move_to(NULL, 0, 0, 0) == 0);
    CHECK(tidal_textarea_set(editor, (Bytes)"A\r\n海", 6));
    CHECK(tidal_textarea_select(editor, 6, 2));
    CHECK(!tidal_textarea_select(editor, 0, 4));
    CHECK(!tidal_textarea_select(editor, UINT32_MAX, 0));
    CHECK(!tidal_textarea_move_to(editor, 1, 0, 2));
    CHECK(tidal_textarea_state(editor, state));
    CHECK(state[0] == 0 && state[1] == 1 && state[3] == 1 && state[4] == 6);
    CHECK(tidal_textarea_selected(editor, NULL, 0) == 5);
    out[0] = 'X';
    CHECK(tidal_textarea_selected(editor, out, 4) == 5 && out[0] == 'X');
    CHECK(tidal_textarea_selected(editor, out, 5) == 5);
    CHECK(out[0] == '\r' && out[1] == '\n' && out[2] == initial[2] && out[3] == initial[3] && out[4] == initial[4]);
    CHECK(tidal_textarea_move_to(editor, 1, 1, 1));
    CHECK(tidal_textarea_selected(editor, out, 5) == 3 && out[0] == initial[2]);
    CHECK(tidal_textarea_move_to(editor, UINT32_MAX, UINT32_MAX, 0));
    CHECK(tidal_textarea_selected(editor, NULL, 0) == 0);
done:
    if (editor) tidal_textarea_destroy(editor);
    if (grid) tidal_destroy(grid);
    return status;
}
#endif
