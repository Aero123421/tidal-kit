/* ABI 1 baseline. Keep this independent of the generator or implementation.
 * New exports may be added. Changing a published signature or enum value
 * requires an explicit compatibility decision. Compiled by tests/compat.py. */
#include <tidal.h>
#include <tidal_pixels.h>

#define VALUE(name, value) _Static_assert((name) == (value), #name)
VALUE(TIDAL_ABI_VERSION, 1);
VALUE(TIDAL_PIXELS_ABI_VERSION, 1);
VALUE(TIDAL_RENDER_ERROR, UINT32_MAX);
VALUE(TIDAL_BOLD, 1);
VALUE(TIDAL_DIM, 2);
VALUE(TIDAL_ITALIC, 4);
VALUE(TIDAL_UNDERLINE, 8);
VALUE(TIDAL_REVERSE, 16);
VALUE(TIDAL_STRIKE, 32);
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

/* C11 checks the host declarations. On Wasm the pointers additionally force
 * typed imports. Instantiating that module links the two real renderers to
 * this C client, so the Wasm engine rejects incompatible calling signatures. */
#ifdef __wasm__
#define IMPORT(name) __attribute__((import_module("env"), import_name(#name)))
#else
#define IMPORT(name)
#endif
#define API(symbol, result, ...) \
    _Static_assert(_Generic(&(symbol), result (*)(__VA_ARGS__): 1, default: 0), #symbol); \
    extern result symbol(__VA_ARGS__) IMPORT(symbol); \
    result (*const check_##symbol)(__VA_ARGS__) __attribute__((used)) = &(symbol)

typedef uint32_t U;
typedef int32_t I;
typedef float F;
typedef tidal_ctx *Grid;
typedef tidal_pixels_ctx *Pixels;
typedef const uint8_t *Bytes;
typedef const char *Text;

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
API(tidal_panel, void, Grid, U, U, U, U, U, U);
API(tidal_line, void, Grid, U, U, U, U, U);
API(tidal_progress, void, Grid, U, U, U, U, U, U);
API(tidal_invalidate, void, Grid);
API(tidal_render, U, Grid);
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
VALUE(TIDAL_PNG_OK, 0);
VALUE(TIDAL_PNG_INVALID_OPTIONS, 1);
VALUE(TIDAL_PNG_INVALID, 2);
VALUE(TIDAL_PNG_UNSUPPORTED, 3);
VALUE(TIDAL_PNG_TOO_LARGE, 4);
VALUE(TIDAL_PNG_ANIMATED, 5);
VALUE(TIDAL_PNG_NO_MEMORY, 6);
API(tidal_pixels_load_png_status, U, Pixels, Bytes, U, U, U, U, U);
#endif
