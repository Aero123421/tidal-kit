#ifndef TIDAL_H
#define TIDAL_H
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Tidal ABI 1. Only the optional native app API takes over the terminal.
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
/* Unicode 17 extended grapheme clusters (UAX #29). End offsets in UTF-8
 * bytes, including len for nonempty text. Each malformed byte stands
 * alone. These are editing boundaries, independent of terminal width.
 * Return the total number even when only the first capacity entries fit.
 * Query with NULL ends, capacity=0. NULL text requires len=0. The output
 * may not overlap text. UINT32_MAX on error or input over 1 MiB. */
uint32_t tidal_grapheme_ends(const char *text, uint32_t len,
                            uint32_t *ends, uint32_t capacity);
/* As tidal_width, counting only complete glyphs that fit in limit cells.
 * A wide glyph at the right edge can leave one cell unused. */
uint32_t tidal_fitted_width(const char *text, uint32_t len, uint32_t limit);
/* Longest single-line prefix ending at both a grapheme and a display
 * glyph boundary. With reserve_ellipsis=1, leave one cell for a marker
 * only on overflow. Neither count includes the marker. Zero limit gives
 * zero counts. Each malformed byte stands alone. Returns 1 on success,
 * 0 without writing for len over 1 MiB, NULL text with nonzero len,
 * NULL out or reserve_ellipsis outside 0..1. */
typedef struct tidal_text_fit { uint32_t bytes, cells; } tidal_text_fit;
uint32_t tidal_fit_text(const char *text, uint32_t len, uint32_t limit,
                        uint32_t reserve_ellipsis, tidal_text_fit *out);
/* Draw one line with SGR styling and tab expansion. Neither call writes
 * escape sequences to the terminal. The first LF ends the line. Other
 * terminal commands are skipped. ALL accepts color and attribute changes,
 * FOREGROUND protects background and reverse, PLAIN uses the base style.
 * Scroll and the result count cells. tab_stop is 0..255 (0 means 1).
 * Pass at most 1 MiB, NULL only with len=0. Invalid input arguments return
 * TIDAL_RENDER_ERROR without drawing. */
enum tidal_ansi_colors { TIDAL_ANSI_ALL = 0, TIDAL_ANSI_FOREGROUND, TIDAL_ANSI_PLAIN };
uint32_t tidal_ansi_line(tidal_ctx *ctx, uint32_t x, uint32_t y, uint32_t max_cells,
                         const char *bytes, uint32_t len, uint32_t fg, uint32_t bg,
                         uint32_t attrs, uint32_t scroll, uint32_t tab_stop, uint32_t colors);
uint32_t tidal_ansi_width(const char *bytes, uint32_t len, uint32_t tab_stop);

/* Repeated horizontal pans over the same immutable line. The index owns a
 * copy through the first LF (excluded). No ctx is needed to create, measure
 * or search it. Input limits and color policies match tidal_ansi_line.
 * Creation returns NULL on invalid arguments or allocation failure. */
typedef struct tidal_ansi_index tidal_ansi_index;
tidal_ansi_index *tidal_ansi_index_create(const char *bytes, uint32_t len, uint32_t tab_stop);
void tidal_ansi_index_destroy(tidal_ansi_index *line);
uint32_t tidal_ansi_index_width(const tidal_ansi_index *line);
/* First visible literal match, using Unicode simple case folding. A valid
 * UTF-8 query is at most 512 bytes. Return 1 and fill [start, end) in
 * display columns on a hit. Return 0 for a miss or empty query. Keep out
 * untouched on a miss or error. out must address two uint32_t values. */
uint32_t tidal_ansi_index_find(const tidal_ansi_index *line, const char *query,
                              uint32_t len, uint32_t out[2]);
/* Same column and error contract. Pass 0 for an exact forward search.
 * TIDAL_SEARCH_BACKWARD selects the rightmost hit, including overlaps.
 * TIDAL_SEARCH_IGNORE_CASE alone matches tidal_ansi_index_find. These two
 * bits can be combined. All other flags, including NO_WRAP, are invalid. */
uint32_t tidal_ansi_index_find_ex(const tidal_ansi_index *line, const char *query,
                                 uint32_t len, uint32_t options, uint32_t out[2]);
/* Pass NULL or [start, end, fg, bg, attrs] to highlight source columns
 * before scrolling. Require start <= end <= width. ellipsis is 0 or 1.
 * Returns the number of cells drawn. As with width and find, invalid
 * arguments return TIDAL_RENDER_ERROR. */
uint32_t tidal_ansi_index_draw(tidal_ctx *ctx, const tidal_ansi_index *line,
                              uint32_t x, uint32_t y, uint32_t max_cells,
                              uint32_t fg, uint32_t bg, uint32_t attrs, uint32_t scroll,
                              uint32_t colors, uint32_t ellipsis, const uint32_t highlight[5]);
/* Literal search in host-owned bytes. The query must be valid UTF-8 and at
 * most 512 bytes. Unicode 17.0.0 simple folding, no normalization or expansion.
 * Malformed label bytes interrupt a match. Empty query matches every label.
 * Both functions borrow all inputs for this call only. Use separate output
 * storage. NULL for bytes or indices requires zero length or capacity.
 * All words here use host byte order. Invalid arguments return UINT32_MAX
 * without writing a partial result.
 *
 * find writes the first half-open byte range in label and returns 1, or
 * returns 0 on a miss with out unchanged. Label limit 64 MiB. */
uint32_t tidal_find(const uint8_t *label, uint32_t len, const uint8_t *query,
                    uint32_t query_len, uint32_t out[2]);
/* Fit a nonempty search match into one row. Input and output ranges
 * are half-open absolute UTF-8 byte offsets. Expand the match to whole
 * graphemes and display glyphs. The output gives the visible source range
 * and the part of the expanded hit inside it. Draw CRLF, CR and LF as one
 * ↵ each and tab as ⇥. Draw … on the indicated edges only. The hit takes
 * priority over markers, so some omissions have no marker. full_hit is 1
 * if the entire expanded hit fits. cells includes markers. highlight_start
 * and highlight_end are half-open cell offsets in that row. If no whole
 * hit cluster fits, highlight a single … instead (empty at limit zero).
 * Returns 1 on success. Returns 0 with out unchanged on NULL, invalid UTF-8,
 * len over 1 MiB, limit over 8192, or an empty, reversed, out-of-range or
 * non-scalar-aligned match. */
typedef struct tidal_excerpt_result {
    uint32_t start, end, hit_start, hit_end, highlight_start, highlight_end;
    uint32_t cells, leading, trailing, full_hit;
} tidal_excerpt_result;
uint32_t tidal_excerpt(const uint8_t *text, uint32_t len, uint32_t start,
                       uint32_t end, uint32_t limit, tidal_excerpt_result *out);
/* Concatenate up to 1,048,576 labels (64 MiB total) with no delimiters.
 * Pass count+1 nondecreasing byte offsets from 0 to len inclusive, even
 * for an empty collection. Returns the total number of matches and writes
 * up to capacity zero-based row indices in their original order. */
uint32_t tidal_filter(const uint8_t *data, uint32_t len, const uint32_t *offsets,
                      uint32_t count, const uint8_t *query, uint32_t query_len,
                      uint32_t *indices, uint32_t capacity);
/* Search rows [first, count) of the same packed index. Pass the original
 * bases and the new count after appending. Checks offsets[first..count]
 * inclusive and returns original row indices, without visiting earlier rows.
 * first == count is valid. As for tidal_filter, the caller owns all storage
 * and the return value counts matches even if indices is too small. */
uint32_t tidal_filter_from(const uint8_t *data, uint32_t len, const uint32_t *offsets,
                           uint32_t count, uint32_t first, const uint8_t *query,
                           uint32_t query_len, uint32_t *indices, uint32_t capacity);
/* Inspect the cell buffer without rendering or changing the diff. Fourteen
 * little-endian words contain ten zero-padded Unicode scalars, cell width
 * (0 for a continuation column), original RGB foreground and background,
 * and attributes. Returns 1 or 0 with out unchanged if outside the grid,
 * null, or covered by a pending high-resolution picture. */
uint32_t tidal_cell_at(tidal_ctx *ctx, uint32_t x, uint32_t y, uint32_t out[14]);
/* Read the requested text cursor as two little-endian x,y cell coordinates.
 * Returns 1 when present or 0 with out unchanged. Set visible=1 to anchor
 * it inside the grid, 0 to clear it. This positions input methods. Paint
 * a visible caret separately. Returns 0 on invalid arguments. */
uint32_t tidal_text_cursor(tidal_ctx *ctx, uint32_t out[2]);
uint32_t tidal_set_text_cursor(tidal_ctx *ctx, uint32_t x, uint32_t y, uint32_t visible);
void tidal_panel(tidal_ctx *ctx, uint32_t x, uint32_t y, uint32_t width,
                 uint32_t height, uint32_t fg, uint32_t bg);
/* Line coordinates are Braille subpixels, 2 by 4 per cell. */
void tidal_line(tidal_ctx *ctx, uint32_t x0, uint32_t y0, uint32_t x1,
                uint32_t y1, uint32_t fg);
void tidal_progress(tidal_ctx *ctx, uint32_t x, uint32_t y, uint32_t width,
                    uint32_t permille, uint32_t fg, uint32_t bg);

/* Measure the clipped destination just before drawing. The display width
 * and height are in pixels, using 8x16 per cell when not measured. Allocate
 * raster_width by raster_height instead, capped to 4096 per axis and
 * 1,048,576 pixels. Cell targets use up to 4x8 samples per cell. Stretch
 * this raster to the original area. A later overlay, mono image or failed
 * allocation can still result in cell fallback. No I/O or reservation.
 * Returns 1 on success, 0 for an empty view or NULL, leaving out untouched. */
enum tidal_pane_kind { TIDAL_PANE_CELLS = 0, TIDAL_PANE_ESTIMATED = 1, TIDAL_PANE_MEASURED = 2 };
typedef struct tidal_image_metrics { uint32_t width, height, raster_width, raster_height, kind; } tidal_image_metrics;
uint32_t tidal_measure_image(tidal_ctx *ctx, uint32_t x, uint32_t y, uint32_t w, uint32_t h,
                             tidal_image_metrics *out);

/* Since 2.0. Draw borrowed, tightly packed RGB24 into ordinary cells.
 * No terminal I/O or pixel library required. See tidal_app_images for
 * optional high-resolution terminal placement. Clip the
 * destination to the grid before fitting. An empty destination is a no-op.
 * Source axes 1..8192, at most 16,777,216 pixels, len = 3*src_w*src_h.
 * data must not alias the grid. The mono renderer always uses a luminance
 * ramp. Set the renderer mode before drawing. Returns 1 on success or 0
 * without drawing if any input is invalid. */
enum tidal_image_fit { TIDAL_IMAGE_CONTAIN = 0, TIDAL_IMAGE_STRETCH = 1, TIDAL_IMAGE_COVER = 2 };
enum tidal_image_mode { TIDAL_IMAGE_QUADRANTS = 0, TIDAL_IMAGE_HALF = 1, TIDAL_IMAGE_MONO = 2 };
uint32_t tidal_draw_rgb(tidal_ctx *ctx, uint32_t x, uint32_t y, uint32_t w, uint32_t h,
                        const uint8_t *data, uint32_t len, uint32_t src_w, uint32_t src_h,
                        uint32_t fit, uint32_t mode, uint32_t background);

/* Commits the ANSI diff. Returns 0 if unchanged or TIDAL_RENDER_ERROR on
 * failure. If output is dropped, invalidate before rendering again.
 * Output is borrowed, not NUL-terminated, and only valid until the next
 * render, resize or destroy. Never free it. It can be NULL for length 0. */
void tidal_invalidate(tidal_ctx *ctx);
uint32_t tidal_render(tidal_ctx *ctx);
/* Like tidal_render, using relative VT motion for a host-owned prompt.
 * Begin at a fresh line, with auto-wrap disabled. The host must fit the
 * grid within the terminal and reserve everything below the starting
 * line. A full paint clears from that line to the end of the display.
 * Each complete frame returns to the first row (possibly at an editor
 * column). Switching to or from absolute output forces a full repaint.
 * On a failed write restore the row before invalidating and retrying. */
uint32_t tidal_render_inline(tidal_ctx *ctx);
/* Output-only CLI status. Same return and borrowed output as tidal_render.
 * Start at column one on a fresh line. Own everything below it. With plain=0,
 * use a VT terminal and leave at least one spare column for auto-wrap. Fit
 * the grid within the terminal height. No terminal modes or input are used.
 * UPDATE draws a transient block, LOG appends one sanitized line above it,
 * FINISH keeps the latest grid and advances past it, CLEAR erases the block.
 * With plain=1 only LOG and FINISH emit output (UTF-8 lines ending in LF,
 * FINISH trims trailing ASCII spaces). Plain output does not consume a diff.
 * Only LOG accepts text. Use at most 1 MiB, disjoint from tidal_output.
 * Embedded controls are data, including CR and LF. Clear or finish before
 * switching output methods. On partial writes reestablish the starting row
 * and invalidate. TIDAL_RENDER_ERROR indicates bad input or render failure. */
enum tidal_live_action {
    TIDAL_LIVE_UPDATE = 0, TIDAL_LIVE_LOG = 1,
    TIDAL_LIVE_FINISH = 2, TIDAL_LIVE_CLEAR = 3
};
uint32_t tidal_render_live(tidal_ctx *ctx, uint32_t action, uint32_t plain,
                           const char *text, uint32_t len);
const uint8_t *tidal_output(tidal_ctx *ctx);
/* Plain UTF-8 grid, LF between rows, spaces retained, no final LF or NUL.
 * Returns required length, or TIDAL_RENDER_ERROR. Query with NULL,0.
 * A smaller buffer stays untouched. Does not change borrowed output or the
 * next render. New in 1.2.0, link against a matching or newer library. */
uint32_t tidal_snapshot(tidal_ctx *ctx, uint8_t *out, uint32_t capacity);
/* Standalone UTF-8 SVG of the current grid in its output mode, 10 x 20
 * units per cell. Pass 1 for vector Braille dots, 0 for font glyphs.
 * Same size query, atomic copy and error contract as tidal_snapshot.
 * An SVG over 64 MiB returns TIDAL_RENDER_ERROR without a partial write.
 * Both calls preview queued graphics as cells without retiring them.
 * The viewer supplies text fonts. No trailing NUL. */
uint32_t tidal_snapshot_svg(tidal_ctx *ctx, uint32_t vector_dots,
                            uint8_t *out, uint32_t capacity);

/* Streaming input decoder. Allocate tidal_parser_size() bytes, e.g. with
 * tidal_alloc. Reset before first use (1 = success, 0 = null pointer).
 * Storage is opaque, byte-aligned, and local to this library instance.
 * No destructor is needed. Release storage with the matching allocator.
 *
 * Pass a byte (0..255) or an action. Use TIMEOUT after a short idle gap
 * to resolve a lone Escape. After each step, process its event if present
 * and call DRAIN until it returns 0 before feeding the next byte.
 * After a resize or change of input targets, use RETIRE_POINTER before
 * feeding more bytes. It returns 0. A mouse press or move that started
 * before that boundary is ignored, including the rest of a discarded
 * press (drag and release). An earlier valid press still gets its release.
 * The bare decoder preserves keyboard input and bracketed paste. For
 * native input with read boundaries, see tidal_parser_begin_read. Older
 * ABI 1 libraries ignore RETIRE_POINTER. Use a matching build for this.
 * Returns 1 for an event, 0 otherwise (out unmodified). Use separate
 * storage for out, six little-endian uint32_t words, in this order:
 *   kind, code, cp, mods, x, y
 * KEY: code = key enum, cp = scalar for CHAR. MOUSE: code = button,
 * cp = mouse kind, x/y = zero-based coordinates. FOCUS: cp = 1 in, 0 out.
 * PASTE_BYTE: cp = untrusted raw byte. Do not interpret as a shortcut or
 * write it directly to a terminal. Paste ends on the first end delimiter.
 * Unused fields are zero. */
/* For an inline prompt, send INLINE_INPUT once after reset, before
 * the first byte. Until the next reset mouse reports have no effect.
 * When filtering background input, send RETIRE_FOCUS on an actual
 * window focus change. It also retires a partial paste opener. Discard
 * the tail of a paste already delivered through PASTE_END. With marked
 * reads, adjacent plain Enter keys are ignored through the end of this
 * read. Without read markers the caller decides which keys to drop.
 * Older ABI 1 libraries ignore unsupported actions. */
enum tidal_parser_action {
    TIDAL_DRAIN = 256, TIDAL_TIMEOUT = 257, TIDAL_RETIRE_POINTER = 258, TIDAL_INLINE_INPUT = 259,
    TIDAL_RETIRE_FOCUS = 260
};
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
/* Default legend for one exact key. cp is a printable Unicode scalar
 * for TIDAL_KEY_CHAR and zero for a named key. Pass TIDAL_CTRL, TIDAL_ALT
 * and TIDAL_SHIFT as a bit mask. Returns 1..24 UTF-8 bytes, or zero for
 * an invalid key. No trailing NUL. NULL or short output only measures. */
uint32_t tidal_key_caption(uint32_t code, uint32_t cp, uint32_t mods,
                           char *out, uint32_t capacity);
/* A custom legend must be visible, single-line UTF-8 up to 1 MiB. */
uint32_t tidal_caption_valid(const char *text, uint32_t len);
uint32_t tidal_parser_size(void);
uint32_t tidal_parser_reset(void *storage);
uint32_t tidal_parser_step(void *storage, uint32_t byte_or_action, uint32_t *out);

typedef struct tidal_rect { uint32_t x, y, w, h; } tidal_rect;

/* Optional high-resolution paint over a readable cell fallback. Draw the
 * text first. Ask for an integer number of pixels per cell on the clipped
 * area. Returns 1 and writes the suggested pixel dimensions, or 0 (out
 * unchanged) for an empty, cell-only, monochrome or over-budget area. */
typedef struct tidal_overlay_metrics { uint32_t width, height, cell_w, cell_h; } tidal_overlay_metrics;
uint32_t tidal_overlay_size(tidal_ctx *ctx, const tidal_rect *area, tidal_overlay_metrics *out);
/* Queue RGB24 instead of the cells at presentation time only if the whole
 * area remains unchanged. Overlap, later edits and allocation failure keep
 * the original text. Snapshots retain real characters. Use the dimensions
 * from tidal_overlay_size for the same area and len = 3 * width * height.
 * The input is copied during the call. Returns 1 if queued, 0 otherwise.
 * Neither result changes the cell contents during drawing. */
uint32_t tidal_overlay_rgb(tidal_ctx *ctx, const tidal_rect *area, const uint8_t *data,
                           uint32_t len, uint32_t width, uint32_t height, uint32_t background);

/* Local coordinates in, absolute clipped rectangle out. Keep these bounds
 * for both drawing and focus. Empty views are valid. Saturate before adding
 * the parent offset, including for windows too small to fit their padding. */
static inline tidal_rect tidal_subrect(tidal_rect parent, tidal_rect local) {
    if (parent.w > UINT32_MAX - parent.x) parent.w = UINT32_MAX - parent.x;
    if (parent.h > UINT32_MAX - parent.y) parent.h = UINT32_MAX - parent.y;
    if (local.x > parent.w) local.x = parent.w;
    if (local.y > parent.h) local.y = parent.h;
    if (local.w > parent.w - local.x) local.w = parent.w - local.x;
    if (local.h > parent.h - local.y) local.h = parent.h - local.y;
    local.x += parent.x;
    local.y += parent.y;
    return local;
}
static inline tidal_rect tidal_inset(tidal_rect parent, uint32_t dx, uint32_t dy) {
    tidal_rect local = {dx, dy, UINT32_MAX, UINT32_MAX};
    tidal_rect r = tidal_subrect(parent, local);
    r.w = r.w > dx ? r.w - dx : 0;
    r.h = r.h > dy ? r.h - dy : 0;
    return r;
}
/* Like tidal_text with a local origin and the view's right edge as limit. */
static inline uint32_t tidal_text_in(tidal_ctx *ctx, tidal_rect view, uint32_t x, uint32_t y,
                                     const char *text, uint32_t len, uint32_t fg,
                                     uint32_t bg, uint32_t attrs) {
    tidal_rect local = {x, y, UINT32_MAX, 1};
    tidal_rect r = tidal_subrect(view, local);
    if (!r.w || !r.h) return 0;
    return tidal_text(ctx, r.x, r.y, r.w, text, len, fg, bg, attrs);
}

/* Restyle complete glyphs in the clipped area. fg and bg are RGB or
 * TIDAL_KEEP_COLOR. opacity is 0..255, applied only to colors. Remove
 * attributes first, then add. Reserved image cells and the IME anchor
 * are untouched. Redraw the base before repeating a translucent overlay.
 * Returns 1 on success, 0 with no changes for invalid values or NULL. */
#define TIDAL_KEEP_COLOR UINT32_MAX
uint32_t tidal_restyle(tidal_ctx *ctx, const tidal_rect *area, uint32_t fg, uint32_t bg,
                       uint32_t opacity, uint32_t add_attrs, uint32_t remove_attrs);

/* A layer owns an immutable copy of the cells in the clipped area. It can
 * outlive the source screen and be drawn on another screen in the same
 * library instance. Rebuild when layout or content changes. A pending
 * pixel placement cannot be captured. Returns NULL on failure and leaves
 * out unchanged. On success optional out receives the clipped source
 * rectangle. Empty layers are valid. Destroy each layer exactly once. */
typedef struct tidal_layer tidal_layer;
tidal_layer *tidal_layer_capture(tidal_ctx *ctx, const tidal_rect *area, tidal_rect *out);
void tidal_layer_destroy(tidal_layer *layer);
/* Draw a crop at the top left of the clipped destination, without scaling.
 * Offsets are relative to the layer. Skip partial glyphs on both edges.
 * Set skip_spaces to 1 to leave the cells under uncombined spaces intact
 * (including colored spaces), or 0 to copy them. Does not move the IME
 * anchor. Returns 1 on success and 0 for NULL or invalid flags. */
uint32_t tidal_layer_draw(const tidal_layer *layer, tidal_ctx *ctx, const tidal_rect *area,
                          uint32_t source_x, uint32_t source_y, uint32_t skip_spaces);
/* Place a menu or tooltip beside the visible part of an anchor. All
 * rectangles use the same coordinate system. Keep the requested gap.
 * The candidate with the most visible cells wins, first wins ties.
 * FLIP tries side then its opposite. AROUND adds right then left after
 * vertical sides, below then above after horizontal sides. FIXED_SIDE
 * uses only side. Align across the anchor, shifting to stay in bounds.
 * Returns 1 on success. An empty area and the requested side mean there
 * is no room or the anchor is outside bounds. Both rectangles must end
 * at or before cell boundary 8192, and width, height, gap must be <=8192.
 * NULL or invalid arguments return 0 without writing. No drawing or I/O. */
enum tidal_popup_side { TIDAL_BELOW, TIDAL_ABOVE, TIDAL_RIGHT_OF, TIDAL_LEFT_OF };
enum tidal_popup_align { TIDAL_ALIGN_START, TIDAL_ALIGN_CENTER, TIDAL_ALIGN_END };
enum tidal_popup_policy { TIDAL_FLIP, TIDAL_AROUND, TIDAL_FIXED_SIDE };
typedef struct tidal_popup_options { uint32_t width, height, side, align, gap, policy; } tidal_popup_options;
typedef struct tidal_popup { tidal_rect area; uint32_t side; } tidal_popup;
uint32_t tidal_place_popup(const tidal_rect *bounds, const tidal_rect *anchor,
                           const tidal_popup_options *options, tidal_popup *out);

/* A virtual grid of equally spaced cards. All indices are zero-based.
 * Sizes and gaps are cells, at most 8192. Both minimums must be positive.
 * A zero maximum removes the cap on that axis. If even one tile cannot
 * fit, it shrinks to the available space. A zero extent yields no tiles.
 * No allocation or per-item storage. Use the output unchanged for queries. */
#define TIDAL_TILE_NONE UINT32_MAX
typedef struct tidal_tile_options {
    uint32_t min_width, min_height, gap_x, gap_y, max_columns, max_rows;
} tidal_tile_options;
typedef struct tidal_tiles {
    tidal_rect area;
    uint32_t count, first, end, columns, rows, gap_x, gap_y;
} tidal_tiles;
/* Align first to the new row width, clamping at the last page. If reveal
 * is not TIDAL_TILE_NONE, scroll just enough to include that item, clamped
 * to the last item. Paint only [first, end). Columns and rows are capacity.
 * Bounds must end at or before cell boundary 8192. Returns 1 on success,
 * 0 without writing on invalid input. */
uint32_t tidal_tiles_layout(const tidal_rect *bounds, uint32_t count, const tidal_tile_options *options,
                            uint32_t first, uint32_t reveal, tidal_tiles *out);
/* Absolute cell rectangle. Returns 0 without writing for an invisible index. */
uint32_t tidal_tiles_rect(const tidal_tiles *tiles, uint32_t index, tidal_rect *out);
/* Absolute cells. Gutters and unoccupied slots return TIDAL_TILE_NONE. */
uint32_t tidal_tiles_hit(const tidal_tiles *tiles, uint32_t x, uint32_t y);
/* Compute a new index, including beyond this page. Arrow keys do not wrap.
 * Page Up/Down move by the row capacity. Home/End jump to the first/last
 * item. Returns TIDAL_TILE_NONE for no change, no items or invalid input. */
uint32_t tidal_tiles_step(const tidal_tiles *tiles, uint32_t index, uint32_t code);

/* Numbers in the domain are data, numbers in the range are positions.
 * Both intervals have distinct finite endpoints and can descend. A log
 * domain must be positive. Pass native doubles. No pointers are retained.
 * init, project, invert and map return 1 on success, 0 without writing on
 * error. Project and invert reject inputs outside the closed interval. */
enum tidal_scale_kind { TIDAL_SCALE_LINEAR = 0, TIDAL_SCALE_LOG = 1 };
typedef struct tidal_scale {
    double domain_start, domain_end, range_start, range_end;
    uint32_t kind, reserved; /* reserved must be 0 */
} tidal_scale;
uint32_t tidal_scale_init(tidal_scale *scale, uint32_t kind, double domain_start,
                          double domain_end, double range_start, double range_end);
uint32_t tidal_scale_project(const tidal_scale *scale, double value, double *out);
uint32_t tidal_scale_invert(const tidal_scale *scale, double position, double *out);
/* Return up to min(capacity, 256) distinct domain values in axis order.
 * One slot gives the start. With two or more, fall back to the endpoints
 * when there are too few useful steps. UINT32_MAX on invalid input.
 * Capacity 0 permits NULL out and returns 0 for a valid scale. */
uint32_t tidal_scale_ticks(const tidal_scale *scale, double *out, uint32_t capacity);
/* Map up to 1048576 values in one call. Project with inverse=0, invert
 * with inverse=1. Out-of-range and nonfinite samples produce NaN gaps.
 * Arrays may be identical or disjoint. NULL arrays require count=0. */
uint32_t tidal_scale_map(const tidal_scale *scale, const double *values,
                         double *out, uint32_t count, uint32_t inverse);

/* Irregular series. xs holds up to 1048576 finite, nondecreasing values.
 * Duplicate times are allowed. NULL input arrays require count=0.
 * Nearest returns the first visible row closest to position in screen
 * space, count on a miss, or UINT32_MAX for malformed data or scale. */
uint32_t tidal_series_nearest(const tidal_scale *x, const double *xs,
                              uint32_t count, double position);
typedef struct tidal_series_point {
    double x, y;
    uint32_t index, move;
} tidal_series_point;
/* Emit first, min, max and last visible sample in each rounded x column
 * once in source order. Nonfinite and out-of-domain ys break the line.
 * move=1 starts a stroke, including at the first point. Other runs within
 * one column may disappear. Return the full point count (<= count), even
 * when only the first capacity points fit. Query with NULL out, capacity=0.
 * Return UINT32_MAX on invalid input. The output must be disjoint from
 * both input arrays. Both scales and both arrays are read-only. */
uint32_t tidal_series_points(const tidal_scale *x, const tidal_scale *y,
                             const double *xs, const double *ys, uint32_t count,
                             tidal_series_point *out, uint32_t capacity);

/* Portable colors. Mode 0 RGB, 1 standard xterm indexed, 2 monochrome.
 * Contrast is a ratio from 1 to 21, or 0 for an unknown or monochrome mode.
 * Ink returns the more legible input foreground. Ties and monochrome use
 * dark. Unknown mode returns TIDAL_RENDER_ERROR. Scale samples 1..256
 * evenly spaced OKLab stops into 1..65536 sRGB colors in one call.
 * Both arrays are host-endian and must be disjoint. The first sample is
 * the first stop. Include both endpoints if size > 1. Returns 1 or 0. */
double tidal_contrast_ratio(uint32_t a, uint32_t b, uint32_t mode);
uint32_t tidal_color_ink(uint32_t bg, uint32_t dark, uint32_t light, uint32_t mode);
uint32_t tidal_color_scale(const uint32_t *stops, uint32_t count, uint32_t *out, uint32_t size);

/* OKLCH uses lightness [0,1], nonnegative chroma and hue in degrees.
 * From RGB writes {l,c,h}, with c=h=0 for gray. Indexed color writes
 * {xterm index 16..255, mapped RGB}. Both return 1 on success or 0
 * without writing if rgb > 0xffffff or out is NULL.
 * To RGB replaces nonfinite inputs with zero, clamps lightness and
 * negative chroma, wraps hue and reduces chroma to fit sRGB. In gamut
 * returns 1 for sRGB colors, 0 otherwise (including nonfinite inputs).
 * Max chroma ends the continuous in-gamut range from neutral. It returns
 * zero unless 0 < l < 1 and treats nonfinite hue as zero degrees. */
uint32_t tidal_oklch_from_rgb(uint32_t rgb, double out[3]);
uint32_t tidal_oklch_to_rgb(double l, double c, double h);
uint32_t tidal_oklch_in_gamut(double l, double c, double h);
double tidal_oklch_max_chroma(double l, double h);
uint32_t tidal_indexed_color(uint32_t rgb, uint32_t out[2]);

/* Plain UTF-8 (up to 1 MiB). Word wrap breaks at ASCII spaces when
 * possible. PROSE adds breaks around East Asian text and keeps common
 * punctuation with its neighbors when possible. GLYPH preserves spaces.
 * CR, LF and CRLF end lines. The
 * final line separator adds no extra row. Height measures at most limit
 * rows, width 0..8192. Text paints from a zero-based wrapped row in the
 * clipped rectangle. Unused cells are untouched. Both calls return the
 * number of rows measured or painted, or TIDAL_RENDER_ERROR. */
/* NONE is supported by editable text areas only. */
enum tidal_wrap { TIDAL_WRAP_WORD = 0, TIDAL_WRAP_GLYPH = 1, TIDAL_WRAP_NONE = 2, TIDAL_WRAP_PROSE = 3 };
uint32_t tidal_wrapped_height(const char *text, uint32_t len, uint32_t width, uint32_t limit, uint32_t wrap);
uint32_t tidal_wrapped_text(tidal_ctx *ctx, const tidal_rect *area, const char *text, uint32_t len,
                            uint32_t first, uint32_t wrap, uint32_t fg, uint32_t bg, uint32_t attrs);

/* Indexed, read-only UTF-8, copied once (up to 1 MiB). One thread at a time.
 * Offsets are zero-based bytes at scalar boundaries. Ranges are [start,end).
 * Text uses the same display glyphs and wrap policy as tidal_wrapped_text.
 * Width 0..8192, with 0 hiding all rows. Create returns NULL on failure.
 * Data is borrowed until destroy, NULL for empty text. Never free or mutate it.
 * In Wasm, recreate memory views after allocation. */
typedef struct tidal_document tidal_document;
typedef struct { uint32_t start, end; } tidal_doc_range;
typedef struct { uint32_t start, end, next; } tidal_doc_row;
typedef struct { uint32_t row, column; } tidal_doc_position;
typedef struct { uint32_t start, end, tag; } tidal_doc_hit;
typedef struct { uint32_t start, end, fg, bg, attrs, tag; } tidal_doc_span;
tidal_document *tidal_document_create(const uint8_t *text, uint32_t len, uint32_t width, uint32_t wrap);
void tidal_document_destroy(tidal_document *doc);
const uint8_t *tidal_document_data(const tidal_document *doc);
/* Return the row count or UINT32_MAX on error. Reflow keeps the previous
 * layout on failure and preserves text, spans and byte offsets on success. */
uint32_t tidal_document_rows(const tidal_document *doc);
uint32_t tidal_document_reflow(tidal_document *doc, uint32_t width, uint32_t wrap);
/* The next three functions return 1 for a result, 0 for a miss or UINT32_MAX
 * for an invalid argument. Only a result changes out.
 * row: displayed bytes [start,end), next is the first byte after any dropped
 * spaces or hard line break. No extra row follows a final line break.
 * locate: map an offset through len inclusive to a wrapped row and cell.
 * Interior offsets map to the glyph start. Dropped bytes and EOF map to the
 * end of the row. Empty text and hidden layouts have no positions.
 * hit: zero-based document coordinates in cells. Either half of a wide
 * glyph yields the same range. No hit on blank space after the text. */
uint32_t tidal_document_row(const tidal_document *doc, uint32_t row, tidal_doc_row *out);
uint32_t tidal_document_locate(const tidal_document *doc, uint32_t offset, tidal_doc_position *out);
uint32_t tidal_document_hit(const tidal_document *doc, uint32_t column, uint32_t row, tidal_doc_hit *out);
/* Copy up to 65,536 sorted, non-overlapping, nonempty style spans.
 * Use zero count to clear. Tags are application data, default 0. The first
 * span touching a display glyph styles the whole glyph and supplies its tag.
 * Selection accepts either direction and returns the ordered range expanded
 * to whole graphemes including CRLF. An empty selection snaps left.
 * Both functions return 1 on success or 0 without changes on failure. */
uint32_t tidal_document_set_spans(tidal_document *doc, const tidal_doc_span *spans, uint32_t count);
uint32_t tidal_document_selection(const tidal_document *doc, uint32_t anchor, uint32_t cursor,
                                  tidal_doc_range *out);
/* Unicode simple-folded literal search from a byte offset, without wrapping.
 * Query is valid UTF-8, at most 512 bytes. Empty query returns no matches.
 * Return the number of non-overlapping ranges written (capacity 0..4096)
 * or UINT32_MAX on error. Resume at the last end. Results retain exact
 * byte boundaries even for parts of a glyph. */
uint32_t tidal_document_find(const tidal_document *doc, const uint8_t *query, uint32_t len,
                             uint32_t from, tidal_doc_range *out, uint32_t capacity);
/* Draw visible rows starting at first. A narrower canvas clips without
 * reflow. Clear the background separately. Optional highlight overrides the
 * style of each glyph touched by its range and never changes action tags.
 * RGB colors, low six attribute bits. Returns the visible row count or
 * UINT32_MAX on error, with no drawing on invalid input. */
uint32_t tidal_document_draw(const tidal_document *doc, tidal_ctx *ctx, const tidal_rect *area,
                             uint32_t first, uint32_t fg, uint32_t bg, uint32_t attrs,
                             const tidal_doc_span *highlight);

enum tidal_axis { TIDAL_COLUMNS = 0, TIDAL_ROWS = 1 };
/* Pure responsive layout, independent of a screen. Start with the minimum
 * of every required track (priority 0), then admit optional tracks whose
 * minima still fit, higher priority first, earlier first on ties. Restore
 * as much uniform gap as fits. Share spare cells by weight, up to each
 * maximum. Weight and minimum default to 1 when zero. A zero maximum
 * means no cap. Equal nonzero minimum and maximum give a fixed track. */
typedef struct tidal_track_spec { uint32_t min_cells, max_cells, weight, priority; } tidal_track_spec;
typedef struct tidal_arrangement { uint32_t fits, shown, gap, spare; } tidal_arrangement;
/* Write count absolute rectangles in input order. Hidden tracks have a
 * zero rectangle and no gaps. gap is the actual uniform gap and spare is
 * unused trailing space. Empty bounds, insufficient room for required
 * minima or no visible tracks give fits=0 and zero rectangles, still a
 * successful layout. Count 1..64, bounds end at or before 8192, gap and
 * sizes 0..8192, weight 0..65535, priority 0..255. Returns 1 on success
 * or 0 without writing on NULL or invalid input. No allocation. */
uint32_t tidal_arrange(const tidal_rect *bounds, uint32_t axis, uint32_t gap, const tidal_track_spec *tracks,
                       uint32_t count, tidal_rect *rects, tidal_arrangement *out);

/* Wrap measured controls in order. Skip zero dimensions. Each line takes
 * its tallest item's height. Align the line left, center (round down) or
 * right with TIDAL_LEFT/CENTER/RIGHT and top-align its items. An overwide
 * item takes a line by itself. Keep gap between items, shrink the uniform
 * row_gap before clipping. Use gap=1, row_gap=0 for standard spacing. */
typedef struct tidal_flow_item { uint32_t width, height; } tidal_flow_item;
typedef struct tidal_flow_result { uint32_t height, lines, shown, row_gap; } tidal_flow_result;
/* Write count absolute clipped rectangles in input order, zero for hidden
 * items. Report occupied height including gaps, visible lines and items
 * (including partial ones), and actual row_gap (0 for fewer than 2 lines).
 * Count 1..64, bounds end at or before 8192, sizes and gaps 0..8192.
 * Returns 1 on success or 0 without writing on NULL or invalid input. */
uint32_t tidal_flow(const tidal_rect *bounds, uint32_t gap, uint32_t row_gap, uint32_t alignment,
                    const tidal_flow_item *items, uint32_t count, tidal_rect *rects, tidal_flow_result *out);

/* Resizable pair of panes. Zero-initialize once per divider. No allocation.
 * position is the preferred first share in basis points (1..9999), or 0
 * for initial_percent. Save and restore this value only, in a fresh zeroed
 * state. Treat dragging (0/1) as read-only and leave reserved untouched.
 * Layout writes three disjoint absolute rectangles in first, divider, second
 * order. Both endpoints of area must fit the 8192 by 8192 coordinate space.
 * Both minima are 1..8192. initial_percent is 1..99. If both panes and a
 * one-cell divider cannot fit, narrow selects the only visible pane.
 * A change of area or options cancels a drag. Use an empty area to hide.
 * Returns 1 on success, 0 on invalid arguments. Input, state and output
 * must not overlap. No pointer is retained. */
enum tidal_narrow_pane { TIDAL_KEEP_FIRST = 0, TIDAL_KEEP_SECOND = 1 };
typedef struct tidal_split { uint32_t position, dragging, reserved[10]; } tidal_split;
uint32_t tidal_split_layout(tidal_split *split, const tidal_rect *area, uint32_t axis,
                            uint32_t min_first, uint32_t min_second, uint32_t initial_percent,
                            uint32_t narrow, tidal_rect out[3]);
/* Use the six little-endian parser words. Returns 1 if consumed (redraw),
 * 0 if ignored and UINT32_MAX on invalid arguments. focused=1 enables keys
 * along the axis, Shift to step by five, Home/End for limits, Enter to reset.
 * Forward the left drag and release outside the divider too. Esc cancels.
 * Middle press resets. Focus loss and paste begin cancel without consuming. */
uint32_t tidal_split_event(tidal_split *split, const uint32_t event[6], uint32_t focused);

typedef struct tidal_theme { uint32_t bg, fg, muted, edge, accent, selected; } tidal_theme;
/* Initializers for a local or static tidal_theme. The last color is the
 * surface for buttons, selections and inline code. */
#define TIDAL_THEME_DEFAULT {0x0b0e18, 0xf2f1fc, 0x959fbc, 0x303a55, 0x69e1e5, 0x24223d}
#define TIDAL_THEME_DUSK {0x101321, 0xe5e8f4, 0x9da8ca, 0x343e59, 0xffc18f, 0x252c45}
#define TIDAL_THEME_HIGH_CONTRAST_DARK {0x000000, 0xffffff, 0xbcd6ed, 0x626e79, 0x7cfff6, 0x101528}
#define TIDAL_THEME_HIGH_CONTRAST_LIGHT {0xffffff, 0x081420, 0x30184a, 0x72798a, 0x001756, 0xe5f0ff}
/* Derive once per theme change. Keep bg and tune fg and accent if needed
 * in RGB and standard xterm indexed modes. Text on bg and selected needs
 * 4.5:1 and progress fill on edge needs 3:1. With high_contrast = 1 text
 * needs 7:1 and edge against bg needs 3:1. Returns 1 on success, 0 with
 * out unchanged for non-RGB colors, invalid flags (use 0 or 1), NULL or
 * when the palette cannot meet those ratios. */
uint32_t tidal_theme_from_colors(uint32_t bg, uint32_t fg, uint32_t accent,
                                 uint32_t high_contrast, tidal_theme *out);
enum tidal_alignment { TIDAL_LEFT = 0, TIDAL_CENTER = 1, TIDAL_RIGHT = 2 };

/* Optional ABI 1 design helpers. Presets return ordinary editable themes.
 * Combine state bits freely. Disabled wins, then pressed, then focused.
 * Styles are complete values, including terminal attributes for mono.
 * A NULL theme selects the default. Returns 1 on success, 0 on invalid
 * arguments with the output untouched. */
typedef struct tidal_style { uint32_t fg, bg, attrs; } tidal_style;
/* As tidal_excerpt, painting on the first clipped row without padding.
 * An empty view uses a zero-cell limit. Styles require RGB colors and
 * valid attribute bits. All pointers required. Returns 1 on success or
 * 0 without drawing or writing out for any invalid input. */
uint32_t tidal_draw_excerpt(tidal_ctx *ctx, const tidal_rect *area, const uint8_t *text,
                            uint32_t len, uint32_t start, uint32_t end, const tidal_style *normal,
                            const tidal_style *highlight, tidal_excerpt_result *out);
enum tidal_preset {
    TIDAL_PRESET_DEFAULT, TIDAL_PRESET_DUSK, TIDAL_PRESET_HIGH_CONTRAST_DARK,
    TIDAL_PRESET_HIGH_CONTRAST_LIGHT, TIDAL_PRESET_PAPER, TIDAL_PRESET_HARBOR
};
enum tidal_role {
    TIDAL_ROLE_TEXT, TIDAL_ROLE_MUTED, TIDAL_ROLE_ACCENT, TIDAL_ROLE_BORDER,
    TIDAL_ROLE_SURFACE, TIDAL_ROLE_CONTROL, TIDAL_ROLE_KEYCAP,
    TIDAL_ROLE_SELECTION, TIDAL_ROLE_PROGRESS
};
enum tidal_state {
    TIDAL_STATE_HOVERED = 1, TIDAL_STATE_SELECTED = 2, TIDAL_STATE_FOCUSED = 4,
    TIDAL_STATE_PRESSED = 8, TIDAL_STATE_DISABLED = 16
};
uint32_t tidal_theme_preset(uint32_t preset, tidal_theme *out);
uint32_t tidal_design_style(const tidal_theme *theme, uint32_t role, uint32_t state,
                            tidal_style *out);

/* Optional ABI 1 design system and master/detail painters. A NULL system
 * or a zeroed tidal_system uses Harbor, regular spacing and no patches.
 * All pointers are borrowed only during the call. No heap or global state.
 * Use a separate output. Return 1 on success or 0 on invalid arguments
 * with no drawing and no change to outputs. */
enum tidal_part {
    TIDAL_PART_BODY, TIDAL_PART_TITLE, TIDAL_PART_SECONDARY, TIDAL_PART_ACCENT,
    TIDAL_PART_RULE, TIDAL_PART_ROW, TIDAL_PART_MARKER, TIDAL_PART_LINE_NUMBER,
    TIDAL_PART_MATCH, TIDAL_PART_SUCCESS, TIDAL_PART_WARNING, TIDAL_PART_DANGER,
    TIDAL_PART_FIELD, TIDAL_PART_BUTTON, TIDAL_PART_TAB, TIDAL_PART_HEADER,
    TIDAL_PART_FOOTER
};
enum tidal_density { TIDAL_REGULAR, TIDAL_COMPACT, TIDAL_SPACIOUS };
enum tidal_system_flags {
    TIDAL_USE_THEME = 1, TIDAL_USE_INSET = 2, TIDAL_USE_GAP = 4
};
/* At most one patch per part. fg/bg are RGB or TIDAL_KEEP_COLOR.
 * Blend colors with opacity 0..255, remove attributes, then add. */
typedef struct tidal_part_patch {
    uint32_t part, fg, bg, opacity, add, remove;
} tidal_part_patch;
#define TIDAL_PATCH_INIT(part) { (part), TIDAL_KEEP_COLOR, TIDAL_KEEP_COLOR, 255, 0, 0 }
typedef struct tidal_system {
    uint32_t density, flags;
    tidal_theme theme;
    uint32_t inset_cells, gap_cells;
    const tidal_part_patch *styles;
    uint32_t count;
} tidal_system;
uint32_t tidal_system_style(const tidal_system *system, uint32_t part, uint32_t state,
                            tidal_style *out);
/* out = {inset on each side, gap between panes}, clamped to fit width.
 * Width, inset_cells and gap_cells are in the range 0..8192. */
uint32_t tidal_system_spacing(const tidal_system *system, uint32_t width, uint32_t out[2]);

/* Pure layout. Coordinates are absolute cells, within 0..8192 including
 * the exclusive ends. NULL options use TIDAL_WORKSPACE_INIT. Below the
 * breakpoint or without enough room for two panes, detail_only (0/1)
 * chooses which pane fills the area. Check has_detail before using detail.
 * minimum and maximum are in 1..8192, percent in 0..100. */
typedef struct tidal_workspace_options {
    uint32_t breakpoint, minimum, maximum, percent, detail_only;
} tidal_workspace_options;
#define TIDAL_WORKSPACE_INIT { 80, 30, 52, 40, 0 }
typedef struct tidal_workspace {
    tidal_rect list, detail;
    uint32_t has_detail;
} tidal_workspace;
uint32_t tidal_workspace_split(const tidal_rect *area, const tidal_system *system,
                               const tidal_workspace_options *options, tidal_workspace *out);

/* Clipped painters. Supply single-line UTF-8, up to 1 MiB combined per
 * call. A NULL string requires length 0. Rectangles are absolute.
 * A panel clears the area, draws its title and returns the inner bounds. */
uint32_t tidal_workspace_panel(tidal_ctx *ctx, const tidal_rect *area,
                               const tidal_system *system, const char *title,
                               uint32_t title_len, tidal_rect *inside);
/* First line only. inset = UINT32_MAX inherits the system's inset. */
typedef struct tidal_heading {
    const char *title;
    uint32_t title_len;
    const char *context;
    uint32_t context_len;
    const char *meta;
    uint32_t meta_len, inset;
} tidal_heading;
uint32_t tidal_workspace_heading(tidal_ctx *ctx, const tidal_rect *area,
                                 const tidal_system *system, const tidal_heading *heading);

/* Keep status phrases whole on the first line. NULL ctx measures.
 * Supply count entries in out, in source order. count is 0..64,
 * both arrays may be NULL for 0. Bounds enclose the visible text only,
 * all zero when hidden. No extra inset. No key or pointer semantics.
 * text must contain a visible glyph. short_text is optional. Omit it
 * with short_len 0. Use single-line UTF-8 without C0, DEL, C1 controls or U+2028/U+2029,
 * at most 1 MiB combined. part is a tidal_part, priority 0..255 (higher
 * first), trailing 0/1. reserve_cells is optional, 0..8192.
 * Keep source order on each edge. Try shorter forms first, expand by
 * priority, then honor reservations together if enough space remains.
 * Returns 1 on success, 0 on invalid input without modifying the frame
 * or output. */
enum tidal_status_form { TIDAL_STATUS_HIDDEN, TIDAL_STATUS_FULL, TIDAL_STATUS_SHORT };
typedef struct tidal_status_fact {
    const char *text;
    uint32_t text_len;
    const char *short_text;
    uint32_t short_len, part, priority, trailing, reserve_cells;
} tidal_status_fact;
typedef struct tidal_status_slot {
    tidal_rect bounds;
    uint32_t form;
} tidal_status_slot;
uint32_t tidal_workspace_status(tidal_ctx *ctx, const tidal_rect *area,
                                const tidal_system *system, const tidal_status_fact *facts,
                                uint32_t count, tidal_status_slot *out);

/* First line only. Pass NULL ctx to measure without drawing. minimum
 * (normally 12) is the space to preserve for the label before showing
 * metadata. strong is 0/1. state combines tidal_state bits. match_start
 * and match_end are a half-open UTF-8 byte range in label or both zero.
 * label_cells counts the complete label. An omitted meta has zero width. */
typedef struct tidal_row {
    const char *label;
    uint32_t label_len;
    const char *meta;
    uint32_t meta_len, state, strong, minimum, match_start, match_end;
} tidal_row;
typedef struct tidal_row_layout {
    tidal_rect label, meta;
    uint32_t label_cells, clipped;
} tidal_row_layout;
uint32_t tidal_workspace_row(tidal_ctx *ctx, const tidal_rect *area,
                             const tidal_system *system, const tidal_row *row,
                             tidal_row_layout *out);

/* One row of atomic shortcut hints. Strings are borrowed UTF-8 with byte
 * lengths. A NULL compact pointer requires the full label. Pass "" with
 * zero length to allow the key alone. Higher priorities (0..255) fit first.
 * Earlier entries win ties. Visible entries stay in declaration order. */
#define TIDAL_MAX_HINTS 64
typedef struct tidal_hint {
    const char *key;
    uint32_t key_len;
    const char *label;
    uint32_t label_len;
    const char *compact;
    uint32_t compact_len, priority;
} tidal_hint;
typedef struct tidal_hint_style {
    uint32_t gap, alignment, pressed;
    uint32_t key_fg, key_bg, key_attrs, label_fg, label_bg, label_attrs;
} tidal_hint_style;
typedef struct tidal_hint_span { uint32_t x, width, compact; } tidal_hint_span;
/* Replace only the first row of area. NULL ctx measures without drawing
 * (area->w <= 8192). NULL style selects the default theme and gap of 2.
 * Preferred gap shrinks to one. Use TIDAL_LEFT/CENTER/RIGHT. pressed is
 * index + 1, or zero for none. If provided, out receives count spans in
 * original order. x is relative to area. Hidden entries have zero width.
 * At most 64 items and 1 MiB total text. Inputs and output must be disjoint.
 * Returns visible count, or UINT32_MAX without changes on invalid input. */
uint32_t tidal_hints(tidal_ctx *ctx, const tidal_rect *area, const tidal_hint *items,
                     uint32_t count, const tidal_hint_style *style, tidal_hint_span *out);

/* A responsive shortcut bar. Zero-initialize options, then set just the
 * fields you need. NULL options and theme use defaults. Wrap (0 or 1)
 * uses available rows. A floating frame needs 3 rows, a toolbar needs 2.
 * Without room they fall back to keycaps. See out->variant for the result.
 * A gap of 0 requests 2 cells. Padding applies to each side of the item.
 * Keycaps also pad the key before a label. Encode as cells + 1
 * (0 for automatic). Both shrink to fit. A NULL separator
 * selects the variant default. An empty string explicitly suppresses it.
 * Only styles selected by overrides are read. Index fields use index + 1
 * or 0 for none. disabled_lo bit 0 is item 0, disabled_hi bit 0 is item 32.
 * primary accents a key and label without selecting it. Explicit key
 * and label colors keep their ink and gain bold weight. trailing starts
 * a right-aligned group and keeps earlier items left-aligned, overriding
 * alignment. Both use index + 1. State never changes geometry.
 * reserve holds preferred content widths before padding for up to count
 * items in input order (0..8192 cells, omitted or zero for natural width).
 * Spare space after a short caption is inert. If the widths do not fit
 * together with the chosen labels, all items use their natural widths. */
enum tidal_hint_variant {
    TIDAL_HINT_MINIMAL, TIDAL_HINT_KEYCAPS, TIDAL_HINT_SEGMENTED,
    TIDAL_HINT_FLOATING, TIDAL_HINT_TOOLBAR
};
enum tidal_hint_override {
    TIDAL_HINT_KEY = 1, TIDAL_HINT_LABEL = 2, TIDAL_HINT_SURFACE = 4, TIDAL_HINT_DIVIDER = 8,
    /* Preserve at least gap cells (default 2) between items on one line.
     * Shorten labels, wrap or omit actions to fit. Otherwise the gap can
     * shrink to one cell. Combine with the style flags in overrides. */
    TIDAL_HINT_KEEP_GAP = 16
};
typedef struct tidal_hint_bar_options {
    uint32_t variant, alignment, gap, padding, wrap;
    uint32_t hovered, selected, focused, pressed, disabled_lo, disabled_hi;
    uint32_t overrides;
    tidal_style key, label, surface, divider;
    uint32_t primary, trailing;
    const char *separator;
    uint32_t separator_len;
    const uint32_t *reserve;
    uint32_t reserve_len;
} tidal_hint_bar_options;
typedef struct tidal_hint_placement {
    tidal_rect bounds, cap, key, label, separator;
    uint32_t compact, disabled;
} tidal_hint_placement;
typedef struct tidal_hint_bar_layout {
    tidal_rect frame;
    uint32_t variant, gap, padding;
    uint32_t background; /* Resolved 0xRRGGBB underlay for tidal_overlay_rgb. */
} tidal_hint_bar_layout;
/* Measure with NULL ctx (width and height <= 8192) or paint in the clipped
 * area. Clears the entire width of the first frame.h rows only. All output
 * rectangles are LOCAL to area. frame includes the floating border. slots
 * receives count placements in input order. bounds is the hit area unless
 * disabled. Hidden entries have zero bounds. cap includes key padding,
 * key and label hold just the text, separator precedes this item. Either
 * output may be NULL. Up to 64 items and 1 MiB total UTF-8 including the
 * separator. Gap and decoded padding <= 8192. Inputs and outputs must be
 * disjoint. No allocation. Returns the visible count, or UINT32_MAX
 * without writing on invalid input. */
uint32_t tidal_hint_bar(tidal_ctx *ctx, const tidal_rect *area, const tidal_hint *items,
                        uint32_t count, const tidal_hint_bar_options *options,
                        const tidal_theme *theme, tidal_hint_placement *slots,
                        tidal_hint_bar_layout *out);

/* Show the full captions of the same shortcuts, including those that did
 * not fit a hint bar. Keys are display text, never parsed as bindings.
 * Position is zero-based. A line offset is used only when one action is
 * taller than the viewport. Keep the position to follow a key on resize.
 * Use the returned positions for arrows, Page Up/Down, Home ({0,0}) and
 * End. Clamp the start to the last page, filling it with whole actions.
 * Movement stops at either edge. A zero height or width returns an empty
 * range and zero positions. Measure at positive width for total_rows. */
typedef struct tidal_guide_position { uint32_t item, line; } tidal_guide_position;
typedef struct tidal_hint_guide_options {
    tidal_guide_position first;
    uint32_t gap, min_label; /* Zero selects 2 cells and 12 cells. */
    uint32_t disabled_lo, disabled_hi; /* Bits outside count must be zero. */
} tidal_hint_guide_options;
typedef struct tidal_hint_guide_layout {
    tidal_guide_position first, previous, next, page_up, page_down, last;
    uint32_t end, count; /* Visible items [first.item, end), input count. */
    uint32_t rows, total_rows; /* Visible rows, full height at this width. */
    uint32_t label_x; /* Aligned captions. Longer keys stack. Zero stacks all. */
} tidal_hint_guide_layout;
/* NULL ctx measures a width and height up to 8192, otherwise clears and
 * paints the clipped area. NULL system and options choose defaults. The
 * system styles title and body control key and caption ink. Only keys
 * receive the disabled state. Up to 64 hints
 * and 1 MiB of valid UTF-8 including unused compact labels. Gap and min_label
 * are at most 8192. Supply disjoint buffers and a non-NULL out. No allocation.
 * Returns 1 on success, 0 without writes on invalid input. */
uint32_t tidal_hint_guide(tidal_ctx *ctx, const tidal_rect *area, const tidal_system *system,
                          const tidal_hint *items, uint32_t count,
                          const tidal_hint_guide_options *options, tidal_hint_guide_layout *out);

/* Label, status and one line of supporting text around a single-row control.
 * Measure with ctx=NULL and set area->w and area->h to the available cells
 * (0..8192). With a live ctx, clip to the screen and draw the surroundings.
 * Draw your control into tidal_subrect(*area, out->input). All four output
 * rectangles are LOCAL to area. Empty parts have zero width. Height is the
 * number of rows wanted at this width, even when area->h is smaller or 0.
 * The control keeps its own text cursor. A null theme or options uses defaults.
 * Combined label and message at most 1 MiB UTF-8, disjoint from out. Returns
 * 1 on success or 0 without touching output or screen on invalid arguments. */
enum tidal_form_status {
    TIDAL_FORM_NORMAL = 0, TIDAL_FORM_PENDING, TIDAL_FORM_VALID, TIDAL_FORM_INVALID
};
typedef struct tidal_form_options {
    uint32_t label_width;     /* Minimum label column for aligned inputs. */
    uint32_t min_input;       /* Stack below this width. 0 selects 12. */
    uint32_t status;          /* normal, ~ pending, + valid or ! invalid */
    uint32_t reserve_message; /* 1 keeps geometry stable as status changes. */
} tidal_form_options;
typedef struct tidal_form_layout {
    tidal_rect label, input, message, marker;
    uint32_t height, stacked, label_clipped, message_clipped;
} tidal_form_layout;
uint32_t tidal_form_row(tidal_ctx *ctx, const tidal_rect *area, const uint8_t *label, uint32_t label_len,
                        const uint8_t *message, uint32_t message_len, const tidal_form_options *options,
                        const tidal_theme *theme, tidal_form_layout *out);

/* Virtual data grid, native and WebAssembly. The host owns all records,
 * source IDs and sort order. The controller copies 1..256 widths in cells
 * (each 1..8192, excluding separators). The first frozen columns stay on
 * the left when space permits. Coordinates and indices start at zero.
 * Structures use host-endian words. Call on one thread at a time. */
typedef struct tidal_grid tidal_grid;
enum tidal_grid_order { TIDAL_GRID_UNSORTED = 0, TIDAL_GRID_ASCENDING, TIDAL_GRID_DESCENDING };
enum tidal_grid_result {
    TIDAL_GRID_IGNORED = 0, TIDAL_GRID_HANDLED, TIDAL_GRID_CHANGED,
    TIDAL_GRID_ACTIVATE, TIDAL_GRID_SORT, TIDAL_GRID_RESIZED
};
typedef struct tidal_grid_state {
    uint32_t rows, columns, frozen;
    uint32_t row, column;
    uint32_t row_start, row_end, column_start, column_end;
    uint32_t sort_column, order, dragging;
} tidal_grid_state;
typedef struct tidal_grid_effect { uint32_t row, column, value; } tidal_grid_effect;
typedef struct tidal_grid_span {
    uint32_t column, x, width, separator;
} tidal_grid_span;
typedef struct tidal_grid_frame {
    uint32_t ticket, first, end, count, frozen;
    tidal_rect header, body, track, thumb;
} tidal_grid_frame;

tidal_grid *tidal_grid_create(uint32_t rows, const uint32_t *widths, uint32_t columns,
                              uint32_t frozen);
void tidal_grid_destroy(tidal_grid *grid);
/* Mutators and get_state return 1 for success, 0 for bad arguments. Call
 * set_rows after replacing records, even when the count stays the same.
 * Select with extend=1 to preserve the previous anchor. The returned
 * selection is a half-open rectangle. When rows=0 there is no selection.
 * Set the sort marker only after applying the sort. Unsorted ignores column.
 * Width returns the configured width, or 0 for an invalid column. */
uint32_t tidal_grid_set_rows(tidal_grid *grid, uint32_t rows);
/* Add to the row count only if the old records remain at the same indices.
 * Preserves selection and drags. Redraw to expose new records. Existing
 * pointer hits use the last painted geometry. Adding zero is a no-op.
 * Returns 0 without changes if the total would exceed UINT32_MAX. */
uint32_t tidal_grid_append_rows(tidal_grid *grid, uint32_t additional);
/* After routing, cancel a drag if the grid lost capture. Returns 1 when
 * a drag was rolled back (redraw), 0 for no drag or a null grid. */
uint32_t tidal_grid_cancel_drag(tidal_grid *grid);
uint32_t tidal_grid_freeze(tidal_grid *grid, uint32_t frozen);
uint32_t tidal_grid_select(tidal_grid *grid, uint32_t row, uint32_t column, uint32_t extend);
uint32_t tidal_grid_set_sort(tidal_grid *grid, uint32_t column, uint32_t order);
uint32_t tidal_grid_set_width(tidal_grid *grid, uint32_t column, uint32_t width);
uint32_t tidal_grid_width(const tidal_grid *grid, uint32_t column);
uint32_t tidal_grid_get_state(const tidal_grid *grid, tidal_grid_state *out);
/* Absolute bounds of the current cell in the last committed layout, including
 * frozen columns. Returns 1 with a nonempty rect. Returns 0 without writing
 * when off-screen, unpainted, invalidated, pending, or given a NULL argument.
 * Begin a new layout after a resize. This does not inspect terminal output. */
uint32_t tidal_grid_cursor_bounds(const tidal_grid *grid, tidal_rect *out);
/* The six input words are little endian. Returns a tidal_grid_result or
 * UINT32_MAX on invalid input. ACTIVATE gives row and column. SORT gives
 * column and desired order in value. RESIZED gives column and width in
 * value. CHANGED requests a repaint. HANDLED consumes an event at a limit.
 * After a layout begins, Enter waits for a visible commit. Replacing painted
 * rows requires a repaint or an explicit keyboard move. For an action that
 * requires a visible cell, also check tidal_grid_cursor_bounds. */
uint32_t tidal_grid_event(tidal_grid *grid, const uint32_t words[6], tidal_grid_effect *out);
/* Begin computes absolute clipped rectangles, [first,end) body rows, count
 * visible spans and the effective number frozen. Zero-sized areas are
 * hidden. Pass capacity >= configured columns. A missing separator is
 * UINT32_MAX. Pass NULL ctx only for geometry in an 8192x8192 cell space.
 * Begin invalidates pointer targets. To publish them call paint, or draw
 * custom content and call commit. An abandoned frame never accepts clicks.
 * A ticket belongs to this grid and its ctx, expires on mutation or another
 * begin, and can be committed only once. A NULL ctx lets paint supply the
 * first target. Resizing to a different size or destroying the bound ctx
 * retires tickets, clicks and activation until a fresh frame commits.
 * All three calls return 1 for success. */
uint32_t tidal_grid_begin(tidal_grid *grid, tidal_ctx *ctx, const tidal_rect *area,
                          tidal_grid_frame *frame, tidal_grid_span *spans, uint32_t capacity);
uint32_t tidal_grid_commit(tidal_grid *grid, uint32_t ticket);
/* Paint and commit. Pack visible labels only, row-major, header first if
 * header.h=1. count=(header.h+end-first)*frame.count. Pass count+1 byte
 * offsets from zero through length. Labels are plain text, up to 16 MiB
 * total. Pass one alignment per configured column or NULL for left.
 * All buffers are borrowed for this call. Paint validates the entire batch
 * before changing the screen. Failed paint does not commit. */
uint32_t tidal_grid_paint(tidal_grid *grid, tidal_ctx *ctx, uint32_t ticket,
                          const uint8_t *data, uint32_t length,
                          const uint32_t *offsets, uint32_t count,
                          const uint32_t *alignments, uint32_t focused,
                          const tidal_theme *theme);

/* Plain multiline UTF-8. max_bytes is 1..1048576. Tab, LF and CRLF are
 * accepted. The editor owns a copy. Create and set start at the end of
 * the value with empty history. Insert replaces the current selection.
 * Set, insert, state and draw return 1 on success, 0 on failure. Text
 * returns the required byte count and copies only if it fits. Both text
 * and event return UINT32_MAX on API errors. Events use parser_step's
 * six little-endian words. State returns five host-endian words, in order:
 * zero-based cursor row, cell column, line count, selection start and end
 * byte offsets (half-open). Route a whole paste to the focused editor.
 * A lost focus or unfocused draw cancels an unfinished paste. Access
 * each handle from one thread at a time, and destroy it once. */
typedef struct tidal_textarea tidal_textarea;
enum tidal_edit_event { TIDAL_EDIT_IGNORED = 0, TIDAL_EDIT_MOVED, TIDAL_EDIT_EDITED, TIDAL_EDIT_REJECTED };
enum tidal_submission_state {
    TIDAL_SUBMIT_READY = 1,
    TIDAL_SUBMIT_PENDING_PASTE = 2,
    TIDAL_SUBMIT_REJECTED = 3
};
tidal_textarea *tidal_textarea_create(const uint8_t *text, uint32_t length, uint32_t max_bytes);
void tidal_textarea_destroy(tidal_textarea *editor);
uint32_t tidal_textarea_set(tidal_textarea *editor, const uint8_t *text, uint32_t length);
/* Soft wrapping preserves every byte, including indentation and trailing
 * spaces. NONE (default) scrolls horizontally. GLYPH breaks at grapheme
 * boundaries. WORD prefers breaks after ASCII spaces and tabs. PROSE
 * also handles East Asian text as in tidal_wrapped_text. Up/Down
 * and Page keys use visual rows after drawing. Positions reported by
 * state and accepted by move remain logical. Redraw before mouse input.
 * Set returns 1 on success, 0 on invalid input or allocation failure.
 * Wrap survives a text reset. The getter returns UINT32_MAX on error. */
uint32_t tidal_textarea_set_wrap(tidal_textarea *editor, uint32_t wrap);
uint32_t tidal_textarea_wrap(const tidal_textarea *editor);
/* Required rows including the insertion point, capped at max_rows.
 * Pass UINT32_MAX for no cap. Zero width or cap yields zero rows.
 * Does not move the viewport. NULL or width >8192 yields UINT32_MAX. */
uint32_t tidal_textarea_height(tidal_textarea *editor, uint32_t width, uint32_t max_rows);
uint32_t tidal_textarea_insert(tidal_textarea *editor, const uint8_t *text, uint32_t length);
/* Recheck on submit, even before another frame. State returns a
 * tidal_submission_state value or 0 for NULL. Rejected input or a cancelled
 * paste blocks submission until a successful edit, set, or explicit Keep.
 * Moving the cursor and marking a revision saved do not clear a rejection.
 * Check programmatic set/insert failures separately. */
uint32_t tidal_textarea_submission_state(const tidal_textarea *editor);
/* Like tidal_textarea_text, but returns UINT32_MAX without writing while
 * blocked or for a NULL editor. An empty draft returns 0 when ready. */
uint32_t tidal_textarea_submission(const tidal_textarea *editor, uint8_t *out, uint32_t capacity);
/* Return 1 only when clearing a rejection. Leaves an active paste alone.
 * Does not save the draft, change the revision or affect undo history. */
uint32_t tidal_textarea_acknowledge_rejection(tidal_textarea *editor);
/* Revisions belong to one live editor. Read the token and text together
 * on the owning thread. Undo/redo restore the original token. After a
 * successful write, pass that snapshot's token to mark_saved, even if
 * editing continued. Serialize writes in the host. Set starts a new clean
 * document and invalidates every earlier token. Revision returns 0 on
 * error, modified returns 0/1 or UINT32_MAX, and mark_saved returns 1 on
 * success or 0 for an invalid token or editor. No I/O or text copy. */
uint64_t tidal_textarea_revision(const tidal_textarea *editor);
uint32_t tidal_textarea_modified(const tidal_textarea *editor);
uint32_t tidal_textarea_mark_saved(tidal_textarea *editor, uint64_t revision);
/* Find the next exact UTF-8 match after the selection, wrapping once.
 * BACKWARD starts before the selection and puts the caret on the left.
 * IGNORE_CASE uses Unicode simple case folding. NO_WRAP stops at the edge.
 * Query length is 0..512 bytes. Return 1 to select whole graphemes
 * (including CRLF) and cancel pending paste/drag. A miss or empty query
 * returns 0, invalid input UINT32_MAX. Both leave the editor unchanged. */
enum tidal_search_option {
    TIDAL_SEARCH_BACKWARD = 1, TIDAL_SEARCH_IGNORE_CASE = 2,
    TIDAL_SEARCH_NO_WRAP = 4
};
uint32_t tidal_textarea_find(tidal_textarea *editor, const uint8_t *query, uint32_t length, uint32_t options);
/* Select a half-open range by UTF-8 byte offsets, in either direction.
 * The cursor follows the second offset. Nonempty ranges expand to whole
 * graphemes including CRLF. Equal offsets place the caret on the left
 * boundary. Return 0 without changes for offsets beyond the text or inside
 * a UTF-8 scalar. Move_to takes a zero-based row and cell column, clamped
 * to the document. Set extend=1 to keep the anchor or 0 to clear it.
 * Both return 1 on success and cancel any drag or unfinished paste.
 * Selected uses the same buffer convention as text. */
uint32_t tidal_textarea_select(tidal_textarea *editor, uint32_t anchor, uint32_t cursor);
uint32_t tidal_textarea_move_to(tidal_textarea *editor, uint32_t row, uint32_t column, uint32_t extend);
uint32_t tidal_textarea_selected(const tidal_textarea *editor, uint8_t *out, uint32_t capacity);
/* Submit one complete paste. Bare CR becomes LF. Pass truncated=1 to
 * discard the entire input without reading text. Returns tidal_edit_event
 * or UINT32_MAX on API errors. Do not also send the same paste as events. */
uint32_t tidal_textarea_paste(tidal_textarea *editor, const uint8_t *text,
                              uint32_t length, uint32_t truncated);
uint32_t tidal_textarea_text(const tidal_textarea *editor, uint8_t *out, uint32_t capacity);
uint32_t tidal_textarea_state(const tidal_textarea *editor, uint32_t out[5]);
uint32_t tidal_textarea_event(tidal_textarea *editor, const uint32_t words[6]);
/* Abandon only an unfinished paste, for example when removing a field
 * during an input batch. Preserves text, revision, history and selection.
 * A paste byte or end without an active paste returns TIDAL_EDIT_REJECTED.
 * A complete empty paste (begin followed by end) is TIDAL_EDIT_IGNORED. */
void tidal_textarea_cancel_paste(tidal_textarea *editor);
uint32_t tidal_textarea_draw(tidal_textarea *editor, tidal_ctx *ctx, const tidal_rect *area,
                             uint32_t focused, const tidal_theme *theme);

/* Use a shared palette and apply the field patch over the rendered editor.
 * A NULL system selects Harbor. Only TIDAL_STATE_FOCUSED and
 * TIDAL_STATE_DISABLED are accepted. Disabled takes priority and draws
 * unfocused, including cancellation of a partial paste. The host routes
 * input. Absolute area ends must be <= 8192. The canvas clips the area.
 * Returns 1 on success or 0 on invalid input without painting. */
uint32_t tidal_textarea_draw_styled(tidal_textarea *editor, tidal_ctx *ctx, const tidal_rect *area,
                                    const tidal_system *system, uint32_t state);

/* Uniformly timed samples, with non-finite values marking gaps. Zero-based
 * half-open sample ranges [first,end). Only draw borrows the samples and
 * only until it returns. All coordinates are absolute, including dot
 * coordinates (2 by 4 per cell). Numeric records below use host byte order. */
typedef struct tidal_sample_range { uint32_t first, end; } tidal_sample_range;
typedef struct tidal_trace_plot {
    tidal_rect area;
    uint32_t count, has_extent;
    float min, max;
} tidal_trace_plot;
typedef struct tidal_trace_options {
    uint32_t fg, bg, attrs, selected_fg, selected_bg, selected_attrs;
    uint32_t first, end, has_extent;
    float min, max;
} tidal_trace_options;
/* Zero initialize. Read the current selection (including preview), moving
 * endpoint and drag flag. first == end means no selection. Leave reserved
 * fields and the rest of this structure unchanged between calls. */
typedef struct tidal_brush {
    uint32_t first, end, cursor, dragging;
    uint32_t reserved[12];
} tidal_brush;
enum tidal_brush_result {
    TIDAL_BRUSH_IGNORED = 0, TIDAL_BRUSH_PREVIEW,
    TIDAL_BRUSH_CHANGED, TIDAL_BRUSH_CANCELLED
};
/* Replace the clipped canvas with a Braille trace. Up to 1,048,576 float
 * samples. NULL values only for count=0. NULL options select the default
 * styles, automatic extent and no highlight. Otherwise set has_extent=1
 * for finite min <= max. Equal bounds center the line. Require first <= end
 * even with a brush. Ordered ranges clip to the source. Automatic extent is
 * absent if no finite values are present. Optional brush replaces the
 * options' highlight with its selection and syncs to the visible area.
 * Returns 1 on success, 0 on invalid input without modifying any outputs. */
uint32_t tidal_trace_draw(tidal_ctx *ctx, const tidal_rect *area, const float *values,
                           uint32_t count, const tidal_trace_options *options,
                           tidal_brush *brush, tidal_trace_plot *out);
/* Geometry from a successful draw. Coordinates are cells when dots=0 or
 * Braille dots when dots=1. band covers all columns intersecting [first,end).
 * dot projects one finite, in-range sample value (x,y). value returns the
 * value at the center of the given row. All four return 1 on success, 0 on
 * a miss or invalid input without modifying the destination. */
uint32_t tidal_trace_hit(const tidal_trace_plot *plot, uint32_t x, uint32_t y, uint32_t dots,
                          tidal_sample_range *out);
uint32_t tidal_trace_band(const tidal_trace_plot *plot, uint32_t first, uint32_t end, tidal_rect *out);
uint32_t tidal_trace_dot(const tidal_trace_plot *plot, uint32_t index, float value, uint32_t out[2]);
uint32_t tidal_trace_value(const tidal_trace_plot *plot, uint32_t y, uint32_t dots, float *out);
/* Sync manually for a custom layout or before setting an initial selection.
 * A change in area or count cancels any drag. Both sync and set clamp to
 * the source count and return 1 on success, 0 if invalid. Set accepts
 * first <= end. An empty range clears the selection. */
uint32_t tidal_brush_sync(tidal_brush *brush, const tidal_rect *area, uint32_t count);
uint32_t tidal_brush_set(tidal_brush *brush, uint32_t first, uint32_t end);
/* As set, with reverse=1 to put the active cursor on the first sample
 * after rebasing a right-to-left selection. Pass 0 for the last sample. */
uint32_t tidal_brush_set_directional(tidal_brush *brush, uint32_t first, uint32_t end,
                                     uint32_t reverse);
/* Both return a tidal_brush_result, or UINT32_MAX on invalid input without
 * changes. Cancel on lost capture or source replacement. The event uses
 * parser_step's six little-endian words. An optional mouse pixel record
 * uses x, y, cell_w and cell_h in host byte order. On big-endian hosts
 * convert the little-endian result from tidal_app_mouse_pixels first.
 * Pass NULL on other events. Escape rolls back an active drag. */
uint32_t tidal_brush_cancel(tidal_brush *brush);
uint32_t tidal_brush_event(tidal_brush *brush, const uint32_t words[6], const uint32_t pixel[4]);

/* A projection between absolute, fractional terminal cells and local raster
 * pixels, for a stretched image in its final visible area. Use the actual
 * drawing size (e.g. raster_width, raster_height from measure_image). Both
 * axes start at 0, with centers at n+0.5. The cell rectangle must be
 * nonempty and end at or before 8192. Each raster extent is 1..65535.
 * project maps raster to terminal. unproject maps terminal to raster.
 * FREE extends the plane, INSIDE rejects points outside its half-open rect,
 * CLAMP keeps captured drags in [0,width) x [0,height). pointer unprojects
 * a mouse event, using the pixel format of tidal_brush_event if available.
 * Return 1 for a result or 0 on invalid input or a miss (out unchanged).
 * Input coordinates must be finite and have magnitude <= 2^40. */
typedef struct tidal_pane_map { tidal_rect area; uint32_t width, height; } tidal_pane_map;
enum tidal_map_mode { TIDAL_MAP_FREE, TIDAL_MAP_INSIDE, TIDAL_MAP_CLAMP };
uint32_t tidal_pane_project(const tidal_pane_map *map, double x, double y, double out[2]);
uint32_t tidal_pane_unproject(const tidal_pane_map *map, double x, double y, uint32_t mode, double out[2]);
uint32_t tidal_pane_pointer(const tidal_pane_map *map, const uint32_t words[6], const uint32_t pixel[4],
                            uint32_t mode, double out[2]);

/* Primary-button gestures for one target. Init returns 1 on success, 0 on
 * failure. Suggested repeat_ms 400 (0 disables grouping), slop_px 3 (0..65535
 * per axis within a cell). Sync the absolute clipped hit area after layout.
 * Feed all events including out-of-area releases, with monotonic milliseconds
 * and optional pixel coordinates as for sliders. Keep your own press anchor.
 * Read held, dragging and clicks (1..3 on press and click, 0 on drag).
 * CLICKED is immediate. RELEASED ends a drag, possibly with no prior motion.
 * Use the final coordinates in both cases. Cancel on capture loss. Resizing
 * the area, blur, keys and paste begin also reset the sequence. Continue
 * routing unrelated events even if they cancel a hold. Sync, cancel and
 * event return a tidal_gesture_result or UINT32_MAX on invalid input with
 * state unchanged. Treat reserved words as opaque. */
typedef struct tidal_gesture {
    tidal_rect area;
    uint32_t repeat_ms, slop_px, held, dragging, clicks, reserved[11];
} tidal_gesture;
enum tidal_gesture_result {
    TIDAL_GESTURE_IGNORED = 0, TIDAL_GESTURE_PRESSED, TIDAL_GESTURE_DRAGGED,
    TIDAL_GESTURE_CLICKED, TIDAL_GESTURE_RELEASED, TIDAL_GESTURE_CANCELLED
};
uint32_t tidal_gesture_init(tidal_gesture *state, uint32_t repeat_ms, uint32_t slop_px);
uint32_t tidal_gesture_sync(tidal_gesture *state, const tidal_rect *area);
uint32_t tidal_gesture_cancel(tidal_gesture *state);
uint32_t tidal_gesture_event(tidal_gesture *state, const uint32_t words[6], const uint32_t pixel[4], uint64_t now_ms);

/* Step slider. Init before use. Read value, maximum, page and dragging.
 * All other fields are private. Maximum is 1..2147483647, value 0..maximum,
 * page 1..maximum (0 on init selects ceil(maximum/10)). Init and set return
 * 1 on success, 0 on invalid input. Set abandons any drag.
 * sync supplies the visible track for custom rendering. draw clips the
 * track, calls sync and paints it. Axis COLUMNS increases from left to
 * right, ROWS from bottom to top. Empty geometry disables pointer input.
 * Pass focus only to the active control. Forward captured moves, releases
 * and focus loss. Mouse and keyboard use the same steps. Shift+arrows
 * moves one page. Esc, blur and geometry or pixel scale changes restore
 * the pre-drag value. As with a brush, a release commits even outside.
 * sync, draw, event and cancel return a tidal_slider_result or UINT32_MAX
 * on invalid arguments without changes. Draw on each non-ignored result.
 * The event and optional pixel record use the same format as brush_event. */
typedef struct tidal_slider {
    tidal_rect area;
    uint32_t maximum, value, page, axis, dragging, saved, origin, pixel_scale;
} tidal_slider;
enum tidal_slider_result {
    TIDAL_SLIDER_IGNORED, TIDAL_SLIDER_PREVIEW, TIDAL_SLIDER_CHANGED, TIDAL_SLIDER_CANCELLED
};
uint32_t tidal_slider_init(tidal_slider *slider, uint32_t maximum, uint32_t value, uint32_t page);
uint32_t tidal_slider_set(tidal_slider *slider, uint32_t value);
uint32_t tidal_slider_sync(tidal_slider *slider, const tidal_rect *area, uint32_t axis);
uint32_t tidal_slider_cancel(tidal_slider *slider);
uint32_t tidal_slider_event(tidal_slider *slider, const uint32_t words[6], const uint32_t pixel[4]);
uint32_t tidal_slider_draw(tidal_slider *slider, tidal_ctx *ctx, const tidal_rect *area,
                           uint32_t axis, uint32_t focused, const tidal_theme *theme);

/* Cubic Bezier timing from (0,0) to (1,1). x1 and x2 lie in [0,1].
 * y1 and y2 may overshoot up to magnitude 65536. Time is on the x axis.
 * Clamp finite progress to [0,1] before evaluating. NULL curve selects
 * CSS ease (0.25,0.1,0.25,1). All functions are pure arithmetic except
 * writes to caller-owned state. No clock reads or memory allocation. */
typedef struct tidal_bezier { double x1, y1, x2, y2; } tidal_bezier;
typedef struct tidal_transition {
    double from, target, start, duration;
    tidal_bezier curve;
} tidal_transition;
uint32_t tidal_ease(const tidal_bezier *curve, double progress, double *out);
/* Init to a constant. Retarget from the current interpolated value.
 * Repeating the exact target, curve and duration keeps the original
 * timeline. Duration 0 snaps. Use monotonic seconds for now and seconds
 * for duration. Both are finite and nonnegative. Target and initial value
 * are finite, magnitude <= 1e100. Init, ease and retarget return 1 on
 * success or 0 on failure, leaving all outputs unchanged on failure. */
uint32_t tidal_transition_init(tidal_transition *state, double value);
uint32_t tidal_transition_retarget(tidal_transition *state, double now, double target,
                                   double duration, const tidal_bezier *curve);
/* Return 1 while another frame is needed, 0 at rest or UINT32_MAX on
 * invalid input (state and output unchanged). Completion and reduced=1
 * settle at the target, so a later change of preference cannot replay it. */
uint32_t tidal_transition_sample(tidal_transition *state, double now, uint32_t reduced, double *out);

/* An embeddable picker owns a copy of 0..131072 NUL-terminated UTF-8
 * labels packed into at most 16 MiB. A zero length means an empty list.
 * Use one thread at a time, destroy once. Query capacity is 1024 bytes.
 * Redraw after TIDAL_PICK_REJECTED. Enter remains blocked until the
 * user edits, clears, navigates or resets the picker.
 * Selected returns original index + 1 or 0. A choice event returns
 * TIDAL_PICK_CHOSEN + the original zero-based index. Invalid events return
 * UINT32_MAX. Query returns the required length, copying only if it fits. */
typedef struct tidal_picker tidal_picker;
enum tidal_pick_event { TIDAL_PICK_IGNORED = 0, TIDAL_PICK_CHANGED, TIDAL_PICK_CANCELLED,
                        TIDAL_PICK_REJECTED, TIDAL_PICK_CHOSEN, TIDAL_PICK_CONFIRMED = 131076 };
tidal_picker *tidal_picker_create(const uint8_t *labels, uint32_t length);
void tidal_picker_destroy(tidal_picker *picker);
void tidal_picker_reset(tidal_picker *picker);
uint32_t tidal_picker_count(const tidal_picker *picker);
uint32_t tidal_picker_selected(const tidal_picker *picker);
/* Optional, side-effect-free check for plain Enter at this instant.
 * CURRENT accepts the highlighted source item (and checks it in a multi
 * picker). CHECKED accepts all checks, including those hidden by the
 * filter. All other values block confirmation. STALE requests a repaint.
 * After drawing, destroying or changing the size of that ctx returns STALE
 * until the next draw. Pending or rejected paste takes precedence. Query
 * and checked items survive. A never-drawn picker accepts keyboard input.
 * This describes the picker only. The host controls event routing, focus,
 * disabled state and validation. NULL returns INVALID. */
enum tidal_pick_confirmation {
    TIDAL_CONFIRM_INVALID = 0, TIDAL_CONFIRM_CURRENT = 1, TIDAL_CONFIRM_CHECKED = 2,
    TIDAL_CONFIRM_PENDING_PASTE = 3, TIDAL_CONFIRM_REJECTED = 4, TIDAL_CONFIRM_TOO_SMALL = 5,
    TIDAL_CONFIRM_STALE = 6, TIDAL_CONFIRM_NO_MATCHES = 7, TIDAL_CONFIRM_UNREADABLE = 8
};
uint32_t tidal_picker_confirmation(const tidal_picker *picker);
uint32_t tidal_picker_query(const tidal_picker *picker, uint8_t *out, uint32_t capacity);
uint32_t tidal_picker_event(tidal_picker *picker, const uint32_t words[6]);
uint32_t tidal_picker_draw(tidal_picker *picker, tidal_ctx *ctx, const tidal_rect *area,
                           uint32_t focused, const tidal_theme *theme);

/* Optional for single and multiple pickers. NULL system selects Harbor.
 * Combine TIDAL_STATE_FOCUSED and TIDAL_STATE_DISABLED only. Disabled takes
 * precedence and affects paint only; the host still routes input. Absolute
 * area ends must be <= 8192 and are clipped to the canvas. Returns 1 on
 * success or 0 on invalid input, without changing the picker or canvas. */
uint32_t tidal_picker_draw_styled(tidal_picker *picker, tidal_ctx *ctx, const tidal_rect *area,
                                  const tidal_system *system, uint32_t state);

/* Multiple selection uses the same query, draw, reset, event and destroy
 * functions. Reset clears the query and all checks. Filtering keeps checks,
 * including those on hidden rows. F2 toggles the current row. Tab and
 * Shift+Tab also move. Ctrl+T toggles all matches. Shift+arrows and
 * Shift+click extend a range. Enter checks the current row when none are
 * checked, then returns TIDAL_PICK_CONFIRMED. Read the result with checked.
 * All three inspection/update calls below use original zero-based indices.
 * checked returns the total, writing all indices in source order only when
 * out != NULL and capacity suffices. is_checked returns 1 or 0. Both return
 * UINT32_MAX on error. set_checked takes 0 or 1 and returns 1 on success.
 * These calls reject a single-select picker or out-of-bounds index. */
tidal_picker *tidal_picker_create_multi(const uint8_t *labels, uint32_t length);
uint32_t tidal_picker_checked(const tidal_picker *picker, uint32_t *out, uint32_t capacity);
uint32_t tidal_picker_is_checked(const tidal_picker *picker, uint32_t index);
uint32_t tidal_picker_set_checked(tidal_picker *picker, uint32_t index, uint32_t checked);
/* Embedded multi-pickers leave F3 to the host by default. Enable it to
 * review the checked indices in source order, including filtered-out rows.
 * F2 removes or restores a check in place. Enter requires a nonempty set.
 * F3, Esc or disabling review restores the search and keeps check edits.
 * A programmatic change to the checked set returns to search as well.
 * Redraw after switching views. Until then, clicks and Enter are ignored.
 * Set returns 1 on success or 0 for NULL, single or enabled > 1.
 * Reviewing returns 1 only while the list of checks is open. */
uint32_t tidal_picker_set_review_enabled(tidal_picker *picker, uint32_t enabled);
uint32_t tidal_picker_reviewing(const tidal_picker *picker);

/* Read-only unified text patch. create copies the UTF-8 bytes and returns
 * NULL for invalid input, allocation failure, more than 8 MiB, 100000 rows
 * or 10000 hunks. An empty patch is valid. Destroy once on the owning thread.
 * set_split accepts 0 (unified, default) or 1 (request paired lines).
 * Split falls back to unified below 72 columns. Read split after drawing.
 * selected is the original unified row index + 1, hunk is the hunk index
 * + 1. Zero means no selection. rows includes headers and notes. offset
 * counts display columns. Counters are native endian. Events use the same
 * six little-endian input words as picker_event. event returns 1 when a
 * redraw is needed, 0 when unchanged or UINT32_MAX for an invalid call.
 * set_split, draw and get_info return 1 on success, 0 on failure. */
typedef struct tidal_diff tidal_diff;
typedef struct tidal_diff_info {
    uint32_t files, hunks, additions, deletions, rows, selected, hunk, split, offset;
} tidal_diff_info;
enum tidal_diff_kind {
    TIDAL_DIFF_HEADER = 1, TIDAL_DIFF_CONTEXT = 2, TIDAL_DIFF_ADDED = 3,
    TIDAL_DIFF_REMOVED = 4, TIDAL_DIFF_NOTE = 5
};
typedef struct tidal_diff_row {
    const uint8_t *text, *path;
    uint32_t text_len, path_len, kind, hunk, old_line, new_line;
} tidal_diff_row;
tidal_diff *tidal_diff_create(const uint8_t *patch, uint32_t length);
void tidal_diff_destroy(tidal_diff *diff);
uint32_t tidal_diff_set_split(tidal_diff *diff, uint32_t enabled);
/* Pass a one-based unified row, as returned by info.selected. A valid
 * selection resets the horizontal offset and highlight and returns 1.
 * Zero or an out-of-range row returns 0 without changing the view. */
uint32_t tidal_diff_select_row(tidal_diff *diff, uint32_t selected);
/* In a split replacement, return the one-based unified row on the other
 * side. Otherwise return 0. Plain t switches sides and keeps the pan.
 * Vertical moves remember this side across context lines and gaps. */
uint32_t tidal_diff_paired_row(const tidal_diff *diff);
/* Use absolute zero-based grid coordinates after either draw call. Returns
 * 1 for a row or Dusk overview hit (redraw), 0 before drawing or on a miss.
 * Clicks follow the last painted layout, even after a search. In a split
 * pair the right pane selects the addition. The divider and missing sides
 * are inert. A failed draw, grid size change or destruction retires hits. */
uint32_t tidal_diff_select_at(tidal_diff *diff, uint32_t x, uint32_t y);
/* Borrow a UTF-8 literal for this call. Search context and changed lines
 * after (backwards=0) or before (1) the selection, wrapping once, with
 * Unicode simple case folding. Returns 1 to select and highlight a hit,
 * 0 for a miss (including empty input), UINT32_MAX for an invalid call.
 * A miss and clear_match remove the highlight without moving. Redraw
 * after either result. Invalid calls leave the view unchanged. */
uint32_t tidal_diff_find(tidal_diff *diff, const uint8_t *query, uint32_t length,
                         uint32_t backwards);
void tidal_diff_clear_match(tidal_diff *diff);
uint32_t tidal_diff_event(tidal_diff *diff, const uint32_t words[6]);
uint32_t tidal_diff_draw(tidal_diff *diff, tidal_ctx *ctx, const tidal_rect *area,
                         const tidal_theme *theme);
/* Paint syntax colors, inline changes and a hunk overview without changing
 * the requested layout. Returns 1 on success, 0 on invalid arguments or
 * failure to allocate the alignment index. */
uint32_t tidal_diff_draw_dusk(tidal_diff *diff, tidal_ctx *ctx, const tidal_rect *area);
uint32_t tidal_diff_get_info(const tidal_diff *diff, tidal_diff_info *out);
/* Read a one-based unified row (such as info.selected) without moving.
 * Returns 1 on success or 0 for invalid arguments without writing to out.
 * hunk and line numbers are one-based. An absent line is 0. kind is a
 * tidal_diff_kind. Both UTF-8 slices are borrowed until tidal_diff_destroy.
 * Use byte lengths, not strlen. Either slice may contain controls or NUL.
 * Text omits line endings and the source marker, preserving @@ and backslash
 * prefixes on headers and notes. Path is the patch label, not a trusted
 * filesystem path. Neither slice is escaped for terminal output. */
uint32_t tidal_diff_get_row(const tidal_diff *diff, uint32_t selected, tidal_diff_row *out);

#if !defined(__wasm__)
/* A native host that routes raw input through tidal_focus may opt into
 * the same split-report checks as a live Tidal session. After parser_reset,
 * use the same live ctx. For each nonempty read, call begin_read before
 * the first byte. Dispatch each event as it arrives and drain to zero.
 * Call end_read after the last callback, before the next wake or draw.
 * This preserves a Tab followed by a partial paste in the same read.
 * A changed hit map retires an unfinished mouse press or move. Plain
 * Enter keys immediately after a discarded left press or its release
 * are ignored for the rest of that read, until another event. A change of
 * keyboard owner also discards a partial paste opener, its contents and an
 * immediately following Enter in that read. If paste_begin already reached
 * the host, the decoder still emits the remaining paste events, including
 * paste_end. Check the focus target before committing. An adjacent plain
 * Enter in the closing read cannot submit the replacement. Reflow with the
 * same owner keeps the paste. The decoder retains no ctx pointer. Return 1 on
 * success, 0 for NULL. Normalized events do not go through this interface. */
uint32_t tidal_parser_begin_read(void *storage, const tidal_ctx *ctx);
uint32_t tidal_parser_end_read(void *storage, const tidal_ctx *ctx);

/* Native cell components. Rectangles use absolute, zero-based cells and are
 * clipped to the surface. Structures use native uint32_t, events remain the
 * six little-endian words emitted by tidal_parser_step. Theme colors use
 * 0xRRGGBB. Pass NULL for the default theme. No pointers are retained. */
typedef struct tidal_track { uint32_t kind, value; } tidal_track;
enum tidal_track_kind { TIDAL_FIXED = 0, TIDAL_PERCENT = 1, TIDAL_FLEX = 2 };
/* Focus routing for native controls. One owner, capacity 1..1024. Create
 * returns NULL for invalid capacity or allocation failure. No allocation
 * per frame or event. Supply all controls in Tab and paint order to sync
 * before painting, after resizing and before routing to changed controls.
 * Region pointers and surface buffers are never retained. A lifetime
 * counter shares the context handle allocation until all synchronized
 * routers detach. Actual resizing and destruction invalidate routing until
 * the next successful sync, even after resizing back to the previous size.
 * Switching to a different surface also cancels capture and paste. After
 * a resize, a paste can resume only if a successful sync restores the same
 * keyboard owner and scope before the next event. */
typedef struct tidal_focus tidal_focus;
typedef struct tidal_focus_region { uint32_t id; tidal_rect area; uint32_t flags; } tidal_focus_region;
enum tidal_focus_flags {
    TIDAL_FOCUS_DISABLED = 1, TIDAL_FOCUS_CAPTURE = 2, TIDAL_FOCUS_MODAL = 4,
    /* Click a shortcut without taking keyboard focus or joining Tab order.
     * Can report hits and bounds. Combine with CAPTURE for confirmation.
     * Provide an equivalent keyboard command in the application. */
    TIDAL_FOCUS_POINTER_ONLY = 8
};
typedef struct tidal_focus_result { uint32_t target, focused, captured, consumed, inside, x, y; } tidal_focus_result;
tidal_focus *tidal_focus_create(uint32_t capacity);
void tidal_focus_destroy(tidal_focus *focus);
/* Retire painted targets when opening or closing a dialog, changing the
 * record under a confirmation button or replacing a pane. Clears capture,
 * pressed, confirmed and paste ownership. Keeps the preferred focus ID
 * and modal restore chain. Until the next sync, valid events succeed with
 * consumed=1 and every other result field zero. Schedule a redraw and sync
 * as part of that draw. Does not drain terminal input or intercept global
 * shortcuts outside the router. No effect before sync or after failed sync. */
void tidal_focus_invalidate(tidal_focus *focus);
/* Unique stable nonzero IDs, count <= capacity, regions may be NULL for 0.
 * All unsigned rectangles clip to ctx. Empty areas are skipped. Last hit
 * wins, even a disabled region blocks clicks below it. At least one cell
 * must be exposed after all later regions in the active scope. Only enabled
 * controls that pass this check can focus or report bounds. Focus persists
 * by ID. If that enabled region clips to zero cells, suspend focus until
 * it fits again or the user navigates. Enter and Space cannot implicitly
 * confirm an adjacent action. Removing or disabling it falls back to the
 * first eligible control. An empty scope retains a preferred ID without
 * a current target or captured pointer. modal=1 activates only
 * MODAL regions (even an empty modal blocks input). modal=0 restores root
 * focus and forbids MODAL regions. Returns 1 on success. Invalid arguments,
 * IDs or flags return 0 and clear routing until a successful sync. */
uint32_t tidal_focus_sync(tidal_focus *focus, tidal_ctx *ctx, const tidal_focus_region *regions,
                          uint32_t count, uint32_t modal);
/* Nested dialogs. Supply the full open path every frame, outermost first.
 * Each dialog needs a distinct nonzero ID, independent of control IDs.
 * Reuse it for repaints. Give a replacement dialog a fresh ID even when
 * its controls are identical. Closing a dialog restores the parent's
 * preferred ID subject to the visibility rules above. Only controls on
 * the top dialog carry TIDAL_FOCUS_MODAL. Omit intermediate controls.
 * modal_ids is borrowed for this call and may be NULL at depth 0 (root).
 * The boolean sync above uses [] for 0 and [1] for 1. Other values fail.
 * Returns 1 on success. A rejected frame clears routing and focus history. */
#define TIDAL_FOCUS_MAX_DEPTH 16u
uint32_t tidal_focus_sync_path(tidal_focus *focus, tidal_ctx *ctx, const tidal_focus_region *regions,
                               uint32_t count, const uint32_t *modal_ids, uint32_t depth);
/* Current ID or 0 for none. Set and bounds return 1 on success, otherwise
 * 0 without changes. For a partly exposed control, bounds return the entire
 * clipped rectangle in absolute cells. Use hit to check an individual cell. */
uint32_t tidal_focus_current(const tidal_focus *focus);
/* Pointer capture owner, including while dragging outside, or 0. Query
 * after sync to cancel gestures whose control no longer owns capture. */
uint32_t tidal_focus_captured(const tidal_focus *focus);
/* Optional release-inside activation. Register buttons with CAPTURE and
 * stable IDs. pressed is the held ID while inside its topmost cells, else
 * 0. It may refer to any captured region. confirmed is the target of a
 * plain Enter or Space, or a matching left release over the original
 * button after an uninterrupted press. It is 0 for every other event.
 * Check it immediately after each successful tidal_focus_event, before
 * another event, sync or set. Only handle IDs that are buttons. A blur,
 * lost capture, new key, paste, covered press point or change in the
 * clipped bounds cancels the pointer gesture. POINTER_ONLY keeps the
 * current keyboard owner. Changing that owner cancels the gesture too.
 * A buttonless move ends stale capture, reaches the hovered region and
 * suppresses any late left release. */
uint32_t tidal_focus_pressed(const tidal_focus *focus);
uint32_t tidal_focus_confirmed(const tidal_focus *focus);
/* Check a centered button label against the last synchronized geometry,
 * including registered overlays. Supply the same original UTF-8 text
 * (<= 1 MiB) used for tidal_button_ex. HIDDEN includes invalid input,
 * disabled or stale targets, padding alone and a truncation mark alone.
 * PARTIAL means at least one whole non-space glyph remains. Require FULL
 * alongside confirmed for actions that need the entire label visible.
 * No canvas reads. Register all covering regions in paint order. */
enum tidal_caption {
    TIDAL_CAPTION_HIDDEN = 0, TIDAL_CAPTION_PARTIAL = 1, TIDAL_CAPTION_FULL = 2
};
uint32_t tidal_focus_button_caption(const tidal_focus *focus, uint32_t id,
                                    const char *text, uint32_t len);
/* Topmost eligible ID at an absolute cell, or 0. Ignores pointer capture
 * and does not change focus. Disabled controls block hits below them. */
uint32_t tidal_focus_hit(const tidal_focus *focus, uint32_t x, uint32_t y);
/* Query from current focus using TIDAL_KEY_LEFT/RIGHT/UP/DOWN. ID or 0
 * for no neighbor, non-arrow or unavailable frame. No mutation or wrap.
 * Among eligible controls past the requested edge, prefer a shared row
 * or column, nearest edges, smallest cross-axis center offset, then
 * registration order. Call tidal_focus_set to make the move. */
uint32_t tidal_focus_neighbor(const tidal_focus *focus, uint32_t code);
uint32_t tidal_focus_set(tidal_focus *focus, uint32_t id);
uint32_t tidal_focus_bounds(const tidal_focus *focus, uint32_t id, tidal_rect *out);
/* Route a parser event. Returns 1 even on a miss. Returns 0 without changes
 * before sync, for NULL arguments or invalid tags, codes, modifiers, scalars
 * or payload values. Unused fields are ignored. Result IDs are 0 for none.
 * Forward the ORIGINAL event to target when nonzero, including when consumed.
 * Picker and TextArea expect absolute mouse coordinates. For custom controls,
 * x,y are clamped local coordinates, inside=1 for a hit within the rectangle.
 * All three are 0 without a mouse target. focused and captured are post-event.
 * consumed=1 prevents fallback (traversal, focus change, modal, orphan paste).
 * Plain Tab/Shift+Tab traverse without reaching children. Left press focuses
 * unless the region is POINTER_ONLY.
 * CAPTURE keeps motion and left release on the pressed control until release,
 * blur, loss of focus/eligibility, removal of CAPTURE or a modal transition.
 * When a capture is cancelled, held motion and release are consumed so
 * the drag cannot end on another control. Hover and a new press still work.
 * A focus change drops the rest of a bracketed paste. To abandon a pending
 * paste in a retained child, send it focus-out then paste-end directly. */
uint32_t tidal_focus_event(tidal_focus *focus, const uint32_t event[6], tidal_focus_result *out);

/* Split into 1..64 rectangles. Fixed tracks first, percentages of gap-free
 * space next, weighted flex tracks last. Percentages are 0..100. Weights
 * are 0..65535. Returns 1 on success, 0 with unchanged output on error. */
uint32_t tidal_layout_split(tidal_ctx *ctx, const tidal_rect *area, uint32_t axis, uint32_t gap,
                            const tidal_track *tracks, uint32_t count, tidal_rect *out);
/* One-line labels, buttons, titled panels, wrapped text and Markdown accept
 * up to 1 MiB of UTF-8. Panel writes its content rectangle into inside.
 * Label/button/panel return 1 on success, 0 on rejection. Paragraph and
 * Markdown return rows painted or UINT32_MAX on rejection. */
uint32_t tidal_label(tidal_ctx *ctx, const tidal_rect *area, const char *text, uint32_t len,
                     uint32_t alignment, const tidal_theme *theme);
/* Same alignment and glyph-aware ellipsis with explicit cell styling.
 * Low 24 bits of fg/bg and low six bits of attrs are used. */
uint32_t tidal_label_style(tidal_ctx *ctx, const tidal_rect *area, const char *text, uint32_t len,
                           uint32_t alignment, uint32_t fg, uint32_t bg, uint32_t attrs);
uint32_t tidal_button(tidal_ctx *ctx, const tidal_rect *area, const char *text, uint32_t len,
                      uint32_t focused, const tidal_theme *theme);
enum tidal_button_state {
    TIDAL_BUTTON_NORMAL, TIDAL_BUTTON_FOCUSED, TIDAL_BUTTON_PRESSED, TIDAL_BUTTON_DISABLED
};
/* Visual states only. Route events separately. Pressed adds an underline
 * to the focus indicator, including in mono. Checkbox paints one row,
 * checked must be 0 or 1. Invalid arguments leave the cells untouched. */
uint32_t tidal_button_ex(tidal_ctx *ctx, const tidal_rect *area, const char *text, uint32_t len,
                         uint32_t state, const tidal_theme *theme);
uint32_t tidal_checkbox(tidal_ctx *ctx, const tidal_rect *area, const char *text, uint32_t len,
                        uint32_t checked, uint32_t state, const tidal_theme *theme);
uint32_t tidal_panel_title(tidal_ctx *ctx, const tidal_rect *area, const char *title, uint32_t len,
                           const tidal_theme *theme, tidal_rect *inside);
uint32_t tidal_paragraph(tidal_ctx *ctx, const tidal_rect *area, const char *text, uint32_t len,
                         const tidal_theme *theme);
uint32_t tidal_markdown(tidal_ctx *ctx, const tidal_rect *area, const char *text, uint32_t len,
                        uint32_t first_row, const tidal_theme *theme);

/* Diverging bars use unsigned magnitudes and Dusk colors. Supply 0..131072
 * samples. Muted, logarithmic and monochrome must be 0 or 1. Pass NULL
 * options for linear scaling with no selection. A monochrome renderer
 * always uses monochrome glyphs. selected is the source
 * index + 1, or 0 for none. Bars may be NULL when count is 0.
 * The plot stores clipped geometry by value. axis is an absolute row
 * when columns > 0. Redraw after resizing. All three functions return
 * 1 on success, 0 for invalid input or a miss, leaving output unchanged. */
typedef struct tidal_bar { uint32_t up, down; uint8_t muted; } tidal_bar;
typedef struct tidal_bar_options { uint32_t selected, logarithmic, monochrome; } tidal_bar_options;
typedef struct tidal_plot { tidal_rect area; uint32_t count, columns, axis; } tidal_plot;
typedef struct tidal_bar_range { uint32_t first, end; } tidal_bar_range;
uint32_t tidal_diverging_bars(tidal_ctx *ctx, const tidal_rect *area, const tidal_bar *bars,
                              uint32_t count, const tidal_bar_options *options, tidal_plot *out);
/* Absolute grid coordinates map to a zero-based half-open source range
 * [first, end). band maps a zero-based source index to its full column,
 * including the gap. Grouped samples share a band. */
uint32_t tidal_plot_at(const tidal_plot *plot, uint32_t x, uint32_t y, tidal_bar_range *out);
uint32_t tidal_plot_band(const tidal_plot *plot, uint32_t index, tidal_rect *out);

/* A command palette copies a packed UTF-8 registry. Each record contains
 * title, shortcut, disabled reason and zero or more aliases. Terminate each
 * field with NUL and each record with one additional NUL. A title and each
 * alias must be nonempty. Empty shortcut means none, empty reason means
 * enabled. For example "Open\0Ctrl+O\0\0load\0\0Quit\0\0\0\0" (exclude the
 * implicit trailing NUL). No C0, DEL or C1 inside fields. At most 1 MiB,
 * 8192 commands and 65536 aliases total. Empty input is valid.
 *
 * Query capacity 1024 bytes. selected returns the original index + 1 or 0.
 * event returns one of the TIDAL_COMMAND_* values, or UINT32_MAX on API
 * errors. Read selected immediately on CHOSEN or DISABLED. Only CHOSEN
 * authorizes dispatch by the host. The palette never executes commands.
 * query returns the required byte length, copying only if it fits.
 * Keep handles single-owner. Destroy once. Draw returns 1 on success. */
typedef struct tidal_palette tidal_palette;
enum tidal_command_event { TIDAL_COMMAND_IGNORED = 0, TIDAL_COMMAND_CHANGED,
    TIDAL_COMMAND_CANCELLED, TIDAL_COMMAND_REJECTED, TIDAL_COMMAND_CHOSEN,
    TIDAL_COMMAND_DISABLED };
tidal_palette *tidal_palette_create(const uint8_t *records, uint32_t length);
void tidal_palette_destroy(tidal_palette *palette);
void tidal_palette_reset(tidal_palette *palette);
uint32_t tidal_palette_count(const tidal_palette *palette);
uint32_t tidal_palette_selected(const tidal_palette *palette);
uint32_t tidal_palette_query(const tidal_palette *palette, uint8_t *out, uint32_t capacity);
uint32_t tidal_palette_event(tidal_palette *palette, const uint32_t words[6]);
uint32_t tidal_palette_draw(tidal_palette *palette, tidal_ctx *ctx, const tidal_rect *area,
                            const tidal_theme *theme);

/* Single-line UTF-8 with atomic paste and pointer selection. Owns a copy,
 * with max_bytes in 1..65536. Rejects terminal controls including Tab and
 * newlines, malformed UTF-8 and directional overrides. An edit rejection
 * preserves the text and blocks Enter until a successful edit, set or Esc.
 * Event takes the six little-endian parser words. Route a whole paste to
 * the focused field. Insert replaces the selection in one operation.
 * Both return a field event kind, or UINT32_MAX for an invalid handle.
 * An invalid event also returns UINT32_MAX. Empty insert is ignored.
 * Text returns the byte count and copies only when it fits. Set, state
 * and draw return 1 on success. State is four host-endian words with cursor
 * and half-open selection byte offsets (cursor, start, end) and rejected
 * (0 or 1). Draw clips to one row. Use a valid UTF-8 placeholder of up to
 * 1 MiB. Use each handle on one thread at a time and destroy it once. */
typedef struct tidal_field tidal_field;
enum tidal_field_event_kind {
    TIDAL_FIELD_IGNORED = 0, TIDAL_FIELD_MOVED, TIDAL_FIELD_EDITED,
    TIDAL_FIELD_REJECTED, TIDAL_FIELD_SUBMITTED, TIDAL_FIELD_CANCELLED
};
tidal_field *tidal_field_create(const uint8_t *text, uint32_t length, uint32_t max_bytes);
void tidal_field_destroy(tidal_field *field);
uint32_t tidal_field_set(tidal_field *field, const uint8_t *text, uint32_t length);
uint32_t tidal_field_insert(tidal_field *field, const uint8_t *bytes, uint32_t length);
/* Same offset and buffer rules as textarea_select and textarea_selected.
 * Moving the caret does not clear a rejection. Interrupting a pending paste
 * with a successful selection rejects that paste. */
uint32_t tidal_field_select(tidal_field *field, uint32_t anchor, uint32_t cursor);
uint32_t tidal_field_selected(const tidal_field *field, uint8_t *out, uint32_t capacity);
uint32_t tidal_field_text(const tidal_field *field, uint8_t *out, uint32_t capacity);
/* Query before reading text from an external action such as a Save button.
 * One means Enter could submit the current value, including an empty one.
 * Zero means pending paste, unresolved rejection or NULL. No state changes.
 * Cancel rejects a pending paste and otherwise changes nothing. */
uint32_t tidal_field_can_submit(const tidal_field *field);
/* Compare tokens within one live field on the UI thread. Successful
 * assignments and edits advance the token, even at equal byte length.
 * Movement, selection and failed edits leave it unchanged. Check
 * can_submit before accepting a delayed result. Returns 0 for NULL. */
uint64_t tidal_field_revision(const tidal_field *field);
void tidal_field_cancel_paste(tidal_field *field);
uint32_t tidal_field_state(const tidal_field *field, uint32_t out[4]);
uint32_t tidal_field_event(tidal_field *field, const uint32_t words[6]);
uint32_t tidal_field_draw(tidal_field *field, tidal_ctx *ctx, const tidal_rect *area,
                          const uint8_t *placeholder, uint32_t length,
                          uint32_t focused, const tidal_theme *theme);

/* Same system, state, bounds and return values as tidal_textarea_draw_styled.
 * Paints and styles only the first row. Placeholder is UTF-8 up to 1 MiB.
 * A disabled field cannot complete a previously started paste. */
uint32_t tidal_field_draw_styled(tidal_field *field, tidal_ctx *ctx, const tidal_rect *area,
                                 const uint8_t *placeholder, uint32_t length,
                                 const tidal_system *system, uint32_t state);

/* Native extension since 2.0.0. One session owns terminal stdin/stdout.
 * Requires a TTY. Open with mouse 0 or 1. tick_ms=0 disables periodic work.
 * next blocks until a step is ready. Pass redraw=1 after changing state.
 * Its out buffer holds six little-endian uint32 words, valid on EVENT (same
 * format as parser_step) and DRAW (width, height, four reserved words).
 * DRAW must be followed by present using a surface of the requested size.
 * Changing surfaces forces a full repaint. Switching a surface between
 * present and tidal_render also repaints once per destination change.
 * TICK runs immediately and then at the interval while focused. DONE means
 * Ctrl+C (by default) or EOF. Stop on UINT32_MAX or failed present. Always close once,
 * including on application-requested exit. present and close return 1 on
 * success. The default session installs no process signal handlers. */
typedef struct tidal_app tidal_app;
typedef struct tidal_waker tidal_waker;
enum tidal_step { TIDAL_DONE = 0, TIDAL_EVENT, TIDAL_TICK, TIDAL_DRAW, TIDAL_WAKE, TIDAL_IDLE };
/* Suggested mode for tidal_set_mode, using environment hints only. A
 * nonempty NO_COLOR or TERM=dumb chooses mono. Truecolor hints and Windows
 * Terminal choose RGB. Otherwise TERM ending in -256color selects indexed.
 * Does not open the terminal, probe it or affect existing contexts. */
uint32_t tidal_terminal_mode(void);
/* Output-only status size for the process standard output (1) or standard
 * error (2), independent of stdin. On success fill {columns,rows} and
 * return 1. The width already reserves one column for wrapping. Clamp to
 * your app and grid limits. Recheck before each live refresh. Returns 0
 * without writing for unsupported streams, TERM=dumb, unavailable sizes
 * and Win32 consoles without VT processing. Does not change any modes. */
enum tidal_live_stream { TIDAL_LIVE_STDOUT = 1, TIDAL_LIVE_STDERR = 2 };
uint32_t tidal_live_size(uint32_t stream, uint32_t out_wh[2]);
tidal_app *tidal_app_open(uint32_t mouse, uint32_t tick_ms);
/* TIDAL_CONTROLLING_TTY opens /dev/tty in foreground Linux/macOS jobs or
 * CONIN$ and CONOUT$ on an attached Windows console, leaving stdin/stdout
 * available to an application or pipeline. On Linux and macOS only,
 * inline_rows=1..8192 draws below a fresh prompt line without switching
 * screens. Inline sessions require mouse=0. Zero flags and rows preserve
 * the default behavior. Unsupported requests fail before entering raw mode. */
#define TIDAL_CONTROLLING_TTY 1u
/* Deliver Ctrl+C as a regular key for copy, clear, or cancel. Provide a
 * separate way to quit. Does not intercept signals or change paste events.
 * This flag is for app sessions only, not tidal_pick_ex. */
#define TIDAL_HANDLE_CTRL_C 0x10u
/* Foreground programs that own process signals only. On Linux/macOS,
 * SIGINT, SIGTERM and SIGHUP request DONE, SIGWINCH repaints and default
 * SIGTSTP/SIGCONT dispositions enable job control. Close restores handlers.
 * Keep the library loaded for the process lifetime. On Windows this does
 * not install signal handlers. On all platforms an isolated Ctrl+C after
 * a stalled paste requests DONE. Pickers return zero for these requests. */
#define TIDAL_STANDALONE 0x20u
/* For CLIs whose host handles signals. After at least 500 ms of silence
 * during bracketed paste, an isolated Ctrl+C requests DONE (zero for
 * pickers), even with TIDAL_HANDLE_CTRL_C. Does not install signal handlers.
 * TIDAL_STANDALONE already includes this behavior. Leave both off if an
 * isolated Ctrl+C inside a slow paste must always be treated as data. */
#define TIDAL_INTERRUPT_PASTE 0x40u
/* Deliver both focus transitions, but withhold key, pointer and paste
 * input while the terminal reports focus loss. A drag or paste cannot
 * resume after focus returns. Cancel any local preview on focus loss.
 * Wakes and built-in Ctrl+C exit still work. With TIDAL_HANDLE_CTRL_C,
 * Ctrl+C is filtered like any other key. Valid for app and picker sessions. */
#define TIDAL_FOCUSED_INPUT 0x80u
/* Additional flags for tidal_app_open_ex with mouse=1. Hover requests
 * unpressed moves (TIDAL_MOUSE_NONE). Select at most one pixel flag.
 * AUTO probes local Kitty only. ZERO and ONE select a known wire origin
 * for other POSIX sessions. All three require confirmed pixel mode and
 * an integral pixel grid. Ordinary cell coordinates remain available. */
#define TIDAL_MOUSE_HOVER 0x100u
#define TIDAL_MOUSE_PIXELS_AUTO 0x200u
#define TIDAL_MOUSE_PIXELS_ZERO 0x400u
#define TIDAL_MOUSE_PIXELS_ONE 0x800u
/* Optional for app_open_ex, app_open_into and test_create. Set once.
 * 0 keeps normal scheduling. 1..240 limits redraws (including request_frame)
 * without starting a timer or delaying input, wakes, ticks or exit. Changes
 * coalesce until the next eligible draw. Resize and focus transitions draw
 * immediately. Invalid rates fail at open/create. For a static initializer
 * on C compilers without __builtin_constant_p, use a known valid constant
 * such as (30u << TIDAL_MAX_REDRAW_FPS_SHIFT). */
#define TIDAL_MAX_REDRAW_FPS_SHIFT 16u
#define TIDAL_MAX_REDRAW_FPS_MASK 0x00ff0000u
#define TIDAL_ENCODE_REDRAW_FPS_(n) \
    ((uint32_t)((uint64_t)(n) <= 240u ? (uint64_t)(n) : 255u) << TIDAL_MAX_REDRAW_FPS_SHIFT)
static inline uint32_t tidal_max_redraw_fps(uint64_t fps) {
    return TIDAL_ENCODE_REDRAW_FPS_(fps);
}
#if defined(__GNUC__) || defined(__clang__)
#define TIDAL_MAX_REDRAW_FPS(n) \
    (__builtin_constant_p(n) ? TIDAL_ENCODE_REDRAW_FPS_(n) : tidal_max_redraw_fps((uint64_t)(n)))
#else
#define TIDAL_MAX_REDRAW_FPS(n) tidal_max_redraw_fps((uint64_t)(n))
#endif
tidal_app *tidal_app_open_ex(uint32_t mouse, uint32_t tick_ms, uint32_t flags, uint32_t inline_rows);
/* Same options as open_ex. Pass an empty pointer slot (*out == NULL).
 * Set wake_out to NULL or pass a second, distinct empty slot to create a
 * waker too. Returns 1 after storing all requested handles, 0 on failure
 * with both slots unchanged. Close the app and destroy the waker separately.
 * Runtimes that can raise exceptions on return from native code can register
 * cleanup for the slots before opening the terminal. */
uint32_t tidal_app_open_into(uint32_t mouse, uint32_t tick_ms, uint32_t flags, uint32_t inline_rows,
                             tidal_app **out, tidal_waker **wake_out);
uint32_t tidal_app_next(tidal_app *app, uint32_t redraw, uint32_t out[6]);
/* After a TIDAL_MOUSE event from next, next_with_waker or poll, read
 * the optional pixel coordinates before requesting the next step.
 * Returns 1 and four little-endian words (zero-based absolute pixel x,
 * pixel y, cell width and height in pixels) or 0 with out unchanged. */
uint32_t tidal_app_mouse_pixels(tidal_app *app, uint32_t out[4]);
/* Wake a blocked UI even when unfocused, without periodic ticks. The UI
 * thread calls next_with_waker instead of next. NULL behaves like next.
 * On TIDAL_WAKE drain your own synchronized queue. out is unchanged.
 * Publish work before notify. Pending notifications coalesce. notify is
 * nonblocking and may be called from any thread (1 success, 0 failure).
 * A waker has a single receiver. The session never retains it. Destroy
 * once after the receiver and all producers stop. create may return NULL. */
tidal_waker *tidal_waker_create(void);
uint32_t tidal_waker_notify(tidal_waker *waker);
void tidal_waker_destroy(tidal_waker *waker);
uint32_t tidal_app_next_with_waker(tidal_app *app, uint32_t redraw, uint32_t out[6], tidal_waker *waker);
/* As next_with_waker with a time limit on waiting for input. Zero checks
 * immediately. Only poll can return TIDAL_IDLE (out unchanged). It neither
 * forces a repaint nor discards pending key sequences on timeout. A
 * rate-limited redraw stays pending across IDLE even with redraw=0 next. */
uint32_t tidal_app_poll(tidal_app *app, uint32_t redraw, uint32_t out[6], tidal_waker *waker,
                        uint32_t timeout_ms);
/* Optional embedded graphics. Call once per DRAW, after resizing ctx and
 * before drawing. Under AUTO, a local Kitty-compatible terminal may display
 * tidal_draw_rgb as pixels. KITTY explicitly selects that protocol. SIXEL
 * requires a known-compatible terminal with private color registers,
 * cursor-relative graphics, text erasure and whole-pixel cell sizes.
 * Measurement is available on Linux and macOS. A host can declare a
 * known size explicitly. SIXEL is never selected automatically. Unknown
 * geometry, oversized panes and panes less than six pixels from the bottom
 * use cells. Forced graphics are invalid in inline or controlling TTY sessions.
 * Mono output, limited memory or a ninth placement uses cells instead.
 * A partial overlay on SIXEL or Kitty keeps pixels if the transferred
 * bitmap has whole pixels per cell on both axes and the visible area fits
 * in 16 rectangles. More complex cuts use cells for that pane.
 * Reissue pictures on every DRAW. Present removes retired placements. Direct
 * tidal_render resolves pending images as ordinary cells. Snapshots leave
 * the transfers pending and show the same cell representation. No
 * input pointer is retained. Returns 1 on success (including fallback). */
enum tidal_image_protocol {
    TIDAL_IMAGES_CELLS = 0, TIDAL_IMAGES_AUTO = 1, TIDAL_IMAGES_KITTY = 2, TIDAL_IMAGES_SIXEL = 3
};
uint32_t tidal_app_images(tidal_app *app, tidal_ctx *ctx, uint32_t protocol);
/* After DRAW, call prepare_frame once before drawing into ctx. It checks
 * dimensions and prepares image output exactly like tidal_app_images,
 * including protocol CELLS. It also stages a monotonic clock and the
 * user's motion preference until present. Returns 1 on success, 0 on
 * failure. The callback runner in tidal_app.h does this automatically.
 * The older tidal_app_images remains supported. */
typedef struct tidal_frame { double seconds; uint32_t focused, reduced_motion; } tidal_frame;
uint32_t tidal_app_prepare_frame(tidal_app *app, tidal_ctx *ctx, uint32_t protocol);
/* Instead of prepare_frame, select SIXEL with explicit cell dimensions
 * in pixels (1..256, excluding borders). Supply the correct dimensions
 * on every DRAW. Successful sizing reports TIDAL_PANE_MEASURED. A screen
 * exceeding 65535 pixels on either axis falls back to cells. */
uint32_t tidal_app_prepare_sixel_frame(tidal_app *app, tidal_ctx *ctx,
                                       uint32_t cell_width, uint32_t cell_height);
/* Returns 1 during a prepared draw, 0 otherwise (out untouched). */
uint32_t tidal_frame_info(const tidal_ctx *ctx, tidal_frame *out);
/* Request just one further draw at 1..240 fps. For multiple requests
 * in one draw, the fastest wins. Any earlier redraw replaces the request.
 * Returns 1 if accepted, 0 if unfocused or motion is reduced, UINT32_MAX
 * outside a prepared draw or for invalid fps. No effect on TICK or WAKE.
 * Call again from that draw only while something is still moving. */
uint32_t tidal_request_frame(tidal_ctx *ctx, uint32_t fps);

/* Native manual clock. Most C programs should use tidal_test_screen in
 * tidal_app.h. These five calls also support hosts with their own runner.
 * Same sizes and flags as an app, no TTY or environment reads. Uses RGB,
 * the cell fallback for images and at most inline_rows rows when nonzero.
 * Destroy with tidal_destroy. Never pass this context to a live session.
 *
 * Filter decoded event words with dispatch before calling your handler.
 * EVENT delivers, IDLE filters and DONE ends the run. Advance once per
 * turn, calling your tick handler only for TICK. Pass reduced_motion as
 * 0 or 1. Begin a draw with redraw=1 if any handler requested a redraw.
 * IDLE skips the draw and keeps any rate-limited redraw pending for a
 * later advance. DRAW opens a scope for frame_info and request_frame.
 * Always end that scope, passing commit=1 for success or 0 to cancel.
 * Returns the ANSI byte count in tidal_output (0 on cancel). Resize with
 * tidal_resize outside a draw, clamping to the inline limit yourself.
 * Invalid calls return UINT32_MAX, or NULL from create. */
tidal_ctx *tidal_test_create(uint32_t width, uint32_t height, uint32_t mouse,
                             uint32_t tick_ms, uint32_t flags, uint32_t inline_rows);
uint32_t tidal_test_dispatch(tidal_ctx *ctx, const uint32_t words[6]);
uint32_t tidal_test_advance(tidal_ctx *ctx, uint32_t elapsed_ms, uint32_t reduced_motion);
uint32_t tidal_test_begin_draw(tidal_ctx *ctx, uint32_t redraw);
uint32_t tidal_test_end_draw(tidal_ctx *ctx, uint32_t commit);

uint32_t tidal_app_present(tidal_app *app, tidal_ctx *ctx);
/* One-way cancellation for a live session. May be called repeatedly from
 * other threads. Signal a waker too to interrupt an input wait immediately.
 * The UI thread still owns polling (DONE) and close. Stop or join every
 * caller before close. Does not install or replace signal handlers. */
void tidal_app_request_stop(tidal_app *app);
/* Linux and macOS hosts that own a signal self-pipe can interrupt blocked
 * output without a helper thread. On the UI thread, attach a dedicated
 * nonblocking pipe read end (fd >= 3) and keep it open and nonblocking
 * until detach (fd = -1) or close. One byte per signal. Bit n in stop_mask
 * requests DONE for signal n (0..31). Other bytes are discarded. Never
 * installs a handler or closes the pipe. Returns 1 on success, 0 if
 * unsupported or invalid. Use only one reader. */
uint32_t tidal_app_watch_signals(tidal_app *app, int32_t fd, uint32_t stop_mask);
uint32_t tidal_app_close(tidal_app *app);
/* Standalone searchable list. Takes over the terminal until selection or
 * cancellation. Supply 1..16384 NUL-terminated UTF-8 labels concatenated
 * into at most 1 MiB total. The prompt accepts 4096 query bytes and
 * strips one final CR, LF or CRLF from a bracketed paste.
 * Color mode as in tidal_set_mode. Returns the
 * original index plus one, zero on cancellation, or UINT32_MAX on failure. */
uint32_t tidal_pick(const uint8_t *labels, uint32_t length, uint32_t mode);
/* Same return values as tidal_pick. Inline pickers disable mouse tracking.
 * TIDAL_STANDALONE, TIDAL_INTERRUPT_PASTE and TIDAL_CONTROLLING_TTY
 * are independent here too. All pickers that open their own terminal
 * apply TIDAL_FOCUSED_INPUT automatically.
 * TIDAL_HANDLE_CTRL_C is invalid, as the picker has no event callback. */
uint32_t tidal_pick_ex(const uint8_t *labels, uint32_t length, uint32_t mode,
                       uint32_t flags, uint32_t inline_rows);
/* As tidal_pick_ex. A notification on cancel requests cancellation and
 * returns zero when consumed, including while unfocused. NULL disables it.
 * Give the picker its own waker. A selection may win a race with notify.
 * Join producers and wait for the picker to return before destroying it. */
uint32_t tidal_pick_with_waker(const uint8_t *labels, uint32_t length, uint32_t mode,
                              uint32_t flags, uint32_t inline_rows, tidal_waker *cancel);
/* As tidal_pick_with_waker with multiple selection. Supply space for one
 * uint32_t per label. Returns the count and writes original zero-based
 * indices in source order. Zero means cancellation, UINT32_MAX failure.
 * Neither cancellation nor failure writes to out. */
uint32_t tidal_pick_many(const uint8_t *labels, uint32_t length, uint32_t mode,
                         uint32_t flags, uint32_t inline_rows, tidal_waker *cancel,
                         uint32_t *out, uint32_t capacity);
#endif

#ifdef __cplusplus
}
#endif
#endif
