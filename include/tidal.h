#ifndef TIDAL_H
#define TIDAL_H
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Tidal ABI 1. No terminal setup or direct terminal I/O.
 * Coordinates are zero-based. Colors are 0xRRGGBB. Use a context on one
 * thread at a time. Every pointer and length must refer to valid storage. */
#define TIDAL_ABI_VERSION 1u
#define TIDAL_RENDER_ERROR UINT32_MAX
enum tidal_attr {
    TIDAL_BOLD = 1, TIDAL_DIM = 2, TIDAL_ITALIC = 4,
    TIDAL_UNDERLINE = 8, TIDAL_REVERSE = 16, TIDAL_STRIKE = 32
};
typedef struct tidal_ctx tidal_ctx;
uint32_t tidal_version(void);
/* Additive ABI 1 features. Mode 0 RGB, 1 indexed, 2 mono. Returns 1 on success. */
uint32_t tidal_set_mode(tidal_ctx *ctx, uint32_t mode);
/* 9 little-endian uint32 words per record in this order:
 * op, x, y, w, h, value, fg, bg, attrs.
 * op=1 fill value=scalar; 2 text w=max_columns h=byte_count value=offset
 * into strings; 3 Braille line (w,h) is endpoint; 4 progress value=permille.
 * records must contain 36*count bytes, strings must contain length bytes.
 * Up to 16384 records, 1 MiB strings, 16 Mi units of aggregate work.
 * Returns 0 on rejection, with no drawing. Buffers must not alias the grid. */
uint32_t tidal_batch(tidal_ctx *ctx, const uint8_t *records, uint32_t count,
                     const uint8_t *strings, uint32_t length);

/* Optional scratch allocation. Release exactly once with the original
 * length. Passing ordinary C strings to tidal_text needs no allocation. */
void *tidal_alloc(uint32_t len);
void tidal_free(void *data, uint32_t len);

/* Dimensions 1..8192, at most 1,048,576 cells. NULL on creation failure.
 * Resize returns 1 on success and 0 on failure. */
tidal_ctx *tidal_create(uint32_t width, uint32_t height);
void tidal_destroy(tidal_ctx *ctx);
uint32_t tidal_resize(tidal_ctx *ctx, uint32_t width, uint32_t height);

void tidal_clear(tidal_ctx *ctx, uint32_t bg);
void tidal_fill(tidal_ctx *ctx, uint32_t x, uint32_t y, uint32_t width,
                uint32_t height, uint32_t codepoint, uint32_t fg,
                uint32_t bg, uint32_t attrs);
/* Single-line UTF-8, explicit byte length up to 1 MiB. The string
 * need only stay valid for the call. Return values count terminal cells. */
uint32_t tidal_text(tidal_ctx *ctx, uint32_t x, uint32_t y, uint32_t max_cells,
                    const char *text, uint32_t len, uint32_t fg, uint32_t bg,
                    uint32_t attrs);
uint32_t tidal_width(const char *text, uint32_t len);
void tidal_panel(tidal_ctx *ctx, uint32_t x, uint32_t y, uint32_t width,
                 uint32_t height, uint32_t fg, uint32_t bg);
/* Line coordinates are Braille subpixels, 2 by 4 per cell. */
void tidal_line(tidal_ctx *ctx, uint32_t x0, uint32_t y0, uint32_t x1,
                uint32_t y1, uint32_t fg);
void tidal_progress(tidal_ctx *ctx, uint32_t x, uint32_t y, uint32_t width,
                    uint32_t permille, uint32_t fg, uint32_t bg);

/* Commits the ANSI diff. Returns 0 if unchanged or TIDAL_RENDER_ERROR on
 * failure. If output is dropped, invalidate before rendering again.
 * Output is borrowed, not NUL-terminated, and only valid until the next
 * render, resize or destroy. Never free it. It can be NULL for length 0. */
void tidal_invalidate(tidal_ctx *ctx);
uint32_t tidal_render(tidal_ctx *ctx);
const uint8_t *tidal_output(tidal_ctx *ctx);
/* Plain UTF-8 grid, LF between rows, spaces retained, no final LF or NUL.
 * Returns required length, or TIDAL_RENDER_ERROR. Query with NULL,0.
 * A smaller buffer stays untouched. Does not change borrowed output or the
 * next render. New in 1.2.0, link against a matching or newer library. */
uint32_t tidal_snapshot(tidal_ctx *ctx, uint8_t *out, uint32_t capacity);

/* Streaming input decoder. Allocate tidal_parser_size() bytes, e.g. with
 * tidal_alloc. Reset before first use (1 = success, 0 = null pointer).
 * Storage is opaque, byte-aligned, and local to this library instance.
 * No destructor is needed. Release storage with the matching allocator.
 *
 * Pass a byte (0..255) or an action. Use TIMEOUT after a short idle gap
 * to resolve a lone Escape. After each step, process its event if present
 * and call DRAIN until it returns 0 before feeding the next byte.
 * Returns 1 for an event, 0 otherwise (out unmodified). Use separate
 * storage for out, six little-endian uint32_t words, in this order:
 *   kind, code, cp, mods, x, y
 * KEY: code = key enum, cp = scalar for CHAR. MOUSE: code = button,
 * cp = mouse kind, x/y = zero-based coordinates. FOCUS: cp = 1 in, 0 out.
 * PASTE_BYTE: cp = untrusted raw byte. Do not interpret as a shortcut or
 * write it directly to a terminal. Paste ends on the first end delimiter.
 * Unused fields are zero. */
enum tidal_parser_action { TIDAL_DRAIN = 256, TIDAL_TIMEOUT = 257 };
enum tidal_event_kind {
    TIDAL_KEY = 1, TIDAL_MOUSE, TIDAL_FOCUS, TIDAL_PASTE_BEGIN,
    TIDAL_PASTE_BYTE, TIDAL_PASTE_END
};
enum tidal_mod { TIDAL_CTRL = 1, TIDAL_ALT = 2, TIDAL_SHIFT = 4 };
enum tidal_key_code {
    TIDAL_KEY_CHAR = 0, TIDAL_KEY_ENTER, TIDAL_KEY_TAB, TIDAL_KEY_ESCAPE,
    TIDAL_KEY_BACKSPACE, TIDAL_KEY_UP, TIDAL_KEY_DOWN, TIDAL_KEY_LEFT,
    TIDAL_KEY_RIGHT, TIDAL_KEY_HOME, TIDAL_KEY_END, TIDAL_KEY_PAGE_UP,
    TIDAL_KEY_PAGE_DOWN, TIDAL_KEY_INSERT, TIDAL_KEY_DELETE,
    TIDAL_KEY_F1, TIDAL_KEY_F2, TIDAL_KEY_F3, TIDAL_KEY_F4, TIDAL_KEY_F5,
    TIDAL_KEY_F6, TIDAL_KEY_F7, TIDAL_KEY_F8, TIDAL_KEY_F9, TIDAL_KEY_F10,
    TIDAL_KEY_F11, TIDAL_KEY_F12
};
enum tidal_mouse_button {
    TIDAL_MOUSE_LEFT = 0, TIDAL_MOUSE_MIDDLE, TIDAL_MOUSE_RIGHT,
    TIDAL_MOUSE_NONE, TIDAL_MOUSE_WHEEL_UP, TIDAL_MOUSE_WHEEL_DOWN,
    TIDAL_MOUSE_WHEEL_LEFT, TIDAL_MOUSE_WHEEL_RIGHT
};
enum tidal_mouse_kind {
    TIDAL_MOUSE_PRESS = 0, TIDAL_MOUSE_RELEASE, TIDAL_MOUSE_MOVE
};
uint32_t tidal_parser_size(void);
uint32_t tidal_parser_reset(void *storage);
uint32_t tidal_parser_step(void *storage, uint32_t byte_or_action, uint32_t *out);

#ifdef __cplusplus
}
#endif
#endif
