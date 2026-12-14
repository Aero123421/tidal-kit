#ifndef TIDAL_APP_H
#define TIDAL_APP_H
/* Optional C11/C++11 helpers for the native ABI in the matching tidal.h.
 * All callbacks run in this header, synchronously on the calling thread. */
#include "tidal.h"
#include <string.h>

#if !defined(__wasm__)
#include <stdlib.h>
#ifdef __cplusplus
extern "C" {
#endif

/* C++11 requires the member types to be declared outside the anonymous union. */
typedef struct tidal_key_fields {
    enum tidal_key_code code;
    uint32_t cp;
} tidal_key_fields;

typedef struct tidal_mouse_fields {
    enum tidal_mouse_button button;
    enum tidal_mouse_kind kind;
    uint32_t x, y; /* zero-based cells for widget routing */
    /* Absolute zero-based pixels when available. Both cell
     * dimensions are zero for a cell-only report. */
    uint32_t pixel_x, pixel_y, cell_w, cell_h;
} tidal_mouse_fields;

/* Typed fields are host-endian. Forward words unchanged to native controls. */
typedef struct tidal_event {
    uint32_t words[6];
    enum tidal_event_kind kind;
    uint32_t mods;
    union {
        tidal_key_fields key;
        tidal_mouse_fields mouse;
        uint32_t focused;
        uint8_t byte;
    };
} tidal_event;

static inline uint32_t tidal_read_word(const uint32_t *word) {
    const unsigned char *p = (const unsigned char *)word;
    return (uint32_t)p[0] | (uint32_t)p[1] << 8 |
           (uint32_t)p[2] << 16 | (uint32_t)p[3] << 24;
}

/* Pass a valid event from tidal_parser_step or a TIDAL_EVENT step. */
static inline tidal_event tidal_decode_event(const uint32_t words[6]) {
    tidal_event e;
    memset(&e, 0, sizeof e);
    memcpy(e.words, words, sizeof e.words);
    e.kind = (enum tidal_event_kind)tidal_read_word(words);
    e.mods = tidal_read_word(words + 3);
    uint32_t code = tidal_read_word(words + 1), cp = tidal_read_word(words + 2);
    switch (e.kind) {
    case TIDAL_KEY:
        e.key.code = (enum tidal_key_code)code;
        e.key.cp = cp;
        break;
    case TIDAL_MOUSE:
        e.mouse.button = (enum tidal_mouse_button)code;
        e.mouse.kind = (enum tidal_mouse_kind)cp;
        e.mouse.x = tidal_read_word(words + 4);
        e.mouse.y = tidal_read_word(words + 5);
        e.mouse.pixel_x = e.mouse.pixel_y = e.mouse.cell_w = e.mouse.cell_h = 0;
        break;
    case TIDAL_FOCUS: e.focused = cp; break;
    case TIDAL_PASTE_BYTE: e.byte = (uint8_t)cp; break;
    default: break;
    }
    return e;
}

/* Construct input for a test or a custom event source. Pass valid fields in
 * host byte order, as documented for tidal_parser_step, with unused fields
 * zero. Both the typed fields and the six little-endian words are populated.
 * This is a constructor, not a parser for untrusted input. */
static inline tidal_event tidal_event_from_fields(enum tidal_event_kind kind,
        uint32_t code, uint32_t cp, uint32_t mods, uint32_t x, uint32_t y) {
    const uint32_t values[6] = {(uint32_t)kind, code, cp, mods, x, y};
    uint32_t words[6];
    unsigned char *p = (unsigned char *)words;
    for (unsigned i = 0; i < 6; ++i)
        for (unsigned j = 0; j < 4; ++j)
            *p++ = (unsigned char)(values[i] >> (8 * j));
    return tidal_decode_event(words);
}

/* cp is a Unicode scalar for TIDAL_KEY_CHAR and zero for other keys. */
static inline tidal_event tidal_key_event(enum tidal_key_code code, uint32_t cp, uint32_t mods) {
    return tidal_event_from_fields(TIDAL_KEY, (uint32_t)code, cp, mods, 0, 0);
}

/* x and y are zero-based cell coordinates. */
static inline tidal_event tidal_mouse_event(enum tidal_mouse_button button,
        enum tidal_mouse_kind kind, uint32_t x, uint32_t y, uint32_t mods) {
    return tidal_event_from_fields(TIDAL_MOUSE, (uint32_t)button, (uint32_t)kind, mods, x, y);
}

/* For TIDAL_MOUSE only. Fractional cell coordinates at the center of
 * the reported pixel, falling back to the center of the reported cell. */
static inline double tidal_mouse_center_x(const tidal_event *e) {
    return e->mouse.cell_w ? (e->mouse.pixel_x + 0.5) / e->mouse.cell_w : e->mouse.x + 0.5;
}
static inline double tidal_mouse_center_y(const tidal_event *e) {
    return e->mouse.cell_h ? (e->mouse.pixel_y + 0.5) / e->mouse.cell_h : e->mouse.y + 0.5;
}

enum tidal_action { TIDAL_IGNORE, TIDAL_REDRAW, TIDAL_QUIT, TIDAL_FAIL };
typedef struct tidal_program {
    /* Paint the full borrowed surface. Nonzero means success. */
    int (*draw)(void *model, tidal_ctx *ctx, tidal_rect screen);
    /* Event is borrowed for TIDAL_EVENT, NULL for TICK, WAKE and IDLE. */
    enum tidal_action (*update)(void *model, enum tidal_step step, const tidal_event *event);
    /* Zero defaults to blocking input on stdin/stdout, cells, no mouse. */
    uint32_t mouse, tick_ms, flags, inline_rows, images;
    uint32_t poll_ms; /* positive enables TIDAL_IDLE on timeout */
    tidal_waker *waker; /* borrowed for the duration of tidal_run */
    /* Only for SIXEL. Zero for both uses host measurement. */
    uint32_t sixel_cell_width, sixel_cell_height;
} tidal_program;

/* Check just NO_COLOR. For all environment hints use tidal_terminal_mode. */
static inline int tidal_no_color(void) {
#if defined(_MSC_VER)
    size_t size = 0;
    return getenv_s(&size, NULL, 0, "NO_COLOR") == 0 && size > 1;
#else
    const char *value = getenv("NO_COLOR");
    return value && *value;
#endif
}

/* NULL on success, otherwise a static diagnostic. Report it after returning,
 * when the session has closed. Callbacks must return normally for cleanup. */
static inline const char *tidal_run(const tidal_program *p, void *model) {
    if (!p || !p->draw || !p->update || p->images > TIDAL_IMAGES_SIXEL ||
        (p->images >= TIDAL_IMAGES_KITTY && ((p->flags & TIDAL_CONTROLLING_TTY) || p->inline_rows)) ||
        ((p->sixel_cell_width || p->sixel_cell_height) &&
         (p->images != TIDAL_IMAGES_SIXEL || !p->sixel_cell_width || !p->sixel_cell_height ||
          p->sixel_cell_width > 256 || p->sixel_cell_height > 256)) ||
        (p->mouse && p->inline_rows))
        return "Invalid Tidal program or terminal options";
    tidal_app *app = tidal_app_open_ex(p->mouse, p->tick_ms, p->flags, p->inline_rows);
    if (!app) return "Cannot open terminal (check TTY, options and session ownership)";

    tidal_ctx *ctx = NULL;
    const char *error = NULL;
    const uint32_t pixel_flags = TIDAL_MOUSE_PIXELS_AUTO | TIDAL_MOUSE_PIXELS_ZERO | TIDAL_MOUSE_PIXELS_ONE;
    uint32_t redraw = 0;
    for (;;) {
        uint32_t words[6];
        uint32_t step = p->poll_ms
            ? tidal_app_poll(app, redraw, words, p->waker, p->poll_ms)
            : tidal_app_next_with_waker(app, redraw, words, p->waker);
        redraw = 0;
        if (step == TIDAL_DONE) break;
        if (step == TIDAL_DRAW) {
            tidal_rect screen = {0, 0, tidal_read_word(words), tidal_read_word(words + 1)};
            if (!ctx) {
                ctx = tidal_create(screen.w, screen.h);
                if (ctx && !tidal_set_mode(ctx, tidal_terminal_mode())) {
                    error = "Cannot set terminal color mode";
                    break;
                }
            } else if (!tidal_resize(ctx, screen.w, screen.h)) {
                error = "Cannot resize drawing surface";
                break;
            }
            if (!ctx) error = "Cannot create drawing surface";
            else if (!(p->sixel_cell_width
                       ? tidal_app_prepare_sixel_frame(app, ctx, p->sixel_cell_width, p->sixel_cell_height)
                       : tidal_app_prepare_frame(app, ctx, p->images))) error = "Cannot prepare frame";
            else if (!p->draw(model, ctx, screen)) error = "Draw callback failed";
            else if (!tidal_app_present(app, ctx)) error = "Cannot present frame";
            if (error) break;
            continue;
        }
        if (step != TIDAL_EVENT && step != TIDAL_TICK && step != TIDAL_WAKE && step != TIDAL_IDLE) {
            error = "Terminal input failed";
            break;
        }
        tidal_event e;
        if (step == TIDAL_EVENT) {
            e = tidal_decode_event(words);
            if (e.kind == TIDAL_MOUSE && (p->flags & pixel_flags)) {
                uint32_t pixels[4];
                if (tidal_app_mouse_pixels(app, pixels)) {
                    e.mouse.pixel_x = tidal_read_word(pixels);
                    e.mouse.pixel_y = tidal_read_word(pixels + 1);
                    e.mouse.cell_w = tidal_read_word(pixels + 2);
                    e.mouse.cell_h = tidal_read_word(pixels + 3);
                }
            }
        }
        enum tidal_action action = p->update(model, (enum tidal_step)step, step == TIDAL_EVENT ? &e : NULL);
        if (action == TIDAL_QUIT) break;
        if (action == TIDAL_REDRAW) redraw = 1;
        else if (action != TIDAL_IGNORE) {
            error = "Update callback failed";
            break;
        }
    }
    tidal_destroy(ctx);
    if (!tidal_app_close(app)) return "Terminal cleanup failed";
    return error;
}

#ifdef __cplusplus
}
#endif
#endif
#endif
